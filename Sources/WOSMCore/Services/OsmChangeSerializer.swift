import Foundation

/// Result of building an `<osmChange>` document from the current document state.
public struct OsmChangeBuildResult {
    public let changesetId: Int64
    public let xml: String
    /// Synchronized dataset (clone of the projection's OSM dataset, including temporary negative ids).
    public let dataset: OsmDataset
    /// Baseline dataset used to compute modifications and deletions.
    public let originalDataset: OsmDataset
    public let createCount: Int
    public let modifyCount: Int
    public let deleteCount: Int
    /// Maps (primitive type, projection OSM id) -> source document feature.
    public internal(set) var featureByOsmKey: [OsmObjectKey: MapFeature]
    /// Maps source document feature id -> projection OSM key.
    public internal(set) var keyByFeatureId: [String: OsmObjectKey]

    public var totalCount: Int { createCount + modifyCount + deleteCount }
}

public struct OsmDiffMapping: Equatable {
    public var type: OsmPrimitiveType
    public var oldId: Int64
    public var newId: Int64
    public var newVersion: Int
}

/// Builds OSM `osmChange` XML (`.osc`), parses `diffResult` responses and applies upload results
/// back to the document.
public enum OsmChangeSerializer {
    // MARK: - Build

    public static func build(document: MapDocument, changesetId: Int64) throws -> OsmChangeBuildResult {
        // 1. Validate features before doing any work.
        for feature in document.features {
            if feature.geometryType == .point || feature.geometryType == .lineString || feature.geometryType == .polygon {
                if feature.parts.count != 1 {
                    throw OsmApiError.invalidData("Feature \(feature.id) has multipart geometry. Split it before uploading to OSM.")
                }
                let minimum = feature.geometryType == .point ? 1 : 2
                let points = feature.points
                let validPoints = points.allSatisfy { $0.isValid }
                if points.count < minimum || !validPoints {
                    throw OsmApiError.invalidData("Feature \(feature.id) has invalid geometry.")
                }
            }
        }
        // 2. Synchronize a projection snapshot (never mutates the caller's document).
        let projection = document.createSnapshot()
        OsmDocumentSync.synchronize(projection)
        guard let current = projection.osm else {
            throw OsmApiError.invalidData("There is no map data to upload.")
        }
        // 3. Baseline dataset.
        let original: OsmDataset
        if let originalOsm = document.originalOsm {
            original = originalOsm.clone()
        } else {
            original = datasetFromOriginalFeatures(Array(document.originalFeatures.values))
        }

        // References: projection feature osm metadata paired with the source document feature.
        let sourceById: [String: MapFeature] = Dictionary(uniqueKeysWithValues: document.features.map { ($0.id, $0) })
        var featureByOsmKey: [OsmObjectKey: MapFeature] = [:]
        var keyByFeatureId: [String: OsmObjectKey] = [:]
        for feature in projection.features {
            guard let meta = feature.osm, let source = sourceById[feature.id] else { continue }
            let key = OsmObjectKey(type: meta.primitiveType, id: meta.id)
            if featureByOsmKey[key] == nil { featureByOsmKey[key] = source }
            keyByFeatureId[feature.id] = key
        }

        // 4. Diff per type.
        let createNodes = current.nodes.values.filter { $0.id < 0 }.sorted { $0.id < $1.id }
        let createWays = current.ways.values.filter { $0.id < 0 }.sorted { $0.id < $1.id }
        let createRelations = current.relations.values.filter { $0.id < 0 }.sorted { $0.id < $1.id }

        let modifyNodes = current.nodes.values.filter { node in
            node.id >= 0 && (original.nodes[node.id].map { !nodeEquals(node, $0) } ?? true)
        }.sorted { $0.id < $1.id }
        let modifyWays = current.ways.values.filter { way in
            way.id >= 0 && (original.ways[way.id].map { !wayEquals(way, $0) } ?? true)
        }.sorted { $0.id < $1.id }
        let modifyRelations = current.relations.values.filter { relation in
            relation.id >= 0 && (original.relations[relation.id].map { !relationEquals(relation, $0) } ?? true)
        }.sorted { $0.id < $1.id }

        let deleteRelations = original.relations.values.filter { current.relations[$0.id] == nil }.sorted { $0.id > $1.id }
        let deleteWays = original.ways.values.filter { current.ways[$0.id] == nil }.sorted { $0.id > $1.id }
        let deleteNodes = original.nodes.values.filter { current.nodes[$0.id] == nil }.sorted { $0.id > $1.id }

        // 5. XML.
        var out = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
        out += "<osmChange version=\"0.6\" generator=\"\(XmlEscape.attribute("WOSM-macOS-\(AppInfo.version)"))\">\n"
        let createCount = createNodes.count + createWays.count + createRelations.count
        if createCount > 0 {
            out += "  <create>\n"
            for node in createNodes { out += nodeXml(node, changesetId: changesetId, indent: "    ") }
            for way in createWays { out += wayXml(way, changesetId: changesetId, indent: "    ") }
            for relation in createRelations { out += relationXml(relation, changesetId: changesetId, indent: "    ") }
            out += "  </create>\n"
        }
        let modifyCount = modifyNodes.count + modifyWays.count + modifyRelations.count
        if modifyCount > 0 {
            out += "  <modify>\n"
            for node in modifyNodes { out += nodeXml(node, changesetId: changesetId, indent: "    ") }
            for way in modifyWays { out += wayXml(way, changesetId: changesetId, indent: "    ") }
            for relation in modifyRelations { out += relationXml(relation, changesetId: changesetId, indent: "    ") }
            out += "  </modify>\n"
        }
        let deleteCount = deleteNodes.count + deleteWays.count + deleteRelations.count
        if deleteCount > 0 {
            out += "  <delete if-unused=\"true\">\n"
            for relation in deleteRelations { out += deleteXml(type: "relation", id: relation.id, version: relation.version, changesetId: changesetId) }
            for way in deleteWays { out += deleteXml(type: "way", id: way.id, version: way.version, changesetId: changesetId) }
            for node in deleteNodes { out += deleteXml(type: "node", id: node.id, version: node.version, changesetId: changesetId) }
            out += "  </delete>\n"
        }
        out += "</osmChange>\n"

        return OsmChangeBuildResult(
            changesetId: changesetId,
            xml: out,
            dataset: current.clone(),
            originalDataset: original,
            createCount: createCount,
            modifyCount: modifyCount,
            deleteCount: deleteCount,
            featureByOsmKey: featureByOsmKey,
            keyByFeatureId: keyByFeatureId)
    }

