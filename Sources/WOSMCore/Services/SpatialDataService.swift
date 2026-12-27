import Foundation
import WOSMNative

public struct SpatialImportProgress {
    public var featuresRead: Int
    public var stage: String

    public init(featuresRead: Int, stage: String) {
        self.featuresRead = featuresRead
        self.stage = stage
    }
}

/// Facade for importing and saving vector documents.
public enum SpatialDataService {
    public static let openFileExtensions = ["osm", "pbf", "shp", "dbf", "shx", "geojson", "json", "gml", "kml", "kmz", "gpx"]
    public static let saveFileExtensions = ["geojson", "osm", "gpx", "kml", "gml"]

    public static func detectFormat(_ path: String) -> SpatialFileFormat? {
        switch (path as NSString).pathExtension.lowercased() {
        case "osm": return .osmXml
        case "pbf": return .osmPbf
        case "shp", "dbf", "shx": return .shapefile
        case "geojson", "json": return .geoJson
        case "gml": return .gml
        case "kml": return .kml
        case "kmz": return .kmz
        case "gpx": return .gpx
        default: return nil
        }
    }

    // MARK: Import

    /// Imports on a background queue; `completion` is called on the main queue.
    public static func importDocument(
        path: String,
        options: SpatialImportOptions = SpatialImportOptions(),
        progress: ((SpatialImportProgress) -> Void)? = nil,
        completion: @escaping (Result<MapDocument, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<MapDocument, Error>
            do {
                let document = try importDocumentSync(path: path, options: options, progress: progress)
                result = .success(document)
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    public static func importDocumentSync(
        path: String,
        options: SpatialImportOptions = SpatialImportOptions(),
        progress: ((SpatialImportProgress) -> Void)? = nil
    ) throws -> MapDocument {
        let fullPath = URL(fileURLWithPath: path).standardizedFileURL.path
        guard let format = detectFormat(fullPath) else {
            throw SpatialDataError.unsupportedFormat("Unsupported map data format: \((fullPath as NSString).pathExtension)")
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: fullPath), options: [.mappedIfSafe])
        } catch {
            throw SpatialDataError.io("Could not read \(fullPath): \(error.localizedDescription)")
        }
        let document: MapDocument
        switch format {
        case .geoJson:
            document = try GeoJsonSpatialFormat.read(data: data, options: options, progress: progress)
        case .osmXml:
            document = try OsmXmlFormat.read(data: data, options: options, progress: progress)
        case .gpx:
            document = makeDocument(features: try GpxSpatialFormat.read(data: data, options: options, progress: progress))
        case .kml:
            document = makeDocument(features: try KmlSpatialFormat.read(data: data, options: options, progress: progress))
        case .kmz:
            document = makeDocument(features: try KmlSpatialFormat.readKmz(data: data, options: options, progress: progress))
        case .gml:
            document = makeDocument(features: try GmlSpatialFormat.read(data: data, options: options, progress: progress))
        case .osmPbf:
            throw SpatialDataError.unsupportedFormat("OpenStreetMap PBF (.pbf) import is not available in this build. Convert the file to .osm XML first.")
        case .shapefile:
            throw SpatialDataError.unsupportedFormat("Shapefile import is not available in this build. Convert the file to GeoJSON first.")
        }
        document.name = (fullPath as NSString).lastPathComponent
        document.sourcePath = fullPath
        document.sourceFormat = format
        document.skippedFeatureCount = 0
        document.markClean(compactOsmHistory: format == .osmXml)
        document.markContentChanged()
        return document
    }

    private static func makeDocument(features: [MapFeature]) -> MapDocument {
        let document = MapDocument()
        document.features = features
        document.invalidateSpatialIndex()
        document.markContentChanged()
        return document
    }

    // MARK: Save

    /// Saves on a background queue; `completion` is called on the main queue.
    public static func save(document: MapDocument, to path: String, backup: Bool = false, completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try saveSync(document: document, to: path, backup: backup)
                DispatchQueue.main.async { completion(.success(())) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    public static func saveSync(document: MapDocument, to path: String, backup: Bool = false) throws {
        let fullPath = URL(fileURLWithPath: path).standardizedFileURL.path
        guard let format = detectFormat(fullPath) else {
            throw SpatialDataError.unsupportedFormat("Unsupported save format: \((fullPath as NSString).pathExtension)")
        }
        if backup, FileManager.default.fileExists(atPath: fullPath) {
            let stamp = Int(Date().timeIntervalSince1970)
            let backupPath = "\(fullPath).\(stamp).bak"
            try? FileManager.default.copyItem(atPath: fullPath, toPath: backupPath)
        }
        let data: Data
        switch format {
        case .geoJson:
            data = try GeoJsonSpatialFormat.write(document: document)
        case .osmXml:
            data = Data(try OsmXmlFormat.write(document: document).utf8)
        case .gpx:
            data = Data(GpxSpatialFormat.write(document: document).utf8)
        case .kml:
            data = Data(KmlSpatialFormat.write(document: document).utf8)
        case .gml:
            data = Data(GmlSpatialFormat.write(document: document).utf8)
        case .kmz, .osmPbf, .shapefile:
            throw SpatialDataError.unsupportedFormat("Saving as \((fullPath as NSString).pathExtension) is not supported. Choose GeoJSON, OSM XML, GPX, KML or GML.")
        }
        try AtomicFile.write(data, to: URL(fileURLWithPath: fullPath))
        document.sourcePath = fullPath
        document.sourceFormat = format
        document.name = (fullPath as NSString).lastPathComponent
        document.markSaved()
    }
}
