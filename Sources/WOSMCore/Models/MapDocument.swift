import Foundation

public enum SpatialFileFormat: String, Codable {
    case osmXml
    case osmPbf
    case shapefile
    case geoJson
    case gml
    case kml
    case kmz
    case gpx
}

/// A vector data layer: a list of features plus an optional OSM dataset and sync history.
public final class MapDataLayer {
    public let id: String
    public var name: String
    public var sourcePath: String?
    public var sourceFormat: SpatialFileFormat?
    public var features: [MapFeature]
    public var osm: OsmDataset?
    public var isVisible: Bool
    public var opacity: Double
    public var isDirty: Bool
    public var downloadBounds: GeoBounds?

    /// Snapshot of features as they were last synchronized with OSM; used to compute diffs.
    public internal(set) var originalFeatures: [String: MapFeature] = [:]
    public internal(set) var originalOsm: OsmDataset?

    private var cachedBounds: GeoBounds?
    private var spatialIndex: MapFeatureSpatialIndex?

    public init(
        id: String = MapFeature.newId(),
        name: String = "Untitled map",
        sourcePath: String? = nil,
        sourceFormat: SpatialFileFormat? = nil,
        features: [MapFeature] = [],
        osm: OsmDataset? = nil,
        isVisible: Bool = true,
        opacity: Double = 1.0,
        isDirty: Bool = false,
        downloadBounds: GeoBounds? = nil
    ) {
        self.id = id
        self.name = name
        self.sourcePath = sourcePath
        self.sourceFormat = sourceFormat
        self.features = features
        self.osm = osm
        self.isVisible = isVisible
        self.opacity = opacity
        self.isDirty = isDirty
        self.downloadBounds = downloadBounds
    }

    public var bounds: GeoBounds {
        if let cached = cachedBounds { return cached }
        var points: [GeoPoint] = []
        for feature in features { points.append(contentsOf: feature.points) }
        let computed = GeoBounds.from(points: points)
        cachedBounds = computed
        return computed
    }

    /// Visible features whose bounds intersect the viewport, using the spatial index.
    public func queryFeatures(_ viewport: GeoBounds) -> [MapFeature] {
        if !isVisible || opacity <= 0 { return [] }
        if spatialIndex == nil || spatialIndex!.featureCount != features.count {
            spatialIndex = MapFeatureSpatialIndex.build(features)
        }
        // The index is a snapshot: if a feature was replaced without invalidation the caller
        // must call invalidateSpatialIndex(); MapEditService does so after structural edits.
        return spatialIndex!.query(viewport)
    }

    public func invalidateSpatialIndex() {
        cachedBounds = nil
        spatialIndex = nil
    }

    public func clone() -> MapDataLayer {
        let clonedOsm = osm?.clone()
        let copy = MapDataLayer(
            id: id,
            name: name,
            sourcePath: sourcePath,
            sourceFormat: sourceFormat,
            features: features.map { $0.clone() },
            osm: clonedOsm,
            isVisible: isVisible,
            opacity: opacity,
            isDirty: isDirty,
            downloadBounds: downloadBounds)
        copy.originalFeatures = originalFeatures.mapValues { $0.clone() }
        if originalOsm === osm {
            copy.originalOsm = clonedOsm
        } else {
            copy.originalOsm = originalOsm?.clone()
        }
        return copy
    }

    /// Original features that no longer exist in `features` (deleted since the last sync).
    public func getDeletedOriginalFeatures() -> [MapFeature] {
        let currentIds = Set(features.map { $0.id })
        return originalFeatures.values.filter { !currentIds.contains($0.id) }
    }

    public func clearOsmHistory() {
        for feature in originalFeatures.values { feature.osm = nil }
        originalOsm = nil
    }

