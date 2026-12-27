import Foundation
import WOSMNative

/// Reader for OpenStreetMap PBF files (OSMData primitive blocks, zlib-compressed blobs).
public enum OsmPbfFormat {
    private static let maxBlobHeaderBytes = 64 * 1024
    private static let maxBlobBytes = 64 * 1024 * 1024

    // MARK: Protobuf primitive reader

    private struct ProtoReader {
        let bytes: [UInt8]
        var position = 0

        var isAtEnd: Bool { position >= bytes.count }

        mutating func readVarint() throws -> UInt64 {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while position < bytes.count {
                let byte = bytes[position]
                position += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
                if shift >= 64 { throw SpatialDataError.invalidData("PBF contains an overlong varint.") }
            }
            throw SpatialDataError.invalidData("PBF data is truncated.")
        }

        mutating func readSignedVarint() throws -> Int64 {
            Int64(bitPattern: try readVarint())
        }

        mutating func readZigZag() throws -> Int64 {
            let value = try readVarint()
            return Int64(bitPattern: (value >> 1) ^ (~(value & 1) &+ 1))
        }

        mutating func readKey() throws -> (field: Int, wire: Int) {
            let key = try readVarint()
            return (Int(key >> 3), Int(key & 7))
        }

        mutating func readLengthDelimited() throws -> [UInt8] {
            let length = Int(try readVarint())
            guard length >= 0, position + length <= bytes.count else {
                throw SpatialDataError.invalidData("PBF field length exceeds the block size.")
            }
            let slice = Array(bytes[position..<(position + length)])
            position += length
            return slice
        }

        mutating func readFixed64() throws -> UInt64 {
            guard position + 8 <= bytes.count else { throw SpatialDataError.invalidData("PBF data is truncated.") }
            var value: UInt64 = 0
            for i in 0..<8 { value |= UInt64(bytes[position + i]) << (UInt64(i) * 8) }
            position += 8
            return value
        }

        mutating func readFixed32() throws -> UInt32 {
            guard position + 4 <= bytes.count else { throw SpatialDataError.invalidData("PBF data is truncated.") }
            var value: UInt32 = 0
            for i in 0..<4 { value |= UInt32(bytes[position + i]) << (UInt32(i) * 8) }
            position += 4
            return value
        }

        mutating func skip(wire: Int) throws {
            switch wire {
            case 0: _ = try readVarint()
            case 1: _ = try readFixed64()
            case 2: _ = try readLengthDelimited()
            case 5: _ = try readFixed32()
            default: throw SpatialDataError.invalidData("PBF uses an unsupported wire type \(wire).")
            }
        }

        static func packedVarints(_ bytes: [UInt8]) throws -> [UInt64] {
            var reader = ProtoReader(bytes: bytes)
            var values: [UInt64] = []
            while !reader.isAtEnd { values.append(try reader.readVarint()) }
            return values
        }

        static func packedZigZag(_ bytes: [UInt8]) throws -> [Int64] {
            var reader = ProtoReader(bytes: bytes)
            var values: [Int64] = []
            while !reader.isAtEnd { values.append(try reader.readZigZag()) }
            return values
        }
    }

    // MARK: File-level parsing

