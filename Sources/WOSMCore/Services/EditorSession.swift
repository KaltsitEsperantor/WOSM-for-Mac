import Foundation

/// A reversible editing operation on a document.
public protocol EditCommand {
    var title: String { get }
    func execute(in document: MapDocument)
    func undo(in document: MapDocument)
}

/// An edit command that can decline to run (for example when it would not change anything);
/// declined commands create no undo entry.
public protocol ConditionalEditCommand: EditCommand {
    func canExecute(in document: MapDocument) -> Bool
}

/// Undo/redo history for `EditCommand`s. Cleared when a new document is loaded or after save.
public final class EditCommandStack {
    private let limit = 200
    private var undoStack: [EditCommand] = []
    private var redoStack: [EditCommand] = []

    /// Called on the main thread after any change to the stack or document.
    public var onChange: (() -> Void)?

    public init() {}

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoTitle: String? { undoStack.last?.title }
    public var redoTitle: String? { redoStack.last?.title }

    /// Chronological history rows for the command history panel: applied entries first
    /// (oldest to newest), then the redoable entries (next to redo first).
    public var historyEntries: [(title: String, isApplied: Bool)] {
        undoStack.map { ($0.title, true) } + redoStack.reversed().map { ($0.title, false) }
    }

    /// Undoes or redoes until exactly `appliedCount` entries are applied.
    @discardableResult
    public func restoreHistory(appliedCount: Int, in document: MapDocument) -> Bool {
        let target = min(max(appliedCount, 0), undoStack.count + redoStack.count)
        while undoStack.count > target {
            guard let command = undoStack.popLast() else { break }
            command.undo(in: document)
            redoStack.append(command)
        }
        while undoStack.count < target {
            guard let command = redoStack.popLast() else { break }
            command.execute(in: document)
            undoStack.append(command)
        }
        onChange?()
        return true
    }

    @discardableResult
    public func execute(_ command: EditCommand, in document: MapDocument) -> Bool {
        if let conditional = command as? ConditionalEditCommand, !conditional.canExecute(in: document) {
            return false
        }
        command.execute(in: document)
        undoStack.append(command)
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
        redoStack.removeAll()
        onChange?()
        return true
    }

    @discardableResult
    public func undo(in document: MapDocument) -> Bool {
        guard let command = undoStack.popLast() else { return false }
        command.undo(in: document)
        redoStack.append(command)
        onChange?()
        return true
    }

    @discardableResult
    public func redo(in document: MapDocument) -> Bool {
        guard let command = redoStack.popLast() else { return false }
        command.execute(in: document)
        undoStack.append(command)
        onChange?()
        return true
    }

    public func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
        onChange?()
    }
}

public final class AddFeaturesCommand: EditCommand {
    public let title: String
    public let features: [MapFeature]
    private let layer: MapDataLayer

    public init(title: String, features: [MapFeature], layer: MapDataLayer) {
        self.title = title
        self.features = features
        self.layer = layer
    }

    public func execute(in document: MapDocument) {
        layer.features.append(contentsOf: features)
        layer.invalidateSpatialIndex()
        document.invalidateSpatialIndex()
        layer.isDirty = true
        document.markContentChanged()
    }

    public func undo(in document: MapDocument) {
        layer.features.removeAll { feature in features.contains { $0 === feature } }
        layer.invalidateSpatialIndex()
        document.invalidateSpatialIndex()
        document.markContentChanged()
    }
}

public final class DeleteFeaturesCommand: EditCommand {
    public let title: String
    public let features: [MapFeature]
    private let layer: MapDataLayer
    private var removedIndexes: [(index: Int, feature: MapFeature)] = []

    public init(title: String, features: [MapFeature], layer: MapDataLayer) {
        self.title = title
        self.features = features
        self.layer = layer
    }

    public func execute(in document: MapDocument) {
        removedIndexes = []
        for (index, feature) in layer.features.enumerated() where features.contains(where: { $0 === feature }) {
            removedIndexes.append((index, feature))
        }
        layer.features.removeAll { feature in features.contains { $0 === feature } }
        layer.invalidateSpatialIndex()
        document.invalidateSpatialIndex()
        layer.isDirty = true
        document.markContentChanged()
    }