    private static func datasetFromOriginalFeatures(_ features: [MapFeature]) -> OsmDataset {
        let dataset = OsmDataset()
        for feature in features {
            guard let meta = feature.osm else { continue }
            switch meta.primitiveType {
            case .node:
                dataset.nodes[meta.id] = OsmNode(id: meta.id, version: meta.version, point: feature.points.first ?? GeoPoint(longitude: 0, latitude: 0), tags: feature.attributes)
            case .way:
                dataset.ways[meta.id] = OsmWay(id: meta.id, version: meta.version, nodeIds: meta.nodeReferences.map { $0.id }, tags: feature.attributes)
            case .relation:
                dataset.relations[meta.id] = OsmRelation(id: meta.id, version: meta.version, members: [], tags: feature.attributes)
            }
        }
        return dataset
    }

    private static func nodeEquals(_ a: OsmNode, _ b: OsmNode) -> Bool {
        a.version == b.version && a.point == b.point && a.tags == b.tags
    }

    private static func wayEquals(_ a: OsmWay, _ b: OsmWay) -> Bool {
        a.version == b.version && a.nodeIds == b.nodeIds && a.tags == b.tags
    }

    private static func relationEquals(_ a: OsmRelation, _ b: OsmRelation) -> Bool {
        a.version == b.version && a.members == b.members && a.tags == b.tags
    }

    // MARK: - XML serialization helpers

    /// Ordinal (UTF-16 code unit) comparison, matching .NET `StringComparer.Ordinal`.
    static func ordinalLess(_ a: String, _ b: String) -> Bool {
        a.utf16.lexicographicallyPrecedes(b.utf16)
    }