    public static func read(data: Data, options: SpatialImportOptions, progress: ((SpatialImportProgress) -> Void)? = nil) throws -> MapDocument {
        let bytes = [UInt8](data)
        var offset = 0
        var nodes: [Int64: (lat: Int64, lon: Int64, tags: [String: String], version: Int)] = [:]
        var ways: [(id: Int64, refs: [Int64], tags: [String: String], version: Int)] = []
        var relations: [OsmRelation] = []
        var stringTable: [String] = []
        var granularity: Int64 = 100
        var latOffset: Int64 = 0
        var lonOffset: Int64 = 0
        var coordinateCount = 0

        func readString(_ index: Int, _ table: [String]) -> String {
            table.indices.contains(index) ? table[index] : ""
        }

        while offset + 4 <= bytes.count {
            var length: UInt32 = 0
            for i in 0..<4 { length = (length << 8) | UInt32(bytes[offset + i]) }
            offset += 4
            let headerLength = Int(length)
            guard headerLength > 0, headerLength <= maxBlobHeaderBytes, offset + headerLength <= bytes.count else {
                throw SpatialDataError.invalidData("PBF blob header is invalid.")
            }
            var headerReader = ProtoReader(bytes: Array(bytes[offset..<(offset + headerLength)]))
            offset += headerLength
            var type = ""
            var dataSize = 0
            while !headerReader.isAtEnd {
                let (field, wire) = try headerReader.readKey()
                switch (field, wire) {
                case (1, 2): type = String(decoding: try headerReader.readLengthDelimited(), as: UTF8.self)
                case (3, 0): dataSize = Int(try headerReader.readVarint())
                default: try headerReader.skip(wire: wire)
                }
            }
            guard dataSize >= 0, offset + dataSize <= bytes.count else {
                throw SpatialDataError.invalidData("PBF blob size exceeds the file.")
            }
            let blobBytes = Array(bytes[offset..<(offset + dataSize)])
            offset += dataSize
            guard type == "OSMData" || type == "OSMHeader" else { continue }
            if type == "OSMHeader" {
                // Verify no unsupported "required_features" (field 4) such as historical data.
                var header = ProtoReader(bytes: blobBytes)
                while !header.isAtEnd {
                    let (field, wire) = try header.readKey()
                    if field == 4, wire == 2, let text = String(data: Data(try header.readLengthDelimited()), encoding: .utf8), text != "OsmSchema-V0.6", text != "DenseNodes" {
                        throw SpatialDataError.invalidData("This PBF file requires the unsupported feature '\(text)'.")
                    }
                    if field != 4 { try header.skip(wire: wire) }
                }
                continue
            }
            let blockData = try extractBlob(blobBytes)
            let block = [UInt8](blockData)
            var reader = ProtoReader(bytes: block)
            stringTable = []
            granularity = 100
            latOffset = 0
            lonOffset = 0
            var groups: [[UInt8]] = []
            while !reader.isAtEnd {
                let (field, wire) = try reader.readKey()
                switch (field, wire) {
                case (1, 2):
                    if let text = String(data: Data(try reader.readLengthDelimited()), encoding: .utf8) {
                        stringTable.append(text)
                    } else {
                        _ = try reader.readLengthDelimited()
                    }
                case (2, 2): groups.append(try reader.readLengthDelimited())
                case (17, 0): granularity = try reader.readSignedVarint()
                case (18, 0): latOffset = try reader.readSignedVarint()
                case (19, 0): lonOffset = try reader.readSignedVarint()
                default: try reader.skip(wire: wire)
                }
            }
            if granularity <= 0 { granularity = 100 }
            let table = stringTable

            for groupBytes in groups {
                var group = ProtoReader(bytes: groupBytes)
                while !group.isAtEnd {
                    let (field, wire) = try group.readKey()
                    guard wire == 2 else { try group.skip(wire: wire); continue }
                    let message = try group.readLengthDelimited()
                    switch field {
                    case 1:
                        if let node = try parseNode(message, table: table) { nodes[node.id] = (lat: node.lat, lon: node.lon, tags: node.tags, version: node.version); coordinateCount += 1 }
                    case 2:
                        coordinateCount += try parseDenseNodes(message, table: table, granularity: granularity, latOffset: latOffset, lonOffset: lonOffset, into: &nodes)
                    case 3:
                        ways.append(try parseWay(message, table: table))
                    case 4:
                        relations.append(try parseRelation(message, table: table))
                    default:
                        break
                    }
                    if coordinateCount > options.maxCoordinates { throw SpatialDataError.limitExceeded("OSM PBF import exceeded \(options.maxCoordinates) coordinates.") }
                }
            }
            progress?(SpatialImportProgress(featuresRead: ways.count, stage: "primitive blocks"))
        }

        // Build the document from raw primitives (same conventions as the OSM XML reader).
        let transform = try ProjectionService.createImportTransform(options)
        let dataset = OsmDataset()
        var features: [MapFeature] = []
        var referenced = Set<Int64>()
        var convertedNodes: [Int64: GeoPoint] = [:]

        func point(for id: Int64) throws -> GeoPoint? {
            if let cached = convertedNodes[id] { return cached }
            guard let raw = nodes[id] else { return nil }
            let latDeg = 1e-9 * (Double(latOffset) + Double(granularity) * Double(raw.lat))
            let lonDeg = 1e-9 * (Double(lonOffset) + Double(granularity) * Double(raw.lon))
            let point = try transform(lonDeg, latDeg)
            convertedNodes[id] = point
            return point
        }

        for way in ways {
            var coords: [GeoPoint] = []
            var references: [OsmNodeReference] = []
            var nodeIds: [Int64] = []
            for ref in way.refs {
                referenced.insert(ref)
                if let p = try point(for: ref) {
                    coords.append(p)
                    nodeIds.append(ref)
                    references.append(OsmNodeReference(id: ref, version: nodes[ref]?.version ?? 1, point: p))
                }
            }
            dataset.ways[way.id] = OsmWay(id: way.id, version: way.version, nodeIds: nodeIds, tags: way.tags)
            guard coords.count >= 2 else { continue }
            let closed = coords.count >= 4 && coords.first == coords.last
            let areaKeys = ["building", "landuse", "natural", "leisure", "amenity", "boundary"]
            let hasAreaTag = way.tags.keys.contains { areaKeys.contains($0) } || way.tags["area"] == "yes"
            let isArea = closed && (hasAreaTag || !way.tags.isEmpty && !way.tags.keys.contains("highway"))
            features.append(MapFeature(
                geometryType: isArea ? .polygon : .lineString,
                parts: [coords],
                attributes: way.tags,
                osm: OsmFeatureMetadata(primitiveType: .way, id: way.id, version: way.version, nodeReferences: references)))
            if features.count > options.maxFeatures { throw SpatialDataError.limitExceeded("OSM PBF import exceeded \(options.maxFeatures) features.") }
            progress?(SpatialImportProgress(featuresRead: features.count, stage: "ways"))
        }
        for (id, raw) in nodes {
            if let p = try point(for: id) {
                dataset.nodes[id] = OsmNode(id: id, version: raw.version, point: p, tags: raw.tags)
            }
            guard !referenced.contains(id), !raw.tags.isEmpty else { continue }
            guard let p = convertedNodes[id] else { continue }
            features.append(MapFeature(
                geometryType: .point,
                parts: [[p]],
                attributes: raw.tags,
                osm: OsmFeatureMetadata(primitiveType: .node, id: id, version: raw.version, nodeReferences: [OsmNodeReference(id: id, version: raw.version, point: p)])))
            if features.count > options.maxFeatures { throw SpatialDataError.limitExceeded("OSM PBF import exceeded \(options.maxFeatures) features.") }
        }
        for relation in relations { dataset.relations[relation.id] = relation }
        dataset.normalizeTemporaryIds()

        let document = MapDocument()
        document.features = features
        document.osm = dataset
        document.invalidateSpatialIndex()
        document.markContentChanged()
        return document
    }

