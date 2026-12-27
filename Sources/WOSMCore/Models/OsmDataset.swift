import Foundation

public enum OsmRelationMemberType: String, Codable {
    case node
    case way
    case relation
}

public struct OsmRelationMember: Hashable {
    public var type: OsmRelationMemberType
    public var id: Int64
    public var role: String

    public init(type: OsmRelationMemberType, id: Int64, role: String) {
        self.type = type
        self.id = id
        self.role = role
    }
}

public final class OsmNode {
    public var id: Int64
    public var version: Int
    public var point: GeoPoint
    public var tags: [String: String]
    /// False for deleted primitives returned by history / changeset downloads.
    public var visible: Bool
    public var changesetId: Int64?

    public init(id: Int64, version: Int = 1, point: GeoPoint, tags: [String: String] = [:], visible: Bool = true, changesetId: Int64? = nil) {
        self.id = id
        self.version = version
        self.point = point
        self.tags = tags
        self.visible = visible
        self.changesetId = changesetId
    }

    public func clone() -> OsmNode {
        OsmNode(id: id, version: version, point: point, tags: tags, visible: visible, changesetId: changesetId)
    }
}

public final class OsmWay {
    public var id: Int64
    public var version: Int
    public var nodeIds: [Int64]
    public var tags: [String: String]
    public var visible: Bool
    public var changesetId: Int64?

    public init(id: Int64, version: Int = 1, nodeIds: [Int64] = [], tags: [String: String] = [:], visible: Bool = true, changesetId: Int64? = nil) {
        self.id = id
        self.version = version
        self.nodeIds = nodeIds
        self.tags = tags
        self.visible = visible
        self.changesetId = changesetId
    }

    public func clone() -> OsmWay {
        OsmWay(id: id, version: version, nodeIds: nodeIds, tags: tags, visible: visible, changesetId: changesetId)
    }
}

public final class OsmRelation {
    public var id: Int64
    public var version: Int
    public var members: [OsmRelationMember]
    public var tags: [String: String]
    public var visible: Bool
    public var changesetId: Int64?

    public init(id: Int64, version: Int = 1, members: [OsmRelationMember] = [], tags: [String: String] = [:], visible: Bool = true, changesetId: Int64? = nil) {
        self.id = id
        self.version = version
        self.members = members
        self.tags = tags
        self.visible = visible
        self.changesetId = changesetId
    }

    public func clone() -> OsmRelation {
        OsmRelation(id: id, version: version, members: members, tags: tags, visible: visible, changesetId: changesetId)
    }
}

/// Raw OpenStreetMap objects keyed by OSM id, including negative temporary ids for new objects.
public final class OsmDataset {
    public var nodes: [Int64: OsmNode] = [:]
    public var ways: [Int64: OsmWay] = [:]
    public var relations: [Int64: OsmRelation] = [:]
    public var nextNodeId: Int64 = -1
    public var nextWayId: Int64 = -1
    public var nextRelationId: Int64 = -1

    public init() {}

    public func clone() -> OsmDataset {
        let copy = OsmDataset()
        copy.nextNodeId = nextNodeId
        copy.nextWayId = nextWayId
        copy.nextRelationId = nextRelationId
        for (id, node) in nodes { copy.nodes[id] = node.clone() }
        for (id, way) in ways { copy.ways[id] = way.clone() }
        for (id, relation) in relations { copy.relations[id] = relation.clone() }
        return copy
    }

    public func createNode(point: GeoPoint, tags: [String: String]? = nil, version: Int = 1) -> Int64 {
        let id = nextNodeId
        nextNodeId -= 1
        nodes[id] = OsmNode(id: id, version: version, point: point, tags: tags ?? [:])
        return id
    }

    public func createWay(nodeIds: [Int64], tags: [String: String]? = nil, version: Int = 1) -> Int64 {
        let id = nextWayId
        nextWayId -= 1
        ways[id] = OsmWay(id: id, version: version, nodeIds: nodeIds, tags: tags ?? [:])
        return id
    }

    public func createRelation(members: [OsmRelationMember], tags: [String: String]? = nil, version: Int = 1) -> Int64 {
        let id = nextRelationId
        nextRelationId -= 1
        relations[id] = OsmRelation(id: id, version: version, members: members, tags: tags ?? [:])
        return id
    }

    /// Re-bases the negative id counters below the smallest negative id currently present.
    public func normalizeTemporaryIds() {
        let minNode = nodes.keys.filter { $0 < 0 }.min() ?? 0
        let minWay = ways.keys.filter { $0 < 0 }.min() ?? 0
        let minRelation = relations.keys.filter { $0 < 0 }.min() ?? 0
        nextNodeId = min(-1, minNode - 1)
        nextWayId = min(-1, minWay - 1)
        nextRelationId = min(-1, minRelation - 1)
    }

    public static func copyTags(_ tags: [String: String]?) -> [String: String] {
        tags ?? [:]
    }
}
