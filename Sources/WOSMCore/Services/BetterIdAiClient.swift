import Foundation

/// Client for the BetterID AI service used to draft changeset comments.
public final class BetterIdAiClient {
    public static let defaultBaseUrl = "https://map.osm.asia/api/osm-ai/"
    public static let defaultProviderOrder = ["deepseek", "openai", "mimo"]

    public let baseUrl: String

    public init(baseUrl: String = BetterIdAiClient.defaultBaseUrl) {
        var trimmed = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.hasSuffix("/") { trimmed += "/" }
        self.baseUrl = trimmed
    }

    /// Sends the changeset summary payload to `summarize` and returns the generated comment.
    public func summarizeChanges(_ summary: [String: Any], providerOrder: [String] = BetterIdAiClient.defaultProviderOrder, completion: @escaping (Result<String, Error>) -> Void) {
        guard let url = URL(string: baseUrl + "summarize") else {
            DispatchQueue.main.async { completion(.failure(OsmApiError.invalidData("The BetterID AI URL is invalid."))) }
            return
        }
        let payload: [String: Any] = ["summary": summary, "provider_order": providerOrder]
        guard let body = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            DispatchQueue.main.async { completion(.failure(OsmApiError.invalidData("The AI request could not be encoded."))) }
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("WOSM-macOS/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 180
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            DispatchQueue.main.async {
                if let error = error { completion(.failure(error)); return }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0, options: []) as? [String: Any] } ?? nil
                if !(200..<300).contains(status) {
                    if let message = json?["error"] as? String, !message.isEmpty {
                        completion(.failure(OsmApiError.invalidData(message)))
                    } else {
                        completion(.failure(OsmApiError.invalidData("BetterID AI 请求失败，HTTP \(status)。")))
                    }
                    return
                }
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || json == nil {
                    completion(.failure(OsmApiError.invalidData("BetterID AI 返回为空。")))
                    return
                }
                let summaryText = (json?["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if summaryText.isEmpty {
                    completion(.failure(OsmApiError.invalidData("AI 生成的变更说明为空。")))
                    return
                }
                completion(.success(summaryText))
            }
        }
        task.resume()
    }
}

/// Builds the compact `summary` payload describing an upload preview for the AI service.
public enum OsmAiChangesetSummaryBuilder {
    private static let featureTagOrder = ["aerialway", "aeroway", "amenity", "barrier", "boundary", "building", "craft", "highway", "historic", "landuse", "leisure", "man_made", "natural", "office", "place", "power", "public_transport", "railway", "route", "shop", "tourism", "waterway"]
    private static let nameKeys = ["name", "official_name", "short_name", "brand", "operator", "ref"]
    private static let placeKeys = ["addr:city", "addr:district", "addr:place", "addr:street", "is_in", "place"]