    public func undo(in document: MapDocument) {
        for (index, feature) in removedIndexes.sorted(by: { $0.index < $1.index }) {
            layer.features.insert(feature, at: min(index, layer.features.count))
        }
        layer.invalidateSpatialIndex()
        document.invalidateSpatialIndex()
        document.markContentChanged()
    }
}

/// Replaces the geometry parts of one feature (move, rotate, vertex drag, align, ...).
public final class SetFeatureGeometryCommand: EditCommand {
    public let title: String
    public let feature: MapFeature
    public let beforeParts: [[GeoPoint]]
    public let afterParts: [[GeoPoint]]
    private let invalidate: () -> Void

    public init(title: String, feature: MapFeature, beforeParts: [[GeoPoint]], afterParts: [[GeoPoint]], invalidate: @escaping () -> Void) {
        self.title = title
        self.feature = feature
        self.beforeParts = beforeParts
        self.afterParts = afterParts
        self.invalidate = invalidate
    }

    public func execute(in document: MapDocument) {
        feature.parts = afterParts
        feature.invalidateGeometry()
        invalidate()
        markChanged(document)
    }

    public func undo(in document: MapDocument) {
        feature.parts = beforeParts
        feature.invalidateGeometry()
        invalidate()
        markChanged(document)
    }

    private func markChanged(_ document: MapDocument) {
        document.invalidateSpatialIndex()
        document.activeDataLayerOrFirst.isDirty = true
        document.markContentChanged()
    }
}

public final class SetFeatureAttributesCommand: EditCommand {
    public let title: String
    public let feature: MapFeature
    public let before: [String: String]
    public let after: [String: String]

    public init(title: String, feature: MapFeature, before: [String: String], after: [String: String]) {
        self.title = title
        self.feature = feature
        self.before = before
        self.after = after
    }

    public func execute(in document: MapDocument) {
        feature.attributes = after
        document.activeDataLayerOrFirst.isDirty = true
        document.markContentChanged()
    }

    public func undo(in document: MapDocument) {
        feature.attributes = before
        document.markContentChanged()
    }
}

/// Applies the same tag patch (`key → value?`, `nil` removes the key) to several features as one undo step.
/// Targets that would not change are skipped; when nothing changes the command declines to execute.
public final class PatchFeaturesAttributesCommand: ConditionalEditCommand {
    public let title = "Update feature tags"
    private let features: [MapFeature]
    private let patch: [String: String?]
    private var previousStates: [(feature: MapFeature, tags: [String: String], layer: MapDataLayer)] = []
    private var previousLayerDirty: [(layer: MapDataLayer, isDirty: Bool)] = []

    public init(features: [MapFeature], patch: [String: String?]) {
        var seen = Set<ObjectIdentifier>()
        var unique: [MapFeature] = []
        for feature in features where !seen.contains(ObjectIdentifier(feature)) {
            seen.insert(ObjectIdentifier(feature))
            unique.append(feature)
        }
        self.features = unique
        var filtered: [String: String?] = [:]
        for (key, value) in patch where !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            filtered[key] = value
        }
        self.patch = filtered
    }

    private func patched(_ attributes: [String: String]) -> [String: String] {
        var result = attributes
        for (key, value) in patch {
            if let value = value {
                result[key] = value
            } else {
                result.removeValue(forKey: key)
            }
        }
        return result
    }

    public func canExecute(in document: MapDocument) -> Bool {
        return features.contains { feature in
            guard document.findDataLayer(of: feature) != nil else { return false }
            return patched(feature.attributes) != feature.attributes
        }
    }

    public func execute(in document: MapDocument) {
        previousStates = []
        previousLayerDirty = []
        var capturedLayers = Set<ObjectIdentifier>()
        for feature in features {
            guard let layer = document.findDataLayer(of: feature) else { continue }
            if !capturedLayers.contains(ObjectIdentifier(layer)) {
                capturedLayers.insert(ObjectIdentifier(layer))
                previousLayerDirty.append((layer, layer.isDirty))
            }
            let updated = patched(feature.attributes)
            if updated == feature.attributes { continue }
            previousStates.append((feature, feature.attributes, layer))
            feature.attributes = updated
            layer.isDirty = true
        }
        guard !previousStates.isEmpty else { return }
        document.markContentChanged()
    }

    public func undo(in document: MapDocument) {
        guard !previousStates.isEmpty else { return }
        for state in previousStates {
            state.feature.attributes = state.tags
        }
        for snapshot in previousLayerDirty {
            snapshot.layer.isDirty = snapshot.isDirty
        }
        document.markContentChanged()
    }
}