    public func captureOsmHistory(compactOsmHistory: Bool) {
        if compactOsmHistory, let osm = osm {
            var compact: [String: MapFeature] = [:]
            for feature in features where feature.osm != nil {
                // Metadata-only snapshot keeps memory bounded for large OSM datasets.
                let snapshot = MapFeature(id: feature.id, geometryType: feature.geometryType, osm: feature.osm?.clone())
                compact[feature.id] = snapshot
            }
            originalFeatures = compact
            originalOsm = osm
            return
        }
        var full: [String: MapFeature] = [:]
        full.reserveCapacity(features.count)
        for feature in features { full[feature.id] = feature.clone() }
        originalFeatures = full
        originalOsm = osm?.clone()
    }

    /// Records the results of a partially applied OSM upload.
    public func applyPartialOsmUploadHistory(
        currentOsm: OsmDataset,
        originalOsm: OsmDataset,
        updatedFeatures: [MapFeature],
        deletedObjects: Set<OsmObjectKey>
    ) {
        osm = currentOsm
        self.originalOsm = originalOsm.clone()
        for (featureId, feature) in originalFeatures {
            if let meta = feature.osm, deletedObjects.contains(OsmObjectKey(type: meta.primitiveType, id: meta.id)) {
                originalFeatures.removeValue(forKey: featureId)
            }
        }
        for feature in updatedFeatures {
            originalFeatures[feature.id] = feature.clone()
        }
        isDirty = true
    }
}

/// Hashable identity for an OSM object (primitive type + id).
public struct OsmObjectKey: Hashable {
    public var type: OsmPrimitiveType
    public var id: Int64

    public init(type: OsmPrimitiveType, id: Int64) {
        self.type = type
        self.id = id
    }
}

/// The open vector document: one or more data layers with an active layer.
public final class MapDocument {
    public var dataLayers: [MapDataLayer]
    private var activeDataLayer: MapDataLayer?
    private var cachedBounds: GeoBounds?
    private var storedName = "Untitled map"
    private var storedSourcePath: String?
    private var storedSourceFormat: SpatialFileFormat?

    public var skippedFeatureCount: Int = 0
    /// Incremented by `markContentChanged()`; UI/view code can use it to detect edits.
    public private(set) var revision: Int64 = 0

    public init() {
        dataLayers = [MapDataLayer()]
    }

    public var name: String {
        get { dataLayers.isEmpty ? storedName : ensureDataLayer().name }
        set {
            storedName = newValue
            ensureDataLayer().name = newValue
        }
    }

    public var sourcePath: String? {
        get { dataLayers.isEmpty ? storedSourcePath : ensureDataLayer().sourcePath }
        set {
            storedSourcePath = newValue
            ensureDataLayer().sourcePath = newValue
        }
    }

    public var sourceFormat: SpatialFileFormat? {
        get { dataLayers.isEmpty ? storedSourceFormat : ensureDataLayer().sourceFormat }
        set {
            storedSourceFormat = newValue
            ensureDataLayer().sourceFormat = newValue
        }
    }

    public var activeDataLayerOrFirst: MapDataLayer {
        ensureDataLayer()
    }

    /// Throws a fatal error only when the layer does not belong to the document, mirroring the
    /// original ArgumentException contract; callers inside the editor pass document layers.
    public func setActiveDataLayer(_ layer: MapDataLayer) {
        precondition(dataLayers.contains(where: { $0 === layer }), "The active data layer must belong to this document.")
        activeDataLayer = layer
        synchronizeMetadata(layer)
    }

    public var features: [MapFeature] {
        get { ensureDataLayer().features }
        set { ensureDataLayer().features = newValue }
    }

    public var osm: OsmDataset? {
        get { ensureDataLayer().osm }
        set { ensureDataLayer().osm = newValue }
    }

    /// Bounds of the last OSM download on the active layer (nil when not an OSM download).
    public var downloadBounds: GeoBounds? {
        get { ensureDataLayer().downloadBounds }
        set { ensureDataLayer().downloadBounds = newValue }
    }

    public var isDirty: Bool {
        get { dataLayers.contains { $0.isDirty } }
        set { ensureDataLayer().isDirty = newValue }
    }

