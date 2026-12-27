import Foundation

public enum OsmUploadStrategy: String {
    case singleRequest
    case chunked
    case individualObjects
}

public struct OsmUploadProgress {
    public var batchLabel: String
    public var operation: String
    public var batchObjectCount: Int
    public var completedObjectCount: Int
    public var totalObjectCount: Int
}

/// Details of the batch that failed, attached to upload errors for user-facing diagnostics.
public struct OsmUploadBatchInfo {
    public var batchLabel: String
    public var operation: String
    public var objects: String
    public var objectCount: Int
    public var xmlBytes: Int
    public var successfulBatches: [String]
}

/// Error raised by the coordinator; carries the underlying API error plus batch context.
public struct OsmUploadError: Error, LocalizedError {
    public let apiError: OsmApiError
    public let batch: OsmUploadBatchInfo?

    public var statusCode: Int? { apiError.statusCode }

    public var errorDescription: String? { apiError.errorDescription }
}

public struct OsmUploadOutcome {
    public var responseXml: String
    public var changesetIds: [Int64]
}

/// Splits an `<osmChange>` document into batches and uploads them with 413 splitting and
/// changeset rotation on bounding-box limit errors, applying partial results as batches succeed.
public final class OsmChangeUploadCoordinator {
    public static let defaultChunkSize = 1000

    private let api: OsmApiClient
    private let apiBaseUrl: String
    private let credential: OsmAccountCredential

    public init(api: OsmApiClient = OsmApiClient(), apiBaseUrl: String, credential: OsmAccountCredential) {
        self.api = api
        self.apiBaseUrl = apiBaseUrl
        self.credential = credential
    }

    // MARK: - Parsed change document

    struct ChangePrimitive {
        let type: OsmPrimitiveType
        let id: Int64
        let version: Int
        let lat: String?
        let lon: String?
        let nodeIds: [Int64]
        let members: [(type: OsmRelationMemberType, ref: Int64, role: String)]
        let tags: [(String, String)]
    }

    struct ChangeOperation {
        let name: String
        let attributes: [(String, String)]
        var primitives: [ChangePrimitive]
    }

    struct UploadBatch {
        var label: String
        let operation: String
        let operationAttributes: [(String, String)]
        var primitives: [ChangePrimitive]
    }

    static func parseChangeDocument(_ xml: String) -> [ChangeOperation] {
        guard let data = xml.data(using: .utf8), let root = try? XmlReader.parse(data) else { return [] }
        var operations: [ChangeOperation] = []
        for section in root.children {
            let name = section.localName
            guard ["create", "modify", "delete"].contains(name) else { continue }
            var attributes: [(String, String)] = []
            for (key, value) in section.attributes.sorted(by: { $0.key < $1.key }) {
                attributes.append((key, value))
            }
            var primitives: [ChangePrimitive] = []
            for type in [OsmPrimitiveType.node, .way, .relation] {
                for element in section.children(type.rawValue) {
                    guard let id = element.attribute("id").flatMap({ Int64($0) }) else { continue }
                    let version = Int(element.attribute("version") ?? "1") ?? 1
                    let nodeIds = element.children("nd").compactMap { $0.attribute("ref").flatMap { Int64($0) } }
                    var members: [(OsmRelationMemberType, Int64, String)] = []
                    for member in element.children("member") {
                        guard let typeText = member.attribute("type"), let memberType = OsmRelationMemberType(rawValue: typeText),
                              let ref = member.attribute("ref").flatMap({ Int64($0) }) else { continue }
                        members.append((memberType, ref, member.attribute("role") ?? ""))
                    }
                    var tags: [(String, String)] = []
                    for tag in element.children("tag") {
                        if let key = tag.attribute("k"), let value = tag.attribute("v") { tags.append((key, value)) }
                    }
                    primitives.append(ChangePrimitive(type: type, id: id, version: version,
                                                      lat: element.attribute("lat"), lon: element.attribute("lon"),
                                                      nodeIds: nodeIds, members: members, tags: tags))
                }
            }
            operations.append(ChangeOperation(name: name, attributes: attributes, primitives: primitives))
        }
        return operations
    }