    static func tagsXml(_ tags: [String: String], indent: String) -> String {
        var out = ""
        let keys = tags.keys.filter { !$0.isEmpty && !$0.hasPrefix("_") }.sorted(by: ordinalLess)
        for key in keys {
            out += "\(indent)<tag k=\"\(XmlEscape.attribute(key))\" v=\"\(XmlEscape.attribute(tags[key] ?? ""))\" />\n"
        }
        return out
    }

    static func nodeXml(_ node: OsmNode, changesetId: Int64, indent: String) -> String {
        let attributes = "id=\"\(node.id)\" version=\"\(node.version)\" changeset=\"\(changesetId)\" lat=\"\(GeoFormat.number(node.point.latitude))\" lon=\"\(GeoFormat.number(node.point.longitude))\""
        let tags = tagsXml(node.tags, indent: indent + "  ")
        if tags.isEmpty { return "\(indent)<node \(attributes) />\n" }
        return "\(indent)<node \(attributes)>\n\(tags)\(indent)</node>\n"
    }

    static func wayXml(_ way: OsmWay, changesetId: Int64, indent: String) -> String {
        var out = "\(indent)<way id=\"\(way.id)\" version=\"\(way.version)\" changeset=\"\(changesetId)\">\n"
        for ref in way.nodeIds { out += "\(indent)  <nd ref=\"\(ref)\" />\n" }
        out += tagsXml(way.tags, indent: indent + "  ")
        out += "\(indent)</way>\n"
        return out
    }

    static func relationXml(_ relation: OsmRelation, changesetId: Int64, indent: String) -> String {
        var out = "\(indent)<relation id=\"\(relation.id)\" version=\"\(relation.version)\" changeset=\"\(changesetId)\">\n"
        for member in relation.members {
            out += "\(indent)  <member type=\"\(member.type.rawValue)\" ref=\"\(member.id)\" role=\"\(XmlEscape.attribute(member.role))\" />\n"
        }
        out += tagsXml(relation.tags, indent: indent + "  ")
        out += "\(indent)</relation>\n"
        return out
    }

    static func deleteXml(type: String, id: Int64, version: Int, changesetId: Int64) -> String {
        "    <\(type) id=\"\(id)\" version=\"\(version)\" changeset=\"\(changesetId)\" />\n"
    }

    // MARK: - diffResult parsing