/// Before/after geometry of one feature inside a transform plan.
public struct FeaturePartsChange {
    public let feature: MapFeature
    public let before: [[GeoPoint]]
    public let after: [[GeoPoint]]

    public init(feature: MapFeature, before: [[GeoPoint]], after: [[GeoPoint]]) {
        self.feature = feature
        self.before = before
        self.after = after
    }
}

/// Records a manual change of a feature's raw OSM identity (upload ▸ Edit raw ID).
public final class SetFeatureOsmMetadataCommand: EditCommand {
    public let title = "Edit raw OSM metadata"
    public let feature: MapFeature
    public let before: OsmFeatureMetadata?
    public let after: OsmFeatureMetadata?

    public init(feature: MapFeature, before: OsmFeatureMetadata?, after: OsmFeatureMetadata?) {
        self.feature = feature
        self.before = before
        self.after = after
    }

    public func execute(in document: MapDocument) {
        feature.osm = after?.clone()
        document.activeDataLayerOrFirst.isDirty = true
        document.markContentChanged()
    }

    public func undo(in document: MapDocument) {
        feature.osm = before?.clone()
        document.markContentChanged()
    }
}

/// A hit result for pointer interaction.
public struct MapHit {
    public enum Target {
        case feature(MapFeature)
        case vertex(feature: MapFeature, part: Int, index: Int)
        case segment(feature: MapFeature, part: Int, segment: Int, point: GeoPoint, distance: Double)
    }

    public var target: Target
    public var screenDistance: Double
}

/// Editing state shared by the main window, canvas and panels: active document, selection,
/// undo history, clipboard and the in-progress draw draft.
public final class EditorSession {
    public private(set) var document: MapDocument
    public let commandStack: EditCommandStack

    /// Synchronous change notification (selection, document content, undo state).
    public var onChange: (() -> Void)?
    /// User-facing status message callback (already localized).
    public var onStatus: ((String) -> Void)?

    public var clipboardFeatures: [MapFeature] = []
    public var clipboardTags: [String: String] = [:]

    // Draft drawing state.
    public private(set) var draftPoints: [GeoPoint] = []
    public var isDrafting: Bool { !draftPoints.isEmpty }

    public init(document: MapDocument = MapDocument()) {
        self.document = document
        self.commandStack = EditCommandStack()
        commandStack.onChange = { [weak self] in self?.onChange?() }
    }

    // MARK: Document / selection

    public func setDocument(_ newDocument: MapDocument) {
        document = newDocument
        clipboardFeatures = []
        clipboardTags = [:]
        draftPoints = []
        commandStack.clear()
        onChange?()
    }

    public var activeLayer: MapDataLayer { document.activeDataLayerOrFirst }

    public var selectedFeatures: [MapFeature] {
        var result: [MapFeature] = []
        for layer in document.dataLayers {
            for feature in layer.features where feature.isSelected { result.append(feature) }
        }
        return result
    }

    public var hasSelection: Bool { !selectedFeatures.isEmpty }

    public func clearSelection() {
        for layer in document.dataLayers {
            for feature in layer.features { feature.isSelected = false }
        }
        onChange?()
    }

    public func select(_ feature: MapFeature, additive: Bool = false) {
        if !additive { clearSelectionQuietly() }
        feature.isSelected = !additive ? true : !feature.isSelected
        onChange?()
    }

    public func selectOnly(_ features: [MapFeature]) {
        clearSelectionQuietly()
        for feature in features { feature.isSelected = true }
        onChange?()
    }

    public func selectAll() {
        clearSelectionQuietly()
        if let layer = visibleDataLayer() {
            for feature in layer.features where !feature.isHidden { feature.isSelected = true }
        }
        onChange?()
    }

    /// Clears selection without notifying observers (callers notify once afterwards).
    public func clearSelectionQuietly() {
        for layer in document.dataLayers {
            for feature in layer.features { feature.isSelected = false }
        }
    }