    /// Splits the change document into batches in the original phase order:
    /// create node/way/relation, modify node/way/relation, delete relation/way/node.
    static func createBatches(changeXml: String, batchLimit: Int) -> [UploadBatch] {
        guard batchLimit > 0 else { return [] }
        let operations = parseChangeDocument(changeXml)
        var batches: [UploadBatch] = []
        let phases: [(op: String, types: [OsmPrimitiveType])] = [
            ("create", [.node, .way, .relation]),
            ("modify", [.node, .way, .relation]),
            ("delete", [.relation, .way, .node]),
        ]
        for phase in phases {
            guard let operation = operations.first(where: { $0.name == phase.op }) else { continue }
            for type in phase.types {
                let primitives = operation.primitives.filter { $0.type == type }
                guard !primitives.isEmpty else { continue }
                var index = 0
                while index < primitives.count {
                    let end = min(index + batchLimit, primitives.count)
                    let chunk = Array(primitives[index..<end])
                    batches.append(UploadBatch(label: "", operation: operation.name, operationAttributes: operation.attributes, primitives: chunk))
                    index = end
                }
            }
        }
        let count = batches.count
        for i in 0..<count {
            batches[i].label = "\(i + 1)/\(count)"
        }
        return batches
    }

    // MARK: - Batch XML serialization

    static func serializeBatch(_ batch: UploadBatch, changesetId: Int64, mappings: [OsmObjectKey: (newId: Int64, newVersion: Int)]) -> String {
        var out = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
        out += "<osmChange version=\"0.6\" generator=\"\(XmlEscape.attribute("WOSM-macOS-\(AppInfo.version)"))\">\n"
        var opAttributes = ""
        for (key, value) in batch.operationAttributes {
            opAttributes += " \(key)=\"\(XmlEscape.attribute(value))\""
        }
        out += "  <\(batch.operation)\(opAttributes)>\n"
        for primitive in batch.primitives {
            out += serializePrimitive(primitive, changesetId: changesetId, mappings: mappings, indent: "    ")
        }
        out += "  </\(batch.operation)>\n</osmChange>\n"
        return out
    }

    static func serializePrimitive(_ primitive: ChangePrimitive, changesetId: Int64, mappings: [OsmObjectKey: (newId: Int64, newVersion: Int)], indent: String, forceDelete: Bool = false) -> String {
        let mappedId = mappings[OsmObjectKey(type: primitive.type, id: primitive.id)]?.newId ?? primitive.id
        let typeName = primitive.type.rawValue
        if primitive.nodeIds.isEmpty && primitive.members.isEmpty && primitive.tags.isEmpty && primitive.lat == nil {
            return "\(indent)<\(typeName) id=\"\(mappedId)\" version=\"\(primitive.version)\" changeset=\"\(changesetId)\" />\n"
        }
        if forceDelete {
            return "\(indent)<\(typeName) id=\"\(mappedId)\" version=\"\(primitive.version)\" changeset=\"\(changesetId)\" />\n"
        }
        var out = "\(indent)<\(typeName) id=\"\(mappedId)\" version=\"\(primitive.version)\" changeset=\"\(changesetId)\""
        if let lat = primitive.lat, let lon = primitive.lon {
            out += " lat=\"\(lat)\" lon=\"\(lon)\""
        }
        out += ">\n"
        switch primitive.type {
        case .node:
            break
        case .way:
            for ref in primitive.nodeIds {
                let mappedRef = mappings[OsmObjectKey(type: .node, id: ref)]?.newId ?? ref
                out += "\(indent)  <nd ref=\"\(mappedRef)\" />\n"
            }
        case .relation:
            for member in primitive.members {
                let memberType: OsmPrimitiveType
                switch member.type {
                case .node: memberType = .node
                case .way: memberType = .way
                case .relation: memberType = .relation
                }
                let mappedRef = mappings[OsmObjectKey(type: memberType, id: member.ref)]?.newId ?? member.ref
                out += "\(indent)  <member type=\"\(member.type.rawValue)\" ref=\"\(mappedRef)\" role=\"\(XmlEscape.attribute(member.role))\" />\n"
            }
        }
        for (key, value) in primitive.tags {
            out += "\(indent)  <tag k=\"\(XmlEscape.attribute(key))\" v=\"\(XmlEscape.attribute(value))\" />\n"
        }
        out += "\(indent)</\(typeName)>\n"
        return out
    }

