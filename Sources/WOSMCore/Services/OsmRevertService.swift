import Foundation

public struct OsmRevertItem: Equatable {
    public var type: OsmPrimitiveType
    public var id: Int64
    /// Localization key: `Osm.Revert.Action.Delete` / `.Restore` / `.Modify`.
    public var actionKey: String
    /// Localization key: `Osm.Revert.Status.Ready` / `.Changed` / `.Missing`.
    public var statusKey: String
    public var isReady: Bool

    public var objectLabel: String {
        "\(L10n.t("Osm.Upload.Primitive.\(type == .node ? "Node" : (type == .way ? "Way" : "Relation"))")) \(id)"
    }

    public var actionLabel: String { L10n.t(actionKey) }
    public var statusLabel: String { L10n.t(statusKey) }
}

public struct OsmRevertPlan {
    public var changesetId: Int64
    public var items: [OsmRevertItem]
    public var changeXml: String

    public var readyCount: Int { items.filter { $0.isReady }.count }
    public var skippedCount: Int { items.count - readyCount }
}

public struct OsmRevertCloseException: Error {
    public var changesetId: Int64
    public var underlying: Error
}

/// Builds and uploads the inverse of an existing OSM changeset (never rewrites history).
public final class OsmRevertService {
    public static let maximumCommentLength = 255

    private let api: OsmApiClient

    public init(api: OsmApiClient = OsmApiClient()) {
        self.api = api
    }

    // MARK: - Internal primitive representation

    private struct Primitive {
        var type: OsmPrimitiveType
        var id: Int64
        var version: Int
        var visible: Bool
        var changesetId: Int64?
        var lat: Double?
        var lon: Double?
        var nodeIds: [Int64] = []
        var members: [(type: OsmRelationMemberType, ref: Int64, role: String)] = []
        var tags: [(String, String)] = []

        init?(xml node: XmlNode) {
            let typeText = node.localName
            guard let type = OsmPrimitiveType(rawValue: typeText),
                  let id = node.attribute("id").flatMap({ Int64($0) }) else { return nil }
            self.type = type
            self.id = id
            self.version = Int(node.attribute("version") ?? "1") ?? 1
            self.visible = (node.attribute("visible") ?? "true").lowercased() != "false"
            self.changesetId = node.attribute("changeset").flatMap { Int64($0) }
            self.lat = node.attribute("lat").flatMap { Double($0) }
            self.lon = node.attribute("lon").flatMap { Double($0) }
            self.nodeIds = node.children("nd").compactMap { $0.attribute("ref").flatMap { Int64($0) } }
            var memberList: [(OsmRelationMemberType, Int64, String)] = []
            for member in node.children("member") {
                if let t = member.attribute("type"), let mt = OsmRelationMemberType(rawValue: t), let ref = member.attribute("ref").flatMap({ Int64($0) }) {
                    memberList.append((mt, ref, member.attribute("role") ?? ""))
                }
            }
            self.members = memberList
            var tagList: [(String, String)] = []
            for tag in node.children("tag") {
                if let k = tag.attribute("k"), let v = tag.attribute("v") { tagList.append((k, v)) }
            }
            self.tags = tagList
        }

        init(node: OsmNode) {
            type = .node; id = node.id; version = node.version; visible = node.visible; changesetId = node.changesetId
            lat = node.point.latitude; lon = node.point.longitude
            tags = node.tags.sorted(by: { OsmChangeSerializer.ordinalLess($0.key, $1.key) }).map { ($0.key, $0.value) }
        }

        init(way: OsmWay) {
            type = .way; id = way.id; version = way.version; visible = way.visible; changesetId = way.changesetId
            nodeIds = way.nodeIds
            tags = way.tags.sorted(by: { OsmChangeSerializer.ordinalLess($0.key, $1.key) }).map { ($0.key, $0.value) }
        }

        init(relation: OsmRelation) {
            type = .relation; id = relation.id; version = relation.version; visible = relation.visible; changesetId = relation.changesetId
            members = relation.members.map { ($0.type, $0.id, $0.role) }
            tags = relation.tags.sorted(by: { OsmChangeSerializer.ordinalLess($0.key, $1.key) }).map { ($0.key, $0.value) }
        }