    /// The data layer paired with the primary/active layer of the Layers panel.
    public func visibleDataLayer() -> MapDataLayer? {
        if let layer = document.dataLayers.last {
            return layer
        }
        return nil
    }

    public var isDirty: Bool { document.isDirty }

    /// Public wrappers used by the canvas after batch selection updates.
    public func clearSelectionQuietlyPublic() { clearSelectionQuietly() }
    public func notifySelectionChangedPublic() { onChange?() }
    public func invalidateIndexesPublic() { invalidateIndexesInternal() }

    // MARK: Editing operations

    public func addFeature(_ feature: MapFeature) {
        addFeatures([feature])
    }

    public func addFeatures(_ features: [MapFeature]) {
        guard !features.isEmpty else { return }
        let layer = activeLayer
        commandStack.execute(AddFeaturesCommand(title: "Add", features: features, layer: layer), in: document)
    }

    public func deleteSelected() {
        let features = selectedFeatures
        guard !features.isEmpty else { return }
        var commands: [EditCommand] = []
        for layer in document.dataLayers {
            let inLayer = features.filter { feature in layer.features.contains { $0 === feature } }
            if !inLayer.isEmpty {
                commands.append(DeleteFeaturesCommand(title: "Delete", features: inLayer, layer: layer))
            }
        }
        guard let command = commands.first else { return }
        commandStack.execute(command, in: document)
        onChange?()
    }

    public func copySelected() {
        let features = selectedFeatures
        guard !features.isEmpty else { return }
        clipboardFeatures = features.map { $0.clone() }
        onStatus?(L10n.f("Main.Status.CopiedFeatures", features.count))
    }

    public func cutSelected() {
        copySelected()
        deleteSelected()
    }

    public func pasteFeatures(offset: GeoPoint = GeoPoint(longitude: 0.0003, latitude: -0.0003)) {
        guard !clipboardFeatures.isEmpty else { return }
        let fresh = clipboardFeatures.map { original -> MapFeature in
            let parts = original.parts.map { part in
                part.map { GeoPoint(longitude: min(max($0.longitude + offset.longitude, -180), 180), latitude: GeoConverter.clampLatitude($0.latitude + offset.latitude)) }
            }
            return MapFeature(geometryType: original.geometryType, parts: parts, attributes: original.attributes)
        }
        commandStack.execute(AddFeaturesCommand(title: "Paste", features: fresh, layer: activeLayer), in: document)
        selectOnly(fresh)
    }

    public func duplicateSelected() {
        let features = selectedFeatures
        guard !features.isEmpty else { return }
        let layer = activeLayer
        let copies = features.map { original -> MapFeature in
            let copy = MapFeature(
                geometryType: original.geometryType,
                parts: original.parts.map { part in part.map { GeoPoint(longitude: $0.longitude + 0.0002, latitude: $0.latitude - 0.0002) } },
                attributes: original.attributes)
            return copy
        }
        commandStack.execute(AddFeaturesCommand(title: "Duplicate", features: copies, layer: layer), in: document)
        selectOnly(copies)
    }

    public func copySelectedTags() {
        let features = selectedFeatures
        guard let first = features.first else { return }
        clipboardTags = first.attributes
        onStatus?(L10n.t("Main.Status.CopiedTags"))
    }

    public func pasteTagsToSelection() {
        guard !clipboardTags.isEmpty else { return }
        for feature in selectedFeatures {
            var merged = feature.attributes
            for (key, value) in clipboardTags { merged[key] = value }
            setAttributes(merged, for: feature)
        }
    }

    /// Updates a feature's raw OSM metadata through the undo stack; returns false when unchanged.
    @discardableResult
    public func setOsmMetadata(_ metadata: OsmFeatureMetadata?, for feature: MapFeature) -> Bool {
        let before = feature.osm?.clone()
        let after = metadata?.clone()
        let equal: Bool
        if before == nil && after == nil { equal = true }
        else if let b = before, let a = after {
            equal = b.primitiveType == a.primitiveType && b.id == a.id && b.version == a.version && b.nodeReferences == a.nodeReferences
        } else { equal = false }
        if equal { return false }
        commandStack.execute(SetFeatureOsmMetadataCommand(feature: feature, before: before, after: after), in: document)
        onChange?()
        return true
    }

