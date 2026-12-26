import Foundation

public enum TilePerformanceMode: Int, Codable {
    case memorySaver = 0
    case responsive = 1
}

public enum GpsTrackColorMode: Int, Codable {
    case singleColor = 0
    case speed
    case fixedValue
    case referenceId
    case timestamp
    case heatmap
}

public enum GpsHeatmapBlendMode: Int, Codable {
    case normal = 0
    case additive
    case multiply
}

public enum MapLayerKind: Int, Codable {
    case raster = 0
    case data = 1
}

public enum SeasonalEventKind: Int {
    case none = 0
    case christmas = 1
    case chineseNewYear = 2
}

public enum SeasonalParticleKind: Int {
    case star = 0
    case snowflake
    case blessing
    case lantern
}

public final class WorkbenchLayoutSettings: Codable {
    public static let defaultRightPanelWidth: Double = 380
    public static let minRightPanelWidth: Double = 280
    public static let maxRightPanelWidth: Double = 640

    public var isRightPanelVisible: Bool
    public var rightPanelWidth: Double

    public init(isRightPanelVisible: Bool = true, rightPanelWidth: Double = WorkbenchLayoutSettings.defaultRightPanelWidth) {
        self.isRightPanelVisible = isRightPanelVisible
        self.rightPanelWidth = rightPanelWidth
    }

    public func clone() -> WorkbenchLayoutSettings {
        WorkbenchLayoutSettings(isRightPanelVisible: isRightPanelVisible, rightPanelWidth: rightPanelWidth)
    }

    private enum CodingKeys: String, CodingKey {
        case isRightPanelVisible = "IsRightPanelVisible"
        case rightPanelWidth = "RightPanelWidth"
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isRightPanelVisible = try container.decodeIfPresent(Bool.self, forKey: .isRightPanelVisible) ?? true
        rightPanelWidth = try container.decodeIfPresent(Double.self, forKey: .rightPanelWidth) ?? WorkbenchLayoutSettings.defaultRightPanelWidth
    }
}

/// A named imagery URL source configured in Settings. `AccessToken` is session-only and never
/// serialized (matching the original `[JsonIgnore]` property).
public final class TileSourcePreset: Codable {
    public var name: String
    public var source: String
    public var mapMaxZoom: Int
    public var imageMaxZoom: Int
    public var accessToken: String
    public var attributionText: String
    public var attributionUrl: String
    public var isVisible: Bool
    public var isKnownSource: Bool
    public var noTileEtags: [String]
    public var noTileMd5s: [String]

    public init(
        name: String = "",
        source: String = "",
        mapMaxZoom: Int = GeoConverter.maxZoom,
        imageMaxZoom: Int = GeoConverter.maxZoom,
        isKnownSource: Bool = false,
        attributionText: String = "",
        attributionUrl: String = "",
        isVisible: Bool = true,
        noTileEtags: [String] = [],
        noTileMd5s: [String] = [],
        accessToken: String = ""
    ) {
        self.name = name
        self.source = source
        self.mapMaxZoom = mapMaxZoom
        self.imageMaxZoom = imageMaxZoom
        self.accessToken = accessToken
        self.attributionText = attributionText
        self.attributionUrl = attributionUrl
        self.isVisible = isVisible
        self.isKnownSource = isKnownSource
        self.noTileEtags = noTileEtags
        self.noTileMd5s = noTileMd5s
    }

