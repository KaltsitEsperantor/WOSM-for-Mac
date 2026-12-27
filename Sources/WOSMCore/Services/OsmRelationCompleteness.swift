import Foundation

public struct IncompleteRelationUpload: Equatable {
    public var relationId: Int64
    public var missingMemberCount: Int

    public init(relationId: Int64, missingMemberCount: Int) {
        self.relationId = relationId
        self.missingMemberCount = missingMemberCount
    }
}

public struct IncompleteRelationUploadReport {
    public var relations: [IncompleteRelationUpload]

    public init(relations: [IncompleteRelationUpload] = []) {
        self.relations = relations
    }

    public var hasIncompleteRelations: Bool { !relations.isEmpty }

    public var missingMemberCount: Int { relations.reduce(0) { $0 + $1.missingMemberCount } }
}

/// Checks whether relations being uploaded reference members that are not present locally.
public enum OsmRelationCompleteness {
    public static func findMissingMembers(dataset: OsmDataset, relation: OsmRelation) -> [OsmRelationMember] {
        relation.members.filter { member in
            switch member.type {
            case .node: return dataset.nodes[member.id] == nil
            case .way: return dataset.ways[member.id] == nil
            case .relation: return dataset.relations[member.id] == nil
            }
        }
    }

    /// Relations in `<create>`/`<modify>` of the change document whose original or synchronized
    /// state references members missing from the local dataset.
    public static func findIncompleteUploadedRelations(document: MapDocument, build: OsmChangeBuildResult) -> IncompleteRelationUploadReport {
        guard let data = build.xml.data(using: .utf8), let root = try? XmlReader.parse(data) else {
            return IncompleteRelationUploadReport()
        }
        var ids = Set<Int64>()
        for section in root.children where section.localName == "create" || section.localName == "modify" {
            for relation in section.children("relation") {
                if let id = relation.attribute("id").flatMap({ Int64($0) }) { ids.insert(id) }
            }
        }
        var results: [IncompleteRelationUpload] = []
        let originalOsm = document.originalOsm
        for id in ids.sorted() {
            var missing = Set<OsmRelationMember>()
            if let originalOsm = originalOsm, let originalRelation = originalOsm.relations[id] {
                for member in findMissingMembers(dataset: originalOsm, relation: originalRelation) { missing.insert(member) }
            }
            if let currentRelation = build.dataset.relations[id] {
                for member in findMissingMembers(dataset: build.dataset, relation: currentRelation) { missing.insert(member) }
            }
            if !missing.isEmpty {
                results.append(IncompleteRelationUpload(relationId: id, missingMemberCount: missing.count))
            }
        }
        return IncompleteRelationUploadReport(relations: results)
    }
}