    static func describe(_ primitives: [ChangePrimitive]) -> String {
        let first = primitives.prefix(8).map { "\($0.type.rawValue) \($0.id)" }.joined(separator: ", ")
        return primitives.count > 8 ? first + ", ... +\(primitives.count - 8)" : first
    }

    private static func diffResultChildElements(_ responseXml: String) -> [String] {
        guard let data = responseXml.data(using: .utf8), let root = try? XmlReader.parse(data) else { return [] }
        return root.children.map { serializeElement($0) }
    }

    private static func serializeElement(_ node: XmlNode) -> String {
        var out = "<\(node.localName)"
        for (key, value) in node.attributes { out += " \(key)=\"\(XmlEscape.attribute(value))\"" }
        if node.children.isEmpty {
            return out + " />"
        }
        out += ">" + node.children.map { serializeElement($0) }.joined() + "</\(node.localName)>"
        return out
    }

    /// Replaces every `changeset="..."` attribute value in the XML with `changesetId`.
    static func restamp(_ xml: String, changesetId: Int64) -> String {
        guard let regex = try? NSRegularExpression(pattern: "changeset=\"[^\"]*\"") else { return xml }
        return regex.stringByReplacingMatches(in: xml, options: [], range: NSRange(xml.startIndex..<xml.endIndex, in: xml), withTemplate: "changeset=\"\(changesetId)\"")
    }

    // MARK: - Upload entry point

    /// Uploads `build` using the chosen strategy. `createAdditionalChangeset` is called when the
    /// server reports a changeset bounding-box limit; it must create and return a new changeset id.
    public func upload(
        document: MapDocument,
        build: OsmChangeBuildResult,
        strategy: OsmUploadStrategy,
        chunkSize: Int,
        createAdditionalChangeset: @escaping (@escaping (Result<Int64, Error>) -> Void) -> Void,
        progress: ((OsmUploadProgress) -> Void)? = nil,
        completion: @escaping (Result<OsmUploadOutcome, Error>) -> Void
    ) {
        if strategy == .chunked && chunkSize <= 0 {
            DispatchQueue.main.async { completion(.failure(OsmApiError.invalidData("Chunk size must be a positive whole number."))) }
            return
        }
        let totalObjects = build.totalCount
        Logger.info("OSM upload started: strategy=\(strategy.rawValue); objects=\(totalObjects); chunkSize=\(chunkSize).")
        switch strategy {
        case .singleRequest:
            uploadSingle(document: document, build: build, changesetId: build.changesetId, rotated: false, totalObjects: totalObjects,
                         createAdditionalChangeset: createAdditionalChangeset, progress: progress, completion: completion)
        case .chunked, .individualObjects:
            let limit = strategy == .individualObjects ? 1 : chunkSize
            let batches = OsmChangeUploadCoordinator.createBatches(changeXml: build.xml, batchLimit: limit)
            var state = BatchUploadState(document: document, build: build, batches: batches, totalObjects: totalObjects)
            state.changesetIds = [build.changesetId]
            uploadNextBatch(state: state, createAdditionalChangeset: createAdditionalChangeset, progress: progress, completion: completion)
        }
    }

    private struct BatchUploadState {
        let document: MapDocument
        let build: OsmChangeBuildResult
        let batches: [UploadBatch]
        let totalObjects: Int
        var index = 0
        var currentChangesetId: Int64 = 0
        var changesetIds: [Int64] = []
        var mappings: [OsmObjectKey: (newId: Int64, newVersion: Int)] = [:]
        var successfulBatches: [String] = []
        var completedObjects = 0
        var combinedResponseChildren: [String] = []
    }

    // MARK: - Single request