    private static func extractBlob(_ blobBytes: [UInt8]) throws -> Data {
        var reader = ProtoReader(bytes: blobBytes)
        var raw: [UInt8]?
        var zlib: [UInt8]?
        var rawSize = 0
        while !reader.isAtEnd {
            let (field, wire) = try reader.readKey()
            switch (field, wire) {
            case (1, 2): raw = try reader.readLengthDelimited()
            case (2, 0): rawSize = Int(try reader.readVarint())
            case (3, 2): zlib = try reader.readLengthDelimited()
            default: try reader.skip(wire: wire)
            }
        }
        if let raw = raw {
            guard raw.count <= maxBlobBytes else { throw SpatialDataError.invalidData("PBF blob is too large.") }
            return Data(raw)
        }
        guard let zlib = zlib else {
            throw SpatialDataError.invalidData("PBF blob uses an unsupported compression method.")
        }
        let limit = rawSize > 0 ? min(rawSize, maxBlobBytes) : 32 * 1024 * 1024
        var error: NSError?
        guard let inflated = WOSMZlibInflate(Data(zlib), UInt(limit), &error) else {
            throw SpatialDataError.invalidData("PBF blob could not be decompressed: \(error?.localizedDescription ?? "invalid zlib data")")
        }
        return inflated as Data
    }