    public func setAttributes(_ attributes: [String: String], for feature: MapFeature) {
        guard feature.attributes != attributes else { return }
        commandStack.execute(SetFeatureAttributesCommand(title: "Edit tags", feature: feature, before: feature.attributes, after: attributes), in: document)
        onChange?()
    }

    /// Applies one tag patch to several features as a single undo step; returns false when nothing changed.
    @discardableResult
    public func applyTagPatch(_ patch: [String: String?], to features: [MapFeature]) -> Bool {
        let command = PatchFeaturesAttributesCommand(features: features, patch: patch)
        let executed = commandStack.execute(command, in: document)
        if executed { onChange?() }
        return executed
    }

    // MARK: Transform plans (preview + single undoable step)

    /// Geometry change for one feature: `before` and `after` are full copies of `parts`.
    public func translationPlan(dLon: Double, dLat: Double) -> [FeaturePartsChange] {
        let features = selectedFeatures
        guard !features.isEmpty, dLon != 0 || dLat != 0 else { return [] }
        var moved: [GeoPoint: GeoPoint] = [:]
        for feature in features {
            for part in feature.parts {
                for p in part where moved[p] == nil {
                    moved[p] = GeoPoint(
                        longitude: min(max(p.longitude + dLon, -180), 180),
                        latitude: GeoConverter.clampLatitude(p.latitude + dLat))
                }
            }
        }
        var changes: [FeaturePartsChange] = []
        for layer in document.dataLayers {
            for feature in layer.features {
                var changed = false
                let after = feature.parts.map { part in
                    part.map { p -> GeoPoint in
                        if let target = moved[p] { changed = true; return target }
                        return p
                    }
                }
                if changed { changes.append(FeaturePartsChange(feature: feature, before: feature.parts, after: after)) }
            }
        }
        return changes
    }

    public func rotationPlan(degrees: Double) -> [FeaturePartsChange] {
        let features = selectedFeatures
        guard !features.isEmpty, degrees != 0 else { return [] }
        let bounds = GeoBounds.from(points: features.flatMap { $0.points })
        guard bounds.isValid else { return [] }
        let frame = LocalMetricFrame.create(origin: bounds.center)
        let radians = degrees * Double.pi / 180
        let cosA = cos(radians)
        let sinA = sin(radians)
        func rotate(_ p: GeoPoint) -> GeoPoint {
            let local = frame.project(p)
            return frame.unproject(LocalPoint(x: local.x * cosA - local.y * sinA, y: local.x * sinA + local.y * cosA))
        }
        return features.map { feature in
            FeaturePartsChange(feature: feature, before: feature.parts, after: feature.parts.map { $0.map(rotate) })
        }
    }

    /// Applies a plan as one undoable command (after restoring the pre-change geometry).
    public func applyPlan(_ plan: [FeaturePartsChange], title: String) {
        guard !plan.isEmpty else { return }
        restorePlan(plan)
        let commands: [EditCommand] = plan.map { change in
            SetFeatureGeometryCommand(title: title, feature: change.feature, beforeParts: change.before, afterParts: change.after) { [weak self] in self?.invalidateIndexesInternal() }
        }
        commandStack.execute(CompositeCommand(title: title, commands: commands), in: document)
        onChange?()
    }

    /// Shows the result of a plan without touching the undo history (live drag preview).
    public func previewPlan(_ plan: [FeaturePartsChange]) {
        for change in plan {
            change.feature.parts = change.after
            change.feature.invalidateGeometry()
        }
        invalidateIndexesInternal()
    }

    /// Restores the pre-change geometry of a plan.
    public func restorePlan(_ plan: [FeaturePartsChange]) {
        for change in plan {
            change.feature.parts = change.before
            change.feature.invalidateGeometry()
        }
        invalidateIndexesInternal()
    }

    /// Translates all selected features (and coincident shared vertices of other features).
    public func translateSelected(dLon: Double, dLat: Double) {
        applyPlan(translationPlan(dLon: dLon, dLat: dLat), title: "Move")
    }

    /// Rotates the selected features around their combined bounds center by `degrees` (counter-clockwise).
    public func rotateSelected(degrees: Double) {
        applyPlan(rotationPlan(degrees: degrees), title: "Rotate")
    }

    // MARK: Geometry tools

