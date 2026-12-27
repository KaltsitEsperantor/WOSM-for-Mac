import Foundation

public struct OsmRelationMemberDownloadResult {
    public var downloadedPrimitiveCount: Int
    public var stillMissingMembers: [OsmRelationMember]

    public init(downloadedPrimitiveCount: Int, stillMissingMembers: [OsmRelationMember]) {
        self.downloadedPrimitiveCount = downloadedPrimitiveCount
        self.stillMissingMembers = stillMissingMembers
    }
}

/// Follow-up download for relation members that were not part of the original map download.
/// Merges the fetched primitives (and the nodes of fetched ways) into the document datasets.
public final class OsmRelationMemberDownloadService {
    private let api: OsmApiClient

    public init(api: OsmApiClient = OsmApiClient()) {
        self.api = api
    }

    public func downloadMissingMembers(document: MapDocument, relationId: Int64, apiBaseUrl: String, completion: @escaping (Result<OsmRelationMemberDownloadResult, Error>) -> Void) {
        func fail(_ message: String) -> Result<OsmRelationMemberDownloadResult, Error> {
            .failure(OsmApiError.invalidData(message))
        }
        guard apiBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines) != "" else {
            DispatchQueue.main.async { completion(fail("OSM API base URL is empty.")) }
            return
        }
        guard let dataset = document.osm else {
            DispatchQueue.main.async { completion(fail("The document has no OSM dataset.")) }
            return
        }
        guard let relation = dataset.relations[relationId] else {
            DispatchQueue.main.async { completion(fail("OSM relation \(relationId) was not found in the document.")) }
            return
        }
        let missing = OsmRelationCompleteness.findMissingMembers(dataset: dataset, relation: relation)
        guard !missing.isEmpty else {
            DispatchQueue.main.async { completion(.success(OsmRelationMemberDownloadResult(downloadedPrimitiveCount: 0, stillMissingMembers: []))) }
            return
        }
        api.downloadPrimitives(apiBaseUrl: apiBaseUrl, members: missing) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let download):
                guard let incoming = try? OsmXmlFormat.read(data: Data(download.xml.utf8), options: SpatialImportOptions()) else {
                    completion(.failure(OsmApiError.invalidData("The downloaded relation members could not be parsed.")))
                    return
                }
                let inserted = self.merge(incoming: incoming, into: document)
                let stillMissing = document.osm.flatMap { dataset -> [OsmRelationMember] in
                    guard let relation = dataset.relations[relationId] else { return [] }
                    return OsmRelationCompleteness.findMissingMembers(dataset: dataset, relation: relation)
                } ?? []
                document.invalidateSpatialIndex()
                completion(.success(OsmRelationMemberDownloadResult(downloadedPrimitiveCount: inserted, stillMissingMembers: stillMissing)))
            }
        }
    }

    private func merge(incoming: MapDocument, into document: MapDocument) -> Int {
        var inserted = 0
        let current = document.osm ?? OsmDataset()
        let original = document.originalOsm
        for (id, node) in incoming.osm?.nodes ?? [:] where current.nodes[id] == nil {
            current.nodes[id] = node.clone()
            inserted += 1
            if let original = original, original.nodes[id] == nil { original.nodes[id] = node.clone() }
        }
        for (id, way) in incoming.osm?.ways ?? [:] where current.ways[id] == nil {
            current.ways[id] = way.clone()
            inserted += 1
            if let original = original, original.ways[id] == nil { original.ways[id] = way.clone() }
        }
        for (id, relation) in incoming.osm?.relations ?? [:] where current.relations[id] == nil {
            current.relations[id] = relation.clone()
            inserted += 1
            if let original = original, original.relations[id] == nil { original.relations[id] = relation.clone() }
        }
        document.osm = current
        let layer = document.activeDataLayerOrFirst
        let existingKeys = Set(layer.features.compactMap { feature -> OsmObjectKey? in
            guard let meta = feature.osm else { return nil }
            return OsmObjectKey(type: meta.primitiveType, id: meta.id)
        })
        let existingIds = Set(layer.features.map { $0.id })
        for feature in incoming.features {
            if let meta = feature.osm {
                let key = OsmObjectKey(type: meta.primitiveType, id: meta.id)
                if existingKeys.contains(key) { continue }
            }
            if existingIds.contains(feature.id) { continue }
            layer.features.append(feature)
        }
        return inserted
    }
}