    // MARK: Primitive messages

    private static func parseInfo(_ bytes: [UInt8]) throws -> Int {
        var reader = ProtoReader(bytes: bytes)
        var version = 1
        while !reader.isAtEnd {
            let (field, wire) = try reader.readKey()
            if field == 1, wire == 0 { version = Int(try reader.readVarint()) } else { try reader.skip(wire: wire) }
        }
        return version
    }

    private static func readIndexes(_ bytes: [UInt8]) throws -> [Int] {
        try ProtoReader.packedVarints(bytes).map { Int($0) }
    }

    private static func tags(keys: [Int], values: [Int], table: [String]) -> [String: String] {
        var tags: [String: String] = [:]
        for (index, key) in keys.enumerated() where index < values.count {
            guard table.indices.contains(key), table.indices.contains(values[index]) else { continue }
            tags[table[key]] = table[values[index]]
        }
        return tags
    }

    private static func parseNode(_ bytes: [UInt8], table: [String]) throws -> (id: Int64, lat: Int64, lon: Int64, tags: [String: String], version: Int)? {
        var reader = ProtoReader(bytes: bytes)
        var id: Int64 = 0
        var keys: [Int] = []
        var values: [Int] = []
        var lat: Int64 = 0
        var lon: Int64 = 0
        var version = 1
        while !reader.isAtEnd {
            let (field, wire) = try reader.readKey()
            switch (field, wire) {
            case (1, 0): id = try reader.readZigZag()
            case (2, 2): keys = try readIndexes(try reader.readLengthDelimited())
            case (3, 2): values = try readIndexes(try reader.readLengthDelimited())
            case (4, 2): version = try parseInfo(try reader.readLengthDelimited())
            case (8, 0): lat = try reader.readZigZag()
            case (9, 0): lon = try reader.readZigZag()
            default: try reader.skip(wire: wire)
            }
        }
        return (id, lat, lon, tags(keys: keys, values: values, table: table), version)
    }

    private static func parseDenseNodes(_ bytes: [UInt8], table: [String], granularity: Int64, latOffset: Int64, lonOffset: Int64, into nodes: inout [Int64: (lat: Int64, lon: Int64, tags: [String: String], version: Int)]) throws -> Int {
        var reader = ProtoReader(bytes: bytes)
        var ids: [Int64] = []
        var lats: [Int64] = []
        var lons: [Int64] = []
        var keysVals: [Int64] = []
        var versions: [Int64] = []
        while !reader.isAtEnd {
            let (field, wire) = try reader.readKey()
            switch (field, wire) {
            case (1, 2): ids = try ProtoReader.packedZigZag(try reader.readLengthDelimited())
            case (5, 2):
                var info = ProtoReader(bytes: try reader.readLengthDelimited())
                while !info.isAtEnd {
                    let (infoField, infoWire) = try info.readKey()
                    if infoField == 1, infoWire == 2 { versions = try ProtoReader.packedVarints(try info.readLengthDelimited()).map { Int64(bitPattern: $0) } } else { try info.skip(wire: infoWire) }
                }
            case (8, 2): lats = try ProtoReader.packedZigZag(try reader.readLengthDelimited())
            case (9, 2): lons = try ProtoReader.packedZigZag(try reader.readLengthDelimited())
            case (10, 2): keysVals = try ProtoReader.packedVarints(try reader.readLengthDelimited()).map { Int64(bitPattern: $0) }
            default: try reader.skip(wire: wire)
            }
        }
        var id: Int64 = 0
        var lat: Int64 = 0
        var lon: Int64 = 0
        var cursor = 0
        var count = 0
        for i in 0..<ids.count {
            id &+= ids[i]
            if i < lats.count { lat &+= lats[i] }
            if i < lons.count { lon &+= lons[i] }
            var tags: [String: String] = [:]
            while cursor < keysVals.count {
                let key = Int(keysVals[cursor])
                cursor += 1
                if key == 0 { break }
                guard cursor < keysVals.count else { break }
                let value = Int(keysVals[cursor])
                cursor += 1
                if table.indices.contains(key), table.indices.contains(value) { tags[table[key]] = table[value] }
            }
            let version = i < versions.count ? Int(versions[i]) : 1
            nodes[id] = (lat, lon, tags, max(1, version))
            count += 1
            _ = granularity
            _ = latOffset
            _ = lonOffset
        }
        return count
    }