    public static func parseDiffMappings(_ xml: String) -> [OsmObjectKey: (newId: Int64, newVersion: Int)] {
        var mappings: [OsmObjectKey: (newId: Int64, newVersion: Int)] = [:]
        guard let data = xml.data(using: .utf8), let root = try? XmlReader.parse(data) else { return mappings }
        for type in [OsmPrimitiveType.node, .way, .relation] {
            for child in root.children(type.rawValue) {
                guard let oldId = child.attribute("old_id").flatMap({ Int64($0) }),
                      let newId = child.attribute("new_id").flatMap({ Int64($0) }),
                      let newVersion = child.attribute("new_version").flatMap({ Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) else { continue }
                mappings[OsmObjectKey(type: type, id: oldId)] = (newId, newVersion)
            }
        }
        return mappings
    }

    /// Mappings keyed by (type, oldId) with plain struct values (convenience for the coordinator).
    public static func parseDiffMappingList(_ xml: String) -> [OsmDiffMapping] {
        parseDiffMappings(xml).map { key, value in
            OsmDiffMapping(type: key.type, oldId: key.id, newId: value.newId, newVersion: value.newVersion)
        }
    }

    /// Merges mapping lists (later entries win).
    public static func mergeMappings(_ lists: [OsmDiffMapping]) -> [OsmObjectKey: (newId: Int64, newVersion: Int)] {
        var result: [OsmObjectKey: (newId: Int64, newVersion: Int)] = [:]
        for mapping in lists {
            result[OsmObjectKey(type: mapping.type, id: mapping.oldId)] = (mapping.newId, mapping.newVersion)
        }
        return result
    }

    /// Every primitive in `batchXml` must have a mapping in `mappings`.
    public static func validateResponseCoversBatch(batchXml: String, mappings: [OsmObjectKey: (newId: Int64, newVersion: Int)]) throws {
        guard let data = batchXml.data(using: .utf8), let root = try? XmlReader.parse(data) else {
            throw OsmApiError.invalidData("The OSM change document could not be parsed.")
        }
        func check(_ element: XmlNode) throws {
            for type in [OsmPrimitiveType.node, .way, .relation] {
                for primitive in element.children(type.rawValue) {
                    guard let id = primitive.attribute("id").flatMap({ Int64($0) }) else {
                        throw OsmApiError.invalidData("OSM change object is missing an ID.")
                    }
                    if mappings[OsmObjectKey(type: type, id: id)] == nil {
                        throw OsmApiError.invalidData("OSM API diffResult did not include \(type.rawValue) \(id); changes were not marked as uploaded.")
                    }
                }
            }
        }
        for section in root.children {
            try check(section)
        }
        try check(root)
    }

    // MARK: - Applying mappings to datasets

    private static func applyMappings(_ dataset: OsmDataset, mappings: [OsmObjectKey: (newId: Int64, newVersion: Int)]) -> (nodeMap: [Int64: Int64], wayMap: [Int64: Int64], relationMap: [Int64: Int64]) {
        var nodeMap: [Int64: Int64] = [:]
        var wayMap: [Int64: Int64] = [:]
        var relationMap: [Int64: Int64] = [:]

        var newNodes: [Int64: OsmNode] = [:]
        for (oldId, node) in dataset.nodes {
            if let mapping = mappings[OsmObjectKey(type: .node, id: oldId)] {
                node.id = mapping.newId
                node.version = mapping.newVersion
                nodeMap[oldId] = mapping.newId
            }
            newNodes[node.id] = node
        }
        dataset.nodes = newNodes

        var newWays: [Int64: OsmWay] = [:]
        for (oldId, way) in dataset.ways {
            if let mapping = mappings[OsmObjectKey(type: .way, id: oldId)] {
                way.id = mapping.newId
                way.version = mapping.newVersion
                wayMap[oldId] = mapping.newId
            }
            way.nodeIds = way.nodeIds.map { nodeMap[$0] ?? $0 }
            newWays[way.id] = way
        }
        dataset.ways = newWays

        var newRelations: [Int64: OsmRelation] = [:]
        for (oldId, relation) in dataset.relations {
            if let mapping = mappings[OsmObjectKey(type: .relation, id: oldId)] {
                relation.id = mapping.newId
                relation.version = mapping.newVersion
                relationMap[oldId] = mapping.newId
            }
            relation.members = relation.members.map { member in
                switch member.type {
                case .node: return OsmRelationMember(type: .node, id: nodeMap[member.id] ?? member.id, role: member.role)
                case .way: return OsmRelationMember(type: .way, id: wayMap[member.id] ?? member.id, role: member.role)
                case .relation: return OsmRelationMember(type: .relation, id: relationMap[member.id] ?? member.id, role: member.role)
                }
            }
            newRelations[relation.id] = relation
        }
        dataset.relations = newRelations
        dataset.normalizeTemporaryIds()
        return (nodeMap, wayMap, relationMap)
    }

    // MARK: - ApplyDiffResult (full upload)

    public static func applyDiffResult(document: MapDocument, build: OsmChangeBuildResult, responseXml: String) throws {
        let mappings = parseDiffMappings(responseXml)
        try validateResponseCoversBatch(batchXml: build.xml, mappings: mappings)

        let dataset = build.dataset.clone()
        _ = applyMappings(dataset, mappings: mappings)
        if let bad = dataset.nodes.keys.first(where: { $0 < 0 }) {
            throw OsmApiError.invalidData("OSM API did not return a mapping for new node \(bad).")
        }
        if let bad = dataset.ways.keys.first(where: { $0 < 0 }) {
            throw OsmApiError.invalidData("OSM API did not return a mapping for new way \(bad).")
        }
        if let bad = dataset.relations.keys.first(where: { $0 < 0 }) {
            throw OsmApiError.invalidData("OSM API did not return a mapping for new relation \(bad).")
        }

        document.osm = dataset
        for (featureId, key) in build.keyByFeatureId {
            guard let feature = document.features.first(where: { $0.id == featureId }) else { continue }
            let mapping = mappings[key]
            let newId = mapping?.newId ?? key.id
            switch key.type {
            case .node:
                if let node = dataset.nodes[newId] {
                    feature.osm = OsmFeatureMetadata(primitiveType: .node, id: node.id, version: node.version,
                                                     nodeReferences: [OsmNodeReference(id: node.id, version: node.version, point: node.point)])
                    feature.parts = [[node.point]]
                    feature.geometryType = .point
                    feature.attributes = node.tags
                    feature.invalidateGeometry()
                } else if let meta = feature.osm {
                    feature.osm = OsmFeatureMetadata(primitiveType: .node, id: newId, version: mapping?.newVersion ?? meta.version)
                }
            case .way:
                if let way = dataset.ways[newId] {
                    let references: [OsmNodeReference] = way.nodeIds.map { ref in
                        let node = dataset.nodes[ref]
                        return OsmNodeReference(id: ref, version: node?.version ?? 1, point: node?.point ?? GeoPoint(longitude: 0, latitude: 0))
                    }
                    let points = references.map { $0.point }
                    feature.osm = OsmFeatureMetadata(primitiveType: .way, id: way.id, version: way.version, nodeReferences: references)
                    if points.count >= 2 {
                        feature.parts = [points]
                        feature.geometryType = (points.count >= 4 && points.first == points.last) ? .polygon : .lineString
                    }
                    feature.attributes = way.tags
                    feature.invalidateGeometry()
                } else if let meta = feature.osm {
                    feature.osm = OsmFeatureMetadata(primitiveType: .way, id: newId, version: mapping?.newVersion ?? meta.version, nodeReferences: meta.nodeReferences)
                }
            case .relation:
                if let relation = dataset.relations[newId] {
                    feature.osm = OsmFeatureMetadata(primitiveType: .relation, id: relation.id, version: relation.version)
                    feature.attributes = relation.tags
                } else if let meta = feature.osm {
                    feature.osm = OsmFeatureMetadata(primitiveType: .relation, id: newId, version: mapping?.newVersion ?? meta.version)
                }
            }
        }
        document.invalidateSpatialIndex()
        document.markClean()
    }

    // MARK: - ApplyPartialDiffResult (chunked uploads)

    public static func applyPartialDiffResult(document: MapDocument, build: OsmChangeBuildResult, batchXml: String, accumulatedMappings: [OsmObjectKey: (newId: Int64, newVersion: Int)]) throws {
        let target = build.dataset.clone()
        _ = applyMappings(target, mappings: accumulatedMappings)
        let current = document.osm?.clone() ?? OsmDataset()
        let original = (document.originalOsm ?? build.originalDataset).clone()

        guard let data = batchXml.data(using: .utf8), let root = try? XmlReader.parse(data) else { return }
        var sections: [(op: String, node: XmlNode)] = []
        for child in root.children {
            switch child.localName {
            case "create", "modify", "delete": sections.append((child.localName, child))
            case "node", "way", "relation": sections.append(("modify", root))
            default: break
            }
        }
        var deletedObjects = Set<OsmObjectKey>()
        var updatedFeatures: [MapFeature] = []
        var seenFeatureIds = Set<String>()

        func processPrimitive(_ op: String, _ type: OsmPrimitiveType, _ element: XmlNode) {
            guard let oldId = element.attribute("id").flatMap({ Int64($0) }) else { return }
            let key = OsmObjectKey(type: type, id: oldId)
            let mapped = accumulatedMappings[key]
            let newId = mapped?.newId ?? oldId
            switch op {
            case "delete":
                for id in Set([oldId, newId]) {
                    switch type {
                    case .node: current.nodes.removeValue(forKey: id); original.nodes.removeValue(forKey: id)
                    case .way: current.ways.removeValue(forKey: id); original.ways.removeValue(forKey: id)
                    case .relation: current.relations.removeValue(forKey: id); original.relations.removeValue(forKey: id)
                    }
                }
                deletedObjects.insert(OsmObjectKey(type: type, id: newId))
            default:
                switch type {
                case .node:
                    if let node = target.nodes[newId] {
                        let copy = node.clone()
                        current.nodes[newId] = copy
                        original.nodes[newId] = copy.clone()
                    }
                case .way:
                    if let way = target.ways[newId] {
                        let copy = way.clone()
                        current.ways[newId] = copy
                        original.ways[newId] = copy.clone()
                    }
                case .relation:
                    if let relation = target.relations[newId] {
                        let copy = relation.clone()
                        current.relations[newId] = copy
                        original.relations[newId] = copy.clone()
                    }
                }
                if let feature = build.featureByOsmKey[key], seenFeatureIds.insert(feature.id).inserted {
                    updateFeature(feature, type: type, newId: newId, current: current, mappings: accumulatedMappings)
                    updatedFeatures.append(feature)
                }
            }
        }

        for (op, section) in sections {
            for type in [OsmPrimitiveType.node, .way, .relation] {
                for element in section.children(type.rawValue) {
                    processPrimitive(op, type, element)
                }
            }
        }
        current.normalizeTemporaryIds()
        document.invalidateSpatialIndex()
        document.applyPartialOsmUploadHistory(currentOsm: current, originalOsm: original, updatedFeatures: updatedFeatures, deletedObjects: deletedObjects)
    }

    private static func updateFeature(_ feature: MapFeature, type: OsmPrimitiveType, newId: Int64, current: OsmDataset, mappings: [OsmObjectKey: (newId: Int64, newVersion: Int)]) {
        switch type {
        case .node:
            let node = current.nodes[newId]
            let version = node?.version ?? (mappings[OsmObjectKey(type: .node, id: newId)]?.newVersion ?? feature.osm?.version ?? 1)
            if let node = node {
                feature.parts = [[node.point]]
                feature.geometryType = .point
                feature.attributes = node.tags
                feature.osm = OsmFeatureMetadata(primitiveType: .node, id: newId, version: node.version,
                                                 nodeReferences: [OsmNodeReference(id: newId, version: node.version, point: node.point)])
            } else {
                feature.osm = OsmFeatureMetadata(primitiveType: .node, id: newId, version: version)
            }
            feature.invalidateGeometry()
        case .way:
            guard let way = current.ways[newId] else {
                feature.osm = OsmFeatureMetadata(primitiveType: .way, id: newId, version: mappings[OsmObjectKey(type: .way, id: newId)]?.newVersion ?? feature.osm?.version ?? 1)
                return
            }
            let oldRefs = feature.osm?.nodeReferences ?? []
            var references: [OsmNodeReference] = []
            for (index, ref) in way.nodeIds.enumerated() {
                let mappedId = mappings[OsmObjectKey(type: .node, id: ref)]?.newId ?? ref
                if let node = current.nodes[mappedId] {
                    references.append(OsmNodeReference(id: node.id, version: node.version, point: node.point))
                } else if index < oldRefs.count {
                    references.append(OsmNodeReference(id: mappedId, version: oldRefs[index].version, point: oldRefs[index].point))
                } else {
                    references.append(OsmNodeReference(id: mappedId, version: 1, point: GeoPoint(longitude: 0, latitude: 0)))
                }
            }
            let points = references.map { $0.point }
            if points.count >= 2 {
                feature.parts = [points]
                feature.geometryType = (points.count >= 4 && points.first == points.last) ? .polygon : .lineString
            }
            feature.attributes = way.tags
            feature.osm = OsmFeatureMetadata(primitiveType: .way, id: way.id, version: way.version, nodeReferences: references)
            feature.invalidateGeometry()
        case .relation:
            if let relation = current.relations[newId] {
                feature.attributes = relation.tags
                feature.osm = OsmFeatureMetadata(primitiveType: .relation, id: relation.id, version: relation.version)
            } else {
                feature.osm = OsmFeatureMetadata(primitiveType: .relation, id: newId, version: mappings[OsmObjectKey(type: .relation, id: newId)]?.newVersion ?? feature.osm?.version ?? 1)
            }
        }
    }
}
