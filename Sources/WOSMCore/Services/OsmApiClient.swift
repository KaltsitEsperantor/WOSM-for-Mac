import Foundation
import WOSMNative

/// Parses OSM API XML responses (`<osm>`, `<osmChange>`) into raw `OsmDataset` objects.
public enum OsmXmlObjects {
    public static func parseObjects(_ xml: String) -> OsmDataset {
        let dataset = OsmDataset()
        guard let data = xml.data(using: .utf8), let root = try? XmlReader.parse(data) else { return dataset }
        for node in root.children("node") {
            guard let id = node.attribute("id").flatMap({ Int64($0) }) else { continue }
            let lat = node.attribute("lat").flatMap { Double($0) } ?? .nan
            let lon = node.attribute("lon").flatMap { Double($0) } ?? .nan
            let visible = (node.attribute("visible") ?? "true").lowercased() != "false"
            let version = Int(node.attribute("version") ?? "1") ?? 1
            let changeset = node.attribute("changeset").flatMap { Int64($0) }
            dataset.nodes[id] = OsmNode(id: id, version: version, point: GeoPoint(longitude: lon, latitude: lat), tags: tags(of: node), visible: visible, changesetId: changeset)
        }
        for way in root.children("way") {
            guard let id = way.attribute("id").flatMap({ Int64($0) }) else { continue }
            let refs = way.children("nd").compactMap { $0.attribute("ref").flatMap { Int64($0) } }
            let visible = (way.attribute("visible") ?? "true").lowercased() != "false"
            let version = Int(way.attribute("version") ?? "1") ?? 1
            let changeset = way.attribute("changeset").flatMap { Int64($0) }
            dataset.ways[id] = OsmWay(id: id, version: version, nodeIds: refs, tags: tags(of: way), visible: visible, changesetId: changeset)
        }
        for relation in root.children("relation") {
            guard let id = relation.attribute("id").flatMap({ Int64($0) }) else { continue }
            var members: [OsmRelationMember] = []
            for member in relation.children("member") {
                guard let typeText = member.attribute("type"), let ref = member.attribute("ref").flatMap({ Int64($0) }),
                      let type = OsmRelationMemberType(rawValue: typeText) else { continue }
                members.append(OsmRelationMember(type: type, id: ref, role: member.attribute("role") ?? ""))
            }
            let visible = (relation.attribute("visible") ?? "true").lowercased() != "false"
            let version = Int(relation.attribute("version") ?? "1") ?? 1
            let changeset = relation.attribute("changeset").flatMap { Int64($0) }
            dataset.relations[id] = OsmRelation(id: id, version: version, members: members, tags: tags(of: relation), visible: visible, changesetId: changeset)
        }
        dataset.normalizeTemporaryIds()
        return dataset
    }

    private static func tags(of node: XmlNode) -> [String: String] {
        var result: [String: String] = [:]
        for tag in node.children("tag") {
            if let key = tag.attribute("k"), let value = tag.attribute("v") { result[key] = value }
        }
        return result
    }
}

/// Completion-based OSM API client (map/primitive reads, changeset create/upload/close, revert helpers).
public final class OsmApiClient {
    public static let defaultApiBaseUrl = "https://api.openstreetmap.org/"
    public static let defaultOverpassMapUrl = "https://overpass-api.de/api/map"
    public static let maximumDownloadArea = 0.25
    public static let maximumOverpassDownloadArea = 25.0
    public static let maximumDownloadBytes = 128 * 1024 * 1024
    public static let maximumIdsPerRequest = 170

    public struct PrimitiveDownloadResult {
        public var xml: String
        public var missing: [OsmRelationMember]
    }

    public var userAgent: String = OsmApiClient.defaultUserAgent

    public static var defaultUserAgent: String {
        "WOSM-macOS/\(AppInfo.version) (OpenStreetMap editor)"
    }

    public init() {}

    // MARK: - URL helpers