        static func from(dataset: OsmDataset, type: OsmPrimitiveType, id: Int64) -> Primitive? {
            switch type {
            case .node: return dataset.nodes[id].map { Primitive(node: $0) }
            case .way: return dataset.ways[id].map { Primitive(way: $0) }
            case .relation: return dataset.relations[id].map { Primitive(relation: $0) }
            }
        }
    }

    private struct Change {
        var type: OsmPrimitiveType
        var id: Int64
        var old: Primitive?
        var new: Primitive?
        var isDeleteOperation: Bool
    }

    private struct Candidate {
        var type: OsmPrimitiveType
        var id: Int64
        var old: Primitive?
        var expectedVersion: Int
        var isDelete: Bool
        var undelete: Bool
    }

    // MARK: - Prepare

    public func prepare(apiBaseUrl: String, changesetId: Int64, completion: @escaping (Result<OsmRevertPlan, Error>) -> Void) {
        api.downloadChangeset(apiBaseUrl: apiBaseUrl, changesetId: changesetId) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
                return
            case .success(let xml):
                let changes: [Change]
                do {
                    changes = try self.parseChanges(xml)
                } catch {
                    completion(.failure(error))
                    return
                }
                let members = changes.map { change -> OsmRelationMember in
                    let memberType: OsmRelationMemberType
                    switch change.type {
                    case .node: memberType = .node
                    case .way: memberType = .way
                    case .relation: memberType = .relation
                    }
                    return OsmRelationMember(type: memberType, id: change.id, role: "")
                }
                self.api.downloadPrimitives(apiBaseUrl: apiBaseUrl, members: members) { primitivesResult in
                    switch primitivesResult {
                    case .failure(let error):
                        completion(.failure(error))
                        return
                    case .success(let download):
                        let current = OsmXmlObjects.parseObjects(download.xml)
                        // Fetch history for delete-section changes (highest version backs the check).
                        let deleteChanges = changes.filter { $0.isDeleteOperation }
                        self.fetchHistories(changes: deleteChanges, apiBaseUrl: apiBaseUrl) { historiesResult in
                            switch historiesResult {
                            case .failure(let error):
                                completion(.failure(error))
                            case .success(let histories):
                                do {
                                    let plan = try self.buildPlan(changesetId: changesetId, changes: changes, current: current, histories: histories)
                                    completion(.success(plan))
                                } catch {
                                    completion(.failure(error))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func parseChanges(_ xml: String) throws -> [Change] {
        guard let data = xml.data(using: .utf8), let root = try? XmlReader.parse(data) else {
            throw OsmApiError.invalidData("The changeset response could not be parsed.")
        }
        var changes: [Change] = []
        var seen = Set<OsmObjectKey>()

        func add(_ change: Change) throws {
            let key = OsmObjectKey(type: change.type, id: change.id)
            if !seen.insert(key).inserted {
                throw OsmApiError.invalidData("The changeset contains duplicate objects of the same type and id.")
            }
            changes.append(change)
        }

        func primitives(in node: XmlNode) -> [Primitive] {
            var list: [Primitive] = []
            for type in ["node", "way", "relation"] {
                for child in node.children(type) {
                    if let primitive = Primitive(xml: child) { list.append(primitive) }
                }
            }
            return list
        }

        for section in root.children {
            switch section.localName {
            case "create":
                for primitive in primitives(in: section) {
                    try add(Change(type: primitive.type, id: primitive.id, old: nil, new: primitive, isDeleteOperation: false))
                }
            case "modify":
                let oldNode = section.first("old")
                let newNode = section.first("new")
                guard let oldElement = oldNode, let newElement = newNode else {
                    throw OsmApiError.invalidData("The modify operation is missing its old or new element set.")
                }
                let oldList = primitives(in: oldElement)
                let newList = primitives(in: newElement)
                var oldByKey: [OsmObjectKey: Primitive] = [:]
                for item in oldList { oldByKey[OsmObjectKey(type: item.type, id: item.id)] = item }
                var matched = Set<OsmObjectKey>()
                for item in newList {
                    let key = OsmObjectKey(type: item.type, id: item.id)
                    guard let old = oldByKey[key] else {
                        throw OsmApiError.invalidData("The modify operation pairs objects that do not match.")
                    }
                    matched.insert(key)
                    try add(Change(type: item.type, id: item.id, old: old, new: item, isDeleteOperation: false))
                }
                if matched.count != oldByKey.count {
                    throw OsmApiError.invalidData("The modify operation pairs objects that do not match.")
                }
            case "delete":
                let hasOld = section.first("old") != nil
                let hasNew = section.first("new") != nil
                if hasNew && !hasOld {
                    throw OsmApiError.invalidData("The delete operation contains a new element without an old element.")
                }
                if hasOld {
                    let oldList = primitives(in: section.first("old")!)
                    let newList = hasNew ? primitives(in: section.first("new")!) : []
                    if newList.isEmpty {
                        for item in oldList {
                            try add(Change(type: item.type, id: item.id, old: item, new: item, isDeleteOperation: true))
                        }
                    } else {
                        var oldByKey: [OsmObjectKey: Primitive] = [:]
                        for item in oldList { oldByKey[OsmObjectKey(type: item.type, id: item.id)] = item }
                        var matched = Set<OsmObjectKey>()
                        for item in newList {
                            let key = OsmObjectKey(type: item.type, id: item.id)
                            guard let old = oldByKey[key] else {
                                throw OsmApiError.invalidData("The delete operation pairs objects that do not match.")
                            }
                            matched.insert(key)
                            try add(Change(type: item.type, id: item.id, old: old, new: item, isDeleteOperation: true))
                        }
                        if matched.count != oldByKey.count {
                            throw OsmApiError.invalidData("The delete operation pairs objects that do not match.")
                        }
                    }
                } else {
                    let bare = primitives(in: section)
                    if bare.isEmpty {
                        throw OsmApiError.invalidData("The delete operation contains no objects.")
                    }
                    for item in bare {
                        try add(Change(type: item.type, id: item.id, old: item, new: item, isDeleteOperation: true))
                    }
                }
            default:
                if ["node", "way", "relation"].contains(section.localName) {
                    throw OsmApiError.invalidData("The changeset contains an unsupported operation element.")
                }
                throw OsmApiError.invalidData("The changeset contains an unsupported operation element.")
            }
        }
        if changes.isEmpty {
            throw OsmApiError.invalidData("The changeset contains no supported OSM primitives.")
        }
        return changes
    }

    private func fetchHistories(changes: [Change], apiBaseUrl: String, completion: @escaping (Result<[OsmObjectKey: Primitive], Error>) -> Void) {
        guard !changes.isEmpty else {
            completion(.success([:]))
            return
        }
        let lock = NSLock()
        let semaphore = DispatchSemaphore(value: 4)
        var remaining = changes.count
        var histories: [OsmObjectKey: Primitive] = [:]
        var firstError: Error?
        for change in changes {
            DispatchQueue.global(qos: .userInitiated).async {
                semaphore.wait()
                self.api.downloadPrimitiveHistory(apiBaseUrl: apiBaseUrl, type: change.type, id: change.id) { result in
                    defer { semaphore.signal() }
                    lock.lock()
                    switch result {
                    case .success(let xml):
                        if let data = xml.data(using: .utf8), let root = try? XmlReader.parse(data) {
                            var best: Primitive?
                            for type in ["node", "way", "relation"] {
                                for child in root.children(type) {
                                    if let primitive = Primitive(xml: child), best == nil || primitive.version > best!.version {
                                        best = primitive
                                    }
                                }
                            }
                            if let best = best { histories[OsmObjectKey(type: change.type, id: change.id)] = best }
                        }
                    case .failure(let error):
                        if firstError == nil { firstError = error }
                    }
                    remaining -= 1
                    let done = remaining == 0
                    let error = firstError
                    let collected = histories
                    lock.unlock()
                    if done {
                        DispatchQueue.main.async {
                            if let error = error {
                                completion(.failure(error))
                            } else {
                                completion(.success(collected))
                            }
                        }
                    }
                }
            }
        }
    }

    private func buildPlan(changesetId: Int64, changes: [Change], current: OsmDataset, histories: [OsmObjectKey: Primitive]) throws -> OsmRevertPlan {
        var items: [OsmRevertItem] = []
        var candidates: [Candidate] = []
        let readyKey = "Osm.Revert.Status.Ready"
        let changedKey = "Osm.Revert.Status.Changed"
        let missingKey = "Osm.Revert.Status.Missing"
        for change in changes {
            let key = OsmObjectKey(type: change.type, id: change.id)
            var currentPrimitive = Primitive.from(dataset: current, type: change.type, id: change.id)
            let isDeletedInTarget = change.isDeleteOperation || (change.new?.visible == false)
            var expectedVersion = change.new?.version ?? 1
            if change.isDeleteOperation {
                if let history = histories[key] {
                    currentPrimitive = history
                    expectedVersion = history.version
                }
            }
            func skipped(_ statusKey: String) {
                items.append(OsmRevertItem(type: change.type, id: change.id, actionKey: "Osm.Revert.Action.Modify", statusKey: statusKey, isReady: false))
            }
            guard let currentPrimitive = currentPrimitive else { skipped(missingKey); continue }
            if currentPrimitive.version != expectedVersion { skipped(changedKey); continue }
            if (currentPrimitive.visible == false) != isDeletedInTarget { skipped(changedKey); continue }
            if change.isDeleteOperation && currentPrimitive.changesetId != changesetId { skipped(changedKey); continue }
            if let old = change.old {
                if change.new == nil { skipped(changedKey); continue }
                if !old.visible && !change.isDeleteOperation {
                    throw OsmApiError.invalidData("The changeset contains an unsupported invisible previous version.")
                }
                let actionKey = change.isDeleteOperation ? "Osm.Revert.Action.Restore" : "Osm.Revert.Action.Modify"
                items.append(OsmRevertItem(type: change.type, id: change.id, actionKey: actionKey, statusKey: readyKey, isReady: true))
                candidates.append(Candidate(type: change.type, id: change.id, old: old, expectedVersion: expectedVersion, isDelete: false, undelete: change.isDeleteOperation))
            } else {
                // The target changeset created this object: revert by deleting it.
                items.append(OsmRevertItem(type: change.type, id: change.id, actionKey: "Osm.Revert.Action.Delete", statusKey: readyKey, isReady: true))
                candidates.append(Candidate(type: change.type, id: change.id, old: nil, expectedVersion: change.new?.version ?? expectedVersion, isDelete: true, undelete: false))
            }
        }
        let changeXml = try buildChangeXml(candidates: candidates)
        return OsmRevertPlan(changesetId: changesetId, items: items, changeXml: changeXml)
    }

    private func buildChangeXml(candidates: [Candidate]) throws -> String {
        var out = "<osmChange version=\"0.6\">"
        let modifyCandidates = candidates.filter { !$0.isDelete }
        if !modifyCandidates.isEmpty {
            out += "<modify>"
            for type in [OsmPrimitiveType.node, .way, .relation] {
                for candidate in modifyCandidates where candidate.type == type {
                    guard let old = candidate.old else { continue }
                    var attributes = "id=\"\(candidate.id)\" version=\"\(candidate.expectedVersion)\" changeset=\"0\""
                    if candidate.undelete {
                        attributes += " visible=\"true\""
                    }
                    if type == .node {
                        guard let lat = old.lat, let lon = old.lon else {
                            throw OsmApiError.invalidData("The changeset contains a node without coordinates.")
                        }
                        attributes += " lat=\"\(GeoFormat.number(lat))\" lon=\"\(GeoFormat.number(lon))\""
                        out += "<node \(attributes)>"
                        for tag in old.tags { out += "<tag k=\"\(XmlEscape.attribute(tag.0))\" v=\"\(XmlEscape.attribute(tag.1))\"/>" }
                        out += "</node>"
                    } else if type == .way {
                        out += "<way \(attributes)>"
                        for ref in old.nodeIds { out += "<nd ref=\"\(ref)\"/>" }
                        for tag in old.tags { out += "<tag k=\"\(XmlEscape.attribute(tag.0))\" v=\"\(XmlEscape.attribute(tag.1))\"/>" }
                        out += "</way>"
                    } else {
                        out += "<relation \(attributes)>"
                        for member in old.members { out += "<member type=\"\(member.type.rawValue)\" ref=\"\(member.ref)\" role=\"\(XmlEscape.attribute(member.role))\"/>" }
                        for tag in old.tags { out += "<tag k=\"\(XmlEscape.attribute(tag.0))\" v=\"\(XmlEscape.attribute(tag.1))\"/>" }
                        out += "</relation>"
                    }
                }
            }
            out += "</modify>"
        }
        let deleteCandidates = candidates.filter { $0.isDelete }
        if !deleteCandidates.isEmpty {
            out += "<delete>"
            for type in [OsmPrimitiveType.relation, .way, .node] {
                for candidate in deleteCandidates where candidate.type == type {
                    out += "<\(type.rawValue) id=\"\(candidate.id)\" version=\"\(candidate.expectedVersion)\" changeset=\"0\"/>"
                }
            }
            out += "</delete>"
        }
        out += "</osmChange>"
        return out
    }

    // MARK: - Upload

    public func upload(apiBaseUrl: String, credential: OsmAccountCredential, plan: OsmRevertPlan, reason: String, completion: @escaping (Result<Int64, Error>) -> Void) {
        let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedReason.isEmpty else {
            DispatchQueue.main.async { completion(.failure(OsmApiError.invalidData(L10n.t("Osm.Revert.ReasonRequired")))) }
            return
        }
        let comment = "Revert changeset \(plan.changesetId): \(trimmedReason)"
        guard comment.count <= OsmRevertService.maximumCommentLength else {
            DispatchQueue.main.async { completion(.failure(OsmApiError.invalidData(L10n.t("Osm.Revert.ReasonTooLong")))) }
            return
        }
        guard plan.readyCount > 0 else {
            DispatchQueue.main.async { completion(.failure(OsmApiError.invalidData("There are no objects to revert."))) }
            return
        }
        api.createRevertChangeset(apiBaseUrl: apiBaseUrl, credential: credential, revertedChangesetId: plan.changesetId, comment: comment) { [weak self] createResult in
            guard let self = self else { return }
            switch createResult {
            case .failure(let error):
                completion(.failure(error))
            case .success(let newChangesetId):
                let xml = OsmChangeUploadCoordinator.restamp(plan.changeXml, changesetId: newChangesetId)
                self.api.uploadChanges(apiBaseUrl: apiBaseUrl, credential: credential, changesetId: newChangesetId, changeXml: xml) { uploadResult in
                    let uploadOutcome: Result<Void, Error>
                    switch uploadResult {
                    case .failure(let error):
                        uploadOutcome = .failure(error)
                    case .success(let responseXml):
                        do {
                            try self.validateDiffResult(responseXml, plan: plan)
                            uploadOutcome = .success(())
                        } catch {
                            uploadOutcome = .failure(error)
                        }
                    }
                    // Always close the changeset.
                    self.api.closeChangeset(apiBaseUrl: apiBaseUrl, credential: credential, changesetId: newChangesetId) { closeResult in
                        switch closeResult {
                        case .success:
                            switch uploadOutcome {
                            case .success:
                                completion(.success(newChangesetId))
                            case .failure(let error):
                                completion(.failure(error))
                            }
                        case .failure(let closeError):
                            switch uploadOutcome {
                            case .success:
                                Logger.error("Failed to close OSM revert changeset \(newChangesetId)", closeError)
                                completion(.failure(OsmRevertCloseException(changesetId: newChangesetId, underlying: closeError)))
                            case .failure(let uploadError):
                                Logger.error("Failed to close OSM revert changeset \(newChangesetId)", closeError)
                                completion(.failure(uploadError))
                            }
                        }
                    }
                }
            }
        }
    }

    private func validateDiffResult(_ xml: String, plan: OsmRevertPlan) throws {
        guard let data = xml.data(using: .utf8), let root = try? XmlReader.parse(data), root.localName == "diffResult" else {
            throw OsmApiError.invalidData("OSM accepted the revert upload but its diff result did not report every planned object. Check the new changeset before retrying.")
        }
        var reported = Set<OsmObjectKey>()
        for type in [OsmPrimitiveType.node, .way, .relation] {
            for child in root.children(type.rawValue) {
                if let oldId = child.attribute("old_id").flatMap({ Int64($0) }) {
                    reported.insert(OsmObjectKey(type: type, id: oldId))
                }
            }
        }
        for item in plan.items where item.isReady {
            if !reported.contains(OsmObjectKey(type: item.type, id: item.id)) {
                throw OsmApiError.invalidData("OSM accepted the revert upload but its diff result did not report every planned object. Check the new changeset before retrying.")
            }
        }
    }
}