    public static func createDefaults() -> [TileSourcePreset] {
        [
            TileSourcePreset(
                name: "Esri 世界影像",
                source: "tms:https://{switch:services,server}.arcgisonline.com/arcgis/rest/services/World_Imagery/MapServer/tile/{zoom}/{y}/{x}",
                mapMaxZoom: GeoConverter.maxZoom, imageMaxZoom: 18, isKnownSource: true,
                attributionText: "Source: Esri World Imagery",
                attributionUrl: "https://www.esri.com/en-us/legal/terms/full-master-agreement",
                noTileEtags: ["\"vvvvvvvvvvvvf\""],
                noTileMd5s: ["f27d9de7f80c13501f470595e327aa6d"]),
            TileSourcePreset(
                name: "Esri 清晰世界影像（测试版）",
                source: "tms:https://clarity.maptiles.arcgis.com/arcgis/rest/services/World_Imagery/MapServer/tile/{zoom}/{y}/{x}",
                mapMaxZoom: GeoConverter.maxZoom, imageMaxZoom: 18, isKnownSource: true,
                attributionText: "Source: Esri World Imagery (Clarity)",
                attributionUrl: "https://www.esri.com/en-us/legal/terms/full-master-agreement",
                noTileEtags: ["\"vvvvvvvvvvvvf\""],
                noTileMd5s: ["f27d9de7f80c13501f470595e327aa6d"]),
            TileSourcePreset(
                name: "Mapbox 卫星",
                source: "xyz:https://api.mapbox.com/styles/v1/mapbox/satellite-v9/tiles/256/{z}/{x}/{y}?access_token={access_token}",
                mapMaxZoom: GeoConverter.maxZoom, imageMaxZoom: 22, isKnownSource: true,
                attributionText: "© Mapbox © OpenStreetMap contributors",
                attributionUrl: "https://www.mapbox.com/about/maps/"),
            TileSourcePreset(
                name: "OpenAerialMap 融合图层，由 Kontur.io 提供",
                source: "xyz:https://tiles.openaerialmap.org/5a9c5d7c6d1a6b0010b81b70/0/{z}/{x}/{y}.png",
                mapMaxZoom: GeoConverter.maxZoom, imageMaxZoom: 19, isKnownSource: true,
                attributionText: "© OpenAerialMap contributors",
                attributionUrl: "https://openaerialmap.org/"),
            TileSourcePreset(
                name: "OpenStreetMap（标准）",
                source: "xyz:https://tile.openstreetmap.org/{z}/{x}/{y}.png",
                mapMaxZoom: GeoConverter.maxZoom, imageMaxZoom: 19, isKnownSource: true,
                attributionText: "© OpenStreetMap contributors",
                attributionUrl: "https://www.openstreetmap.org/copyright"),
            TileSourcePreset(
                name: "OpenTopoMap",
                source: "xyz:https://{switch:a,b,c}.tile.opentopomap.org/{z}/{x}/{y}.png",
                mapMaxZoom: GeoConverter.maxZoom, imageMaxZoom: 17, isKnownSource: true,
                attributionText: "Map data © OpenStreetMap contributors, SRTM | Map style © OpenTopoMap (CC-BY-SA)",
                attributionUrl: "https://opentopomap.org/about"),
        ]
    }

    public func clone() -> TileSourcePreset {
        TileSourcePreset(
            name: name, source: source, mapMaxZoom: mapMaxZoom, imageMaxZoom: imageMaxZoom,
            isKnownSource: isKnownSource, attributionText: attributionText, attributionUrl: attributionUrl,
            isVisible: isVisible, noTileEtags: noTileEtags, noTileMd5s: noTileMd5s, accessToken: accessToken)
    }

    private enum CodingKeys: String, CodingKey {
        case name = "Name"
        case source = "Source"
        case mapMaxZoom = "MapMaxZoom"
        case imageMaxZoom = "ImageMaxZoom"
        case attributionText = "AttributionText"
        case attributionUrl = "AttributionUrl"
        case isVisible = "IsVisible"
        case isKnownSource = "IsKnownSource"
        case noTileEtags = "NoTileEtags"
        case noTileMd5s = "NoTileMd5s"
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        mapMaxZoom = try container.decodeIfPresent(Int.self, forKey: .mapMaxZoom) ?? GeoConverter.maxZoom
        imageMaxZoom = try container.decodeIfPresent(Int.self, forKey: .imageMaxZoom) ?? GeoConverter.maxZoom
        accessToken = ""
        attributionText = try container.decodeIfPresent(String.self, forKey: .attributionText) ?? ""
        attributionUrl = try container.decodeIfPresent(String.self, forKey: .attributionUrl) ?? ""
        isVisible = try container.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
        isKnownSource = try container.decodeIfPresent(Bool.self, forKey: .isKnownSource) ?? false
        noTileEtags = try container.decodeIfPresent([String].self, forKey: .noTileEtags) ?? []
        noTileMd5s = try container.decodeIfPresent([String].self, forKey: .noTileMd5s) ?? []
    }
}