    private func uploadSingle(document: MapDocument, build: OsmChangeBuildResult, changesetId: Int64, rotated: Bool, totalObjects: Int,
                              createAdditionalChangeset: @escaping (@escaping (Result<Int64, Error>) -> Void) -> Void,
                              progress: ((OsmUploadProgress) -> Void)?,
                              completion: @escaping (Result<OsmUploadOutcome, Error>) -> Void) {
        let xml = OsmChangeUploadCoordinator.restamp(build.xml, changesetId: changesetId)
        api.uploadChanges(apiBaseUrl: apiBaseUrl, credential: credential, changesetId: changesetId, changeXml: xml) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let responseXml):
                let mappings = OsmChangeSerializer.parseDiffMappings(responseXml)
                do {
                    try OsmChangeSerializer.validateResponseCoversBatch(batchXml: xml, mappings: mappings)
                } catch {
                    completion(.failure(error))
                    return
                }
                progress?(OsmUploadProgress(batchLabel: "1/1", operation: "single request", batchObjectCount: totalObjects, completedObjectCount: totalObjects, totalObjectCount: totalObjects))
                Logger.info("OSM upload succeeded: batch=1/1; operation=single request; objects=\(totalObjects); response=\(responseXml.replacingOccurrences(of: "\n", with: " "))")
                completion(.success(OsmUploadOutcome(responseXml: responseXml, changesetIds: [changesetId])))
            case .failure(let error):
                guard let apiError = error as? OsmApiError else {
                    Logger.error("OSM upload failed", error)
                    completion(.failure(error))
                    return
                }
                let context = OsmUploadBatchInfo(batchLabel: "1/1", operation: "single request", objects: "\(totalObjects) objects", objectCount: totalObjects, xmlBytes: xml.utf8.count, successfulBatches: [])
                if apiError.isChangesetBoundingBoxLimitExceeded && !rotated {
                    Logger.info("OSM upload hit changeset bounding box limit; rotating changeset and retrying.")
                    createAdditionalChangeset { createResult in
                        switch createResult {
                        case .failure(let createError):
                            completion(.failure(createError))
                        case .success(let newId):
                            self.uploadSingle(document: document, build: build, changesetId: newId, rotated: true, totalObjects: totalObjects,
                                               createAdditionalChangeset: createAdditionalChangeset, progress: progress) { retryResult in
                                switch retryResult {
                                case .success(var outcome):
                                    outcome.changesetIds.insert(changesetId, at: 0)
                                    completion(.success(outcome))
                                case .failure(let retryError):
                                    if let retryApi = retryError as? OsmApiError, retryApi.statusCode == 413, !retryApi.isChangesetBoundingBoxLimitExceeded {
                                        // Fall back to chunked upload on the rotated changeset.
                                        self.fallbackToChunked(document: document, build: build, changesetId: newId, totalObjects: totalObjects, createAdditionalChangeset: createAdditionalChangeset, progress: progress, completion: completion)
                                    } else if let retryApi = retryError as? OsmApiError {
                                        completion(.failure(OsmUploadError(apiError: retryApi, batch: context)))
                                    } else {
                                        completion(.failure(retryError))
                                    }
                                }
                            }
                        }
                    }
                    return
                }
                if apiError.statusCode == 413 {
                    // Too large for a single request: fall back to chunked upload.
                    self.fallbackToChunked(document: document, build: build, changesetId: changesetId, totalObjects: totalObjects, createAdditionalChangeset: createAdditionalChangeset, progress: progress, completion: completion)
                    return
                }
                Logger.error("OSM upload failed: batch=1/1; operation=single request; objectCount=\(totalObjects); xmlBytes=\(xml.utf8.count); status=\(apiError.statusCode ?? 0); body=\(apiError.responseBody)")
                completion(.failure(OsmUploadError(apiError: apiError, batch: context)))
            }
        }
    }

    private func fallbackToChunked(document: MapDocument, build: OsmChangeBuildResult, changesetId: Int64, totalObjects: Int,
                                   createAdditionalChangeset: @escaping (@escaping (Result<Int64, Error>) -> Void) -> Void,
                                   progress: ((OsmUploadProgress) -> Void)?,
                                   completion: @escaping (Result<OsmUploadOutcome, Error>) -> Void) {
        let batches = OsmChangeUploadCoordinator.createBatches(changeXml: build.xml, batchLimit: OsmChangeUploadCoordinator.defaultChunkSize)
        var state = BatchUploadState(document: document, build: build, batches: batches, totalObjects: totalObjects)
        state.currentChangesetId = changesetId
        state.changesetIds = [changesetId]
        uploadNextBatch(state: state, createAdditionalChangeset: createAdditionalChangeset, progress: progress, completion: completion)
    }

    // MARK: - Batch upload

    private func uploadNextBatch(state: BatchUploadState, createAdditionalChangeset: @escaping (@escaping (Result<Int64, Error>) -> Void) -> Void,
                                 progress: ((OsmUploadProgress) -> Void)?,
                                 completion: @escaping (Result<OsmUploadOutcome, Error>) -> Void) {
        var state = state
        guard state.index < state.batches.count else {
            var xml = "<diffResult version=\"0.6\" generator=\"\(XmlEscape.attribute("WOSM-macOS-\(AppInfo.version)"))\">\n"
            for child in state.combinedResponseChildren { xml += "  \(child)\n" }
            xml += "</diffResult>\n"
            completion(.success(OsmUploadOutcome(responseXml: xml, changesetIds: state.changesetIds)))
            return
        }
        let batch = state.batches[state.index]
        let changesetId = state.currentChangesetId == 0 ? state.build.changesetId : state.currentChangesetId
        uploadBatch(batch, state: state, changesetId: changesetId, allowRotation: true, createAdditionalChangeset: createAdditionalChangeset, progress: progress) { pieceResult in
            switch pieceResult {
            case .failure(let error):
                completion(.failure(error))
            case .success(let piece):
                state.mappings.merge(piece.mappings) { _, new in new }
                state.combinedResponseChildren.append(contentsOf: piece.responseChildren)
                state.successfulBatches.append(contentsOf: piece.successfulBatchLabels)
                state.completedObjects += piece.uploadedObjects
                state.changesetIds.append(contentsOf: piece.createdChangesetIds)
                if let lastChangeset = piece.createdChangesetIds.last { state.currentChangesetId = lastChangeset }
                state.index += 1
                self.uploadNextBatch(state: state, createAdditionalChangeset: createAdditionalChangeset, progress: progress, completion: completion)
            }
        }
    }

    private struct PieceResult {
        var mappings: [OsmObjectKey: (newId: Int64, newVersion: Int)]
        var responseChildren: [String]
        var successfulBatchLabels: [String]
        var uploadedObjects: Int
        var createdChangesetIds: [Int64]
    }

    private func uploadBatch(_ batch: UploadBatch, state: BatchUploadState, changesetId: Int64, allowRotation: Bool,
                             createAdditionalChangeset: @escaping (@escaping (Result<Int64, Error>) -> Void) -> Void,
                             progress: ((OsmUploadProgress) -> Void)?,
                             completion: @escaping (Result<PieceResult, Error>) -> Void) {
        let xml = OsmChangeUploadCoordinator.serializeBatch(batch, changesetId: changesetId, mappings: state.mappings)
        let objectsDescription = OsmChangeUploadCoordinator.describe(batch.primitives)
        let objectCount = batch.primitives.count
        Logger.info("OSM upload batch sending: batch=\(batch.label); operation=\(batch.operation); objectCount=\(objectCount); objects=\(objectsDescription); xmlBytes=\(xml.utf8.count).")
        api.uploadChanges(apiBaseUrl: apiBaseUrl, credential: credential, changesetId: changesetId, changeXml: xml) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let responseXml):
                let batchMappings = OsmChangeSerializer.parseDiffMappings(responseXml)
                do {
                    try OsmChangeSerializer.validateResponseCoversBatch(batchXml: xml, mappings: batchMappings)
                } catch {
                    completion(.failure(error))
                    return
                }
                var accumulated = state.mappings
                accumulated.merge(batchMappings) { _, new in new }
                do {
                    try OsmChangeSerializer.applyPartialDiffResult(document: state.document, build: state.build, batchXml: xml, accumulatedMappings: accumulated)
                } catch {
                    completion(.failure(error))
                    return
                }
                let completed = state.completedObjects + objectCount
                progress?(OsmUploadProgress(batchLabel: batch.label, operation: batch.operation, batchObjectCount: objectCount, completedObjectCount: completed, totalObjectCount: state.totalObjects))
                Logger.info("OSM upload batch succeeded: batch=\(batch.label); operation=\(batch.operation); objectCount=\(objectCount); response=\(responseXml.replacingOccurrences(of: "\n", with: " "))")
                completion(.success(PieceResult(mappings: batchMappings,
                                               responseChildren: OsmChangeUploadCoordinator.diffResultChildElements(responseXml),
                                               successfulBatchLabels: [batch.label],
                                               uploadedObjects: objectCount,
                                               createdChangesetIds: [])))
            case .failure(let error):
                guard let apiError = error as? OsmApiError else {
                    Logger.error("OSM upload batch failed", error)
                    completion(.failure(error))
                    return
                }
                let context = OsmUploadBatchInfo(batchLabel: batch.label, operation: batch.operation, objects: objectsDescription, objectCount: objectCount, xmlBytes: xml.utf8.count, successfulBatches: state.successfulBatches)
                Logger.error("OSM upload batch failed: batch=\(batch.label); operation=\(batch.operation); objectCount=\(objectCount); xmlBytes=\(xml.utf8.count); successful=\(state.successfulBatches.joined(separator: ",")); status=\(apiError.statusCode ?? 0); body=\(apiError.responseBody)")
                if apiError.isChangesetBoundingBoxLimitExceeded && allowRotation {
                    createAdditionalChangeset { createResult in
                        switch createResult {
                        case .failure(let createError):
                            completion(.failure(createError))
                        case .success(let newId):
                            var rotatedState = state
                            rotatedState.currentChangesetId = newId
                            self.uploadBatch(batch, state: rotatedState, changesetId: newId, allowRotation: false, createAdditionalChangeset: createAdditionalChangeset, progress: progress) { retryResult in
                                switch retryResult {
                                case .success(var piece):
                                    piece.createdChangesetIds.insert(newId, at: 0)
                                    completion(.success(piece))
                                case .failure(let retryError):
                                    if let retryApi = retryError as? OsmApiError {
                                        completion(.failure(OsmUploadError(apiError: retryApi, batch: context)))
                                    } else {
                                        completion(.failure(retryError))
                                    }
                                }
                            }
                        }
                    }
                    return
                }
                if apiError.statusCode == 413 && objectCount > 1 {
                    Logger.info("OSM upload batch returned HTTP 413; splitting batch \(batch.label) (\(objectCount) objects).")
                    let half = objectCount / 2
                    var left = batch
                    left.primitives = Array(batch.primitives[..<half])
                    left.label = "\(batch.label).1"
                    var right = batch
                    right.primitives = Array(batch.primitives[half...])
                    right.label = "\(batch.label).2"
                    self.uploadBatch(left, state: state, changesetId: changesetId, allowRotation: allowRotation, createAdditionalChangeset: createAdditionalChangeset, progress: progress) { leftResult in
                        switch leftResult {
                        case .failure(let leftError):
                            completion(.failure(leftError))
                        case .success(let leftPiece):
                            var rightState = state
                            rightState.mappings.merge(leftPiece.mappings) { _, new in new }
                            rightState.successfulBatches.append(contentsOf: leftPiece.successfulBatchLabels)
                            rightState.completedObjects += leftPiece.uploadedObjects
                            let rightChangeset = leftPiece.createdChangesetIds.last ?? changesetId
                            rightState.currentChangesetId = rightChangeset
                            self.uploadBatch(right, state: rightState, changesetId: rightChangeset, allowRotation: allowRotation, createAdditionalChangeset: createAdditionalChangeset, progress: progress) { rightResult in
                                switch rightResult {
                                case .failure(let rightError):
                                    completion(.failure(rightError))
                                case .success(let rightPiece):
                                    var merged = leftPiece
                                    merged.mappings.merge(rightPiece.mappings) { _, new in new }
                                    merged.responseChildren.append(contentsOf: rightPiece.responseChildren)
                                    merged.successfulBatchLabels.append(contentsOf: rightPiece.successfulBatchLabels)
                                    merged.uploadedObjects += rightPiece.uploadedObjects
                                    merged.createdChangesetIds.append(contentsOf: rightPiece.createdChangesetIds)
                                    completion(.success(merged))
                                }
                            }
                        }
                    }
                    return
                }
                completion(.failure(OsmUploadError(apiError: apiError, batch: context)))
            }
        }
    }
}
