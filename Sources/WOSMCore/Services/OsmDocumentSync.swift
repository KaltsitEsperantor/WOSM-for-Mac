import Foundation

/// Synchronizes the document's features into its raw OSM dataset (`document.osm`), assigning
/// temporary negative ids to new objects and keeping existing OSM ids for features that carry
/// `Osm` metadata. Mirrors the original `OsmDocumentSync.Synchronize` pipeline in a simplified
/// form (no relation geometry synthesis; relation membership is preserved as-is).
public enum OsmDocumentSync {
    public static func synchronize(_ document: MapDocument) {
        let dataset = document.osm?.clone() ?? OsmDataset()
        dataset.normalizeTemporaryIds()

        func coordKey(_ p: GeoPoint) -> String {
            String(format: "%.7f,%.7f", p.latitude, p.longitude)
        }

        var nodeIdByCoord: [String: Int64] = [:]
        for (id, node) in dataset.nodes {
            let key = coordKey(node.point)
            if nodeIdByCoord[key] == nil { nodeIdByCoord[key] = id }
        }
        let pointFeatureNodeIds = Set(document.features.compactMap { feature -> Int64? in
            guard feature.geometryType == .point, let meta = feature.osm, meta.primitiveType == .node else { return nil }
            return meta.id
        })

        // 1. Point features -> nodes (POIs keep their own node even when coincident).
        for feature in document.features where feature.geometryType == .point {
            guard let point = feature.points.first else { continue }
            let nodeId: Int64
            if let meta = feature.osm, meta.primitiveType == .node {
                nodeId = meta.id
                if let existing = dataset.nodes[nodeId] {
                    existing.point = point
                    existing.tags = feature.attributes
                } else {
                    dataset.nodes[nodeId] = OsmNode(id: nodeId, version: meta.version, point: point, tags: feature.attributes)
                    if nodeId <= dataset.nextNodeId { dataset.nextNodeId = nodeId - 1 }
                }
            } else {
                nodeId = dataset.createNode(point: point, tags: feature.attributes, version: 1)
                let key = coordKey(point)
                if nodeIdByCoord[key] == nil { nodeIdByCoord[key] = nodeId }
            }
            feature.osm = OsmFeatureMetadata(primitiveType: .node, id: nodeId, version: dataset.nodes[nodeId]?.version ?? 1,
                                             nodeReferences: [OsmNodeReference(id: nodeId, version: dataset.nodes[nodeId]?.version ?? 1, point: point)])
        }

        // 2. Line / polygon features -> ways with nodes.
        for feature in document.features where feature.geometryType != .point {
            let originalMeta = feature.osm?.primitiveType == .way ? feature.osm : nil
            let originalRefs = originalMeta?.nodeReferences ?? []
            var nodeIds: [Int64] = []
            var references: [OsmNodeReference] = []
            var flattened: [GeoPoint] = []
            for part in feature.parts { flattened.append(contentsOf: part) }
            for (index, point) in flattened.enumerated() {
                let key = coordKey(point)
                var chosen: Int64?
                if originalMeta != nil, index < originalRefs.count {
                    let ref = originalRefs[index]
                    if let node = dataset.nodes[ref.id] {
                        if coordKey(node.point) == key {
                            chosen = ref.id
                        } else if coordKey(node.point) == coordKey(ref.point) {
                            // The vertex was edited: move the existing node instead of creating a new one.
                            node.point = point
                            nodeIdByCoord[key] = ref.id
                            chosen = ref.id
                        }
                    }
                }
                if chosen == nil, let existingId = nodeIdByCoord[key] {
                    let ownedByPoint = pointFeatureNodeIds.contains(existingId)
                    let isOriginalRef = originalRefs.contains { $0.id == existingId }
                    if !ownedByPoint || isOriginalRef {
                        chosen = existingId
                    }
                }
                let nodeId: Int64
                if let chosen = chosen {
                    nodeId = chosen
                    if dataset.nodes[chosen] == nil {
                        dataset.nodes[chosen] = OsmNode(id: chosen, version: 1, point: point, tags: [:])
                    }
                } else {
                    nodeId = dataset.createNode(point: point, tags: nil, version: 1)
                    nodeIdByCoord[key] = nodeId
                }
                nodeIds.append(nodeId)
                references.append(OsmNodeReference(id: nodeId, version: dataset.nodes[nodeId]?.version ?? 1, point: point))
            }
            guard !nodeIds.isEmpty else { continue }
            let wayId: Int64
            if let meta = originalMeta {
                wayId = meta.id
                if let existing = dataset.ways[wayId] {
                    existing.nodeIds = nodeIds
                    existing.tags = feature.attributes
                } else {
                    dataset.ways[wayId] = OsmWay(id: wayId, version: meta.version, nodeIds: nodeIds, tags: feature.attributes)
                    if wayId <= dataset.nextWayId { dataset.nextWayId = wayId - 1 }
                }
            } else {
                wayId = dataset.createWay(nodeIds: nodeIds, tags: feature.attributes, version: 1)
            }
            feature.osm = OsmFeatureMetadata(primitiveType: .way, id: wayId, version: dataset.ways[wayId]?.version ?? 1, nodeReferences: references)
        }

        // 3. Relation features: tags are synchronized; members stay as stored.
        for feature in document.features where feature.osm?.primitiveType == .relation {
            guard let meta = feature.osm else { continue }
            if let relation = dataset.relations[meta.id] {
                relation.tags = feature.attributes
            } else {
                let relation = OsmRelation(id: meta.id, version: meta.version, members: [], tags: feature.attributes)
                dataset.relations[meta.id] = relation
                if meta.id <= dataset.nextRelationId { dataset.nextRelationId = meta.id - 1 }
            }
        }

        // 4. Prune objects that were represented by features and are now deleted.
        let originalFeatures = Array(document.originalFeatures.values)
        let currentFeatures = document.features
        func ids(of type: OsmPrimitiveType, in features: [MapFeature]) -> Set<Int64> {
            Set(features.compactMap { feature -> Int64? in
                guard let meta = feature.osm, meta.primitiveType == type else { return nil }
                return meta.id
            })
        }
        let originalWayFeatureIds = ids(of: .way, in: originalFeatures)
        let currentWayIds = ids(of: .way, in: currentFeatures)
        for id in originalWayFeatureIds where !currentWayIds.contains(id) {
            dataset.ways.removeValue(forKey: id)
        }
        let originalNodeFeatureIds = ids(of: .node, in: originalFeatures)
        let currentNodeIds = ids(of: .node, in: currentFeatures)
        for id in originalNodeFeatureIds where !currentNodeIds.contains(id) {
            dataset.nodes.removeValue(forKey: id)
        }
        let originalRelationFeatureIds = ids(of: .relation, in: originalFeatures)
        let currentRelationIds = ids(of: .relation, in: currentFeatures)
        for id in originalRelationFeatureIds where !currentRelationIds.contains(id) {
            dataset.relations.removeValue(forKey: id)
        }

        // 5. Remove nodes that are no longer referenced by any way or relation.
        var referencedNodes = Set<Int64>()
        for (_, way) in dataset.ways {
            for ref in way.nodeIds { referencedNodes.insert(ref) }
        }
        for (_, relation) in dataset.relations {
            for member in relation.members where member.type == .node && member.id > 0 { referencedNodes.insert(member.id) }
        }
        var originallyReferencedNodes = Set<Int64>()
        if let originalOsm = document.originalOsm {
            for (_, way) in originalOsm.ways {
                for ref in way.nodeIds { originallyReferencedNodes.insert(ref) }
            }
        }
        for (id, node) in dataset.nodes where !referencedNodes.contains(id) {
            if currentNodeIds.contains(id) { continue } // node belongs to a point feature
            if id < 0 {
                dataset.nodes.removeValue(forKey: id)
            } else if node.tags.isEmpty && originallyReferencedNodes.contains(id) {
                dataset.nodes.removeValue(forKey: id)
            }
        }
        document.osm = dataset
    }
}