    public static func build(document: MapDocument, preview: OsmChangeBuildResult) -> [String: Any] {
        // Primitive counts from the change XML sections.
        var counts: [String: [String: Int]] = [
            "created": ["node": 0, "way": 0, "relation": 0],
            "modified": ["node": 0, "way": 0, "relation": 0],
            "deleted": ["node": 0, "way": 0, "relation": 0],
        ]
        if let data = preview.xml.data(using: .utf8), let root = try? XmlReader.parse(data) {
            for section in root.children {
                let action: String
                switch section.localName {
                case "create": action = "created"
                case "modify": action = "modified"
                case "delete": action = "deleted"
                default: continue
                }
                for type in ["node", "way", "relation"] {
                    counts[action]?[type] = section.children(type).count
                }
            }
        }

        struct FeatureChange {
            let action: String
            let after: MapFeature?
            let before: MapFeature?
        }
        var changes: [FeatureChange] = []
        let originalById = Dictionary(uniqueKeysWithValues: document.originalFeatures.values.map { ($0.id, $0) })
        let originalOsm = document.originalOsm
        func resolvedOriginal(_ stored: MapFeature) -> MapFeature {
            if !stored.parts.isEmpty || !stored.attributes.isEmpty { return stored }
            guard let meta = stored.osm, let dataset = originalOsm else { return stored }
            let copy = MapFeature(id: stored.id, geometryType: stored.geometryType, attributes: stored.attributes, osm: meta.clone())
            switch meta.primitiveType {
            case .node:
                if let node = dataset.nodes[meta.id] {
                    copy.parts = [[node.point]]
                    copy.attributes = node.tags
                }
            case .way:
                if let way = dataset.ways[meta.id] {
                    copy.parts = [way.nodeIds.compactMap { dataset.nodes[$0]?.point }]
                    if copy.parts[0].count >= 4 && copy.parts[0].first == copy.parts[0].last { copy.geometryType = .polygon } else { copy.geometryType = .lineString }
                    copy.attributes = way.tags
                }
            case .relation:
                if let relation = dataset.relations[meta.id] { copy.attributes = relation.tags }
            }
            copy.invalidateGeometry()
            return copy
        }
        for feature in document.features {
            if let stored = originalById[feature.id] {
                let original = resolvedOriginal(stored)
                let geometryChanged = original.geometryType != feature.geometryType || original.parts != feature.parts
                if geometryChanged || original.attributes != feature.attributes {
                    changes.append(FeatureChange(action: "modified", after: feature, before: original))
                }
            } else {
                changes.append(FeatureChange(action: "created", after: feature, before: nil))
            }
        }
        for deleted in document.getDeletedOriginalFeatures() {
            changes.append(FeatureChange(action: "deleted", after: nil, before: resolvedOriginal(deleted)))
        }

        func geometryString(_ feature: MapFeature?) -> String {
            guard let feature = feature else { return "feature" }
            if feature.osm?.primitiveType == .relation { return "relation" }
            switch feature.geometryType {
            case .point: return "point"
            case .lineString: return "line"
            case .polygon: return "area"
            }
        }
        func featureString(_ feature: MapFeature?) -> String {
            guard let feature = feature else { return "feature" }
            for key in featureTagOrder {
                if let value = feature.attributes[key], !value.isEmpty { return "\(key)=\(value)" }
            }
            return geometryString(feature)
        }
        func nameString(_ feature: MapFeature?) -> String? {
            guard let feature = feature else { return nil }
            for key in nameKeys {
                if let value = feature.attributes[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { return value }
            }
            return nil
        }
        func isClosed(_ feature: MapFeature) -> Bool {
            feature.geometryType == .polygon || feature.parts.contains { $0.count > 2 && $0.first == $0.last }
        }

        var actualChanges: [[String: Any]] = []
        var tagKeySet = Set<String>()
        var placeSet = Set<String>()
        var namedFeatures: [[String: Any]] = []
        var namedSeen = Set<String>()
        var closedFeatures: [[String: Any]] = []
        var closedSeen = Set<String>()
        var featureCounts: [String: Int] = [:]
        var featureActions: [String: [String: Int]] = [:]
        var meaningful: [String: [String: Int]] = [:]
        for change in changes {
            let tags = change.after?.attributes ?? change.before?.attributes ?? [:]
            for key in tags.keys where !key.hasPrefix("_") && key != "name" && !key.hasPrefix("name:") {
                tagKeySet.insert(key)
            }
            for key in placeKeys {
                if let value = tags[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { placeSet.insert(value) }
            }
            let fString = featureString(change.after ?? change.before)
            featureCounts[fString, default: 0] += 1
            var actionCounts = featureActions[fString] ?? [:]
            actionCounts[change.action, default: 0] += 1
            featureActions[fString] = actionCounts
            let geom = geometryString(change.after ?? change.before)
            meaningful[change.action, default: [:]][geom, default: 0] += 1

            let nameAfter = nameString(change.after)
            let nameBefore = nameString(change.before)
            if let name = nameAfter {
                let key = "\(change.action)|\(name)"
                if namedSeen.insert(key).inserted { namedFeatures.append(["action": change.action, "name": name]) }
            }
            if let feature = change.after ?? change.before, isClosed(feature) {
                let name = nameAfter ?? nameBefore ?? ""
                let key = "\(name)|\(fString)"
                if closedSeen.insert(key).inserted { closedFeatures.append(["name": name, "feature": fString]) }
            }
            var added: [[String: String]] = []
            var removed: [[String: String]] = []
            var changed: [[String: String]] = []
            let before = change.before?.attributes ?? [:]
            let after = change.after?.attributes ?? [:]
            for key in Set(before.keys).union(after.keys).sorted(by: OsmChangeSerializer.ordinalLess) {
                let b = before[key]
                let a = after[key]
                if b == nil, let a = a { added.append(["key": key, "value": a]) }
                else if let b = b, a == nil { removed.append(["key": key, "value": b]) }
                else if let b = b, let a = a, a != b { changed.append(["key": key, "before": b, "after": a]) }
            }
            if actualChanges.count < 20 {
                var changeDict: [String: Any] = [
                    "action": change.action,
                    "feature_after": featureString(change.after),
                    "feature_before": featureString(change.before),
                    "geometry": geom,
                    "geometry_changed": change.action == "modified" && (change.after?.parts != change.before?.parts),
                    "tag_changes": [
                        "added": Array(added.prefix(20)),
                        "changed": Array(changed.prefix(20)),
                        "removed": Array(removed.prefix(20)),
                    ],
                ]
                if let n = nameAfter { changeDict["name_after"] = n }
                if let n = nameBefore { changeDict["name_before"] = n }
                actualChanges.append(changeDict)
            }
        }
        let sortedFeatures = featureCounts.sorted { $0.value != $1.value ? $0.value > $1.value : OsmChangeSerializer.ordinalLess($0.key, $1.key) }.prefix(12).map { ["feature": $0.key, "count": $0.value] as [String: Any] }
        let sortedActions = featureActions.sorted {
            let l = ($0.value["created"] ?? 0) + ($0.value["modified"] ?? 0) + ($0.value["deleted"] ?? 0)
            let r = ($1.value["created"] ?? 0) + ($1.value["modified"] ?? 0) + ($1.value["deleted"] ?? 0)
            return l != r ? l > r : OsmChangeSerializer.ordinalLess($0.key, $1.key)
        }.prefix(12).map { item -> [String: Any] in
            ["feature": item.key, "created": item.value["created"] ?? 0, "modified": item.value["modified"] ?? 0, "deleted": item.value["deleted"] ?? 0]
        }
        var meaningfulCounts: [String: [String: Int]] = [:]
        var supportingNodes: [String: Int] = [:]
        for action in ["created", "modified", "deleted"] {
            let countsForAction = meaningful[action] ?? [:]
            meaningfulCounts[action] = ["point": countsForAction["point"] ?? 0, "line": countsForAction["line"] ?? 0, "area": countsForAction["area"] ?? 0, "relation": countsForAction["relation"] ?? 0]
            let nodes = counts[action]?["node"] ?? 0
            supportingNodes[action] = max(0, nodes - (countsForAction["point"] ?? 0))
        }
        return [
            "actual_changes": actualChanges,
            "closed_features": Array(closedFeatures.prefix(12)),
            "counts": counts,
            "feature_actions": sortedActions,
            "features": sortedFeatures,
            "meaningful_counts": meaningfulCounts,
            "named_features": Array(namedFeatures.prefix(12)),
            "places": Array(placeSet.sorted().prefix(12)),
            "supporting_geometry_nodes": supportingNodes,
            "surrounding_named_areas": [],
            "tag_keys": Array(tagKeySet.sorted(by: OsmChangeSerializer.ordinalLess).prefix(30)),
            "total": preview.totalCount,
        ]
    }
}