    /// Rewrites each selected feature's parts with `transform` as one undoable step.
    public func transformSelected(title: String, _ transform: ([[GeoPoint]]) -> [[GeoPoint]]) {
        let features = selectedFeatures
        guard !features.isEmpty else { return }
        var changes: [FeaturePartsChange] = []
        for feature in features {
            let after = transform(feature.parts)
            if after != feature.parts { changes.append(FeaturePartsChange(feature: feature, before: feature.parts, after: after)) }
        }
        applyPlan(changes, title: title)
    }

    public func orthogonalizeSelected() {
        transformSelected(title: "Orthogonalize") { parts in parts.map { GeometryTools.orthogonalize($0) } }
    }

    public func alignSelectedInCircle() {
        transformSelected(title: "Align in circle") { parts in parts.map { GeometryTools.alignInCircle($0) } }
    }

    public func alignSelectedInLine() {
        transformSelected(title: "Align in line") { parts in parts.map { GeometryTools.alignInLine($0) } }
    }

    public func distributeSelected() {
        transformSelected(title: "Distribute") { parts in parts.map { GeometryTools.distributeAlongLine($0) } }
    }

    public func simplifySelected() {
        transformSelected(title: "Simplify") { parts in parts.map { GeometryTools.simplify($0) } }
    }

    public func reverseSelected() {
        transformSelected(title: "Reverse") { parts in parts.map { Array($0.reversed()) } }
    }

    public func mirrorSelectedEastWest() {
        let features = selectedFeatures
        guard !features.isEmpty else { return }
        let bounds = GeoBounds.from(points: features.flatMap { $0.points })
        guard bounds.isValid else { return }
        let center = bounds.center.longitude
        transformSelected(title: "Mirror") { parts in
            parts.map { part in part.map { GeometryTools.mirrorEastWest($0, acrossLongitude: center) } }
        }
    }

    /// Creates a circular polygon from the first and last vertices of the selection.
    @discardableResult
    public func createCircleFromSelection() -> MapFeature? {
        let points = selectedFeatures.flatMap { $0.points }
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        let center = GeoPoint(longitude: (first.longitude + last.longitude) / 2, latitude: (first.latitude + last.latitude) / 2)
        let frame = LocalMetricFrame.create(origin: center)
        let edge = frame.project(first)
        let radius = sqrt(edge.x * edge.x + edge.y * edge.y)
        guard radius > 0 else { return nil }
        let feature = MapFeature(geometryType: .polygon, parts: [GeometryTools.circle(center: center, radiusMeters: radius)])
        addFeature(feature)
        selectOnly([feature])
        return feature
    }

    /// Inserts a vertex into a segment of a feature (double-click on a line).
    public func insertVertex(feature: MapFeature, part: Int, segment: Int, at point: GeoPoint) {
        guard feature.parts.indices.contains(part) else { return }
        let points = feature.parts[part]
        guard segment >= 0, segment < points.count - 1 else { return }
        var after = feature.parts
        after[part].insert(point, at: segment + 1)
        applyPlan([FeaturePartsChange(feature: feature, before: feature.parts, after: after)], title: "Insert vertex")
    }

    // MARK: Visibility

    public func hideSelected() {
        let features = selectedFeatures
        guard !features.isEmpty else { return }
        for feature in features {
            feature.isHidden = true
            feature.isSelected = false
        }
        document.activeDataLayerOrFirst.isDirty = true
        document.markContentChanged()
        onChange?()
    }

    public func showAllFeatures() {
        for layer in document.dataLayers {
            for feature in layer.features { feature.isHidden = false }
        }
        document.markContentChanged()
        onChange?()
    }

    /// Removes the given vertex; degenerate features (a line/point left with too few points) are deleted.
    public func deleteVertex(feature: MapFeature, part: Int, index: Int) {
        guard feature.parts.indices.contains(part), feature.parts[part].indices.contains(index) else { return }
        let layer = document.dataLayers.first { $0.features.contains { $0 === feature } }
        var parts = feature.parts
        parts[part].remove(at: index)
        let minimum = feature.geometryType == .point ? 1 : (feature.geometryType == .polygon ? 3 : 2)
        let remaining = parts.reduce(0) { $0 + $1.count }
        let before = feature.parts
        if remaining < minimum || parts[part].isEmpty && feature.parts.count == 1 {
            feature.parts = before
            if let layer = layer {
                commandStack.execute(DeleteFeaturesCommand(title: "Delete feature", features: [feature], layer: layer), in: document)
            }
        } else {
            commandStack.execute(SetFeatureGeometryCommand(title: "Delete vertex", feature: feature, beforeParts: before, afterParts: parts) { [weak self] in self?.invalidateIndexesInternal() }, in: document)
        }
        onChange?()
    }