/// One entry in the Layers panel / settings `ImageLayers` list: raster imagery, a reference
/// image overlay or a vector data layer.
public final class MapImageLayer: Codable {
    public var id: String
    public var name: String
    public var sourceName: String
    public var source: String
    public var isVisible: Bool
    public var isPrimary: Bool
    public var kind: MapLayerKind
    public var opacity: Double
    public var hasTransparency: Bool
    public var dataPath: String
    public var referenceImagePath: String
    public var referencePreviewPath: String
    public var referenceCorners: [GeoPoint]

    public var isReferenceImage: Bool {
        !referenceImagePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !referencePreviewPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var visibilityLabel: String {
        isVisible ? L10n.t("MapLayer.Visibility.Hide") : L10n.t("MapLayer.Visibility.Show")
    }

    public var kindLabel: String {
        kind == .data ? L10n.t("MapLayer.Kind.Data") : L10n.t("MapLayer.Kind.Imagery")
    }

    public init(
        id: String = MapFeature.newId(),
        name: String = "",
        sourceName: String = "",
        source: String = "",
        isVisible: Bool = true,
        isPrimary: Bool = false,
        kind: MapLayerKind = .raster,
        opacity: Double = 1.0,
        hasTransparency: Bool = false,
        dataPath: String = "",
        referenceImagePath: String = "",
        referencePreviewPath: String = "",
        referenceCorners: [GeoPoint] = []
    ) {
        self.id = id
        self.name = name
        self.sourceName = sourceName
        self.source = source
        self.isVisible = isVisible
        self.isPrimary = isPrimary
        self.kind = kind
        self.opacity = opacity
        self.hasTransparency = hasTransparency
        self.dataPath = dataPath
        self.referenceImagePath = referenceImagePath
        self.referencePreviewPath = referencePreviewPath
        self.referenceCorners = referenceCorners
    }

    public static func fromSource(_ source: TileSourcePreset) -> MapImageLayer {
        MapImageLayer(name: source.name, sourceName: source.name, source: source.source, isVisible: true, kind: .raster, opacity: 1.0)
    }

    public static func fromDataFile(_ path: String) -> MapImageLayer {
        MapImageLayer(
            name: (path as NSString).lastPathComponent, isVisible: true, isPrimary: true, kind: .data, opacity: 1.0, dataPath: path)
    }

    public static func fromReferenceImage(sourcePath: String, previewPath: String, corners: [GeoPoint]) -> MapImageLayer {
        MapImageLayer(
            name: (sourcePath as NSString).lastPathComponent, isVisible: true, kind: .raster,
            opacity: 0.65, hasTransparency: true, referenceImagePath: sourcePath,
            referencePreviewPath: previewPath, referenceCorners: corners)
    }

    public func clone() -> MapImageLayer {
        MapImageLayer(
            id: id, name: name, sourceName: sourceName, source: source, isVisible: isVisible,
            isPrimary: isPrimary, kind: kind, opacity: opacity, hasTransparency: hasTransparency,
            dataPath: dataPath, referenceImagePath: referenceImagePath, referencePreviewPath: referencePreviewPath,
            referenceCorners: referenceCorners)
    }

    private enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case sourceName = "SourceName"
        case source = "Source"
        case isVisible = "IsVisible"
        case isPrimary = "IsPrimary"
        case kind = "Kind"
        case opacity = "Opacity"
        case hasTransparency = "HasTransparency"
        case dataPath = "DataPath"
        case referenceImagePath = "ReferenceImagePath"
        case referencePreviewPath = "ReferencePreviewPath"
        case referenceCorners = "ReferenceCorners"
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? MapFeature.newId()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        sourceName = try container.decodeIfPresent(String.self, forKey: .sourceName) ?? ""
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        isVisible = try container.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
        isPrimary = try container.decodeIfPresent(Bool.self, forKey: .isPrimary) ?? false
        kind = MapLayerKind(rawValue: try container.decodeIfPresent(Int.self, forKey: .kind) ?? 0) ?? .raster
        opacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 1.0
        hasTransparency = try container.decodeIfPresent(Bool.self, forKey: .hasTransparency) ?? false
        dataPath = try container.decodeIfPresent(String.self, forKey: .dataPath) ?? ""
        referenceImagePath = try container.decodeIfPresent(String.self, forKey: .referenceImagePath) ?? ""
        referencePreviewPath = try container.decodeIfPresent(String.self, forKey: .referencePreviewPath) ?? ""
        referenceCorners = try container.decodeIfPresent([GeoPoint].self, forKey: .referenceCorners) ?? []
    }
}
