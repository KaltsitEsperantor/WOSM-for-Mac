import Foundation

/// Reads ESRI Shapefiles: `.shp` geometry, optional `.dbf` attributes and `.prj` projection.
public enum ShapefileSpatialFormat {
    public static func read(path: String, options: SpatialImportOptions, progress: ((SpatialImportProgress) -> Void)? = nil) throws -> [MapFeature] {
        let input = URL(fileURLWithPath: path).standardizedFileURL
        let directory = input.deletingLastPathComponent()
        let baseName = input.deletingPathExtension().lastPathComponent
        let shpURL = companionURL(directory: directory, base: baseName, ext: "shp") ?? input
        guard shpURL.pathExtension.lowercased() == "shp" else {
            throw SpatialDataError.invalidData("The Shapefile set does not contain a .shp file named \(baseName).shp.")
        }
        let shpData: Data
        do {
            shpData = try Data(contentsOf: shpURL, options: [.mappedIfSafe])
        } catch {
            throw SpatialDataError.io("Could not read \(shpURL.path): \(error.localizedDescription)")
        }

        var transform = try ProjectionService.createImportTransform(options)
        if let prjURL = companionURL(directory: directory, base: baseName, ext: "prj"), let wkt = try? String(contentsOf: prjURL, encoding: .utf8), !wkt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                transform = try ProjectionService.createImportTransform(wkt: wkt)
            } catch {
                throw SpatialDataError.invalidData("The Shapefile .prj projection could not be used: \(error.localizedDescription)")
            }
        }

        let attributes: [[String: String]]
        if let dbfURL = companionURL(directory: directory, base: baseName, ext: "dbf"), let dbfData = try? Data(contentsOf: dbfURL) {
            let cpgURL = companionURL(directory: directory, base: baseName, ext: "cpg")
            let codePage = cpgURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
            attributes = (try? DbfReader.read(dbfData, codePage: codePage)) ?? []
        } else {
            attributes = []
        }

        var features: [MapFeature] = []
        var coordinateCount = 0
        var recordIndex = 0
        var offset = 100
        let bytes = [UInt8](shpData)
        guard bytes.count >= 100 else {
            throw SpatialDataError.invalidData("The .shp file is truncated.")
        }
        while offset + 8 <= bytes.count {
            let contentLengthWords = Int(beInt32(bytes, offset + 4))
            guard contentLengthWords >= 0 else { break }
            let contentLength = contentLengthWords * 2
            let contentStart = offset + 8
            guard contentStart + contentLength <= bytes.count, contentLength >= 4 else { break }
            defer {
                offset = contentStart + contentLength
                recordIndex += 1
            }
            let shapeType = Int(leInt32(bytes, contentStart))
            let recordAttributes = recordIndex < attributes.count ? attributes[recordIndex] : [:]
            switch shapeType {
            case 0:
                continue
            case 1, 11, 21:
                guard contentLength >= 20 else { continue }
                let x = leDouble(bytes, contentStart + 4)
                let y = leDouble(bytes, contentStart + 12)
                coordinateCount += 1
                features.append(MapFeature(geometryType: .point, parts: [[try transform(x, y)]], attributes: recordAttributes))
            case 3, 13, 23, 5, 15, 25:
                guard contentLength >= 44 else { continue }
                let numParts = Int(leInt32(bytes, contentStart + 36))
                let numPoints = Int(leInt32(bytes, contentStart + 40))
                guard numParts >= 1, numPoints >= 1, contentLength >= 44 + 4 * numParts + 16 * numPoints else { continue }
                coordinateCount += numPoints
                if coordinateCount > options.maxCoordinates { throw SpatialDataError.limitExceeded("Shapefile import exceeded \(options.maxCoordinates) coordinates.") }
                var parts: [[(x: Double, y: Double)]] = []
                let partsOffset = contentStart + 44
                let pointsOffset = partsOffset + 4 * numParts
                for partIndex in 0..<numParts {
                    let start = Int(leInt32(bytes, partsOffset + 4 * partIndex))
                    let end = partIndex + 1 < numParts ? Int(leInt32(bytes, partsOffset + 4 * (partIndex + 1))) : numPoints
                    guard start >= 0, end <= numPoints, start < end else { continue }
                    var ring: [(Double, Double)] = []
                    for i in start..<end {
                        ring.append((leDouble(bytes, pointsOffset + 16 * i), leDouble(bytes, pointsOffset + 16 * i + 8)))
                    }
                    parts.append(ring)
                }
                if shapeType == 3 || shapeType == 13 || shapeType == 23 {
                    var geoParts: [[GeoPoint]] = []
                    for part in parts {
                        let points = try part.map { try transform($0.x, $0.y) }
                        if !points.isEmpty { geoParts.append(points) }
                    }
                    if !geoParts.isEmpty {
                        features.append(MapFeature(geometryType: .lineString, parts: geoParts, attributes: recordAttributes))
                    }
                } else {
                    features.append(contentsOf: buildPolygons(parts: parts, transform: transform, attributes: recordAttributes))
                }
            default:
                continue
            }
            if features.count > options.maxFeatures { throw SpatialDataError.limitExceeded("Shapefile import exceeded \(options.maxFeatures) features.") }
            progress?(SpatialImportProgress(featuresRead: features.count, stage: "shapefile records"))
        }
        return features
    }

    private static func buildPolygons(parts: [[(x: Double, y: Double)]], transform: (Double, Double) throws -> GeoPoint, attributes: [String: String]) -> [MapFeature] {
        // ESRI shapefile convention: clockwise rings are exterior, counter-clockwise rings are holes.
        var exteriors: [(ring: [(x: Double, y: Double)], area: Double, index: Int)] = []
        var holes: [[(x: Double, y: Double)]] = []
        for (index, ring) in parts.enumerated() {
            guard ring.count >= 3 else { continue }
            let area = signedArea(ring)
            if area <= 0 { exteriors.append((ring, abs(area), index)) } else { holes.append(ring) }
        }
        if exteriors.isEmpty {
            // No clockwise rings: treat every ring as its own polygon.
            exteriors = parts.filter { $0.count >= 3 }.enumerated().map { ($0.element, abs(signedArea($0.element)), $0.offset) }
            holes = []
        }
        var ringsByExterior: [Int: [[(x: Double, y: Double)]]] = [:]
        for hole in holes {
            guard let probe = hole.first else { continue }
            var bestExterior: Int?
            var bestArea = Double.greatestFiniteMagnitude
            for exterior in exteriors where pointInRing(probe, exterior.ring) && exterior.area < bestArea {
                bestArea = exterior.area
                bestExterior = exterior.index
            }
            if let target = bestExterior {
                ringsByExterior[target, default: []].append(hole)
            } else if let first = exteriors.first {
                ringsByExterior[first.index, default: []].append(hole)
            }
        }
        var features: [MapFeature] = []
        for exterior in exteriors.sorted(by: { $0.index < $1.index }) {
            var geoParts: [[GeoPoint]] = []
            let allRings = [exterior.ring] + (ringsByExterior[exterior.index] ?? [])
            for ring in allRings {
                guard let converted = try? ring.map({ try transform($0.x, $0.y) }), !converted.isEmpty else { continue }
                geoParts.append(converted)
            }
            if !geoParts.isEmpty {
                features.append(MapFeature(geometryType: .polygon, parts: geoParts, attributes: attributes))
            }
        }
        return features
    }

    private static func signedArea(_ ring: [(x: Double, y: Double)]) -> Double {
        var sum = 0.0
        for i in 0..<ring.count {
            let a = ring[i]
            let b = ring[(i + 1) % ring.count]
            sum += a.x * b.y - b.x * a.y
        }
        return sum / 2.0
    }

    private static func pointInRing(_ point: (x: Double, y: Double), _ ring: [(x: Double, y: Double)]) -> Bool {
        var inside = false
        var j = ring.count - 1
        for i in 0..<ring.count {
            let a = ring[i]
            let b = ring[j]
            if ((a.y > point.y) != (b.y > point.y)) && (point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y + 1e-18) + a.x) {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    private static func companionURL(directory: URL, base: String, ext: String) -> URL? {
        let fm = FileManager.default
        let direct = directory.appendingPathComponent("\(base).\(ext)")
        if fm.fileExists(atPath: direct.path) { return direct }
        if let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            return entries.first { $0.deletingPathExtension().lastPathComponent == base && $0.pathExtension.lowercased() == ext }
        }
        return nil
    }

    private static func beInt32(_ b: [UInt8], _ o: Int) -> Int32 {
        Int32(bitPattern: (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3]))
    }

    private static func leInt32(_ b: [UInt8], _ o: Int) -> Int32 {
        Int32(bitPattern: UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24))
    }

    private static func leDouble(_ b: [UInt8], _ o: Int) -> Double {
        var bits: UInt64 = 0
        for i in 0..<8 { bits |= UInt64(b[o + i]) << (UInt64(i) * 8) }
        return Double(bitPattern: bits)
    }
}