    private static func parseWay(_ bytes: [UInt8], table: [String]) throws -> (id: Int64, refs: [Int64], tags: [String: String], version: Int) {
        var reader = ProtoReader(bytes: bytes)
        var id: Int64 = 0
        var keys: [Int] = []
        var values: [Int] = []
        var refsDelta: [Int64] = []
        var version = 1
        while !reader.isAtEnd {
            let (field, wire) = try reader.readKey()
            switch (field, wire) {
            case (1, 0): id = try reader.readSignedVarint()
            case (2, 2): keys = try readIndexes(try reader.readLengthDelimited())
            case (3, 2): values = try readIndexes(try reader.readLengthDelimited())
            case (4, 2): version = try parseInfo(try reader.readLengthDelimited())
            case (8, 2): refsDelta = try ProtoReader.packedZigZag(try reader.readLengthDelimited())
            default: try reader.skip(wire: wire)
            }
        }
        var refs: [Int64] = []
        var current: Int64 = 0
        for delta in refsDelta {
            current &+= delta
            refs.append(current)
        }
        return (id, refs, tags(keys: keys, values: values, table: table), version)
    }

    private static func parseRelation(_ bytes: [UInt8], table: [String]) throws -> OsmRelation {
        var reader = ProtoReader(bytes: bytes)
        var id: Int64 = 0
        var keys: [Int] = []
        var values: [Int] = []
        var roles: [Int64] = []
        var memberDeltas: [Int64] = []
        var types: [Int64] = []
        var version = 1
        while !reader.isAtEnd {
            let (field, wire) = try reader.readKey()
            switch (field, wire) {
            case (1, 0): id = try reader.readSignedVarint()
            case (2, 2): keys = try readIndexes(try reader.readLengthDelimited())
            case (3, 2): values = try readIndexes(try reader.readLengthDelimited())
            case (4, 2): version = try parseInfo(try reader.readLengthDelimited())
            case (8, 2): roles = try ProtoReader.packedVarints(try reader.readLengthDelimited()).map { Int64(bitPattern: $0) }
            case (9, 2): memberDeltas = try ProtoReader.packedZigZag(try reader.readLengthDelimited())
            case (10, 2): types = try ProtoReader.packedVarints(try reader.readLengthDelimited()).map { Int64(bitPattern: $0) }
            default: try reader.skip(wire: wire)
            }
        }
        var members: [OsmRelationMember] = []
        var current: Int64 = 0
        for (index, delta) in memberDeltas.enumerated() {
            current &+= delta
            let type: OsmRelationMemberType
            switch index < types.count ? types[index] : 0 {
            case 1: type = .way
            case 2: type = .relation
            default: type = .node
            }
            let roleIndex = index < roles.count ? Int(roles[index]) : 0
            let role = table.indices.contains(roleIndex) ? table[roleIndex] : ""
            members.append(OsmRelationMember(type: type, id: current, role: role))
        }
        return OsmRelation(id: id, version: version, members: members, tags: tags(keys: keys, values: values, table: table))
    }
}