    public static func validateBaseURL(_ apiBaseUrl: String) throws {
        guard let url = URL(string: apiBaseUrl), let scheme = url.scheme?.lowercased(), let host = url.host else {
            throw OsmApiError.invalidData("OSM API 地址必须使用 HTTPS；本机测试地址可以使用 HTTP。")
        }
        if scheme == "https" { return }
        if scheme == "http" && OsmAccountStore.isLoopbackHost(host) { return }
        throw OsmApiError.invalidData("OSM API 地址必须使用 HTTPS；本机测试地址可以使用 HTTP。")
    }

    public static func createURL(apiBaseUrl: String, relativePath: String) throws -> URL {
        try validateBaseURL(apiBaseUrl)
        let trimmed = apiBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.hasSuffix("/") ? trimmed : trimmed + "/"
        guard let url = URL(string: relativePath, relativeTo: URL(string: base))?.absoluteURL else {
            throw OsmApiError.invalidData("OSM API 地址无效。")
        }
        return url
    }

    // MARK: - Changesets

    /// Creates a changeset and returns its id. Tags are written in the original order:
    /// created_by, comment, optional source, optional review_requested, then extra tags.
    public func createChangeset(
        apiBaseUrl: String,
        credential: OsmAccountCredential,
        comment: String,
        source: String? = nil,
        reviewRequested: Bool = false,
        extraTags: [(String, String)] = [],
        completion: @escaping (Result<Int64, Error>) -> Void
    ) {
        var xml = "<osm><changeset>\n"
        xml += "  <tag k=\"created_by\" v=\"\(XmlEscape.attribute("WOSM-macOS-\(AppInfo.version)"))\"/>\n"
        xml += "  <tag k=\"comment\" v=\"\(XmlEscape.attribute(comment))\"/>\n"
        let trimmedSource = (source ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSource.isEmpty {
            xml += "  <tag k=\"source\" v=\"\(XmlEscape.attribute(trimmedSource))\"/>\n"
        }
        if reviewRequested {
            xml += "  <tag k=\"review_requested\" v=\"yes\"/>\n"
        }
        for (key, value) in extraTags {
            xml += "  <tag k=\"\(XmlEscape.attribute(key))\" v=\"\(XmlEscape.attribute(value))\"/>\n"
        }
        xml += "</changeset></osm>"
        let url: URL
        do {
            url = try OsmApiClient.createURL(apiBaseUrl: apiBaseUrl, relativePath: "api/0.6/changeset/create")
        } catch {
            DispatchQueue.main.async { completion(.failure(error)) }
            return
        }
        send(url: url, method: "PUT", credential: credential, body: Data(xml.utf8), contentType: "text/xml; charset=utf-8", timeout: 180) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let (data, status)):
                let body = String(data: data, encoding: .utf8) ?? ""
                if !(200..<300).contains(status) {
                    completion(.failure(OsmApiError.http(status: status, body: body)))
                    return
                }
                if let id = Int64(body.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    completion(.success(id))
                } else {
                    completion(.failure(OsmApiError.invalidData("OSM API 返回了无效的变更集 ID。")))
                }
            }
        }
    }

    /// Creates a revert changeset tagged with `created_by`, `comment` and `reverts=<id>`.
    public func createRevertChangeset(
        apiBaseUrl: String,
        credential: OsmAccountCredential,
        revertedChangesetId: Int64,
        comment: String,
        completion: @escaping (Result<Int64, Error>) -> Void
    ) {
        createChangeset(apiBaseUrl: apiBaseUrl, credential: credential, comment: comment, source: nil, reviewRequested: false,
                        extraTags: [("reverts", String(revertedChangesetId))], completion: completion)
    }

    public func closeChangeset(
        apiBaseUrl: String,
        credential: OsmAccountCredential,
        changesetId: Int64,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        let url: URL
        do {
            url = try OsmApiClient.createURL(apiBaseUrl: apiBaseUrl, relativePath: "api/0.6/changeset/\(changesetId)/close")
        } catch {
            DispatchQueue.main.async { completion(.failure(error)) }
            return
        }
        send(url: url, method: "PUT", credential: credential, body: nil, contentType: nil, timeout: 180) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let (data, status)):
                if (200..<300).contains(status) {
                    completion(.success(()))
                } else {
                    completion(.failure(OsmApiError.http(status: status, body: String(data: data, encoding: .utf8) ?? "")))
                }
            }
        }
    }

    /// Uploads an `<osmChange>` document to a changeset. On HTTP 413 the request is retried once
    /// with a gzip-compressed body. Returns the `<diffResult>` response body.
    public func uploadChanges(
        apiBaseUrl: String,
        credential: OsmAccountCredential,
        changesetId: Int64,
        changeXml: String,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        let url: URL
        do {
            url = try OsmApiClient.createURL(apiBaseUrl: apiBaseUrl, relativePath: "api/0.6/changeset/\(changesetId)/upload")
        } catch {
            DispatchQueue.main.async { completion(.failure(error)) }
            return
        }
        send(url: url, method: "POST", credential: credential, body: Data(changeXml.utf8), contentType: "text/xml; charset=utf-8", timeout: 180) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let (data, status)):
                let body = String(data: data, encoding: .utf8) ?? ""
                if (200..<300).contains(status) {
                    completion(.success(body))
                    return
                }
                guard status == 413 else {
                    completion(.failure(OsmApiError.http(status: status, body: body)))
                    return
                }
                Logger.info("OSM upload request returned HTTP 413 before gzip retry; responseBody=\(Logger.redactSensitiveData(body))")
                guard let gzipped = WOSMGzipCompressString(changeXml) else {
                    completion(.failure(OsmApiError.http(status: 413, body: body)))
                    return
                }
                self.sendRaw(url: url, method: "POST", credential: credential, body: gzipped, headers: ["Content-Type": "text/xml; charset=utf-8", "Content-Encoding": "gzip"], timeout: 180) { retryResult in
                    switch retryResult {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success(let (retryData, retryStatus)):
                        let retryBody = String(data: retryData, encoding: .utf8) ?? ""
                        Logger.info("OSM gzip upload retry returned HTTP \(retryStatus); responseBody=\(Logger.redactSensitiveData(retryBody))")
                        if (200..<300).contains(retryStatus) {
                            completion(.success(retryBody))
                        } else if retryStatus == 415 || retryStatus == 501 {
                            // Server cannot handle gzip: report the original 413 so the coordinator may split.
                            completion(.failure(OsmApiError.http(status: 413, body: body)))
                        } else {
                            completion(.failure(OsmApiError.http(status: retryStatus, body: retryBody)))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Read operations

    public func downloadChangeset(apiBaseUrl: String, changesetId: Int64, completion: @escaping (Result<String, Error>) -> Void) {
        guard changesetId > 0 else {
            DispatchQueue.main.async { completion(.failure(OsmApiError.invalidData("Changeset id must be positive."))) }
            return
        }
        let url: URL
        do {
            url = try OsmApiClient.createURL(apiBaseUrl: apiBaseUrl, relativePath: "api/0.6/changeset/\(changesetId)/download")
        } catch {
            DispatchQueue.main.async { completion(.failure(error)) }
            return
        }
        send(url: url, method: "GET", credential: nil, body: nil, contentType: nil, timeout: 180) { result in
            OsmApiClient.handleTextResult(result, completion: completion)
        }
    }

    public func downloadPrimitiveHistory(apiBaseUrl: String, type: OsmPrimitiveType, id: Int64, completion: @escaping (Result<String, Error>) -> Void) {
        guard id > 0 else {
            DispatchQueue.main.async { completion(.failure(OsmApiError.invalidData("Primitive id must be positive."))) }
            return
        }
        let url: URL
        do {
            url = try OsmApiClient.createURL(apiBaseUrl: apiBaseUrl, relativePath: "api/0.6/\(type.rawValue)/\(id)/history")
        } catch {
            DispatchQueue.main.async { completion(.failure(error)) }
            return
        }
        send(url: url, method: "GET", credential: nil, body: nil, contentType: nil, timeout: 180) { result in
            OsmApiClient.handleTextResult(result, completion: completion)
        }
    }

    /// Fetches the given members plus the nodes of downloaded ways, in batches of 170 ids with
    /// 404/410 splitting. Returns the combined `<osm>` XML and the members that could not be found.
    public func downloadPrimitives(apiBaseUrl: String, members: [OsmRelationMember], completion: @escaping (Result<PrimitiveDownloadResult, Error>) -> Void) {
        // Deduplicate positive ids per type.
        var requestedNodes: [Int64] = []
        var requestedWays: [Int64] = []
        var requestedRelations: [Int64] = []
        var seen = Set<String>()
        for member in members where member.id > 0 {
            let key = "\(member.type.rawValue):\(member.id)"
            if !seen.insert(key).inserted { continue }
            switch member.type {
            case .node: requestedNodes.append(member.id)
            case .way: requestedWays.append(member.id)
            case .relation: requestedRelations.append(member.id)
            }
        }
        var combined = OsmDataset()
        var order: [String] = []
        var missing: [OsmRelationMember] = []

        func record(_ dataset: OsmDataset) {
            for (id, node) in dataset.nodes {
                let key = "node:\(id)"
                if combined.nodes[id] == nil { order.append(key) }
                combined.nodes[id] = node
            }
            for (id, way) in dataset.ways {
                let key = "way:\(id)"
                if combined.ways[id] == nil { order.append(key) }
                combined.ways[id] = way
            }
            for (id, relation) in dataset.relations {
                let key = "relation:\(id)"
                if combined.relations[id] == nil { order.append(key) }
                combined.relations[id] = relation
            }
        }

        func fetch(type: OsmPrimitiveType, ids: [Int64], completion: @escaping (Result<Void, Error>) -> Void) {
            guard !ids.isEmpty else {
                completion(.success(()))
                return
            }
            let plural: String
            let parameter: String
            switch type {
            case .node: plural = "nodes"; parameter = "nodes"
            case .way: plural = "ways"; parameter = "ways"
            case .relation: plural = "relations"; parameter = "relations"
            }
            func fetchBatch(_ batch: [Int64], completion: @escaping (Result<Void, Error>) -> Void) {
                guard !batch.isEmpty else {
                    completion(.success(()))
                    return
                }
                let list = batch.map { String($0) }.joined(separator: ",")
                let url: URL
                do {
                    url = try OsmApiClient.createURL(apiBaseUrl: apiBaseUrl, relativePath: "api/0.6/\(plural)?\(parameter)=\(list)")
                } catch {
                    completion(.failure(error))
                    return
                }
                self.send(url: url, method: "GET", credential: nil, body: nil, contentType: nil, timeout: 180) { result in
                    switch result {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success(let (data, status)):
                        let body = String(data: data, encoding: .utf8) ?? ""
                        if (200..<300).contains(status) {
                            if data.count > OsmApiClient.maximumDownloadBytes {
                                completion(.failure(OsmApiError.invalidData("OSM 下载响应超过 128 MB 安全上限，请缩小框选区域。")))
                                return
                            }
                            let parsed = OsmXmlObjects.parseObjects(body)
                            record(parsed)
                            completion(.success(()))
                        } else if status == 404 || status == 410 {
                            if batch.count > 1 {
                                let half = batch.count / 2
                                fetchBatch(Array(batch[..<half])) { left in
                                    switch left {
                                    case .failure(let error): completion(.failure(error))
                                    case .success:
                                        fetchBatch(Array(batch[half...]), completion: completion)
                                    }
                                }
                            } else {
                                missing.append(OsmRelationMember(type: OsmRelationMemberType(rawValue: type.rawValue) ?? .node, id: batch[0], role: ""))
                                completion(.success(()))
                            }
                        } else {
                            completion(.failure(OsmApiError.http(status: status, body: String(body.prefix(4096)))))
                        }
                    }
                }
            }
            // Split into chunks of maximumIdsPerRequest.
            var index = 0
            func nextChunk() {
                guard index < ids.count else {
                    completion(.success(()))
                    return
                }
                let end = min(index + OsmApiClient.maximumIdsPerRequest, ids.count)
                let chunk = Array(ids[index..<end])
                index = end
                fetchBatch(chunk) { result in
                    switch result {
                    case .failure(let error): completion(.failure(error))
                    case .success: nextChunk()
                    }
                }
            }
            nextChunk()
        }

        fetch(type: .node, ids: requestedNodes) { result in
            if case .failure(let error) = result { DispatchQueue.main.async { completion(.failure(error)) }; return }
            fetch(type: .way, ids: requestedWays) { result in
                if case .failure(let error) = result { DispatchQueue.main.async { completion(.failure(error)) }; return }
                fetch(type: .relation, ids: requestedRelations) { result in
                    if case .failure(let error) = result { DispatchQueue.main.async { completion(.failure(error)) }; return }
                    // Fetch nodes referenced by the downloaded ways.
                    var wayNodeIds: [Int64] = []
                    var nodeSeen = Set<Int64>()
                    for (_, way) in combined.ways {
                        for ref in way.nodeIds where ref > 0 && nodeSeen.insert(ref).inserted {
                            wayNodeIds.append(ref)
                        }
                    }
                    fetch(type: .node, ids: wayNodeIds) { result in
                        switch result {
                        case .failure(let error):
                            DispatchQueue.main.async { completion(.failure(error)) }
                        case .success:
                            let xml = OsmApiClient.serialize(dataset: combined, order: order)
                            DispatchQueue.main.async {
                                completion(.success(PrimitiveDownloadResult(xml: xml, missing: missing)))
                            }
                        }
                    }
                }
            }
        }
    }

    /// Gets the authenticated user's display name (`<user display_name="...">`).
    public func getUserDisplayName(apiBaseUrl: String, credential: OsmAccountCredential, completion: @escaping (Result<String, Error>) -> Void) {
        OsmApiClient.getUserDisplayName(apiBaseUrl: apiBaseUrl, credential: credential, completion: completion)
    }

    public static func getUserDisplayName(apiBaseUrl: String, credential: OsmAccountCredential, completion: @escaping (Result<String, Error>) -> Void) {
        let url: URL
        do {
            url = try OsmApiClient.createURL(apiBaseUrl: apiBaseUrl, relativePath: "api/0.6/user/details")
        } catch {
            DispatchQueue.main.async { completion(.failure(error)) }
            return
        }
        OsmApiClient().send(url: url, method: "GET", credential: credential, body: nil, contentType: nil, timeout: 20) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let (data, status)):
                let body = String(data: data, encoding: .utf8) ?? ""
                guard (200..<300).contains(status) else {
                    completion(.failure(OsmApiError.http(status: status, body: body)))
                    return
                }
                if let root = try? XmlReader.parse(data), let user = root.first("user"), let name = user.attribute("display_name"), !name.isEmpty {
                    completion(.success(name))
                } else {
                    completion(.success("Verified account"))
                }
            }
        }
    }

    // MARK: - Serialization

    private static func serialize(dataset: OsmDataset, order: [String]) -> String {
        var out = "<osm version=\"0.6\" generator=\"\(XmlEscape.attribute("WOSM-macOS-\(AppInfo.version)"))\">\n"
        func appendNode(_ node: OsmNode) {
            var attrs = " id=\"\(node.id)\" version=\"\(node.version)\""
            if let changeset = node.changesetId { attrs += " changeset=\"\(changeset)\"" }
            if node.visible { attrs += " lat=\"\(GeoFormat.number(node.point.latitude))\" lon=\"\(GeoFormat.number(node.point.longitude))\"" } else { attrs += " visible=\"false\"" }
            if node.tags.isEmpty {
                out += "  <node\(attrs)/>\n"
            } else {
                out += "  <node\(attrs)>\n"
                for key in node.tags.keys.sorted() { out += "    <tag k=\"\(XmlEscape.attribute(key))\" v=\"\(XmlEscape.attribute(node.tags[key] ?? ""))\"/>\n" }
                out += "  </node>\n"
            }
        }
        func appendWay(_ way: OsmWay) {
            out += "  <way id=\"\(way.id)\" version=\"\(way.version)\"\(way.visible ? "" : " visible=\"false\"")>\n"
            for ref in way.nodeIds { out += "    <nd ref=\"\(ref)\"/>\n" }
            for key in way.tags.keys.sorted() { out += "    <tag k=\"\(XmlEscape.attribute(key))\" v=\"\(XmlEscape.attribute(way.tags[key] ?? ""))\"/>\n" }
            out += "  </way>\n"
        }
        func appendRelation(_ relation: OsmRelation) {
            out += "  <relation id=\"\(relation.id)\" version=\"\(relation.version)\"\(relation.visible ? "" : " visible=\"false\"")>\n"
            for member in relation.members { out += "    <member type=\"\(member.type.rawValue)\" ref=\"\(member.id)\" role=\"\(XmlEscape.attribute(member.role))\"/>\n" }
            for key in relation.tags.keys.sorted() { out += "    <tag k=\"\(XmlEscape.attribute(key))\" v=\"\(XmlEscape.attribute(relation.tags[key] ?? ""))\"/>\n" }
            out += "  </relation>\n"
        }
        var emitted = Set<String>()
        for key in order where emitted.insert(key).inserted {
            let parts = key.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let id = Int64(parts[1]) else { continue }
            switch parts[0] {
            case "node": if let node = dataset.nodes[id] { appendNode(node) }
            case "way": if let way = dataset.ways[id] { appendWay(way) }
            case "relation": if let relation = dataset.relations[id] { appendRelation(relation) }
            default: break
            }
        }
        for (id, node) in dataset.nodes where !emitted.contains("node:\(id)") { appendNode(node) }
        for (id, way) in dataset.ways where !emitted.contains("way:\(id)") { appendWay(way) }
        for (id, relation) in dataset.relations where !emitted.contains("relation:\(id)") { appendRelation(relation) }
        out += "</osm>\n"
        return out
    }

    // MARK: - Transport

    private static func handleTextResult(_ result: Result<(Data, Int), Error>, completion: (Result<String, Error>) -> Void) {
        switch result {
        case .failure(let error):
            completion(.failure(error))
        case .success(let (data, status)):
            let body = String(data: data, encoding: .utf8) ?? ""
            if (200..<300).contains(status) {
                completion(.success(body))
            } else {
                completion(.failure(OsmApiError.http(status: status, body: body)))
            }
        }
    }

    private func send(url: URL, method: String, credential: OsmAccountCredential?, body: Data?, contentType: String?, timeout: TimeInterval, completion: @escaping (Result<(Data, Int), Error>) -> Void) {
        var headers: [String: String] = [:]
        if let contentType = contentType { headers["Content-Type"] = contentType }
        sendRaw(url: url, method: method, credential: credential, body: body, headers: headers, timeout: timeout, completion: completion)
    }

    private func sendRaw(url: URL, method: String, credential: OsmAccountCredential?, body: Data?, headers: [String: String], timeout: TimeInterval, completion: @escaping (Result<(Data, Int), Error>) -> Void) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = timeout
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/xml, text/xml, */*; q=0.5", forHTTPHeaderField: "Accept")
        if let credential = credential {
            do {
                try credential.apply(to: &request)
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
        }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout, 120)
        config.httpMaximumConnectionsPerHost = 8
        let session = URLSession(configuration: config)
        let task = session.dataTask(with: request) { data, response, error in
            defer { session.finishTasksAndInvalidate() }
            if let error = error {
                let nsError = error as NSError
                if nsError.code == NSURLErrorCancelled {
                    DispatchQueue.main.async { completion(.failure(OsmApiError.cancelled)) }
                } else if nsError.code == NSURLErrorTimedOut {
                    DispatchQueue.main.async { completion(.failure(OsmApiError.connection(L10n.t("Osm.Download.Error.Timeout")))) }
                } else {
                    DispatchQueue.main.async { completion(.failure(OsmApiError.connection(error.localizedDescription))) }
                }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async { completion(.success((data ?? Data(), status))) }
        }
        task.resume()
    }
}