    /// Moves one vertex; every vertex at the same coordinates across all layers moves with it.
    public func moveVertex(feature: MapFeature, part: Int, index: Int, to newPoint: GeoPoint) {
        guard feature.parts.indices.contains(part), feature.parts[part].indices.contains(index) else { return }
        let original = feature.parts[part][index]
        guard original != newPoint else { return }
        var changedFeatures: [MapFeature] = []
        var newPartsByFeature: [ObjectIdentifier: [[GeoPoint]]] = [:]
        for layer in document.dataLayers {
            for candidate in layer.features {
                var parts = candidate.parts
                var changed = false
                for p in parts.indices {
                    for i in parts[p].indices where parts[p][i] == original {
                        parts[p][i] = newPoint
                        changed = true
                    }
                }
                if changed {
                    changedFeatures.append(candidate)
                    newPartsByFeature[ObjectIdentifier(candidate)] = parts
                }
            }
        }
        guard !changedFeatures.isEmpty else { return }
        let commands: [EditCommand] = changedFeatures.compactMap { candidate in
            guard let after = newPartsByFeature[ObjectIdentifier(candidate)] else { return nil }
            let before = candidate.parts
            return SetFeatureGeometryCommand(title: "Move vertex", feature: candidate, beforeParts: before, afterParts: after) { [weak self] in self?.invalidateIndexesInternal() }
        }
        commandStack.execute(CompositeCommand(title: "Move vertex", commands: commands), in: document)
        onChange?()
    }

    private func invalidateIndexesInternal() {
        document.invalidateSpatialIndex()
        for layer in document.dataLayers { layer.invalidateSpatialIndex() }
    }

    // MARK: Draft drawing

    public func startDraft(at point: GeoPoint) {
        draftPoints = [point]
        onChange?()
    }

    public func appendDraftPoint(_ point: GeoPoint) {
        if let last = draftPoints.last, last == point { return }
        draftPoints.append(point)
        onChange?()
    }

    public func removeLastDraftPoint() {
        guard !draftPoints.isEmpty else { return }
        draftPoints.removeLast()
        onChange?()
    }

    public func cancelDraft() {
        draftPoints = []
        onChange?()
    }

    /// Commits the draft as a feature; returns nil when there are too few points.
    @discardableResult
    public func finishDraft(area: Bool) -> MapFeature? {
        let points = draftPoints
        draftPoints = []
        let minimum = area ? 3 : 2
        guard points.count >= minimum else {
            onChange?()
            return nil
        }
        var ring = points
        if area && ring.first != ring.last { ring.append(ring[0]) }
        let feature = MapFeature(geometryType: area ? .polygon : .lineString, parts: [ring], attributes: [:])
        addFeature(feature)
        selectOnly([feature])
        return feature
    }

    /// Adds a single-node feature at the given location and selects it.
    @discardableResult
    public func addPointFeature(at point: GeoPoint) -> MapFeature {
        let feature = MapFeature(geometryType: .point, parts: [[point]], attributes: [:])
        addFeature(feature)
        selectOnly([feature])
        return feature
    }

    // MARK: History

    @discardableResult
    public func undo() -> Bool {
        let done = commandStack.undo(in: document)
        if done { onChange?() }
        return done
    }

    @discardableResult
    public func redo() -> Bool {
        let done = commandStack.redo(in: document)
        if done { onChange?() }
        return done
    }
}

/// Groups several commands into one undoable step.
public final class CompositeCommand: EditCommand {
    public let title: String
    public let commands: [EditCommand]

    public init(title: String, commands: [EditCommand]) {
        self.title = title
        self.commands = commands
    }

    public func execute(in document: MapDocument) {
        for command in commands { command.execute(in: document) }
    }

    public func undo(in document: MapDocument) {
        for command in commands.reversed() { command.undo(in: document) }
    }
}