    public var bounds: GeoBounds {
        if let cached = cachedBounds { return cached }
        var points: [GeoPoint] = []
        for layer in dataLayers {
            for feature in layer.features { points.append(contentsOf: feature.points) }
        }
        let computed = GeoBounds.from(points: points)
        cachedBounds = computed
        return computed
    }

    public var originalFeatures: [String: MapFeature] {
        ensureDataLayer().originalFeatures
    }

    public var originalOsm: OsmDataset? {
        ensureDataLayer().originalOsm
    }

    public func queryFeatures(_ viewport: GeoBounds) -> [MapFeature] {
        var result: [MapFeature] = []
        for layer in dataLayers {
            result.append(contentsOf: layer.queryFeatures(viewport))
        }
        return result
    }

    public func invalidateSpatialIndex() {
        cachedBounds = nil
        for layer in dataLayers { layer.invalidateSpatialIndex() }
    }

    public func markContentChanged() {
        revision += 1
    }

    public func markClean(updateOsmHistory: Bool = true, compactOsmHistory: Bool = false) {
        let layer = ensureDataLayer()
        if updateOsmHistory {
            layer.captureOsmHistory(compactOsmHistory: compactOsmHistory)
        }
        clearSelection()
        layer.isDirty = false
    }

    public func markSaved() {
        clearSelection()
        ensureDataLayer().isDirty = false
    }

    @discardableResult
    public func addDataLayer(_ layer: MapDataLayer) -> MapDataLayer {
        dataLayers.append(layer)
        invalidateSpatialIndex()
        markContentChanged()
        return layer
    }

    public func findDataLayer(of feature: MapFeature) -> MapDataLayer? {
        dataLayers.first { layer in layer.features.contains { $0 === feature } }
    }

    public func getDeletedOriginalFeatures() -> [MapFeature] {
        ensureDataLayer().getDeletedOriginalFeatures()
    }

    public func clearOsmHistory() {
        ensureDataLayer().clearOsmHistory()
    }

    public func applyPartialOsmUploadHistory(
        currentOsm: OsmDataset,
        originalOsm: OsmDataset,
        updatedFeatures: [MapFeature],
        deletedObjects: Set<OsmObjectKey>
    ) {
        ensureDataLayer().applyPartialOsmUploadHistory(
            currentOsm: currentOsm,
            originalOsm: originalOsm,
            updatedFeatures: updatedFeatures,
            deletedObjects: deletedObjects)
        invalidateSpatialIndex()
    }

    /// Deep copy of the document, with the given layer (default: active) as the active layer.
    public func createSnapshot(activeDataLayer layer: MapDataLayer? = nil) -> MapDocument {
        let target = layer ?? ensureDataLayer()
        guard let index = dataLayers.firstIndex(where: { $0 === target }) else {
            preconditionFailure("The snapshot layer must belong to this document.")
        }
        let snapshot = MapDocument()
        snapshot.name = target.name
        snapshot.sourcePath = target.sourcePath
        snapshot.sourceFormat = target.sourceFormat
        snapshot.skippedFeatureCount = skippedFeatureCount
        snapshot.dataLayers = dataLayers.map { $0.clone() }
        snapshot.activeDataLayer = snapshot.dataLayers[index]
        snapshot.revision = revision
        return snapshot
    }

    @discardableResult
    private func ensureDataLayer() -> MapDataLayer {
        if dataLayers.isEmpty {
            dataLayers.append(MapDataLayer(name: storedName, sourcePath: storedSourcePath, sourceFormat: storedSourceFormat))
        }
        if activeDataLayer == nil || !dataLayers.contains(where: { $0 === activeDataLayer }) {
            activeDataLayer = dataLayers[0]
        }
        let layer = activeDataLayer!
        synchronizeMetadata(layer)
        return layer
    }

    private func synchronizeMetadata(_ layer: MapDataLayer) {
        storedName = layer.name
        storedSourcePath = layer.sourcePath
        storedSourceFormat = layer.sourceFormat
    }

    private func clearSelection() {
        for layer in dataLayers {
            for feature in layer.features { feature.isSelected = false }
        }
    }
}