/// dBASE III/IV attribute table reader used for Shapefile attributes.
enum DbfReader {
    struct Field {
        let name: String
        let type: Character
        let length: Int
        let decimals: Int
    }

    static func read(_ data: Data, codePage: String?) throws -> [[String: String]] {
        let bytes = [UInt8](data)
        guard bytes.count >= 32 else { return [] }
        let recordCount = Int(UInt32(bytes[4]) | (UInt32(bytes[5]) << 8) | (UInt32(bytes[6]) << 16) | (UInt32(bytes[7]) << 24))
        let headerLength = Int(UInt16(bytes[8]) | (UInt16(bytes[9]) << 8))
        let recordLength = Int(UInt16(bytes[10]) | (UInt16(bytes[11]) << 8))
        guard headerLength >= 32, recordLength >= 1, headerLength <= bytes.count else { return [] }

        var fields: [Field] = []
        var offset = 32
        while offset + 32 <= headerLength && bytes[offset] != 0x0D {
            let nameBytes = Array(bytes[offset..<(offset + 11)])
            let name = String(decoding: nameBytes.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let typeByte = bytes[offset + 11]
            let length = Int(bytes[offset + 16])
            let decimals = Int(bytes[offset + 17])
            if !name.isEmpty {
                fields.append(Field(name: name, type: Character(UnicodeScalar(typeByte)), length: length, decimals: decimals))
            }
            offset += 32
        }

        let encoding = stringEncoding(codePage: codePage)
        var records: [[String: String]] = []
        records.reserveCapacity(recordCount)
        var recordOffset = headerLength
        for _ in 0..<recordCount {
            guard recordOffset + recordLength <= bytes.count else { break }
            if bytes[recordOffset] == 0x2A { // deleted record
                recordOffset += recordLength
                continue
            }
            var fieldOffset = recordOffset + 1
            var record: [String: String] = [:]
            for field in fields {
                guard fieldOffset + field.length <= recordOffset + recordLength else { break }
                let raw = Array(bytes[fieldOffset..<(fieldOffset + field.length)])
                fieldOffset += field.length
                var text = decode(raw, encoding: encoding).trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\u{0}"))
                switch field.type {
                case "N", "F":
                    if text.isEmpty {
                        // skip empty numbers
                    } else if field.decimals == 0, let intValue = Int64(text) {
                        text = String(intValue)
                    } else if let value = Double(text) {
                        text = field.decimals > 0 ? String(format: "%.\(min(field.decimals, 12))f", value) : String(value)
                    }
                case "L":
                    if ["T", "t", "Y", "y"].contains(text) { text = "true" } else if ["F", "f", "N", "n"].contains(text) { text = "false" }
                default:
                    break
                }
                if !text.isEmpty { record[field.name] = text }
            }
            records.append(record)
            recordOffset += recordLength
        }
        return records
    }

    private static func stringEncoding(codePage: String?) -> String.Encoding {
        guard let codePage = codePage?.lowercased(), !codePage.isEmpty else { return .utf8 }
        if codePage.contains("utf") || codePage.contains("65001") { return .utf8 }
        for number in [codePage, codePage.replacingOccurrences(of: "cp", with: "")] {
            if let numeric = Int(number) {
                switch numeric {
                case 936, 54936:
                    return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
                case 1252:
                    return .windowsCP1252
                case 932, 943:
                    return .shiftJIS
                case 949:
                    return .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)))
                case 950:
                    return .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))
                case 1251:
                    return .windowsCP1251
                default:
                    break
                }
            }
        }
        return .utf8
    }

    private static func decode(_ bytes: [UInt8], encoding: String.Encoding) -> String {
        if let text = String(bytes: bytes, encoding: encoding) { return text }
        return String(decoding: bytes, as: UTF8.self)
    }
}
