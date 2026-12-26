# 01 — Models & Core Services (`WOSMCore`)

Porting specification for the macOS (Swift + ObjC) port of **WPF-OpenStreetmap-Editor**.
Source of truth: `/Users/wsm/work/WPF-OpenStreetmap-Editor` — `src/WPF-OpenStreetmap-Editor/Models/`,
`src/WPF-OpenStreetmap-Editor/Services/` (the 17 files listed below), and
`tests/WPF-OpenStreetmap-Editor.Tests/Services/`.

In-scope source files:
`Models/{OsmDataset,GeoPoint,MapDocument,MapFeature,MapFeatureSpatialIndex,FeatureFilterDefinition,TagPreset,ValidationIssue}.cs`;
`Services/{GeoConverter,ProjectionService,MapDisplayTransform,TileRenderLayout,LocalMetricFrame,GeoMeasurement,MapCoordDisplay,IMapCoordDisplay,EditorSession,MapEditDataset,OsmDocumentSync,SharedVertexLocator,VertexShareIndex,OsmNodeReferenceMatcher,MapLayerKind,SelectionService,DocumentExportPathService}.cs`.

Target: macOS **10.13 High Sierra** minimum, Swift + ObjC, no async/await, no Combine, no SwiftUI.
Text marked **[internal]** is not public API in C# but is relied upon by other components and tests.

---

## 0. Conventions, lifecycle and type mapping

| C# | Swift / ObjC | Notes |
|---|---|---|
| `double` | `Double` / `CGFloat` (CG) | Always IEEE-754 binary64. Never use `Float`. |
| `long` (OSM ids) | `Int64` | Temporary ids are negative. |
| `int` | `Int32` | Counts, indices, versions, zoom. |
| `GeoPoint(longitude, latitude)` | `struct GeoPoint: Hashable` | **Longitude first, latitude second** everywhere. |
| `GeoBounds(minLon, minLat, maxLon, maxLat)` | `struct GeoBounds` | Same order. |
| `readonly record struct` | value `struct` with synthesized `==`/`Hashable` | Exact bit/numeric comparison, no tolerance. |
| `sealed record` | `struct` (if all value fields) or immutable class | C# record equality is field-wise; for `IReadOnlyList`/`IReadOnlyDictionary` fields it is **reference** equality (see hazards). |
| `sealed class` | `final class` | Identity semantics; do **not** implement value equality. Use `ObjectIdentifier` for sets/dicts. |
| `Dictionary<string,string>` with `StringComparer.Ordinal` | see §0.1 | Swift `String` equality is Unicode-canonical, not ordinal. |
| `List<T>` | `[T]` | Mutable, reference semantics; `init`-only fields are replaced wholesale in `Clone`. |
| `Guid.NewGuid().ToString("N")` | `UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()` | 32 lowercase hex chars, no dashes. |
| `double.Epsilon` | `Double.leastNonzeroMagnitude` | **Smallest subnormal (~4.94e-324), not machine epsilon.** `abs(x) < double.Epsilon` is true only for `x == 0` (or `-0.0`). |
| `Math.Round(x, digits, MidpointRounding.AwayFromZero)` | `rounded(.awayFromZero)` on scaled value | Half away from zero, never banker's rounding. |
| `string.Create(provider, $"...")` | locale-aware `NumberFormatter`/ICU | `F1`/`F0`/`F2` honor the passed culture (default current culture). |
| `Math.Clamp(v, lo, hi)` | `min(max(v, lo), hi)` | C# throws if `lo > hi`; call sites always pass valid ranges. |
| `System.Windows.Point` (`VertexHit.ScreenPoint`) | `CGPoint` | UI layer only. |
| `IEnumerable<T>` (lazy LINQ) | lazy `Sequence` or materialized array | Several methods return deferred queries; see each method. |

### 0.1 Strings, equality, hashing

- All tag dictionaries and feature-id sets use **ordinal** string comparison (case-sensitive, byte/UTF-16-unit
  order). Swift `String ==` treats canonically equivalent Unicode as equal (`"é"` composed vs decomposed);
  a tag map keyed by `String` in Swift is subtly more permissive. For strict C# parity store tags as
  `[String: String]` but be aware of this difference; compare ids with `utf8`/`String.Compare(..., options: .literal)`.
- `StringComparison.OrdinalIgnoreCase` is used for relation roles (`"inner"`), relation `type` values
  (`"multipolygon"`, `"boundary"`), and projection aliases. Use ASCII case folding (`lowercased()` on known
  ASCII values) rather than locale-aware comparison.
- `GeoPoint`/`GeoBounds` equality is `Double.Equals` semantics: `0.0 == -0.0`; **`NaN == NaN`** (record struct
  generates `EqualityComparer<double>.Default`, whose `Equals` treats NaN equal to NaN). `Dictionary<GeoPoint,…>`
  and `HashSet<GeoPoint>` therefore treat two NaNs as the same key. When porting to Swift, wrap coordinates in
  a `GeoKey` that canonicalizes `-0.0 -> 0.0` and NaN bit patterns if exact dictionary parity matters. Valid
  points (`IsValid == true`) can never be NaN, and all OSM lookups operate on valid points.
- C# `HashSet<T>`/`Dictionary<T,…>` default equality for classes (`MapFeature`, `MapDataLayer`) is **reference
  identity**. Swift classes must provide `Hashable` via `ObjectIdentifier` (or hold them in a wrapper). Tests
  rely on `Assert.Same` / reference sets.

### 0.2 Caching and invalidation (applies to model classes)

`MapFeature`, `MapDataLayer` and `MapDocument` cache computed bounds/counts/spatial indexes privately.
They are **not** automatically invalidated by direct mutation of `Parts`/`Features`/`DataLayers`.
The mutation helpers in `MapEditDataset` invalidate correctly; any code that edits collections directly must
call:

- `MapFeature.InvalidateGeometry()` after changing `Parts` (clears `_cachedBounds`, `_cachedCoordinateCount`).
- `MapDataLayer.InvalidateSpatialIndex()` after changing `Features` or any feature geometry (clears layer bounds
  and the layer's spatial index).
- `MapDocument.InvalidateSpatialIndex()` after changing anything reachable from layers (clears document bounds
  and invalidates every layer's index).

---

## 1. Models

### 1.1 `GeoPoint`, `GeoBounds` (`Models/GeoPoint.cs`)

`GeoPoint` — `readonly record struct` positional `(double Longitude, double Latitude)`.

- `IsValid` (computed): `Longitude.isFinite && Latitude.isFinite && -180 <= Longitude <= 180 && -90 <= Latitude <= 90`.
  Note: Web Mercator's latitude limit (85.05112878) is **not** part of `IsValid`.
- Value equality (exact doubles). No constructors besides the positional one.

`GeoBounds` — `readonly record struct` positional `(double MinLongitude, double MinLatitude, double MaxLongitude, double MaxLatitude)`.

- `IsValid`: all four finite and `MinLongitude <= MaxLongitude` and `MinLatitude <= MaxLatitude`.
- `Center`: `GeoPoint((MinLongitude + MaxLongitude) / 2, (MinLatitude + MaxLatitude) / 2)` (no validity check).
- `Intersects(GeoBounds other)`: inclusive box overlap:
  `a.MinLon <= b.MaxLon && a.MaxLon >= b.MinLon && a.MinLat <= b.MaxLat && a.MaxLat >= b.MinLat`.
  Any NaN component makes every comparison false, so invalid bounds intersect nothing.
- `static FromPoints(IEnumerable<GeoPoint>)`: skips points with `!IsValid`; if at least one valid point,
  returns min/max lon/lat over valid points; otherwise returns `GeoBounds(NaN, NaN, NaN, NaN)`.
- Used by `MapFeature.Bounds` (all parts, all points), `MapDataLayer.Bounds`, `MapDocument.Bounds`,
  `MapEditService.GetGeometryCenter` (returns `Center` or `GeoPoint(NaN, NaN)` when invalid), CLI bounds,
  viewport queries.

No dedicated unit tests; behavior is exercised through bounds assertions such as
`RemoveFeaturesCommand_ExecuteAndUndoInvalidateDocumentBounds` (document with points lon 1 and lon 20:
`Bound.MaxLongitude == 20`; after removing the far feature `== 1`; after undo `== 20`) and
`VectorMapInteractionTests.ScreenRectToGeoBounds_NormalizesDraggedCorners` (`bounds.IsValid == true`).

### 1.2 `OsmDataset` and OSM primitives (`Models/OsmDataset.cs`)

Enums:

- `OsmRelationMemberType { Node, Way, Relation }` (0,1,2) — used for relation members.
- `OsmPrimitiveType { Node, Way, Relation }` (0,1,2) — defined in `MapFeature.cs`, used by `OsmFeatureMetadata`.

`OsmDataset` (sealed class):

- `Dictionary<long, OsmNode> Nodes { get; }` — never null, empty by default.
- `Dictionary<long, OsmWay> Ways { get; }`
- `Dictionary<long, OsmRelation> Relations { get; }`
- `long NextNodeId { get; set; } = -1`, `NextWayId = -1`, `NextRelationId = -1` — next temporary id to hand out.
- `OsmDataset Clone()` — new dataset with the same `Next*Id`; every node/way/relation deep-cloned via its `Clone()`.
- `long CreateNode(GeoPoint point, IReadOnlyDictionary<string,string>? tags = null, int version = 1)`:
  allocates `id = NextNodeId--` (so first call returns `-1`, then `-2`, …), stores
  `OsmNode { Id = id, Version = version, Point = point, Tags = CopyTags(tags) }`, returns `id`.
- `long CreateWay(IReadOnlyList<long> nodeIds, tags = null, version = 1)`: `id = NextWayId--`; stores
  `OsmWay { Id, Version, NodeIds = nodeIds.ToList(), Tags = CopyTags(tags) }`; returns id.
- `long CreateRelation(IReadOnlyList<OsmRelationMember> members, tags = null, version = 1)`: `id = NextRelationId--`;
  stores `OsmRelation { Id, Version, Members = members.ToList(), Tags = CopyTags(tags) }`; returns id.
- `void NormalizeTemporaryIds()`: for each of Nodes/Ways/Relations independently:
  `Next = Min(-1, min(id < 0 keys, default 0) - 1)`.
  Examples: no negative keys → `-1`; keys `{-1,-2,-3}` → `-4`; keys `{-1,-5}` → `-6`.
  Result: the next allocation is always strictly below every existing temporary id, and never above `-1`.
- `static Dictionary<string,string> CopyTags(IReadOnlyDictionary<string,string>? tags)`: null → new empty
  dictionary with `StringComparer.Ordinal`; non-null → shallow copy preserving ordinal comparer.

`OsmNode` (sealed class): `long Id` (default 0), `int Version = 1`, `GeoPoint Point`, `Dictionary<string,string> Tags`
(ordinal, empty default). `Clone()` copies id/version/point and copies tags via `CopyTags`.

`OsmWay` (sealed class): `long Id`, `int Version = 1`, `List<long> NodeIds = []` (ordered, may contain duplicates
for closed rings and repeated nodes), `Dictionary<string,string> Tags` (ordinal). `Clone()` copies the list
(`NodeIds.ToList()`) and tags.

`OsmRelationMember` (sealed record): positional `(OsmRelationMemberType Type, long Id, string Role)`.
Value equality (tested with `Assert.Equal` on member lists). `Role` may be `""` (empty) or any string; `"inner"`
(case-insensitive) is special.

`OsmRelation` (sealed class): `long Id`, `int Version = 1`, `List<OsmRelationMember> Members = []`, `Dictionary Tags`.
`Clone()` copies members (`Members.ToList()`; members are immutable records) and tags.

ID allocation invariants:
- Real OSM ids are positive (`> 0`); newly created primitives get negative temporary ids; `0` never allocated.
- Ids are unique per primitive type (a node id and a way id may share the same number).
- `long` wraparound at the negative extreme is not handled.

### 1.3 `MapFeature`, geometry and OSM metadata (`Models/MapFeature.cs`)

Enums: `MapGeometryType { Point, LineString, Polygon }` (0,1,2).

`OsmFeatureMetadata` (sealed class):

- `OsmPrimitiveType PrimitiveType` (default `Node` = 0)
- `long Id` (default 0)
- `int Version` (default **0** — note this differs from `OsmNode`/`OsmWay`/`OsmRelation`, whose default is 1)
- `List<OsmNodeReference> NodeReferences = []` — for ways, index-aligned cache of nodes; not maintained by
  every edit (see §5.4 / §6.4).
- `Clone()`: copies PrimitiveType/Id/Version and `NodeReferences.ToList()`.

`OsmNodeReference` (sealed record): positional `(long Id, int Version, GeoPoint Point)`.

`MapFeature` (sealed class):

- `string Id { get; init; }` default `Guid.NewGuid().ToString("N")` (32 lowercase hex).
  Known id conventions: OSM features `osm-node-{id}`, `osm-way-{id}`, `osm-relation-{id}`; GeoJSON import uses
  the GeoJSON `id` or `feature-{index}` (MultiPolygon `{id}-{i}`, GeometryCollection `{id}-{childIndex}`);
  user-created features use fresh GUIDs. Ids must be unique within a layer (see hazards §9).
- `MapGeometryType GeometryType { get; set; }` (default Point).
- `List<List<GeoPoint>> Parts { get; init; } = []` — list of parts; each part is an ordered list of points.
  Conventions: `Point` = one part with one point (GeoJSON MultiPoint import can produce several single-point
  parts); `LineString` = one part, ≥2 points (can be multi-part from MultiLineString); `Polygon` = parts are
  rings, part 0 = outer ring, later parts = holes (except relation features: all parts are outer rings, inner
  members are not materialized). Closed ring = `Count > 2 && first == last`; OSM "closed way" = `Count > 3 &&
  first == last` (at least 3 distinct vertices + closing duplicate).
- `Dictionary<string,string> Attributes { get; init; }` — ordinal keys/values; OSM tags for OSM features.
- `OsmFeatureMetadata? Osm { get; set; }` — null for non-OSM features.
- `bool IsHidden { get; set; }` (default false) — user hide flag, independent of layer `IsVisible`.
- `bool IsSelected { get; set; }` (default false) — maintained by `SelectionService`.
- `IEnumerable<GeoPoint> Points` — lazy flatten of all parts.
- `GeoBounds Bounds` — cached (`_cachedBounds ??= GeoBounds.FromPoints(Points)`). Invalid bounds when no valid point.
- `int CoordinateCount` — cached sum of point counts across parts.
- `void InvalidateGeometry()` — clears both caches.
- `MapFeature Clone()` — copies `Id` (same id), `GeometryType`, deep-copies every part (`part.ToList()`),
  copies `Attributes` (ordinal), clones `Osm`, copies `IsHidden` and `IsSelected`. Caches are **not** copied
  (recomputed lazily).

Mutation/copy semantics: `Parts` and each part list are mutable in place; `Attributes` is mutable in place.
`Clone` is the only deep-copy helper. `MapEditDataset` treats feature presence/identity by reference, not by id.

### 1.4 `MapDocument`, `MapDataLayer`, `SpatialFileFormat` (`Models/MapDocument.cs`)

`SpatialFileFormat { OsmXml, OsmPbf, Shapefile, GeoJson, Gml, Kml, Kmz, Gpx }` (0..7).

#### `MapDataLayer`

Private state: `_cachedBounds`, `_spatialIndex`, `_originalFeatures` (ordinal dict by feature id, empty initially),
`_originalOsm`.

Public surface:

| Member | Type / default | Behavior |
|---|---|---|
| `Id` | `string` = GUID N | Stable layer identity; preserved by `Clone` and `CreateSnapshot`; used for ordering in `MapEditDataset.RemoveFeatures` and for autosave file names. |
| `Name` | `string` = `"Untitled map"` | Display/save name. |
| `SourcePath` | `string?` = null | Source file path (as imported/saved). |
| `SourceFormat` | `SpatialFileFormat?` = null | Format of `SourcePath`. |
| `Features` | `List<MapFeature>` (get only) | Ordered features belonging to this layer. Mutable list; direct edits require `InvalidateSpatialIndex()`. |
| `Osm` | `OsmDataset?` | Current OSM dataset for this layer (null for non-OSM layers). |
| `IsVisible` | `bool` = true | Layer visibility. |
| `Opacity` | `double` = 1.0 | Layer opacity. |
| `IsDirty` | `bool` = false | Per-layer unsaved-changes flag. |
| `DownloadBounds` | `GeoBounds?` = null | Bounds recorded from an OSM download/`<bounds>` element; round-tripped to OSM XML. |
| `Bounds` | `GeoBounds` (get) | Cached `FromPoints(Features.SelectMany(f => f.Points))` (includes hidden features/features regardless of `IsVisible`). |
| `OriginalFeatures` | `IReadOnlyDictionary<string, MapFeature>` (get) | Baseline snapshot captured by `CaptureOsmHistory`; keyed by feature id (ordinal); empty until first `MarkClean(updateOsmHistory: true)`. |
| `OriginalOsm` | `OsmDataset?` (get) | Baseline dataset (`_originalOsm`). |

Methods:

- `IEnumerable<MapFeature> QueryFeatures(GeoBounds viewport)`:
  if `!IsVisible || Opacity <= 0` → empty sequence (note: NaN opacity passes the check);
  otherwise lazily builds/caches `_spatialIndex = MapFeatureSpatialIndex.Build(Features)` and returns
  `_spatialIndex.Query(viewport)`. Does **not** filter `feature.IsHidden`.
- `void InvalidateSpatialIndex()`: `_cachedBounds = null; _spatialIndex = null;`
- `MapDataLayer Clone()`: new layer with same `Id`, `Name`, `SourcePath`, `SourceFormat`, `IsVisible`,
  `Opacity`, `IsDirty`, `DownloadBounds`; clones `Osm`; adds `Features.Select(f => f.Clone())`;
  clones every `_originalFeatures` entry (new dict, ordinal); `_originalOsm` becomes the **same clone as `Osm`**
  if source `_originalOsm` and source `Osm` were the same object (`ReferenceEquals`), else `_originalOsm?.Clone()`.
  Caches (`_cachedBounds`, `_spatialIndex`) are not copied.
- **[internal]** `IReadOnlyList<MapFeature> GetDeletedOriginalFeatures()`: values of `_originalFeatures` whose `Id`
  is not among current `Features` ids.
- **[internal]** `void ClearOsmHistory()`: sets `feature.Osm = null` on each stored original (mutates the clones),
  then `_originalOsm = null`.
- **[internal]** `void CaptureOsmHistory(bool compactOsmHistory)`:
  - If `compactOsmHistory && Osm != null`: `_originalFeatures` = one entry per current feature that has `Osm != null`,
    mapping id → `new MapFeature { Id, GeometryType, Osm = feature.Osm.Clone() }` (**Parts empty, Attributes empty,
    flags default**); `_originalOsm = Osm` (aliased, not cloned). Used on OSM import/save.
  - Otherwise: `_originalFeatures` = full `Clone()` of every current feature (duplicate ids throw), `_originalOsm = Osm?.Clone()`.
- **[internal]** `void ApplyPartialOsmUploadHistory(OsmDataset currentOsm, OsmDataset originalOsm, IEnumerable<MapFeature> updatedFeatures, IReadOnlySet<(OsmPrimitiveType Type, long Id)> deletedObjects)`:
  `Osm = currentOsm` (not cloned); `_originalOsm = originalOsm.Clone()`; removes entries from `_originalFeatures`
  whose `feature.Osm` is non-null and `(PrimitiveType, Id)` is in `deletedObjects`; for each updated feature sets
  `_originalFeatures[feature.Id] = feature.Clone()`; sets `IsDirty = true`.

#### `MapDocument`

Private state: `_cachedBounds`, `_name = "Untitled map"`, `_sourcePath`, `_sourceFormat`, `_activeDataLayer`.

- Constructor: `DataLayers.Add(new MapDataLayer())` — a fresh document always has exactly one layer (id/name defaults).
- `List<MapDataLayer> DataLayers { get; }` — public mutable list. Direct `DataLayers.Add/Remove` bypasses
  `InvalidateSpatialIndex`/`MarkContentChanged`.
- `MapDataLayer ActiveDataLayer { get; set; }`:
  - getter: `EnsureDataLayer()` — if `DataLayers` is empty, adds a new `MapDataLayer` initialized with `_name`,
    `_sourcePath`, `_sourceFormat`; if `_activeDataLayer` is null or no longer in `DataLayers`, selects
    `DataLayers[0]`; always synchronizes `_name/_sourcePath/_sourceFormat` from the active layer; returns it.
  - setter: null → `ArgumentNullException`; layer not in `DataLayers` → `ArgumentException("The active data layer must belong to this document.")`;
    otherwise sets `_activeDataLayer` and synchronizes metadata from it.
- `Name`, `SourcePath`, `SourceFormat`:
  - getter: if `DataLayers.Count == 0` returns the backing field `_name/_sourcePath/_sourceFormat` **without creating
    a layer**; otherwise `EnsureDataLayer().Name` (etc.).
  - setter: sets the backing field then `EnsureDataLayer().Name = value` (etc.).
  - Setting via object initializer therefore writes the default layer created by the constructor.
- `List<MapFeature> Features => ActiveDataLayer.Features` (always the active layer).
- `OsmDataset? Osm { get => ActiveDataLayer.Osm; set => ActiveDataLayer.Osm = value; }`.
- `bool IsDirty`:
  - getter: `DataLayers.Any(layer => layer.IsDirty)` — true if **any** layer is dirty.
  - setter: sets `ActiveDataLayer.IsDirty = value` only.
- `int SkippedFeatureCount { get; set; }` (default 0) — propagated to snapshots.
- `long Revision { get; private set; }` (default 0) — incremented **only** by `MarkContentChanged()`. `MarkClean`,
  `MarkSaved`, `AddDataLayer`? (`AddDataLayer` calls `MarkContentChanged`), switching active layer and setting `Osm`
  do not otherwise touch it. Used by the renderer to detect content changes.
- `GeoBounds Bounds` — cached over all layers' features: `FromPoints(DataLayers.SelectMany(l => l.Features).SelectMany(f => f.Points))`.
- `IReadOnlyDictionary<string, MapFeature> OriginalFeatures => ActiveDataLayer.OriginalFeatures;`
- `OsmDataset? OriginalOsm => ActiveDataLayer.OriginalOsm;`
- `IEnumerable<MapFeature> QueryFeatures(GeoBounds viewport)` — lazy `DataLayers.SelectMany(layer => layer.QueryFeatures(viewport))`
  (each layer may return empty when hidden/opacity ≤ 0).
- `void InvalidateSpatialIndex()` — clears `_cachedBounds` and calls `InvalidateSpatialIndex()` on every layer.
- `void MarkContentChanged()` — `Revision++`.
- `void MarkClean(bool updateOsmHistory = true, bool compactOsmHistory = false)`:
  if `updateOsmHistory`, calls `ActiveDataLayer.CaptureOsmHistory(compactOsmHistory)`; sets `IsSelected = false` on
  **every feature of every layer**; sets `ActiveDataLayer.IsDirty = false`. Other layers' dirty flags remain.
- `void MarkSaved()`: clears selection on all features; `ActiveDataLayer.IsDirty = false`. Does not touch OSM history.
- `MapDataLayer AddDataLayer(MapDataLayer layer)`: null → `ArgumentNullException`; appends to `DataLayers`, calls
  `InvalidateSpatialIndex()` and `MarkContentChanged()` (Revision++); returns `layer`. Does **not** change active layer.
- `MapDataLayer? FindDataLayer(MapFeature feature)`: first layer whose `Features` contains the **same object**
  (reference equality); throws on null feature.
- `IReadOnlyList<MapFeature> GetDeletedOriginalFeatures()` — delegates to active layer.
- `void ClearOsmHistory()` — delegates to active layer.
- **[internal]** `void ApplyPartialOsmUploadHistory(...)` — delegates to active layer then `InvalidateSpatialIndex()`.
- **[internal]** `MapDocument CreateSnapshot()` and `MapDocument CreateSnapshot(MapDataLayer activeDataLayer)`:
  - `activeLayerIndex = DataLayers.IndexOf(activeDataLayer)`; `< 0` → `ArgumentException("The snapshot layer must belong to this document.")`.
  - Creates a new `MapDocument` whose `Name/SourcePath/SourceFormat` come from `activeDataLayer` and
    `SkippedFeatureCount` is copied; clears its default layer; adds `Clone()` of every layer in order; sets
    `_activeDataLayer` to the cloned layer at the same index. Revision resets to 0; caches are not copied.
  - Snapshot shares no feature/Osm objects with the original; IDs (layer and feature) are preserved.

Observable behaviors pinned by tests:

- `new MapDocument()` immediately has one `ActiveDataLayer`; setting `Name`/`SourcePath`/`SourceFormat` updates that layer
  (`MapDataLayerSelectionServiceTests.SelectPrimaryDataLayer_ChangesDocumentSaveMetadataToSelectedDataset`:
  document `Name="first.osm"`, `SourcePath=…/first.osm`, `SourceFormat=OsmXml`; adding layer `second.geojson` with
  `GeoJson` and selecting it makes `document.Name/SourcePath/SourceFormat` equal the second layer's values).
- Switching `ActiveDataLayer` swaps `Features`, `Osm`, `OriginalFeatures`, `OriginalOsm`, metadata getters, and which
  layer is dirtied by `IsDirty = true` / `MarkSaved()`.
- `ActiveDataLayer_SaveStateDoesNotClearOtherDatasetChanges`: first layer dirty, second layer added dirty, active =
  second; `MarkSaved()` → second `IsDirty == false`, first still `true`, `document.IsDirty == true`.
- `ApplyDiffResult` / upload flow: `OsmChangeSerializer.Build` operates on `document.CreateSnapshot()`; live
  `secondWay.Parts` stay unchanged (`Build_MovingSharedWayNodeModifiesOneDatasetNode`) — snapshot isolation.
- `SpatialDataServiceTests.ImportAsync_OsmXmlResolvesWaysAndMetadata`: after OSM import `MarkClean(compactOsmHistory: true)`
  → `Assert.Same(document.Osm, document.OriginalOsm)` and every `OriginalFeatures` value has empty `Parts`
  (only `Id`, `GeometryType`, `Osm` metadata populated).
- `Build_UsesOnlyActiveDataLayerAndItsOsmHistory`: snapshot copies both layers' `OriginalFeatures`/`OriginalOsm`
  and preserves the active layer id; building for first vs second layer sees only that layer's delta.

Serialization note: `MapDocument`/`MapDataLayer`/`MapFeature` are **not** directly JSON-serialized (no JSON attributes
on these types; app settings serialize only layer metadata such as `MapImageLayer`). External formats are adapters:
GeoJSON (`GeoJsonSpatialFormat`): `{"type":"FeatureCollection","features":[{"type":"Feature","id":"<feature.Id>",
"properties":{"<sorted attribute key>":"<value>",…},"geometry":{"type":"Point|MultiPoint|LineString|MultiLineString|Polygon",
"coordinates":[lon,lat,…]}}]}`; reads also accept `MultiPolygon` (split to `{id}-{i}`), `GeometryCollection`
(`{id}-{childIndex}`), `Feature`, or bare geometry (`feature-{index}` fallback id); coordinates are `[x,y]` passed
through the import projection transform. OSM XML writes `<osm version="0.6">`, optional `<bounds minlat minlon maxlat maxlon>`
from `ActiveDataLayer.DownloadBounds` when valid, then nodes/ways/relations from `OsmDocumentSync.Synchronize`.

### 1.5 `MapFeatureSpatialIndex` (`Models/MapFeatureSpatialIndex.cs`)

Immutable grid index over a snapshot array of feature references. Constants:

| Constant | Value |
|---|---|
| `DefaultCellSizeDegrees` | `0.05` |
| `MinCellSizeDegrees` | `0.0025` |
| `MaxCellSizeDegrees` | `1.0` |
| `TargetFeaturesPerCell` | `16` |
| `MinTargetCellCount` | `256` |
| `MaxTargetCellCount` | `65_536` |
| `MaxIndexedCellsPerFeature` | `512` |
| `MaxQueryCells` | `65_536` |

Properties: `int FeatureCount` (`_features.Length`), `int CellCount` (`_cells.Count`), `int CoordinateCount`
(sum of `feature.CoordinateCount` for all snapshot features, chosen during `Build`), `double CellSizeDegrees`,
`int LargeFeatureCount`.

`static MapFeatureSpatialIndex Build(IReadOnlyList<MapFeature> features)`:

1. `snapshot = features.ToArray()` (references, no clones).
2. `cellSize = ChooseCellSize(snapshot, out coordinateCount)`:
   - `coordinateCount` = sum of `CoordinateCount` for every feature (including invalid).
   - Over features with `Bounds.IsValid`: count them and accumulate min/max longitude/latitude.
   - No valid feature → `DefaultCellSizeDegrees` (`0.05`).
   - `lonSpan = max(maxLon - minLon, 0.0025)`, `latSpan = max(maxLat - minLat, 0.0025)`.
   - `targetCellCount = clamp(validFeatureCount / 16, 256, 65536)` (integer division).
   - `cellSize = clamp(sqrt(lonSpan * latSpan / targetCellCount), 0.0025, 1.0)`.
3. If snapshot empty → returns index with no cells/large features, computed `cellSize`, `coordinateCount`.
4. For each feature index:
   - `bounds = feature.Bounds`; `!bounds.IsValid` → add to `largeFeatureIndexes` (skipped from grid).
   - `range = GetCellRange(bounds, cellSize)`: clamp lon to `[-180,180]`, lat to `[-90,90]`; each cell index =
     `(int)Math.Floor(value / cellSize)` (int cast of floor; values in ±72000, no overflow).
   - `cellCount = (long)(MaxX - MinX + 1) * (MaxY - MinY + 1)`; if `<= 0` or `> 512` → add to large list.
   - Otherwise add featureIndex to every cell `(x,y)` in the range.
5. Cell keys: `PackCell(x, y) = ((long)x << 32) ^ (uint)y` (unique 64-bit key; y stored as unsigned 32-bit).
   Buckets converted to `int[]`.
6. `_seenStamps = new int[features.Length]`, `_queryStamp = 0`.

`IEnumerable<MapFeature> Query(GeoBounds viewport)`:

- If `!viewport.IsValid` → returns the **entire** snapshot array (unfiltered).
- `range = GetCellRange(viewport, _cellSizeDegrees)`; `queryCellCount = GetCellCount(range)`.
- If `queryCellCount <= 0 || queryCellCount > 65536` → returns the **entire** snapshot array, unfiltered.
  (Example: viewport `(-180,-90,180,90)` with a small cell size exceeds the limit and disables culling.)
- Otherwise `QueryCells` (lazy iterator):
  - `stamp = Interlocked.Increment(ref _queryStamp)`; when the result equals `int.MaxValue`, clears `_seenStamps`
    and resets `_queryStamp = 1` and returns stamp `1` (so `_queryStamp` never overflows; starts at 1).
  - First yields every `largeFeatureIndexes` feature (in build order) if not yet seen for this stamp **and**
    `feature.Bounds.Intersects(viewport)`.
  - Then iterates cells `y = MinY..MaxY`, `x = MinX..MaxX`; for each bucket, for each featureIndex: if not seen for
    this stamp and `feature.Bounds.Intersects(viewport)` → yield.
  - `TryMarkSeen(index, stamp)`: returns false if `_seenStamps[index] == stamp`, else writes stamp and returns true.
  - Result ordering: large features first (build order), then cells row-major in y, then x, within a bucket in
    feature-index order. Features spanning multiple cells are yielded once. Features whose cached `Bounds` are invalid
    are never yielded for a valid viewport (their `Intersects` is always false), but are yielded for an invalid viewport.

Hazards: query enumeration mutates `_seenStamps`/`_queryStamp`; re-entrant/interleaved enumeration of the same index
produces duplicates, and concurrent enumeration is not thread-safe despite the atomic increment. A returned
`IEnumerable` re-runs the query with a fresh stamp on each enumeration. The index captures feature references and
cached bounds at `Build` time; geometry edits after build require a rebuild.

Tests (`VectorRenderPlannerTests`):

- `SpatialIndex_UsesFinerCellsForDenseLocalData`: 64×64 point features at `x*0.001, y*0.001` (4096 features):
  `CellSizeDegrees < 0.05` (computed `0.063/16 = 0.0039375`), `CellCount > 1`, `FeatureCount == 4096`.
- `SpatialIndex_QueryCullsDenseLocalDataToViewport`: 100×100 grid spacing `0.001`; query `GeoBounds(0,0,0.0091,0.0091)`
  → exactly `100` features (computed cell size `0.00396`; 3×3 cells then bbox filter `x<=9, y<=9`).
- `SpatialIndex_QueryDoesNotDuplicateFeaturesThatSpanCells`: line `(0,0)-(0.01,0.01)`; query `(0,0,0.01,0.01)`
  → the single feature once.
- `VectorRenderPlannerTests.Create_FromDocumentSkipsHiddenDataLayers` etc. use `MapDocument.QueryFeatures` via
  `VectorRenderPlanner` (hidden layer / opacity 0 layers excluded at layer level; `feature.IsHidden` filtered by planner).

### 1.6 Feature filters (`Models/FeatureFilterDefinition.cs`)

- `FeatureFilterEffect { Hide, Dim }` (0,1).
- `FeatureFilterDefinition` (sealed record, init-only, `Id` is `required`):
  `string Id`; `string Query = ""`; `bool IsEnabled = true`; `bool IsInverse = false`; `FeatureFilterEffect Effect = Hide`.
- `FeatureFilterResult` (sealed record): `(bool IsHidden, bool IsDimmed, IReadOnlyList<string> MatchingFilterIds)`;
  static singleton `FeatureFilterResult.Visible = new(false, false, [])`.

Semantics implemented by `FeatureFilterService.Evaluate(feature, filters)` (uses `FeatureSearchService.Matches(feature, query)`):
for each filter with `IsEnabled`: `isMatch = Matches(feature, Query)`; if `IsInverse`, invert; if match, append
`filter.Id` to `MatchingFilterIds` and set `hide`/`dim` for the filter's effect (both flags can be true). No matches →
returns the **same instance** `FeatureFilterResult.Visible`. Otherwise `(hide, dim, read-only list in filter order)`.
`EvaluateAll(features, filters)` → dictionary by `feature.Id` (ordinal; duplicate ids throw).

`FeatureSearchService.Matches` (query semantics needed by filters): query is split on whitespace
(`RemoveEmptyEntries | TrimEntries`); empty query matches everything; all terms must match. A term matches if any of:
case-insensitive ordinal substring of `feature.Id`, of `GeometryType` name (`Point`/`LineString`/`Polygon`), the words
`hidden`/`visible` (exact, case-insensitive) against `IsHidden`, OSM metadata text (`Node`/`Way`/`Relation`,
id, `node/1`-style `type/id`, `v{Version}`), or attributes (`key=value` splits at first `=` and requires key and
value to each contain the substring; otherwise key or value contains the term).

Tests (`FeatureFilterServiceTests`):

- Feature `id="cafe"`, tags `amenity=cafe, name="Corner Cafe"`; filters `[("poi","amenity=cafe",Dim), ("named","corner",Hide)]`
  → `IsHidden == true`, `IsDimmed == true`, `MatchingFilterIds == ["poi","named"]`.
- Feature `id="road"`, `highway=residential`; filters `[("non-buildings","building",Hide,inverse:true), ("disabled","highway",Dim,enabled:false)]`
  → `IsHidden == true`, `IsDimmed == false`, ids `["non-buildings"]`.
- No matching filter → `Assert.Same(FeatureFilterResult.Visible, result)`.
- `EvaluateAll([road, lake], [("hide-water","natural=water")])` → `results["road"].IsHidden == false`, `results["lake"].IsHidden == true`.

### 1.7 Validation models (`Models/ValidationIssue.cs`)

- `ValidationSeverity { Information, Warning, Error }` (0,1,2).
- `ValidationObjectType { Feature, Node, Way, Relation }` (0,1,2,3).
- `ValidationFixKind { RemoveTag, RemoveConsecutiveDuplicatePoints, ClosePolygon }` (0,1,2).
- `ValidationObjectReference` (sealed record): `(ValidationObjectType Type, string Id)`.
- `ValidationFixSuggestion` (sealed record): `(ValidationFixKind Kind, string Description, string? TagKey = null)`.
- `ValidationIssue` (sealed record): `(string RuleId, ValidationSeverity Severity, string Message, ValidationObjectReference Target, ValidationFixSuggestion? SuggestedFix = null)`.
- `ValidationContext` (sealed record, in `ValidationService.cs`): `(IReadOnlyList<MapFeature> Features, OsmDataset? OsmDataset = null)`.

Consumers: `ValidationService.Validate(context)` orders issues by `Severity` descending (`Error` first), then `RuleId`
ordinal, then `Target.Type`, then `Target.Id` ordinal. Feature-level issues use `Target.Type == Feature` with the
feature id; dataset-level issues use `Node`/`Way`/`Relation` with the **OSM id as string** (e.g., `"10"`).
Models are immutable value records; fix suggestions never mutate data (the UI/command layer applies them).

Tests (`ValidationServiceTests`):

- Feature tagged `bad=key` and `name=" "` → issues include
  `RuleId "tag.invalid-key"`, `Severity Error`, `SuggestedFix == new ValidationFixSuggestion(RemoveTag, "Remove the invalid tag.", "bad=key")`,
  and `RuleId "tag.empty-value"` with `SuggestedFix.TagKey == "name"`; the feature's attributes are unchanged.
- Line with 1 point → `geometry.insufficient-points`; line with consecutive duplicate → `geometry.consecutive-duplicate-points`
  with fix `RemoveConsecutiveDuplicatePoints`; unclosed bow-tie polygon → `geometry.unclosed-polygon` (fix `ClosePolygon`)
  and `geometry.self-intersection`.
- Dataset way id 10 with tags `building=yes`, unclosed and self-crossing → both issues target `Id "10"`.
- Relation id 7 with members `Node 1`, `Way 99`, `Way 99` → `relation.missing-member`, 3× `relation.invalid-multipolygon-role`,
  once `relation.duplicate-member`.
- When the same node exists in both `Features` (metadata `Node Id 42`) and `OsmDataset`, duplicate mirror issues are
  suppressed and the single `tag.empty-value` issue targets `ValidationObjectType.Node` (id `42`).

### 1.8 Tag presets (`Models/TagPreset.cs`)

Enums:

- `[Flags] TagPresetGeometry { None = 0, Point = 1, Line = 2, Area = 4, Any = Point | Line | Area = 7 }`.
  (Note `Any` is `7`, not `0`.)
- `TagPresetCategory { Road, Path, Building, Address, Place, Amenity, Shop, LandUse, Natural, PublicTransport, Custom }` (0..10).
- `TagPresetFieldKind { Text, Number, Choice, Checkbox }` (0..3).
- `TagPresetFieldImportance { Recommended, Optional }` (0,1).

Records:

- `TagPresetChoice(string Value, string Label)`.
- `TagPresetField(string Key, string Label, TagPresetFieldKind Kind, TagPresetFieldImportance Importance = Optional, IReadOnlyList<TagPresetChoice>? Choices = null)`.
- `TagPreset(string Id, string Name, TagPresetCategory Category, TagPresetGeometry Geometries, IReadOnlyDictionary<string,string> Tags, IReadOnlyList<TagPresetField> Fields, IReadOnlyList<string> SearchTerms, string? Icon = null, string? NameContext = null)`:
  computed `DisplayName => PresetNameLocalizer.GetName(Name, NameContext)` (localized name for the current UI language,
  falling back to English; depends on mutable global localization state, so compute on read and do not cache across
  language changes).
- `TagPresetGroup(string Key, string Name, string? Icon, IReadOnlyList<TagPresetGroup> Groups, IReadOnlyList<TagPreset> Items, string? NameContext = null)`:
  computed `DisplayName` as above.

`PresetToolbarButton` (sealed class, mutable): `string Id = Guid N`, `string? PresetId`, `string? GroupKey`,
`string Label = ""`, `string? Icon`; `Clone()` copies all five fields.

XML source mapping (implemented by `TagPresetXmlParser`, JOSM preset namespace `http://josm.openstreetmap.de/tagging-preset-1.0`):
- Preset id = `xml:{groupPath}/{name}` (or `xml:{name}` at root), de-duplicated with `#2`, `#3`, …; missing name → `"Untitled preset"`.
- `type` attribute tokens: `node` → Point; `way` → Line; `closedway` → Line|Area; `area`/`multipolygon` → Area;
  absent/blank → `Any`; unknown tokens ignored.
- `<key key= value=>`/`<tag k= v=>` → `Tags` (`TryAdd`, first wins). Other field elements: `combo`/`multiselect`/`multi_select` →
  Choice (+ choices from `<list_entry value display_value|short_description>` or `values`/`display_values` split by `,` for combo,
  `;` for multiselect, or custom `delimiter`); `check`/`checkbox` → Checkbox; others → Number if key contains `max`, `:lanes`,
  or equals `lanes|capacity|levels|height|width|length|population|ele`, else Text. Label = `text` ?? `title` ?? `description` ?? key.
- `Category`: derived from tags (first match in dictionary iteration order): `addr*` → Address; `highway` footway/cycleway/path/steps/
  bridleway/track/pedestrian → Path else Road; `building`/`place`/`amenity`/`shop`/`landuse`/`natural`; `public_transport|railway|aerialway|aeroway|waterway|route`
  → PublicTransport; fallback from group name keywords; else Custom.
- `SearchTerms`: `[name]` + for each tag `key`, `key=value`, `value` + for each field `key`, `label`.

Tests (`PresetToolbarServiceTests`, `PresetNameLocalizerTests`, `TagPresetCatalogTests`, `TagPresetXmlParserTests`):
toolbar buttons with `PresetId = "road.residential"` resolve to a single action whose label defaults to the preset name
("Residential Road") and `Tags["highway"] == "residential"`; `GroupKey = "Highways/Streets"` resolves to a group with 2
flattened items; unknown ids/group keys are skipped by `Resolve` and pruned by `RemoveUnresolvable` (returns whether the list
changed).

### 1.9 `SelectionService` (`Services/SelectionService.cs`)

- `event EventHandler? Changed` (synchronous, no payload; raised only when the selected set actually changes).
- `IReadOnlyCollection<MapFeature> Features` — live view of the internal `HashSet<MapFeature>` (reference identity; do not
  rely on order).
- `int Count`.
- `bool Set(IEnumerable<MapFeature> features)`: `next = features.Distinct()` (reference); `changed = next.Count != _features.Count || next.Any(f => !_features.Contains(f))`
  (set equality, order-insensitive). Always clears `IsSelected = false` on all old members, clears the set, sets
  `IsSelected = true` and adds each new one. Raises `Changed` iff `changed`; returns `changed`.
  Even when unchanged, flags are re-applied, and new features passed in are merged? No — the set is replaced by `next`;
  if set equal, membership is identical.
- `void Clear()` → `Set([])` (raises `Changed` if previously non-empty).

No direct unit tests. Threading: UI thread only. `IsSelected` on `MapFeature` is owned by this service; avoid setting it
elsewhere. `MapDocument.MarkClean`/`MarkSaved` clear `IsSelected` on all features without notifying `SelectionService`
(after `MarkClean`, `SelectionService.Features` can still contain features marked `IsSelected == false`; call `Clear()`
if UI state must match).

### 1.10 `MapLayerKind` (`Services/MapLayerKind.cs`)

`enum MapLayerKind { Raster = 0, Data = 1 }`. Used by settings-level map layers (`MapImageLayer.Kind`, default `Raster`)
to distinguish raster tile layers from vector data layers; `MapDataLayer` itself has no kind. Data layers are matched to
`MapDataLayer`s by source path then name (see `MapDataLayerSelectionService`).

---

## 2. Coordinate, projection and measurement services

### 2.1 `GeoConverter` (`Services/GeoConverter.cs`) — static, pure

Constants: `TileSize = 256`, `MaxLatitude = 85.05112878`, `MinZoom = 0`, `MaxZoom = 22`.

Formulas (Slippy / Web Mercator EPSG:3857, world pixel origin top-left, X east, Y south):

- `ClampLatitude(lat) = max(min(lat, 85.05112878), -85.05112878)`.
- `GetTileCount(zoom) = 1 << zoom` (`Int32`; `2^zoom`; defined for 0..22).
- `LatLonToTileXY(lat, lon, zoom)`:
  `n = 2^zoom`; `latRad = ClampLatitude(lat) * π / 180`;
  `tileX = floor((lon + 180) / 360 * n)`;
  `tileY = floor((1 - ln(tan(latRad) + 1/cos(latRad)) / π) / 2 * n)`.
  Longitude is **not** clamped (out-of-range input yields out-of-range tiles); no bounds clamp on result.
- `LatLonToPixelXY(lat, lon, zoom)`: `n = 2^zoom`; `world = 256 * n`;
  `px = (lon + 180) / 360 * world`;
  `py = (1 - ln(tan(latRad) + 1/cos(latRad)) / π) / 2 * world`; `latRad` uses clamped latitude.
- `GetMetersPerPixel(lat, zoom)`:
  `(2 * π * 6378137.0) * cos(ClampLatitude(lat) * π / 180) / (256 * 2^zoom)`.
  (Constant numerator `40075016.68557849`; at lat 0, zoom 0 ≈ `156543.033928`.)
- `PixelXYToLatLon(pixelX, pixelY, zoom)`: `world = 256 * 2^zoom`;
  `lon = pixelX / world * 360 - 180`;
  `nPi = π - 2π * pixelY / world`;
  `lat = (180 / π) * atan(sinh(nPi))`;
  returns `(Lat, Lon)` — note return tuple order is `(Lat, Lon)` while input is `(lat, lon)` and pixel is `(X, Y)`.

Tests (`GeoConverterTests`):

- `ClampLatitude(90) == 85.05112878`; `ClampLatitude(-90) == -85.05112878`; `ClampLatitude(12.5) == 12.5`.
- `GetTileCount`: zoom 0 → 1; 1 → 2; 4 → 16.
- `LatLonToTileXY(0, 0, 1) == (1, 1)`.
- `GetMetersPerPixel`: `(0, 0) ≈ 156543.03` (±0.01); `(60, 0) ≈ 156543.03 / 2` (±0.01); `(0, 18) ≈ 156543.03 / 2^18` (±1e-6).
- Round trip `(lat 1.3521, lon 103.8198, zoom 12)`: `LatLonToPixelXY` → `PixelXYToLatLon` returns lat/lon equal to 10 decimal places.

### 2.2 `ProjectionService` (`Services/ProjectionService.cs`) — static, wraps ProjNet

`sealed record ProjectionDefinition(string Id, string Name, string? WellKnownText = null)`.

Projection id constants (all lowercase):

| Constant | Value | Built-in definition name | WKT |
|---|---|---|---|
| `Wgs84Id` | `epsg:4326` | WGS 84 longitude/latitude (EPSG:4326) | null (ProjNet `GeographicCoordinateSystem.WGS84`) |
| `WebMercatorId` | `epsg:3857` | Web Mercator meters (EPSG:3857) | null (ProjNet `ProjectedCoordinateSystem.WebMercator`) |
| `Cgcs2000Id` | `epsg:4490` | CGCS2000 longitude/latitude (EPSG:4490) | `Cgcs2000GeographicWkt` |
| `Cgcs2000MercatorId` | `cgcs2000:mercator` | CGCS2000 Mercator meters | `Cgcs2000MercatorWkt` |
| `Jgd2011Id` | `epsg:6668` | JGD2011 longitude/latitude (EPSG:6668) | `Jgd2011GeographicWkt` |
| `Jgd2000Id` | `epsg:4612` | JGD2000 longitude/latitude (EPSG:4612) | `Jgd2000GeographicWkt` |
| `Etrs89Id` | `epsg:4258` | ETRS89 longitude/latitude (EPSG:4258) | `Etrs89GeographicWkt` |
| `Etrs89Utm32NId` | `epsg:25832` | ETRS89 / UTM zone 32N (EPSG:25832) | `Etrs89Utm32NWkt` |
| `Etrs89Utm33NId` | `epsg:25833` | ETRS89 / UTM zone 33N (EPSG:25833) | `Etrs89Utm33NWkt` |
| `CustomWktId` | `custom:wkt` | Custom WKT | supplied by caller (`CustomProjectionWkt`) |

`IReadOnlyList<ProjectionDefinition> GetDefinitions()` returns the ten entries above in table order.

`NormalizeProjectionId(string? projectionId)`:
- null/empty/whitespace → `epsg:4326`.
- Trim, then ordinal-ignore-case alias lookup; **unknown ids silently fall back to `epsg:4326`**.

Alias table (keys case-insensitive):

- `epsg:4326`: `wgs84`, `wgs 84`, `epsg4326`, `epsg:4326`
- `epsg:3857`: `webmercator`, `web mercator`, `epsg3857`, `epsg:3857`, `epsg900913`, `epsg:900913`, `epsg102100`, `epsg:102100`
- `epsg:4490`: `cgcs2000`, `epsg4490`, `epsg:4490`
- `cgcs2000:mercator`: `cgcs2000:mercator`
- `epsg:6668`: `jgd2011`, `epsg6668`, `epsg:6668`
- `epsg:4612`: `jgd2000`, `epsg4612`, `epsg:4612`
- `epsg:4258`: `etrs89`, `epsg4258`, `epsg:4258`
- `epsg:25832`: `etrs89utm32n`, `etrs89 / utm zone 32n`, `utm32n`, `epsg25832`, `epsg:25832`
- `epsg:25833`: `etrs89utm33n`, `etrs89 / utm zone 33n`, `utm33n`, `epsg25833`, `epsg:25833`
- `custom:wkt`: `custom`, `custom:wkt`

Transforms:

- `Func<double,double,GeoPoint> CreateImportTransform(SpatialImportOptions options)` → `CreateImportTransform(options.SourceProjectionId, options.CustomProjectionWkt)`.
  (`SpatialImportOptions` defaults: `SourceProjectionId = "epsg:4326"`, `CustomProjectionWkt = ""`, `MaxFeatures = 1_000_000`,
  `MaxCoordinates = 8_000_000`.)
- `Func<double,double,GeoPoint> CreateImportTransform(string? projectionId, string? customWkt = null)`:
  1. `normalizedId = NormalizeProjectionId(projectionId)`.
  2. If `normalizedId == epsg:4326`: returns `(x, y) => ValidatePoint(x, y)` (x = longitude, y = latitude).
  3. Else `transform = CreateCoordinateTransform(normalizedId, epsg:4326, sourceCustomWkt: customWkt)`; returns
     `(x, y) => ValidatePoint(result.X, result.Y)`.
- `Func<double,double,(double X, double Y)> CreateCoordinateTransform(string? sourceProjectionId, string? targetProjectionId, string? sourceCustomWkt = null, string? targetCustomWkt = null)`:
  1. Normalize both ids. If equal → identity `(x, y) => (x, y)` (no WKT parsing, no validation).
  2. Build source & target coordinate systems (below); create ProjNet transformation source→target; transform `[x, y]` → `(result[0], result[1])`.
- `GeoPoint ValidatePoint(double longitude, double latitude)`: constructs `GeoPoint(longitude, latitude)` and, if
  `!IsValid`, throws `InvalidDataException` with exact message:
  `"Spatial data contains coordinates outside the valid longitude/latitude range. Select the correct import projection and try again."`
- Coordinate-system creation:
  - `epsg:4326` → `GeographicCoordinateSystem.WGS84`.
  - `epsg:3857` → `ProjectedCoordinateSystem.WebMercator`.
  - `custom:wkt` → `customWkt?.Trim()`; other built-ins → their WKT from definitions.
  - Blank/missing WKT → `InvalidDataException("Enter a coordinate system WKT before using the custom projection.")`.
  - Parse failure → `InvalidDataException("The configured projection WKT could not be parsed.", inner)`.

Behavior notes: when `NormalizeProjectionId` maps an unknown id to WGS84, projected coordinates (e.g. metres) will
fail `ValidatePoint` on import with the range message. When `MapDisplayTransform` uses the identity fast path, no
validation occurs. Projected→WGS84 results are not range-checked; the display transform clamps them (§2.3).

Tests (`SpatialDataServiceTests`):

- `ProjectionService_Cgcs2000MercatorPresetCanTransformCoordinates`: `CreateImportTransform("cgcs2000:mercator")(0, 0)`
  → longitude 0, latitude 0 (±1e-10).
- `ProjectionService_Etrs89Utm33NTransformsBerlinCoordinate`: `CreateImportTransform("epsg:25833")(391779.26, 5820072.16)`
  → longitude ≈ `13.405` (3 dp), latitude ≈ `52.52` (2 dp).
- `ImportAsync_GeoJsonTransformsConfiguredProjectedCoordinates`: GeoJSON point with
  `x = 6378137 * 10° in rad`, `y = 6378137 * ln(tan(π/4 + 20°/2))` imported with `SourceProjectionId = "epsg:3857"`
  → point `(10, 20)` (±1e-6). (Spherical Web Mercator: `x = lon·π/180·R`, `y = ln(tan(π/4 + lat/2))·R`, `R = 6378137`.)
- Shapefile import tests repeat the Web Mercator case and EPSG:25832/25833 cases.

Authoritative WKT strings (copy verbatim; used for built-in definitions and for PROJ/WKT parsing in the port):

```text
Cgcs2000GeographicWkt:
GEOGCS["China Geodetic Coordinate System 2000",DATUM["China_2000",SPHEROID["CGCS2000",6378137,298.257222101]],PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433],AUTHORITY["EPSG","4490"]]
Cgcs2000MercatorWkt:
PROJCS["CGCS2000 / Mercator",GEOGCS["China Geodetic Coordinate System 2000",DATUM["China_2000",SPHEROID["CGCS2000",6378137,298.257222101]],PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433]],PROJECTION["Mercator_1SP"],PARAMETER["central_meridian",0],PARAMETER["scale_factor",1],PARAMETER["false_easting",0],PARAMETER["false_northing",0],UNIT["metre",1]]
Jgd2011GeographicWkt:
GEOGCS["JGD2011",DATUM["Japanese_Geodetic_Datum_2011",SPHEROID["GRS 1980",6378137,298.257222101]],PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433],AUTHORITY["EPSG","6668"]]
Jgd2000GeographicWkt:
GEOGCS["JGD2000",DATUM["Japanese_Geodetic_Datum_2000",SPHEROID["GRS 1980",6378137,298.257222101]],PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433],AUTHORITY["EPSG","4612"]]
Etrs89GeographicWkt:
GEOGCS["ETRS89",DATUM["European_Terrestrial_Reference_System_1989",SPHEROID["GRS 1980",6378137,298.257222101,AUTHORITY["EPSG","7019"]],AUTHORITY["EPSG","6258"]],PRIMEM["Greenwich",0,AUTHORITY["EPSG","8901"]],UNIT["degree",0.0174532925199433,AUTHORITY["EPSG","9122"]],AUTHORITY["EPSG","4258"]]
Etrs89Utm32NWkt:
PROJCS["ETRS89 / UTM zone 32N",GEOGCS["ETRS89",DATUM["European_Terrestrial_Reference_System_1989",SPHEROID["GRS 1980",6378137,298.257222101,AUTHORITY["EPSG","7019"]],TOWGS84[0,0,0,0,0,0,0],AUTHORITY["EPSG","6258"]],PRIMEM["Greenwich",0,AUTHORITY["EPSG","8901"]],UNIT["degree",0.0174532925199433,AUTHORITY["EPSG","9122"]],AUTHORITY["EPSG","4258"]],PROJECTION["Transverse_Mercator"],PARAMETER["latitude_of_origin",0],PARAMETER["central_meridian",9],PARAMETER["scale_factor",0.9996],PARAMETER["false_easting",500000],PARAMETER["false_northing",0],UNIT["metre",1,AUTHORITY["EPSG","9001"]],AXIS["Easting",EAST],AXIS["Northing",NORTH],AUTHORITY["EPSG","25832"]]
Etrs89Utm33NWkt:
PROJCS["ETRS89 / UTM zone 33N",GEOGCS["ETRS89",DATUM["European_Terrestrial_Reference_System_1989",SPHEROID["GRS 1980",6378137,298.257222101,AUTHORITY["EPSG","7019"]],TOWGS84[0,0,0,0,0,0,0],AUTHORITY["EPSG","6258"]],PRIMEM["Greenwich",0,AUTHORITY["EPSG","8901"]],UNIT["degree",0.0174532925199433,AUTHORITY["EPSG","9122"]],AUTHORITY["EPSG","4258"]],PROJECTION["Transverse_Mercator"],PARAMETER["latitude_of_origin",0],PARAMETER["central_meridian",15],PARAMETER["scale_factor",0.9996],PARAMETER["false_easting",500000],PARAMETER["false_northing",0],UNIT["metre",1,AUTHORITY["EPSG","9001"]],AXIS["Easting",EAST],AXIS["Northing",NORTH],AUTHORITY["EPSG","25833"]]
```

### 2.3 `MapDisplayTransform` (`Services/MapDisplayTransform.cs`)

`MapDisplayAlignmentOptions` (sealed class, init-only): `string ProjectionId = "epsg:4326"`, `string CustomProjectionWkt = ""`,
`double OffsetX = 0`, `double OffsetY = 0`.

`MapDisplayTransform` (sealed class):

- `static readonly MapDisplayTransform Identity` — identity pair `(p) => p` for both directions (no validation/clamping).
- Private constructor taking `Func<GeoPoint, GeoPoint> documentToDisplay` and `displayToDocument`.
- `GeoPoint DocumentToDisplay(GeoPoint point)`; `GeoPoint DisplayToDocument(GeoPoint point)`.
- `static MapDisplayTransform Create(MapDisplayAlignmentOptions? options)`:
  - `options == null` or `IsIdentity(options)` → returns `Identity`.
    `IsIdentity`: `NormalizeProjectionId(options.ProjectionId) == "epsg:4326" && |OffsetX| < double.Epsilon && |OffsetY| < double.Epsilon`
    (i.e. offsets exactly 0; an unknown projection id normalizes to WGS84 and with zero offsets yields Identity).
  - `projectionId = NormalizeProjectionId(options.ProjectionId)`; `customWkt = (options.CustomProjectionWkt ?? "").Trim()`.
  - `fromWgs84 = CreateCoordinateTransform("epsg:4326", projectionId, targetCustomWkt: customWkt)`
    (WGS84 → projected CRS; identity when projectionId is WGS84).
  - `toWgs84 = CreateCoordinateTransform(projectionId, "epsg:4326", sourceCustomWkt: customWkt)`.
  - DocumentToDisplay: if `!point.IsValid` return `point` unchanged;
    `projected = fromWgs84(point.Longitude, point.Latitude)`;
    `display = toWgs84(projected.X + OffsetX, projected.Y + OffsetY)`;
    return `ClampDisplayPoint(display.X, display.Y)`.
  - DisplayToDocument: if `!input.IsValid` return `input` unchanged;
    `projected = fromWgs84(point.Longitude, point.Latitude)`;
    `document = toWgs84(projected.X - OffsetX, projected.Y - OffsetY)`;
    return `ClampDisplayPoint(document.X, document.Y)`.
  - Offsets are in the projected CRS's linear units (metres) when the projection is projected; when the projection is
    WGS84 the CRS is degrees, so offsets are degrees. Output of both directions is clamped WGS84.
  - `ClampDisplayPoint(lon, lat)`: if either is non-finite → `GeoPoint(NaN, NaN)`; else
    `GeoPoint(clamp(lon, -180, 180), GeoConverter.ClampLatitude(lat))` (latitude clamped to ±85.05112878).
- Usage in viewport math (`VectorMapInteraction.GeoViewportProjection`): `GeoToScreen(point)` maps
  `display = DocumentToDisplay(point)`, then `LatLonToPixelXY(display.Latitude, display.Longitude, zoom)` and adds
  `halfViewport - centerPixel + panOffset`; `ScreenToGeo` reverses pixels→lat/lon then `DisplayToDocument`.
  `MapDisplayTransform.Identity` is the default when no transform is supplied.

Tests:

- `SpatialDataServiceTests.MapDisplayTransform_AppliesMetricOffsetReversibly`: options `ProjectionId = "epsg:25833"`,
  `OffsetX = 25`, `OffsetY = -15`; document point `(13.405, 52.52)` → displayed longitude differs by more than 1e-8
  from 13.405; `DisplayToDocument(DocumentToDisplay(p))` restores lon/lat to 1e-6.
- `VectorMapInteractionTests.DisplayTransform_OffsetsScreenPositionWithoutChangingDocumentPoint`: WGS84, offsets `(1, -2)`,
  doc point `(10, 20)`, center lat 20 / lon 10, zoom 8, viewport 800×600 → round trip restores to 1e-8; screen point is
  right of and below the viewport center.
- `VectorMapInteractionTests.HitTest_UsesDisplayTransform`: WGS84, `OffsetX = 1`; screen computed via `GeoToScreen`
  hits the point feature.

### 2.4 `TileRenderLayout` (`Services/TileRenderLayout.cs`) — static

Types: `readonly record struct TilePlacement(double Left, double Top, double Width, double Height)`;
`readonly record struct TileRange(int StartX, int EndX, int StartY, int EndY)` (inclusive bounds).

- `IEnumerable<(int X, int Y, double Distance)> EnumerateRequestsByDistance(TileRange range, double centerPixelX, double centerPixelY)`:
  builds a list iterating `tileY = StartY..EndY` outer, `tileX = StartX..EndX` inner; tile center =
  `((tileX + 0.5) * 256, (tileY + 0.5) * 256)`; `Distance = (tileCenterX - centerPixelX)^2 + (tileCenterY - centerPixelY)^2`;
  returns the list ordered ascending by `Distance` (stable: ties keep row-major order). Materialized list (not lazy).
- `bool Contains(TileRange range, int tileX, int tileY)`: inclusive both axes.
- `TilePlacement GetTilePlacement(int tileX, int tileY, double centerPixelX, double centerPixelY, double viewportWidth, double viewportHeight)`:
  `Left = tileX * 256 - centerPixelX + viewportWidth / 2`; `Top = tileY * 256 - centerPixelY + viewportHeight / 2`;
  `Width = Height = 256`.
- `TilePlacement GetTilePlacement(int tileX, int tileY, int tileZoom, int renderZoom, double centerPixelX, double centerPixelY, double viewportWidth, double viewportHeight)`:
  `zoomDelta = max(0, renderZoom - tileZoom)`; `scale = 1 << zoomDelta`; `tileSize = 256 * scale`;
  `Left = tileX * tileSize - centerPixelX + viewportWidth / 2`; `Top = tileY * tileSize - centerPixelY + viewportHeight / 2`;
  `Width = Height = tileSize`. `centerPixelX/Y` are in render-zoom world pixels. If `renderZoom < tileZoom`, scale is 1.
- `TileRange GetVisibleTileRange(double centerPixelX, double centerPixelY, double viewportWidth, double viewportHeight, int zoom, int tileBuffer)`:
  `margin = max(0, tileBuffer) * 256`;
  `startX = floor((cx - vw/2 - margin) / 256)`; `endX = floor((cx + vw/2 + margin) / 256)`;
  `startY = floor((cy - vh/2 - margin) / 256)`; `endY = floor((cy + vh/2 + margin) / 256)`;
  `maxTile = 2^zoom - 1`; each of the four clamped to `[0, maxTile]`.
- `double SnapToDevicePixel(double value, double dpiScale)`: normalize scale to 1.0 if not finite or ≤ 0;
  `Round(value * scale, AwayFromZero) / scale`.
- `double GetViewportCoverage(IEnumerable<TilePlacement> placements, double viewportWidth, double viewportHeight)`:
  1. Return 0 if width/height ≤ 0 or non-finite.
  2. Clip each placement to rect `(0, 0, vw, vh)`: non-positive/non-finite placement → empty; result
     `(max(Left,0), max(Top,0), min(Left+W,vw), min(Top+H,vh))`; keep only rects with `Right > Left && Bottom > Top`.
  3. If none → 0.
  4. Collect all clipped rect `Left`/`Right` edges, distinct, sorted ascending (`xEdges`).
  5. For each slab `[xEdges[i], xEdges[i+1]]` with width > 0: collect `(Top, Bottom)` of clipped rects with
     `rect.Left < right && rect.Right > left`, sort by Top; merge intervals (`top <= currentBottom` ⇒ extend
     `currentBottom = max(currentBottom, bottom)`, touching intervals merge); sum covered y length.
  6. `coveredArea += width * coveredY`; return `clamp(coveredArea / (vw * vh), 0, 1)`.

Tests (`TileRenderLayoutTests`):

- `EnumerateRequestsByDistance`: range X 0..2, Y 0..0, center `(384, 128)` → X order `[1, 0, 2]`, first distance `0`.
- `Contains(TileRange(2,5,3,6))`: `(2,4)` true, `(5,4)` true, `(1,4)` false, `(2,7)` false.
- `GetTilePlacement` adjacent tiles: `first.Left + first.Width == right.Left` and `first.Top + first.Height == below.Top`
  to 10 dp for `(3,4)/(4,4)/(3,5)`, center `(123.37, 456.61)`, viewport `1023.5×767.25`.
- `GetTilePlacement(0, 0, 0.3, 0.3, 512, 512)` → Left/Top `255.7`, Width/Height `256`.
- Zoom overload `(tileX:1, tileY:1, tileZoom:1, renderZoom:3, center 1024,1024, viewport 512×512)` → Left/Top `256`,
  Width/Height `1024` (scale 4).
- `GetVisibleTileRange(128, 128, 1920, 1080, zoom: 0, tileBuffer: 1)` → all four bounds `0`.
- `SnapToDevicePixel(10.33, 1.25)` → `10.4` (10 dp) (`10.33 * 1.25 = 12.9125 → 13 → 10.4`).
- `GetViewportCoverage([(0,0,100,100), (50,0,100,100)], 200, 100)` → `0.75`.
- `GetViewportCoverage([(100,100,256,256)], 1024, 768)` → `256*256/(1024*768) ≈ 0.08333` (in `[0.08, 0.09]`).

### 2.5 `LocalMetricFrame` (`Services/LocalMetricFrame.cs`) — **[internal]**, static factory

Types: `readonly record struct LocalPoint(double X, double Y)` (X east metres, Y north metres — internal);
`readonly record struct LocalMetricFrame(GeoPoint Origin, double MetersPerDegreeLongitude, double MetersPerDegreeLatitude)`
(internal).

- `const double EarthRadiusMeters = 6378137.0` (WGS84 semi-major; **different** from `GeoMeasurement.EarthRadiusMeters`).
- `static LocalMetricFrame Create(GeoPoint origin)`:
  `latRad = ClampLatitude(origin.Latitude) * π / 180`;
  `MetersPerDegreeLatitude = 6378137 * π / 180` (= `111319.49079327358` constant);
  `MetersPerDegreeLongitude = MetersPerDegreeLatitude * cos(latRad)`.
- `LocalPoint Project(GeoPoint p)`: `((p.Lon - Origin.Lon) * MPerDegLon, (p.Lat - Origin.Lat) * MPerDegLat)`.
- `GeoPoint Unproject(LocalPoint p)`:
  `lonOffset = |MPerDegLon| <= double.Epsilon ? 0 : p.X / MPerDegLon`;
  `GeoPoint(clamp(Origin.Lon + lonOffset, -180, 180), ClampLatitude(Origin.Lat + p.Y / MPerDegLat))`.
- `LocalPoint GetDelta(GeoPoint start, GeoPoint end)`: `((end.Lon - start.Lon) * MPerDegLon, (end.Lat - start.Lat) * MPerDegLat)`.

Accuracy: equirectangular, longitude scale fixed at origin latitude — intended for geometry spanning a few km.
Consumers: `MapEditService` (rotate, orthogonalize, meters ↔ degrees conversion via the same radius), `GeometryAlignService`,
`BuildingRectangleService`, `BezierPenPath`, `MainWindow.BuildingTool`. The scale is the identical formula used by
`MapEditService.GetMeterOffsets` (`latOffset = north / R * 180/π`; `lonOffset = east / (R cos(latRad)) * 180/π`).

Tests (via consumers, e.g., `MapEditServiceTests`): `MovePartsByMeters` with `(east: 2, north: 2, referenceLatitude: 0)`
on `(0, 0)` → `(0.0000179663057, 0.0000179663057)` (10 dp); `RotateParts` 90° around `(0,0)` maps `(1,0)` → `(0,1)` and
`(0,1)` → `(-1,0)`; at `(12, 70)` rotating `(12.001, 70)` by 90° gives latitude `70 + 0.001 * cos(70°)` (10 dp).

### 2.6 `GeoMeasurement` (`Services/GeoMeasurement.cs`) — static, pure

`const double EarthRadiusMeters = 6_371_008.8` (mean Earth radius, IUGG; **not** 6378137).

- `double DistanceMeters(GeoPoint a, GeoPoint b)` — haversine:
  `latA = rad(a.Lat)`, `latB = rad(b.Lat)`;
  `sLat = sin((latB - latA) / 2)`, `sLon = sin(rad(b.Lon - a.Lon) / 2)`;
  `h = sLat² + cos(latA) * cos(latB) * sLon²`;
  return `2 * R * asin(sqrt(min(1, h)))`.
- `double BearingDegrees(GeoPoint from, GeoPoint to)` — initial bearing, 0 = north, 90 = east:
  `y = sin(Δlon) * cos(latTo)`; `x = cos(latFrom) * sin(latTo) - sin(latFrom) * cos(latTo) * cos(Δlon)`;
  `deg = atan2(y, x) * 180 / π`; return `(deg + 360) mod 360`.
- `double LengthMeters(IReadOnlyList<GeoPoint> points)`: sum of `DistanceMeters(points[i-1], points[i])` for i = 1..n-1;
  0 for 0/1 points; null → `ArgumentNullException`.
- `double AreaSquareMeters(IReadOnlyList<GeoPoint> ring)` — spherical excess (Chamberlain & Duquette), ring may be open
  or closed and either winding; antimeridian-crossing rings are not handled:
  `count = (ring.Count > 1 && ring[0] == ring[^1]) ? ring.Count - 1 : ring.Count`;
  if `count < 3 || ring[0..count).Distinct().Count() < 3` → 0;
  `sum = Σ_{i=0..count-1} rad(ring[(i+1) % count].Lon - ring[(i+count-1) % count].Lon) * sin(rad(ring[i].Lat))`;
  return `|sum| * R² / 2`.
  (Distinct uses GeoPoint equality; a ring with <3 distinct vertices yields 0.)
- `string FormatLength(double meters, IFormatProvider? provider = null)` — provider defaults to current culture:
  - if `Round(meters, 1, AwayFromZero) < 100` → `"{meters:F1} m"` (e.g. `"0.0 m"`, `"12.3 m"`);
  - else if `Round(meters, 0, AwayFromZero) < 1000` → `"{meters:F0} m"`;
  - else → `"{meters / 1000.0:F2} km"`.
  Threshold checks use the rounded value so `"100.0 m"` and `"1000 m"` never appear.
- `string FormatArea(double squareMeters, IFormatProvider? provider = null)`:
  - if `Round(squareMeters, 0, AwayFromZero) < 10_000` → `"{squareMeters:F0} m²"`;
  - else if `squareMeters < 1_000_000` → `"{squareMeters / 10_000.0:F2} ha"`;
  - else → `"{squareMeters / 1_000_000.0:F2} km²"`.

Tests (`GeoMeasurementTests`, invariant culture unless noted):

- `DistanceMeters((0,0),(0,1)) == R * π/180` (±1e-6) and ≈ `111195` (±1.0); symmetric to 1e-9; identical points → 0.
- Along a parallel: `DistanceMeters((0,0),(1,0))` vs `(0,60)-(1,60)` → north ≈ equator / 2 (±100 m).
- `BearingDegrees` from `(0,0)`: to `(1,0)` → 90; `(0,1)` → 0; `(0,-1)` → 180; `(-1,0)` → 270 (±1e-9).
- `LengthMeters([(10,50),(10.001,50),(10.001,50.001)])` = sum of 2 segments (±1e-9); 1 point → 0; empty → 0.
- `AreaSquareMeters` of a 100 m square centered at lon 10, lat 0 and lat 50 → `10_000` (±100); closed vs open (first 4 points)
  vs reversed ring equal to 1e-6; `[a,b]`, `[a,b,a,b]`, `[]` → 0.
- `FormatLength` (invariant): `0.0 → "0.0 m"`, `12.34 → "12.3 m"`, `99.96 → "100 m"`, `123.4 → "123 m"`,
  `999.6 → "1.00 km"`, `1234.0 → "1.23 km"`, `12_345_678 → "12345.68 km"`.
- `FormatArea` (invariant): `0 → "0 m²"`, `123.4 → "123 m²"`, `9999.4 → "9999 m²"`, `12345 → "1.23 ha"`,
  `999999 → "100.00 ha"`, `1_234_567 → "1.23 km²"`.
- Culture: `de-DE` → `FormatLength(12.34) == "12,3 m"`, `FormatArea(1_234_567) == "1,23 km²"`.

Related aggregate (`FeatureMeasurementService.Measure`, used by the Measurement tool; `sealed record FeatureMeasurement(int FeatureCount, int VertexCount, double LengthMeters, double AreaSquareMeters)`):
- Per feature: `FeatureCount++`; `VertexCount += Σ parts (count > 2 && first == last ? count - 1 : count)`.
- `LineString`: `LengthMeters += Σ GeoMeasurement.LengthMeters(part)`.
- `Polygon`: `LengthMeters += Σ PerimeterMeters(part)` where a closing segment `Distance(last, first)` is added when the
  ring is open; `AreaSquareMeters += max(0, Σ sign_i * AreaSquareMeters(ring_i))` with sign `+1` for index `< holesStartAt`,
  `-1` after; `holesStartAt = int.MaxValue` when `feature.Osm?.PrimitiveType == Relation` (all parts outer), else `1`
  (part 0 outer, later parts holes).
- Tests: point + 3-point line + polygon (100 m outer square, 20 m hole square) → `(3, 12, lineLen + outerPerim + innerPerim, 9600 ± 100)`;
  open polygon ring → `VertexCount 4`, length `400 ± 1` (closing segment added); outer 20 m + inner 100 m → area clamped 0;
  empty input → `(0, 0, 0, 0)`.

### 2.7 `MapCoordDisplay` / `IMapCoordDisplay` (`Services/MapCoordDisplay.cs`, `IMapCoordDisplay.cs`)

WPF widget + interface (interface comment notes it is reserved and not called anywhere in the current app; no unit tests).

`IMapCoordDisplay : IDisposable`: `void Update(GeoPoint location)`, `void Clear()`, `void AttachTo(FrameworkElement parent)`,
`void Detach()`, `bool IsVisible { get; set; }`.

`MapCoordDisplay` (sealed, implements `IMapCoordDisplay`):

- UI: `Border` container (`Height 26`, `Padding 8,0,8,0`, top border thickness 1 transparent, transparent background,
  initially `Visibility.Collapsed`) hosting a `TextBlock` (`FontSize 11`, `FontFamily "Consolas"`, vertically centered).
  Port to AppKit: an `NSView`/`NSTextField` strip 26 pt high with 8 pt horizontal padding, 11 pt monospaced font,
  1 pt top separator, hidden until `Update`.
- `IsVisible`: maps to `Visible`/`Collapsed`; `Update(location)`: sets text from `FormatCoordinates(location)` and makes visible;
  `Clear()`: text `""`, hides; `Dispose()`: idempotent, calls `Detach()`.
- `AttachTo(parent)`: no-op if already attached to same parent; otherwise `Detach()`, store parent;
  `Panel` → append container to `Children`; `ContentControl` → `Content = container`; `Decorator` → `Child = container`;
  other element types are stored but not attached.
- `Detach()`: removes/clears content/child depending on parent type, then clears stored parent.
- `FormatCoordinates(GeoPoint location)` (private static), exact output:
  - `latDir = Latitude >= 0 ? 'N' : 'S'` (`-0.0` counts as N); `lonDir = Longitude >= 0 ? 'E' : 'W'`;
    `lat = |Latitude|`, `lon = |Longitude|`.
  - If `lat >= 1.0` (note: only latitude is tested):
    `latDeg = (int)lat`; `latMin = (int)((lat - latDeg) * 60)`; `latSec = (lat - latDeg - latMin / 60.0) * 3600`;
    same for lon; output
    `"{latDeg:00}°{latMin:00}′{latSec:00.0}″{latDir}  {lonDeg:000}°{lonMin:00}′{lonSec:00.0}″{lonDir}"`
    (two spaces between latitude and longitude; degrees-width 2 for latitude, 3 for longitude; minutes width 2;
    seconds width `00.0`; truncation toward zero for degrees/minutes; seconds rounded to 1 dp without carry — e.g.
    59.96″ formats as `60.0″`).
    Derived example: `(lon 103.8198, lat 1.3521)` → `01°21′07.6″N  103°49′11.3″E`.
  - Else (lat < 1): `"Lat: {lat:F6}°{latDir}  Lon: {lon:F6}°{lonDir}"` (two spaces; six decimals, e.g.
    `(103.8198, 0.5)` → `Lat: 0.500000°N  Lon: 103.819800°E`).
  - Formatting uses the current culture for numeric formatting (no invariant provider passed); locale with comma decimal
    separator yields commas in seconds/decimals. Port with the app's current locale or force invariant to match visual
    expectations. UI-thread only.

---

## 3. Editing core

### 3.1 `EditorSession` (`Services/EditorSession.cs`)

`enum DraftCompletion { Line, ClosedRing, SinglePoint }`:
- `Line`: keep open line; drafts with < 2 vertices are discarded.
- `ClosedRing`: close ring → polygon; needs 3 distinct vertices.
- `SinglePoint`: like Line, but a 1-vertex draft becomes a Point feature (JOSM behavior).

`EditorSession` (sealed class):

- Constructor: `Dataset = new MapEditDataset()` (Document null); `CommandStack = new EditCommandStack(Dataset)`.
- `MapEditDataset Dataset { get; }`; `EditCommandStack CommandStack { get; }`; `MapDocument? Document => Dataset.Document`;
  `MapFeature? DraftLine { get; private set; }`; `bool HasDraftLine => DraftLine is not null`.
- `void ReplaceDocument(MapDocument? document)`:
  `CancelDraftLine(); Dataset.ReplaceDocument(document); CommandStack.Clear();`
  (cancels draft against the old document first; clears undo/redo history).
- `MapDocument EnsureDocument()` → `Dataset.EnsureDocument()`; `bool Execute(IEditCommand)` / `Undo()` / `Redo()` delegate
  to the command stack and return its result.
- `bool AddDraftLinePoint(GeoPoint point)`:
  - `!point.IsValid` → false.
  - If no draft: `DraftLine = new MapFeature { GeometryType = LineString, Parts = [[]] }`; `Dataset.AddFeature(DraftLine, markDirty: false)`
    (appends to `ActiveDataLayer.Features`; increments `Revision`; does not dirty the layer).
  - Then `Dataset.AppendPoint(DraftLine, 0, point, markDirty: false).HasValue` (also invalidates feature geometry,
    layer/document spatial index, increments `Revision`).
- `MapFeature? FinishDraftLine(DraftCompletion completion = Line)`:
  1. No draft → null.
  2. Detach `completedLine = DraftLine; DraftLine = null`.
  3. `insertionIndex = Dataset.IndexOf(completedLine)`; `Dataset.RemoveFeature(completedLine, markDirty: false)` (increments Revision;
     invalidates indexes).
  4. `Parts.Count == 0` → null. `points = Parts[0]`.
  5. Switch:
     - `SinglePoint` with `points.Count == 1`: `GeometryType = Point` (no geometry invalidation needed).
     - `ClosedRing`: if `points.Distinct().Count() < 3` → null (draft discarded); if `points[0] != points[^1]` append a copy
       of `points[0]`; `GeometryType = Polygon`; `InvalidateGeometry()`.
     - default (`Line`, or `SinglePoint` with 0 or ≥2 points): if `points.Count < 2` → null; geometry stays `LineString`.
  6. `Execute(new AddFeatureCommand(completedLine, insertionIndex >= 0 ? insertionIndex : null))`;
     return `completedLine` if executed else null. (Command captures pre-dirty state, inserts at original index, marks dirty,
     pushes onto history; undo removes it and restores dirty flags and Revision is incremented on both add/remove.)
- `bool RemoveLastDraftLinePoint()`: false if no draft / no parts / empty part 0; else removes last point of part 0 with
  `markDirty: false`. The draft feature stays in the document (possibly with an empty part) and `HasDraftLine` stays true.
- `bool CancelDraftLine()`: false if no draft; clears `DraftLine`, `Dataset.RemoveFeature(draft, markDirty: false)`; returns true.

Tests (`MapEditServiceTests`, `MapDataLayerSelectionServiceTests`):

- `FinishDraftLine_CommitsUndoableLineFeature`: after `MarkClean` + `ReplaceDocument`, adding `(1,1)` and `(2,2)` returns true
  and `document.IsDirty == false`; `FinishDraftLine()` returns a feature, `IsDirty == true`, single feature; `Undo()` → no features,
  `IsDirty == false`.
- `FinishDraftLine_ClosedRingCreatesPolygonAndClosesIt`: points `(0,0),(1,0),(1,1)` + `ClosedRing` → polygon, `Parts[0].Count == 4`,
  last == first.
- `FinishDraftLine_ClosedRingNeedsThreeDistinctVertices`: 2 points `(0,0),(1,0)` → null, `HasDraftLine == false`, document features empty.
- `FinishDraftLine_SinglePointKeepsLoneVertexAsPointFeature`: fresh session → null; one point `(3,4)` → `Point` geometry with
  `[[(3,4)]]`; undo → empty.
- `FinishDraftLine_LineDiscardsSingleVertex`: one point + default `Line` → null, features empty.
- `RemoveLastDraftLinePoint_PopsVertexWithoutEndingDraft`: two points → remove last → draft part `[(0,0)]`, still has draft;
  remove again true; third call false.
- `MapDataLayerSelectionServiceTests.SelectPrimaryDataLayer_RoutesNewFeaturesAndDraftLinesToPathMatch`: after selecting a data
  layer as active and `ReplaceDocument(document)`, `AddFeatureCommand(node)`, `AddFeaturesCommand([pasted])`, and a draft line
  all land in the selected layer in order `[node, pasted, line]`; first layer stays empty.

### 3.2 `MapEditDataset` (`Services/MapEditDataset.cs`)

Records:
- `readonly record struct FeaturePlacement(MapFeature Feature, int Index, MapDataLayer? Layer = null)`.
- `readonly record struct FeatureHiddenState(MapFeature Feature, bool IsHidden)`.
- `sealed record MapDirtyState(IReadOnlyDictionary<MapDataLayer, bool> Layers)` (dictionary keyed by layer reference).

`MapEditDataset` (sealed class):

- Constructor `MapEditDataset(MapDocument? document = null)`; `MapDocument? Document { get; private set; }`;
  `ReplaceDocument(document)`; `EnsureDocument()` creates `new MapDocument()` if null and returns it.
- `bool Contains(MapFeature feature)` → `GetLayer(feature) is not null`; `int IndexOf(MapFeature feature)` → index in owning
  layer or -1; `MapDataLayer? GetLayer(MapFeature feature)` → `Document?.FindDataLayer(feature)` (reference equality).
- `bool AddFeature(MapFeature feature, int? index = null, bool markDirty = true)`:
  `document = EnsureDocument()`; `layer = document.ActiveDataLayer`; if already present in any layer → false;
  `insertIndex = clamp(index ?? layer.Features.Count, 0, layer.Features.Count)`; insert; `MarkFeatureSetChanged`:
  `layer.InvalidateSpatialIndex()`, `document.InvalidateSpatialIndex()`, `document.MarkContentChanged()` (Revision++),
  if `markDirty` → `layer.IsDirty = true`. Returns true.
- `bool RemoveFeature(MapFeature feature, bool markDirty = true)`: null document or not found → false; removes from its layer;
  `MarkFeatureSetChanged` for that layer; true.
- `IReadOnlyList<FeaturePlacement> RemoveFeatures(IEnumerable<MapFeature> features, bool markDirty = true)`:
  - null document → `[]`.
  - `placements` = distinct input features mapped to `(feature, layer?.Features.IndexOf(feature) ?? -1, layer)`, filtered
    `Index >= 0`, ordered by `Layer.Id` (ordinal) then `Index`.
  - none → `[]`.
  - For each layer group (by layer reference): remove at indexes in **descending** order; `layer.InvalidateSpatialIndex()`.
  - `document.InvalidateSpatialIndex()`; `MarkLayersChanged(layers, markDirty)`: `document.MarkContentChanged()` always;
    if `markDirty`, set `IsDirty = true` on each distinct involved layer.
  - Returns the placements in the sorted order (used by undo to restore exact indexes).
- `void RestoreFeatures(IEnumerable<FeaturePlacement> placements, bool markDirty = true)`:
  EnsureDocument; iterate placements ordered by `Index` ascending; skip if feature already in document; layer =
  `placement.Layer ?? document.ActiveDataLayer`; `index = clamp(placement.Index, 0, layer.Features.Count)`; insert;
  `layer.InvalidateSpatialIndex()`; collect layers. If any restored: `document.InvalidateSpatialIndex()`;
  `MarkLayersChanged(restoredLayers, markDirty)`. (Cross-layer restore works; ascending index order preserves per-layer order.)
- `bool SetFeatureHidden(MapFeature feature, bool isHidden, bool markDirty = false)`:
  false if not contained or already equal; else set `feature.IsHidden`; `MarkContentChanged(feature, markDirty)`
  (Revision++ always; layer dirty only if `markDirty` — **default false**, so hiding does not dirty by default);
  return true. Does not invalidate the spatial index.
- `int? AppendPoint(MapFeature feature, int partIndex, GeoPoint point, bool markDirty = true)`:
  invalid if `!Contains`, `partIndex < 0`, or `partIndex >= Parts.Count` → null; appends to `Parts[partIndex]`;
  `MarkGeometryChanged`: `feature.InvalidateGeometry()`, owning layer & document `InvalidateSpatialIndex()`,
  `document.MarkContentChanged()`, layer dirty if `markDirty`; returns new point index. Does **not** validate `point.IsValid`.
- `bool RemovePointAt(MapFeature feature, int partIndex, int pointIndex, bool markDirty = true)`: validates contains/part/point
  indexes; `RemoveAt`; `MarkGeometryChanged`; true.
- `bool ReplaceParts(MapFeature feature, IEnumerable<List<GeoPoint>> parts, bool markDirty = true)`:
  false if not contained; `Parts.Clear()`; add `parts.Select(p => p.ToList())` (defensive copies); `MarkGeometryChanged`; true.
- `MapDirtyState CaptureDirtyState()`: dictionary of every layer in `Document.DataLayers` → `IsDirty` (empty if Document null).
- `void RestoreDirty(MapDirtyState? state)`: null → no-op; sets each captured layer's `IsDirty` to its captured value.
- `void MarkContentChanged(bool markDirty = true)`: null document → no-op; `Document.MarkContentChanged()`; if markDirty →
  `ActiveDataLayer.IsDirty = true`.
- `void MarkContentChanged(MapFeature feature, bool markDirty = true)`: null document → no-op; find owning layer;
  `Document.MarkContentChanged()`; if markDirty && layer != null → layer dirty.
- `void MarkContentChanged(IEnumerable<MapFeature> features, bool markDirty = true)`: map features to layers (nulls allowed),
  `MarkLayersChanged`: null document → no-op; Revision++ always; if markDirty mark distinct non-null layers dirty.

Notes: `Revision` increments on **every** feature-set/geometry/mark-content mutation regardless of `markDirty`; `markDirty`
only controls `IsDirty`. Index invalidation happens even for `markDirty: false`. Feature identity is reference-based.

Command stack contract (`Services/EditCommandStack.cs`, `Services/EditCommands.cs` — supporting):
- `interface IEditCommand { string Description; bool Execute(MapEditDataset); void Undo(MapEditDataset); }`.
- `EditCommandStack(MapEditDataset)`; `Changed` event; `CanUndo/CanRedo`; `UndoDescription`/`RedoDescription`;
  `HistoryPosition` (0..Count); `History` → entries `(Position = index+1, Description, IsApplied = index < position)`;
  `Execute(cmd)`: false result → not recorded, returns false; else truncates redo branch, appends, `position++`, raises `Changed`.
  `Undo()`: last applied → `Undo`, `position--`, `Changed`. `Redo()`: calls `Execute` on next entry; if it returns false, raises
  `Changed` and returns false **without** advancing position (entry stays). `MoveToHistoryPosition(target)`: validates
  `0 <= target <= History.Count` else `ArgumentOutOfRangeException`; loops Undo/Redo; returns false if a step fails.
  `Clear()`: if history empty → no event; else clears, position 0, event.
- `AddFeatureCommand(MapFeature feature, int? index = null)` (`Description = "Add feature"`): Execute captures dirty state and
  `AddFeature(feature, index)`; Undo saves current index into `_index`, removes feature, restores dirty state (so redo re-inserts
  at the same place).
- `AddFeaturesCommand(IEnumerable<MapFeature>, int? index = null)` (`"Add features"`): places conceptually at
  `startIndex = clamp(index ?? document.Features.Count, 0, count)` + offset; adds in ascending index order, records actual
  placements (layer-aware); returns false and restores dirty state if nothing added. Undo removes added features and restores dirty.
- `RemoveFeaturesCommand(features)` (`"Remove features"`): Execute requires non-null Document; captures dirty state;
  `RemoveFeatures`; returns `placements.Count > 0`. Undo `RestoreFeatures` + `RestoreDirty`.
- `SetFeatureHiddenCommand(features, isHidden)` (`"Hide features"`/`"Show features"`): records previous states for features in
  dataset whose flag differs; returns false if none; applies with default `markDirty: false` and restores dirty state so hiding
  never dirties; Undo re-applies previous flags and restores dirty state.
- `SetFeatureAttributesCommand(feature, attributes)` / `CreatePatch(feature, IEnumerable<KeyValuePair<string,string?>>)`:
  replace-all or patch; null value removes key; blank keys ignored; returns false when no effective change; marks owning layer
  dirty via `MarkContentChanged(feature)`; Undo restores prior attributes and dirty state.
- `SetFeaturePartsCommand(beforeStates, afterStates)` (uses `FeaturePartsSnapshot(MapFeature Feature, IReadOnlyList<IReadOnlyList<GeoPoint>> Parts)`):
  clones snapshots at construction; returns false unless a feature's parts differ; applies via `ReplaceParts(..., markDirty: false)`
  and `MarkContentChanged(features)` (so layer dirty is set for changed features); Undo applies before-states and restores dirty.
- `SetFeatureOsmMetadataCommand(feature, metadata)`: clones metadata; compares PrimitiveType/Id/Version/NodeReferences sequence;
  no change → false; sets `feature.Osm`, marks content changed; Undo restores clone and dirty state.
- `AppendFeaturePointCommand(feature, partIndex, point, addFeatureIfMissing = false, int? featureIndex = null)`: adds feature if
  missing (when allowed), appends point; if append fails and feature was added, removes it and restores dirty; Undo removes point
  and (if it added the feature) removes the feature.

Tests:
- `AddFeaturesCommand_UndoAndRedoTreatsBatchAsSingleEdit`: existing feature + 2 copies → order `[existing, copy-1, copy-2]`,
  dirty true; undo → `[existing]`, dirty false; redo → all three, dirty true.
- `RemoveFeaturesCommand_UndoRestoresOriginalOrder`: `[first, second, third]`, remove `[first, third]` → `["second"]`, dirty true;
  undo → `[first, second, third]`, dirty false.
- `RemoveFeaturesCommand_UndoRestoresFeaturesToOriginalDataLayer`: overlay feature in second layer removed → undo restores it to
  the overlay layer (not active) and base feature remains in first layer; dirty restored false.
- `SetFeatureHiddenCommand_UndoRestoresVisibilityWithoutDirtyingDocument`: hide sets `IsHidden == true`, `document.IsDirty == false`;
  undo restores false and stays clean.
- `ReplaceParts_AdvancesRevisionWithoutDirtyingPreviewEdit`: `MarkClean` then `ReplaceParts(feature, [[(2,2)]], markDirty: false)`
  → `Revision == 1`, `IsDirty == false`, point updated.
- `RemoveFeaturesCommand_ExecuteAndUndoInvalidateDocumentBounds`: bounds recomputed after remove/undo (see §1.1).
- `SetFeaturePartsCommand_UndoRestoresOriginalGeometry`, `SetFeatureAttributesCommand_UndoRestoresTagsAndDirtyState`,
  `SetFeatureOsmMetadataCommand_UndoRestoresMetadata` (dirty false after undo, values restored).
- `EditCommandStackHistoryTests`: `MoveToHistoryPosition(0)` undoes both adds, history entries show `IsApplied false`, moving to 2
  re-applies; executing after undo discards redo branch (`History.Count == 2`, `CanRedo == false`); `MoveToHistoryPosition(1)` on
  empty history throws `ArgumentOutOfRangeException`.
- `MapDataLayerSelectionServiceTests.FeatureCommand_MarksAndRestoresOwningLayerDirtyState`: patching a feature owned by the
  second layer dirties only the second layer; undo leaves both clean.

### 3.3 Shared vertex editing

`VertexEditTarget` (`SharedVertexLocator.cs`): `readonly record struct VertexEditTarget(MapFeature Feature, int PartIndex, int PointIndex)`.
`VertexHit` (in `VectorMapInteraction.cs`): `sealed record VertexHit(MapFeature Feature, int PartIndex, int PointIndex, System.Windows.Point ScreenPoint)` — the `ScreenPoint` is UI-only and ignored by the locator.

#### `SharedVertexLocator` (static)

- `bool TryGetOsmNodeId(MapFeature feature, int pointIndex, out long nodeId)`:
  - `feature.Osm?.PrimitiveType == Node` → `nodeId = feature.Osm.Id; return true` (regardless of point index validity).
  - `feature.Osm?.PrimitiveType != Way || feature.Parts.Count == 0` → false.
  - Only part 0 is considered. `part = Parts[0]`, `refs = Osm.NodeReferences`. Trusted only when
    `refs.Count == part.Count && 0 <= pointIndex < part.Count && refs[pointIndex].Point == part[pointIndex]`.
    Otherwise false (stale cache after insertion/removal/drag).
  - Else `nodeId = refs[pointIndex].Id; return true`.
- `int NormalizeClosedRingPointIndex(IReadOnlyList<GeoPoint> part, int pointIndex)`:
  `IsClosedRing(part) && pointIndex == part.Count - 1 ? 0 : pointIndex`, where
  `IsClosedRing(part) = part.Count > 2 && part[0] == part[^1]`.
- `IReadOnlyList<VertexEditTarget> FindTargets(IEnumerable<MapFeature> features, VertexHit hit)`:
  1. Null checks (`ArgumentNullException`).
  2. Validate `hit.PartIndex` in `[0, hit.Feature.Parts.Count)` and `hit.PointIndex` in `[0, Parts[PartIndex].Count)`;
     invalid → `[]`.
  3. Materialize `features` once if not already `IReadOnlyList<MapFeature>`.
  4. `seen` set of targets, `targets` list.
  5. If `TryGetOsmNodeId(hit.Feature, hit.PointIndex, out nodeId)`:
     for each target from `FindByOsmNode(candidates, nodeId)` add if unseen.
     - `FindByOsmNode`: for each feature: if `GeometryType == Point && Osm?.PrimitiveType == Node && Osm.Id == nodeId &&
       Parts.Count > 0 && Parts[0].Count > 0` → yield `(feature, 0, 0)` and continue. Otherwise only for
       `Osm?.PrimitiveType == Way && Parts.Count > 0`: inspect `part = Parts[0]`, `count = closed ? Count - 1 : Count`; yield
       `(feature, 0, i)` for each i where `TryGetOsmNodeId(feature, i, out id)` and `id == nodeId`.
  6. `point = hit.Feature.Parts[hit.PartIndex][hit.PointIndex]`; for each target from `FindByCoordinate(candidates, point)` add
     if unseen.
     - `FindByCoordinate`: every feature, every part (all parts), `count = closed ? Count - 1 : Count`, every i with
       `part[i] == point` (exact GeoPoint equality) → yield `(feature, partIndex, i)`.
  7. `self = (hit.Feature, hit.PartIndex, NormalizeClosedRingPointIndex(part, hit.PointIndex))`; add if unseen.
  - Result order: node-id matches first (feature order, then index order for ways), then coordinate matches (feature order,
    part order, point order), then self if not already present.
- Closed-ring semantics: the closing duplicate (last vertex of a ring with >2 points and equal first/last) is never indexed or
  returned; hitting it normalizes to index 0.

Tests (`SharedVertexLocatorTests`; `shared = (10,20)`):

- Union: `trackedWay = [(9,20), shared]` refs `[1,2]`; `trackedOtherNode = [shared, (11,20)]` refs `[2,3]`; `drawnLine = [shared,
  (10,21)]`; `unrelated = [(0,0),(1,1)]`. Hit `(trackedWay, 0, 1)` → 3 targets: `(trackedWay,0,1)`, `(trackedOtherNode,0,0)`,
  `(drawnLine,0,0)`.
- `FindTargets_IgnoresStaleNodeReferencesAfterVertexRemoval`: `wayA` originally `[p0,p1,p2,p3]` refs `[10,11,12,13]`, remove index 1
  → `[p0,p2,p3]` (refs count 4 ≠ 3); `wayB = [p2,(2,1)]` refs `[12,20]`. Hit `(wayB,0,0)` → 2 targets: `(wayA,0,1)` and itself;
  never `(wayA,0,2)`.
- `TryGetOsmNodeId_RequiresAlignedReferenceAtVertexCoordinate`: `[(0,0),(1,0)]` refs `[1,2]` → index 1 returns true, id 2; moving
  point 1 to `(1.5,0)` → false; inserting `(0.5,0)` at index 1 (counts 3 vs 2) → false for index 0.
- `FindTargets_FollowsNodeIdWhenCoordinatesDrifted`: way `[(9,20),(10.5,20)]` refs `[1,2]`; point feature at `(10,20)` with
  `Osm Node Id 2`; hit `(way,0,1)` → includes `(pointFeature,0,0)`.
- `FindTargets_NormalizesClosingVertexOfRing`: ring `[(0,0),(1,0),(1,1),(0,0)]` (Polygon), hit `(ring,0,3)` → exactly
  `[(ring,0,0)]`.
- `FindTargets_AlwaysIncludesHitVertex`: line `[(0,0),(1,1)]`, hit `(line,0,1)` → `[(line,0,1)]`.
- Invalid indexes: pointIndex 5 → `[]`; partIndex 1 (single-part feature) → `[]`.

#### `VertexShareIndex` and `SharedVertexFollowers` (`Services/VertexShareIndex.cs`)

`VertexShareIndex` (sealed class, snapshot index; build once per document revision; not updated by later edits):

- Private dictionaries: `_byCoordinate: Dictionary<GeoPoint, List<VertexEditTarget>>`, `_byNodeId: Dictionary<long, List<VertexEditTarget>>`.
- `static VertexShareIndex Build(IEnumerable<MapFeature> features)`:
  for each feature, each part, `count = (part.Count > 2 && part[0] == part[^1]) ? part.Count - 1 : part.Count`;
  for each `pointIndex` in `0..<count`: target `(feature, partIndex, pointIndex)` added to `_byCoordinate[part[pointIndex]]`;
  additionally, **only when `partIndex == 0`** and `SharedVertexLocator.TryGetOsmNodeId(feature, pointIndex, out id)` → added to
  `_byNodeId[id]`. Insertion order preserved within each list. Features are snapshotted by reference; coordinates are snapshotted
  by value.
- `IReadOnlyList<VertexEditTarget> FindTargets(GeoPoint originalPoint, long? nodeId)`:
  dedupe preserving order: all targets in `_byNodeId[nodeId]` (if nodeId has value and key exists) first, then all targets in
  `_byCoordinate[originalPoint]`. `nodeId == null` → coordinate matches only; missing keys skipped; returns list (empty possible).

`SharedVertexFollowers` (static): computes follower geometry for features sharing junction vertices with an edit.

- `IReadOnlyList<MapFeature> FindFollowerFeatures(VertexShareIndex index, IReadOnlyList<FeaturePartsSnapshot> editedStates)`:
  `edited = set of state.Feature`; iterate each state, each part, each point (`0..<part.Count`, including closing duplicate):
  `nodeId = partIndex == 0 && TryGetOsmNodeId(state.Feature, pointIndex, out id) ? id : null`;
  for each `target` in `index.FindTargets(part[pointIndex], nodeId)`:
  if target.Feature not in `edited` and not yet seen (by feature reference) → append. Result order: first encounter order
  (editedStates order → part → point → FindTargets order).
- `IReadOnlyList<FeaturePartsSnapshot> CreateFollowerStates(VertexShareIndex index, IReadOnlyList<FeaturePartsSnapshot> before,
  IReadOnlyList<FeaturePartsSnapshot> after, IReadOnlyList<FeaturePartsSnapshot> followerOriginals)`:
  1. `edited = set of before.Feature`.
  2. `followerParts` = dictionary feature → deep-copied parts (`followerOriginals`; duplicates would throw).
  3. `afterByFeature = after.ToDictionary(state => state.Feature)` (duplicate features throw).
  4. For each `beforeState`: find `afterState`; skip if missing or `afterState.Parts.Count != beforeState.Parts.Count`.
     For each partIndex: `oldPart`, `newPart`; skip if `oldPart.Count != newPart.Count` (vertex count changed → indices no longer
     pair). For each pointIndex where `oldPart[i] != newPart[i]`:
     `nodeId = partIndex == 0 && TryGetOsmNodeId(beforeState.Feature, i, out id) ? id : null`;
     for each `target` in `index.FindTargets(oldPart[i], nodeId)`:
       skip if `target.Feature` is edited or not in `followerParts`;
       `followerParts[target.Feature] = MapEditService.MoveVertex(parts, target.PartIndex, target.PointIndex, newPart[i])`.
  5. Returns one `FeaturePartsSnapshot` per original follower (same order) with new `IReadOnlyList<IReadOnlyList<GeoPoint>>` copies;
     original `MapFeature` objects are **not** mutated.
- Dependency `MapEditService.MoveVertex(parts, partIndex, pointIndex, point)`: copies all parts; if `point` invalid or indexes out
  of range returns the copy unchanged; otherwise sets `part[pointIndex] = point` and, if the part was a closed ring
  (`Count > 2 && first == last`), also sets `part[^1] = point` when `pointIndex == 0` or `part[0] = point` when
  `pointIndex == part.Count - 1` (keeps ring closed). Tests (`MapEditServiceTests.MoveVertex_UpdatesClosedRingEndpoint`) verify
  this ring behavior.

Tests (`VertexShareIndexTests`):

- Combine: `junction=(10,20)`; `tracked=[(9,20),junction]` refs `[1,2]`; `drifted=[(10.1,20),(11,20)]` refs `[2,3]`;
  `drawn=[junction,(10,21)]`. `index.FindTargets(junction, nodeId: 2)` → 3 targets: `(tracked,0,1)`, `(drifted,0,0)`, `(drawn,0,0)`.
- `FindFollowerFeatures_ExcludesEditedFeatures`: `junction=(0,0)`; `moved=[junction,(1,0)]`, `alsoMoved=[junction,(0,1)]`,
  `follower=[junction,(-1,0)]`, `unrelated=[(5,5),(6,6)]`; edited `[moved, alsoMoved]` → followers `[follower]`.
- `CreateFollowerStates_MovesSharedVertexAndKeepsRingClosed`: road `[(0,0),(1,0)]`; building polygon ring
  `[(0,0),(0,-1),(-1,-1),(0,0)]`; before road `[(0,0),(1,0)]`, after `[(0.5,0.5),(1.5,0.5)]` → building follower ring
  `[(0.5,0.5),(0,-1),(-1,-1),(0.5,0.5)]`; original `building.Parts[0][0]` remains `(0,0)`.
- `CreateFollowerStates_SkipsPartsWhoseVertexCountChanged`: road before 2 points, after 3 points → follower `[(0,0),(0,1)]` unchanged.
- `CreateFollowerStates_DoesNotTrustStaleReferencesAfterVertexRemoval`: `wayA` was `[p0,(1,0),p2,p3]` refs `[10,11,12,13]`, remove
  index 1 → `[p0,p2,p3]`; `wayB=[p2,(2,1)]` refs `[12,20]`; move `wayB` point 0 from `p2=(2,0)` to `(2.5,0.5)` → follower
  `wayA` becomes `[p0, (2.5,0.5), p3]` (only index 1 moves; stale ref index 2 is not used).

### 3.4 `OsmNodeReferenceMatcher` (`Services/OsmNodeReferenceMatcher.cs`) — **[internal]**

`readonly record struct OsmNodeReferenceMatch(OsmNodeReference Reference, int OriginalIndex)`.

- `IReadOnlyList<OsmNodeReference?> Match(points, originalNodes)` → `MatchWithIndexes(...)` mapped to `.Reference`.
- `IReadOnlyList<OsmNodeReferenceMatch?> MatchWithIndexes(IReadOnlyList<GeoPoint> points, IReadOnlyList<OsmNodeReference>? originalNodes)`:
  - `matches` array of length `points.Count` (all null initially). If `originalNodes` null/empty or `points` empty → return nulls.
  - Build `indexesByPoint: Dictionary<GeoPoint, Queue<int>>` enqueuing each original node index in order (handles duplicate
    coordinates).
  - `minimumOriginalIndex = 0`. For `i = 0..<points.Count`: look up queue for `points[i]`; if none continue; dequeue while
    `peek < minimumOriginalIndex`; if empty continue; `originalIndex = dequeue`; `minimumOriginalIndex = originalIndex + 1`;
    `matches[i] = (originalNodes[originalIndex], originalIndex)`.
    This is an order-preserving greedy anchor match (anchors have strictly increasing original indexes; repeated equal points pair
    in order).
  - `MatchUnanchoredGaps(matches, originalNodes)`: scan `i = 0..matches.Length` inclusive; at each anchor (or sentinel at the end):
    `nextOriginal = anchor.OriginalIndex` (or `originalNodes.Count` for the sentinel); `unmatchedCount = i - gapStart`;
    if `unmatchedCount > 0 && unmatchedCount == nextOriginal - previousOriginal - 1` → pair `matches[gapStart + k]` with
    `originalNodes[previousOriginal + 1 + k]` for `k = 0..<unmatchedCount`. Then `previousOriginal = nextOriginal; gapStart = i + 1`.
    Leading gap (`previousOriginal = -1`) and trailing gap (sentinel) are covered. Gaps where counts differ (an insertion or
    removal happened in that gap) stay unmatched.
  - Purpose: dragged nodes between anchors stay the same node (modification) instead of delete+create, while an insert+move in the
    same gap is deliberately ambiguous and yields fresh node(s) + pruning.
- `IReadOnlyList<OsmNodeReferenceMatch?> MatchEditedWay(points, originalNodes)`:
  - If `originalNodes != null && points.Count == originalNodes.Count`:
    - `TryMatchReorderedPoints(points, originalNodes) ?? index-aligned pairs` — i.e., if the points are a pure permutation of the
      original point multiset (same order → null sentinel → index-aligned; reordered/rotated/reversed → matched by coordinate
      queues, all original refs consumed), else pair `points[i]` with `originalNodes[i]` unconditionally (index-aligned).
  - Else `MatchWithIndexes(points, originalNodes)`.
- `TryMatchReorderedPoints(points, originalNodes)` (private): empty points → `[]`; if `IsSameOrder(points, originalNodes)`
  (`points[i] == originalNodes[i].Point` for all i) → returns null (caller falls back to index-aligned); build coordinate queues;
  for each point, if no queue or empty → null; dequeue; if all queues empty at end → matches, else null.
- IsSameOrder checks point coordinates only (not versions).

Observed via sync tests: reversed way `[A,B,C]` → refs `[3,2,1]` with nodes unmoved
(`OsmChangeSerializerTests.Build_ReversedWayReordersNodeReferencesWithoutMovingNodes`); inserted point after existing nodes
(`SpatialDataServiceTests.SaveAsync_OsmXmlReusesOriginalWayNodesAfterInsertedPoint`): way 10 v4 refs `[1@first, 2@second, 3@third]`,
parts `[first, inserted, second, third]` → saved way node refs `["1", createdNodeId, "2", "3"]` (inserted node gets a new negative id);
moved vertex after insert keeps its node (§5.9).

---

## 4. OSM document synchronization (`Services/OsmDocumentSync.cs`) — **[internal] static**

`OsmDocumentSync` reconciles the active layer's `Features` (edits) with `document.Osm` (dataset), producing a new normalized
`OsmDataset` and writing it back to `document.Osm`. It also **mutates feature objects** in the document (sets/updates
`feature.Osm`, rewrites `Parts`, `GeometryType`, `NodeReferences`, invalidates geometry). It runs on whatever document it is
given: `OsmChangeSerializer.Build` passes a `CreateSnapshot()`, OSM XML save passes the document itself, data validator passes
a snapshot. It does not touch `OriginalFeatures`, `OriginalOsm`, `IsDirty`, or `Revision`.

### 4.1 `Synchronize(MapDocument document)` — pipeline

1. `dataset = document.Osm?.Clone() ?? new OsmDataset()`.
2. `dataset.NormalizeTemporaryIds()`.
3. `referencedBeforeEdits = GetReferencedNodeIdsBeforeEdits(document, dataset)`:
   all node ids referenced by ways in the cloned dataset ∪ all node ids referenced by ways in `document.OriginalOsm` (baseline,
   if present). Relation-only node members are **not** included. The baseline is included because topology commands may shrink
   `way.NodeIds` in `document.Osm` before sync runs.
4. `ApplyDeletedFeatures(document, dataset)`: for every original feature in `document.OriginalFeatures` whose `Id` is **not**
   among current `document.Features` ids and whose `Osm != null` → delete its primitive:
   - Node: if the node is referenced by any way `NodeIds` or any relation member of type Node → **clear its Tags** (node stays);
     else remove from `dataset.Nodes`. Then remove all relation members with `(Node, id)`.
   - Way: remove from `dataset.Ways`; remove all relation members with `(Way, id)`.
   - Relation: remove from `dataset.Relations`; remove all relation members with `(Relation, id)`.
   (Deleting a relation never deletes its member nodes; deleting a way leaves its nodes to the pruning step.)
5. `nodeIndex = new NodeCoordinateIndex(dataset)`: maps point → node id for all current `dataset.Nodes.Values`, built with
   `TryAdd` (first enumerated node wins for coincident coordinates). Also maintained as nodes are created/moved.
6. For each feature in `OrderFeaturesForSync(document)` (stable ordering of `document.Features`, see §4.2): `ApplyFeature`
   (see §4.3–§4.6).
7. `PruneUnreferencedTemporaryObjects(document, dataset)`:
   - `currentNodes/currentWays/currentRelations` = OSM ids of current features by `Osm.PrimitiveType`.
   - Remove every temporary (`id < 0`) relation not in `currentRelations`; remove every temporary way not in `currentWays`.
   - `PruneMissingTemporaryRelationMembers`: in every relation, remove members with `member.Id < 0` whose target primitive
     (Node/Way/Relation per member type) is missing from the dataset.
   - `referencedNodes` = way node ids ∪ relation node-member ids; remove every temporary node not in `currentNodes` and not in
     `referencedNodes`.
8. `PruneNodesDetachedByEdits(document, dataset, referencedBeforeEdits)`: `currentNodes` = ids of current Node features;
   `referencedNodes` = way node ids ∪ relation node-member ids. For each `nodeId` in `referencedBeforeEdits`: skip (keep) if it is
   referenced now, is a current Node feature, is missing from `dataset.Nodes`, or has non-empty `Tags`; otherwise remove it.
   - Net effect: untagged nodes that were used by a way at baseline or at sync start and are now unused are deleted (JOSM-like
     way-deletion cleanup); tagged nodes are kept; pre-existing orphans (unreferenced in both states) are kept; relation-only
     members are kept.
9. `dataset.NormalizeTemporaryIds()`.
10. `RefreshFeatureGeometries(document, dataset)` (all features of `document.Features`):
    - Node (`dataset.Nodes` has id, `Parts.Count == 1`, `Parts[0].Count > 0`): `Parts[0][0] = node.Point`; `InvalidateGeometry()`.
    - Way (`dataset.Ways` has id): `wayPoints = ResolveWayPoints(dataset, way.NodeIds)` (skips missing node ids); if
      `wayPoints.Count >= 2`: `Parts = [wayPoints]`; `GeometryType = (wayPoints.Count > 3 && first == last) ? Polygon : LineString`;
      `Osm.NodeReferences = CreateNodeReferences(dataset, way.NodeIds)`; `InvalidateGeometry()`.
    - Relation (`dataset.Relations` has id): `relationFeature = CreateRelationFeature(dataset, relation)`; if non-null:
      `Parts = relationFeature.Parts`; `InvalidateGeometry()` (if null, feature is left unchanged).
    - Finally `document.InvalidateSpatialIndex()`.
11. `document.Osm = dataset`; return `dataset`.

`ApplyFeature` dispatch:
- `feature.Osm == null` → `CreatePrimitiveForFeature`.
- Node / Way / Relation metadata → `ApplyNodeFeature` / `ApplyWayFeature` / `ApplyRelationFeature`.

### 4.2 `OrderFeaturesForSync` (ordering rank table)

`document.Features` is stably sorted ascending by rank (ties keep list order):

| Rank | Condition |
|---|---|
| 0 | `feature.Osm?.PrimitiveType == Node` (any geometry) |
| 1 | `feature.Osm == null && feature.GeometryType == Point` (new POIs) |
| 2 | `feature.Osm?.PrimitiveType == Way && HasOriginalVertexCount(document, feature)` (existing ways, unchanged vertex count) |
| 3 | `feature.Osm?.PrimitiveType == Way && !HasOriginalVertexCount` (ways with inserted/removed vertices) |
| 4 | `feature.Osm?.PrimitiveType == Relation` |
| 5 | everything else (new lines/polygons with `Osm == null`; any other) |

`HasOriginalVertexCount(document, feature)`: if `OriginalFeatures` has no entry with `feature.Id`, or
`original.Parts.Count != 1`, or `feature.Parts.Count != 1` → **true**; else `original.Parts[0].Count == feature.Parts[0].Count`.
Note: with **compact OSM history** (`OriginalFeatures` entries have empty `Parts`), this always returns true, so all existing
ways (and previously created ways absent from `OriginalFeatures`) rank 2. Rank 3 only occurs with full history clones.

Rationale: nodes are positioned/indexed before ways can snap to them (existing node features and new POIs before new lines);
existing ways with unchanged vertex count are matched by references and re-index moved nodes first; ways with inserted/removed
vertices (coordinate-only matches) then find nodes at new locations; new lines last.

### 4.3 Node/POI creation and node features

`CreatePrimitiveForFeature(dataset, nodeIndex, feature)` (for `feature.Osm == null`):
- If `Parts.Count != 1 || Parts[0].Count == 0` → no-op.
- `GeometryType == Point`: **always creates a new node** `dataset.CreateNode(Parts[0][0], feature.Attributes)` (a POI owns its
  node even if another node sits at the same coordinate; two POIs at the same point stay distinct); `nodeIndex.Add(node)`;
  `feature.Osm = { Node, id, Version = 1 }`. Returns.
- Non-point: if `Parts[0].Count < 2` → no-op. Else `nodeIds = CreateNodesForPart(dataset, nodeIndex, Parts[0])`;
  `wayId = dataset.CreateWay(nodeIds, feature.Attributes)`; `feature.Osm = { Way, wayId, Version = 1, NodeReferences =
  CreateNodeReferences(dataset, nodeIds) }`.
- `CreateNodesForPart`: iterate points; if `i == last && points.Count > 2 && points[i] == points[0] && firstNodeId.HasValue`
  → append `firstNodeId` (closing vertex reuses the first node) and continue; else `GetOrCreateNode(dataset, nodeIndex, point)`;
  record `firstNodeId ??= nodeId`; append.
- `GetOrCreateNode`: if `nodeIndex.TryGetNodeId(point, out id)` return id; else `id = dataset.CreateNode(point)` (no tags,
  version 1), `nodeIndex.Add(node)`, return id.

`ApplyNodeFeature(dataset, nodeIndex, feature)` (feature has Node metadata):
- Guard `Parts.Count == 1 && Parts[0].Count > 0`; else no-op.
- `point = Parts[0][0]`. If `dataset.Nodes` has `feature.Osm.Id`: `nodeIndex.Move(node, point)`. Else create
  `OsmNode { Id = feature.Osm.Id, Version = feature.Osm.Version, Point = point }`, add to `dataset.Nodes`, `nodeIndex.Add(node)`.
- `node.Tags = CopyTags(feature.Attributes)`. Existing node's `Version` is not changed from `feature.Osm.Version`.

`NodeCoordinateIndex.Move(node, point)`: if the map's entry for `node.Point` equals this node's id, remove that old key; set
`node.Point = point`; `Add(node)` (`TryAdd`: if another node already occupies `point`, the other node keeps the coordinate and the
moved node is not indexed there). This implements "moving a node onto a coordinate already occupied by another node does not
merge them".

### 4.4 Way features and `ReconcileWayNodes`

`ApplyWayFeature(document, dataset, nodeIndex, feature)`:
- Guard `Parts.Count == 1 && Parts[0].Count >= 2`; else no-op.
- If `dataset.Ways` lacks `feature.Osm.Id`: create `OsmWay { Id = feature.Osm.Id, Version = feature.Osm.Version }` and add.
  (Existing ways keep their dataset `Version`.)
- `originalFeature = document.OriginalFeatures[feature.Id]` if present.
- `originalReferences` (preference order):
  1. `originalFeature.Osm.NodeReferences` if `Count > 0`;
  2. else `feature.Osm.NodeReferences` if `Count > 0`;
  3. else `CreateNodeReferences(dataset, way.NodeIds)`.
- `originalPart = originalFeature?.Parts.Count == 1 ? originalFeature.Parts[0] : null`.
- `way.NodeIds = ReconcileWayNodes(dataset, nodeIndex, feature.Parts[0], originalPart, originalReferences)`.
- `way.Tags = CopyTags(feature.Attributes)`.
- `feature.Osm.NodeReferences = CreateNodeReferences(dataset, way.NodeIds)`.

`ReconcileWayNodes(dataset, nodeIndex, points, originalPoints, originalReferences)`:
1. `matchedNodes = OsmNodeReferenceMatcher.MatchEditedWay(points, originalReferences)` (length = `points.Count`).
2. `firstNodeId = null`; `nodeIds = []`.
3. For `i = 0..<points.Count`:
   - **Closing vertex rule first**: if `i == points.Count - 1 && points.Count > 2 && points[i] == points[0] && firstNodeId.HasValue`
     → append `firstNodeId`, continue (closes ring with the same node id; overrides any reference match).
   - If `matchedNodes[i]` is a match:
     - `nodeId = match.Reference.Id`.
     - If `dataset.Nodes` lacks `nodeId`: create `OsmNode { Id = nodeId, Version = match.Reference.Version, Point =
       match.Reference.Point }`, add to dataset, `nodeIndex.Add(node)`.
     - If `WasMatchedPointEdited(originalPoints, match, points[i])`: `nodeIndex.Move(node, points[i])`.
       `WasMatchedPointEdited`: if `originalPoints != null && 0 <= match.OriginalIndex < originalPoints.Count` →
       `originalPoints[match.OriginalIndex] != currentPoint`; else `match.Reference.Point != currentPoint`.
       (An unedited matched node is **not** moved back to its reference point; if an earlier feature moved the dataset node, the
       way adopts the node's current dataset position at refresh.)
   - Else (unmatched point): `nodeId = GetOrCreateNode(dataset, nodeIndex, points[i])` (joins a node at the exact same coordinate
     already indexed, e.g. a new POI processed earlier, or a node moved/re-indexed by an earlier way; otherwise creates a new
     temporary node).
   - `firstNodeId ??= nodeId`; append `nodeId`.
4. Return `nodeIds`.

### 4.5 Relation features

`ApplyRelationFeature(document, dataset, nodeIndex, feature)`:
- If `dataset.Relations` lacks `feature.Osm.Id`: create `OsmRelation { Id = feature.Osm.Id, Version = feature.Osm.Version }`.
- `relation.Tags = CopyTags(feature.Attributes)` (members are never modified here; preserved from dataset).
- `HasRelationGeometryChange(document, dataset, feature, relation)`:
  - If `OriginalFeatures` has `feature.Id` with `Parts.Count > 0` (full history): return `!PartsEqual(feature.Parts, original.Parts)`.
  - Else: `relationFeature = CreateRelationFeature(dataset, relation)`; return `relationFeature != null &&
    !PartsEqual(feature.Parts, relationFeature.Parts)` (if no renderable geometry exists → false → skip geometry update).
  - `PartsEqual`: same part count and each part `SequenceEqual` (GeoPoint equality).
  - If no geometry change → return.
- `outerWays = GetRenderableOuterWays(dataset, relation)` — relation members where `Type == Way`, role (case-insensitive) is not
  `"inner"`, way exists in dataset, resolved points have `Count > 3 && first == last`.
- If `outerWays.Count != feature.Parts.Count`: throw `InvalidDataException`:
  `"Relation {relation.Id} geometry has {feature.Parts.Count:N0} editable parts but {outerWays.Count:N0} outer way members."`
  (`N0` uses current culture group separators).
- `originalFeature = OriginalFeatures[feature.Id]` if present. For each `i` in `0..<outerWays.Count`:
  - `part = feature.Parts[i]`; if `part.Count < 4 || part[0] != part[^1]` → throw `InvalidDataException`:
    `"Relation {relation.Id} part {i + 1:N0} must be a closed ring."`
  - `originalPart = originalFeature != null && i < originalFeature.Parts.Count ? originalFeature.Parts[i] : null`.
  - `originalReferences = CreateNodeReferences(dataset, way.NodeIds)` (current dataset way nodes).
  - `way.NodeIds = ReconcileWayNodes(dataset, nodeIndex, part, originalPart, originalReferences)`.
- Inner members and member ways not represented in `feature.Parts` are untouched.

### 4.6 Feature construction helpers and dataset conversion

- `MapFeature CreateNodeFeature(OsmNode node)`:
  `Id = "osm-node-{node.Id}"`, `GeometryType = Point`, `Parts = [[node.Point]]`, `Attributes = CopyTags(node.Tags)`,
  `Osm = { Node, node.Id, node.Version }`.
- `MapFeature? CreateWayFeature(OsmDataset dataset, OsmWay way)`:
  `points = ResolveWayPoints(dataset, way.NodeIds)` (missing node ids skipped); `< 2` points → null;
  `isClosed = points.Count > 3 && points[0] == points[^1]`;
  `Id = "osm-way-{way.Id}"`, `GeometryType = isClosed ? Polygon : LineString`, `Parts = [points]`,
  `Attributes = CopyTags(way.Tags)`, `Osm = { Way, way.Id, way.Version, NodeReferences = CreateNodeReferences(dataset, way.NodeIds) }`.
- `MapFeature? CreateRelationFeature(OsmDataset dataset, OsmRelation relation)`:
  returns null unless `relation.Tags["type"]` equals `"multipolygon"` or `"boundary"` (ordinal ignore-case).
  `parts`: for each member with `Type == Way`, role not `"inner"` (ordinal ignore-case; null role is outer), way exists, and
  resolved points `Count > 3 && first == last` → add points. No parts → null.
  `Id = "osm-relation-{relation.Id}"`, `GeometryType = Polygon`, `Parts = parts`, `Attributes = CopyTags(relation.Tags)`,
  `Osm = { Relation, relation.Id, relation.Version }` (NodeReferences empty).
- `List<OsmNodeReference> CreateNodeReferences(OsmDataset dataset, IReadOnlyList<long> nodeIds)`:
  for each id present in `dataset.Nodes`, append `(node.Id, node.Version, node.Point)`; missing ids skipped; order and duplicates
  preserved.
- `OsmDataset CreateDatasetFromFeatures(IEnumerable<MapFeature> features)`:
  for each feature with `Osm != null`:
  - Node: if `Parts.Count == 1 && Parts[0].Count > 0` → `dataset.Nodes[id] = OsmNode { Id, Version = Osm.Version, Point =
    Parts[0][0], Tags = CopyTags(Attributes) }`.
  - Way: for each reference in `Osm.NodeReferences`, `dataset.Nodes.TryAdd(ref.Id, OsmNode { Id = ref.Id, Version = ref.Version,
    Point = ref.Point })` (no tags; first wins); `dataset.Ways[id] = OsmWay { Id, Version = Osm.Version, NodeIds = refs ids,
    Tags = CopyTags(Attributes) }` (even if references are empty).
  - Relation: `dataset.Relations[id] = OsmRelation { Id, Version = Osm.Version, Tags = CopyTags(Attributes) }` — **Members are
    empty** (relation members cannot be reconstructed from features).
  - Finally `dataset.NormalizeTemporaryIds()`.
  Used by `OsmChangeSerializer` to reconstruct the baseline dataset when `OriginalOsm` is null, and by partial upload.

### 4.7 Pruning helpers (edge rules)

- `GetCurrentFeatureIds(document, type)`: OSM ids (from `feature.Osm`) of current `document.Features` with `Osm.PrimitiveType == type`.
- `IsNodeReferenced(dataset, nodeId)`: any way `NodeIds` contains it, or any relation member `(Node, nodeId)` exists.
- `RemoveRelationMembers(dataset, type, id)`: removes matching members from every relation.
- `ResolveWayPoints(dataset, nodeIds)`: points of existing nodes in order; missing ids skipped (a way with missing nodes yields
  fewer points; if <2, `CreateWayFeature` returns null and refresh skips it).
- `PruneUnreferencedTemporaryObjects`: temporary relation/way removal is driven by **current features' metadata ids**; a temporary
  way created for a new line gets its `feature.Osm` set in step 6, so it is kept. Temporary nodes referenced by any way (current or
  temporary) or relation member are kept.
- `GetReferencedNodeIds(dataset)` = way node ids ∪ relation node-member ids.

### 4.8 Failure modes

| Condition | Exception / message |
|---|---|
| Relation feature parts count differs from current renderable outer ways on geometry change | `InvalidDataException`: `"Relation {id} geometry has {parts:N0} editable parts but {outerWays:N0} outer way members."` |
| Relation feature part not a closed ring (count < 4 or first != last) on geometry change | `InvalidDataException`: `"Relation {id} part {index1:N0} must be a closed ring."` |
| Null document | `ArgumentNullException` |

No exception for missing nodes, invalid coordinates, or multipart ways (part count ≠ 1 is silently skipped by `ApplyWayFeature`).

### 4.9 Test matrix (`OsmDocumentSyncTests`, points `A=(103.80,1.30)`, `B=(103.81,1.31)`, `C=(103.82,1.32)`, `D=(103.83,1.33)`, `E=(103.84,1.34)`)

`CreateDocument` helper: build `OsmDataset`, set `document.Osm`, add `CreateWayFeature` for every way, then `MarkClean()` (full
history clone). Nodes default version 1 unless noted.

| # | Test | Setup → expected result |
|---|---|---|
| 1 | New line starting on existing node reuses it | Nodes 1@A, 2@B; way 10 `[1,2]`; new line `[A,C]`. Synced: new way `NodeIds[0] == 1`; `Nodes.Count == 3` (1,2,new C); exactly one node at A. |
| 2 | Two new lines sharing an endpoint | Lines `[A,B]` then `[B,C]`. `Ways[first].NodeIds[1] == Ways[second].NodeIds[0]`; `Nodes.Count == 3`. |
| 3 | Inserted vertex and new line at same point | Nodes 1@A, 3@C; way 10 `[1,3]`; insert B into way feature at index 1; new line `[B,D]` inserted at feature index 0. `Ways[10].NodeIds == [1, id<0, 3]`; that id equals line's `NodeIds[0]`; single node at B. |
| 4 | New way vertex on tagged point feature uses the point node | Node 2@B tagged `amenity=cafe`; add its node feature; `MarkClean()`; new line `[B,C]`. Way `NodeIds[0] == 2`; `Nodes[2].Tags["amenity"] == "cafe"`; `Nodes.Count == 2`. |
| 5 | Two point features at same coordinate stay distinct | New POI `bench` at A and POI `waste_basket` at A. Different `Osm.Id`s; `Nodes.Count == 2`. |
| 6 | New way through new point uses point node regardless of order | New line `[A,B]` added before new POI at B. Way `NodeIds[1] == point.Osm.Id`; `Nodes.Count == 2`. |
| 7 | Moving shared node from both ways keeps one node at new location | Nodes 1@A, 2@B, 3@C; ways 10 `[1,2]`, 11 `[2,3]`; both features replace B by `moved=(B.lon+0.001, B.lat)`; new line `[moved,D]`. `Nodes[2].Point == moved`; way10 `[1,2]`, way11 `[2,3]`; line `NodeIds[0] == 2`; `Nodes.Count == 4`. |
| 8 | Moved node does not merge with node already at target | Nodes 1@A, 2@B, 3@C, 4@D; ways 10 `[1,2]`, 11 `[3,4]`; way10 point 1 → C. `Nodes[2].Point == C` and `Nodes[3].Point == C`; ways unchanged. |
| 9 | Untouched imported data unchanged | Versions 2,5; tagged node 4; way 10 v7 `[1,2,4]`; way 11 `[2,3]`. Identical node keys/versions/tags, way versions/node ids; `NextNodeId == -1`, `NextWayId == -1`. |
| 10 | Deleting way removes only its exclusive untagged nodes | Nodes 1@A, 2@B(tagged `highway=crossing`), 3@C, 4@D, 5@E; ways 10 `[1,2,3,4]`, 11 `[4,5]`; node feature for node 3; `MarkClean()`; remove way-10 feature. Way 10 gone; nodes `[2,3,4,5]`; `OsmChangeSerializer.Build` → `DeleteCount == 2`, create+modify 0. |
| 11 | Keeps nodes that were already unreferenced | Nodes 1,2,99; way 10 `[1,2]`; remove way-10 feature. Only `[99]` remains (1,2 pruned because referenced at baseline; 99 was never referenced). |
| 12 | Modifying unrelated node preserves relation members outside downloaded data | Node 1 tagged `name=junction`, 2, 3; way 10 `[1,2,3,1]`; relation 20 v4 members `[Way 10 outer, Way 99 inner, Node 98 label]`, `type=multipolygon`; add node-1 feature and relation feature; `MarkClean()`; change node-1 `name` to `updated`. `Build(99)`: `ModifyCount == 1`, only `<node>` in `<modify>`, no `<relation>`; `build.Dataset.Relations[20].Members` still all three. |
| 13 | Deleting relation keeps its untagged member nodes | Nodes 1,2,7; way 10 `[1,2]`; relation 20 members `[Way 10 outer, Node 7 label]`; relation feature with empty Parts; `MarkClean()`; remove relation feature. Relation 20 gone; nodes `[1,2,7]` remain (node 7 was relation-only, not in `referencedBeforeEdits`). |
| 14 | Removing middle vertex deletes its untagged node | Way 10 `[1,2,3]`; remove feature point index 1. Way `[1,3]`; nodes `[1,3]` (node 2 pruned). |
| 15 | Removes node detached in dataset since baseline | Way 10 `[1,2,3]`; clone Osm, set `edited.Ways[10].NodeIds = [1,3]`, `document.Osm = edited`; remove feature point 1 and `NodeReferences[1]`. Way `[1,3]`; nodes `[1,3]`. |
| 16 | New point on vertex inserted into existing way shares one node | Way 10 `[1,2]`; insert `join=(103.805,1.305)` at index 1; new POI at `join` tagged `amenity=bench`. `Nodes.Count == 3`; `Ways[10].NodeIds[1] == poi.Osm.Id`; node has `amenity=bench`. |
| 17 | Moved vertex after insert keeps its node | Way 10 `[1,2,3,4]`; insert at index 1; move original C (now index 3) to `movedC=(103.8205,1.3205)`. `NodeIds.Count == 5`; `NodeIds[3] == 3`; `Nodes[3].Point == movedC`; `Build` → `CreateCount == 1`, `DeleteCount == 0`. |
| 18 | Move next to insert creates new node but keeps geometry | Way 10 `[1,2,3]`; insert at 1; move B (now index 2) to `(103.8105,1.3105)`. Way node points are `[A, inserted, movedB, C]`; node 2 removed. |
| 19 | Dragged junction after insert stays shared regardless of order | Ways 10 `[1,2,3]`, 11 `[3,4]`; way 10 insert at 1 and move its C (index 3) to `movedJ=(103.8205,1.3205)`; way 11 first point → `movedJ`. `Nodes.Count == 5`; `Ways[11].NodeIds[0] == Ways[10].NodeIds[3] == 3`; `Nodes[3].Point == movedJ`. |
| 20 | Restoring deleted way recreates its nodes without changes | Nodes 1@A v2, 2@B v3; way 10 v4 `[1,2]` `highway=service`; remove feature → sync gives empty Nodes/Ways; re-add same feature → way 10 `[1,2]` v4, nodes 1 v2 / 2 v3 at A/B; `Build` total count 0. |

Serializer-level tests exercising sync:
- `Build_SeparatesCreatedModifiedAndDeletedFeatures`: deleted way feature not in doc; modified node; new way → create 3 (2 nodes + 1 way),
  modify 1, delete 1.
- `Build_ReversedWayReordersNodeReferencesWithoutMovingNodes`: reversed parts `[C,B,A]` → way `NodeIds [3,2,1]`, nodes unmoved, 1 modify.
- `Build_CompactOsmBaselineStillDetectsDeletedWay`: compact baseline, clear features → delete way 10 + nodes 1,2 (3 deletes), dataset empty.
- `Build_MovingSharedWayNodeModifiesOneDatasetNode`: move shared node 2 in way 10 only → node 2 modified once; way 11 not modified;
  live `secondWay.Parts[0][0]` still old `shared` (snapshot isolation).
- `Build_ModifyingUnrelatedNodePreservesRelationMembersOutsideDownloadedData` (= #12).
- `SaveAsync_OsmXmlReusesOriginalWayNodesAfterInsertedPoint`: `["1", createdNodeId, "2", "3"]`.
- `ImportAsync_OsmXmlResolvesWaysAndMetadata`: node feature `Osm.Id 1`, way feature `Osm.Version 4`, 3 points, compact history assertions.

---

## 5. `DocumentExportPathService` (`Services/DocumentExportPathService.cs`) — static, pure

All methods take the document's `SourcePath`/`Name` (getters proxy the active layer) and return **strings only**; no files are
created or written. C# `System.IO.Path` semantics (see port notes for macOS).

- `string CreateDefaultFileName(MapDocument document, string extension)`:
  - null document → `ArgumentNullException`.
  - `baseName = GetFileNameWithoutExtension(document.SourcePath ?? document.Name)`.
    If `SourcePath` is non-null it is used even when empty/whitespace (then `baseName` is empty and `Name` is ignored).
  - `baseName` blank/whitespace → `"map"`.
  - Return `baseName + extension` (concatenation; no dot handling; callers pass `".geojson"`, `".gpx"` etc.).
  - Edge cases: `SourcePath = "data/city.osm"` → `"city.geojson"`; `SourcePath = null, Name = ""` → `"map.gpx"`;
    `SourcePath = null, Name = "Untitled map"` → `"Untitled map.gpx"` (spaces preserved); name `"city.tar.osm"` → `"city.tar"`;
    a leading-dot-only name such as `".osm"` produces an empty base name under .NET rules → fallback `"map"` (verify against
    the .NET reference when porting dotfiles).
- `string? CreateSiblingPath(MapDocument document, string extension)`:
  - null document → `ArgumentNullException`.
  - `string.IsNullOrWhiteSpace(document.SourcePath)` → null.
  - `directory = GetDirectoryName(GetFullPath(SourcePath))`; if blank/whitespace → null.
  - `baseName = GetFileNameWithoutExtension(SourcePath)`; if blank → `GetFileNameWithoutExtension(document.Name)`; if still blank → `"map"`.
  - Return `Path.Combine(directory, baseName + extension)`.
  - Test: `SourcePath = <tmp>/documents/city.osm`, extension `".gpx"` → `<tmp>/documents/city.gpx` (directory from full path).
  - Test: default `new MapDocument()` (`SourcePath` null) → null.
- `string? CreateParentPath(MapDocument document)`:
  - null document → `ArgumentNullException`.
  - `string.IsNullOrWhiteSpace(SourcePath)` → null.
  - `sourcePath = GetFullPath(SourcePath)`; `directory = GetDirectoryName(sourcePath)`; if blank → null.
  - `parent = Directory.GetParent(directory)`; if null → null (root directory or no containing directory).
  - Return `Path.Combine(parent.FullName, GetFileName(sourcePath))` (keeps file name and extension; only the directory moves up one level).
  - Test: `SourcePath = <tmp>/exports/nested/city.geojson` → `<tmp>/exports/city.geojson`.
  - Note: `CreateParentPath` uses `Directory.GetParent` (filesystem-aware) whereas the other two are lexical `Path` operations.

Observed test cases (`DocumentExportPathServiceTests`):
- `CreateDefaultFileName` with `Name="ignored.osm"`, `SourcePath=data/city.osm`, ext `.geojson` → `"city.geojson"`.
- `CreateDefaultFileName` with `Name=""` → `"map.gpx"`.
- `CreateSiblingPath` / `CreateParentPath` as above.

---

## 6. Threading, ownership and side effects

- **Model/editing objects are single-threaded (UI thread)**: `MapDocument`, `MapDataLayer`, `MapFeature`, `MapEditDataset`,
  `EditorSession`, `SelectionService`, `EditCommandStack` have no locks. All mutations must happen on the main thread; any
  background work must use snapshots (`MapDocument.CreateSnapshot`) or immutable copies (`MapFeature.Clone` data).
- **Events** (`SelectionService.Changed`, `EditCommandStack.Changed`) fire synchronously on the mutating thread after state is
  consistent. Do not mutate the subject from inside a handler in a way that re-enters the same operation (no re-entrancy guards).
- **Background import**: `SpatialDataService.ImportAsync` constructs a fresh document in `Task.Run` and calls `MarkClean` there;
  the document is not shared until the task completes. `MapFeatureSpatialIndex.Build` and all pure services
  (`GeoConverter`, `GeoMeasurement`, `LocalMetricFrame`, `TileRenderLayout`, `DocumentExportPathService`,
  `OsmNodeReferenceMatcher`, `SharedVertexLog/Locator`) are stateless and safe on any thread.
- **Snapshots**: `CreateSnapshot` is the isolation primitive for background upload/autosave/validation; it deep-clones features and
  OSM datasets but shares nothing mutable. `OsmChangeSerializer.Build` and `DocumentBackupService` use it.
- **Live save hazard**: `SpatialDataService.SaveAsync` passes the live document into `WriteFormat` inside a `Task.Run`
  (`WriteSnapshotAsync` clones first, `SaveAsync` does not). OSM XML save calls `OsmDocumentSync.Synchronize(document)`, which
  **mutates the live document** (feature parts/Osm, `document.Osm`) and then sets `SourcePath/SourceFormat/Name/MarkSaved` on the
  worker thread. In the macOS port, take a snapshot before background serialization or serialize on the main thread with an
  immutable snapshot; never edit concurrently.
- **`OsmDocumentSync.Synchronize` ownership**: it mutates `document.Osm`, every active-layer `feature.Osm`, and refreshes
  `feature.Parts`/`GeometryType`/`InvalidateGeometry()` on the document passed to it. It does not dirty layers or touch baseline
  history. Callers that must preserve the visible document (upload build, validation) pass a snapshot.
- **`MapFeatureSpatialIndex.Query`**: lazy iterator mutating shared `_seenStamps`/`_queryStamp`; do not enumerate the same index
  concurrently or interleaved (duplicate results possible). Materialize (`.ToList()`) before crossing threads.
- **Caches**: `MapFeature._cachedBounds/_cachedCoordinateCount`, `MapDataLayer._cachedBounds/_spatialIndex`,
  `MapDocument._cachedBounds` are unsynchronized. `MapDataLayer.QueryFeatures` lazily builds the spatial index from the current
  `Features` list on first call after invalidation.
- **Rendering filter layering**: `MapDataLayer.QueryFeatures` applies layer `IsVisible` and `Opacity > 0`, not `feature.IsHidden`;
  `VectorRenderPlanner` filters `feature.IsHidden`, viewport intersection, feature/coordinate budgets and counts hidden/outside/omitted.
- **Determinism**: dictionaries (`HashSet`/`Dictionary`) do not guarantee iteration order in .NET; tests that depend on order use
  lists (`Features`, `DataLayers`, parts, `History`, sorted `OrderBy`). Do not build behavior on dictionary enumeration order
  (e.g., `NodeCoordinateIndex` "first wins" for coincident nodes depends on `dataset.Nodes.Values` insertion order in practice).

---

## 7. Cross-cutting invariants and constants

- **Constants**: `GeoConverter.TileSize = 256`, `MaxLatitude = 85.05112878`, `MinZoom = 0`, `MaxZoom = 22`;
  `GeoTile`/spatial index constants (`0.05`, `0.0025`, `1.0`, `16`, `256`, `65_536`, `512`, `65_536`);
  `LocalMetricFrame.EarthRadiusMeters = 6378137.0`; `GeoMeasurement.EarthRadiusMeters = 6371008.8`;
  `MapCoordDisplay` height 26, padding 8/0, font 11 monospaced.
- **Two Earth radii — do not unify**: geodetic/measurement (haversine, spherical area, human-readable lengths in status text)
  uses mean radius `6371008.8`; projection-adjacent metric helpers (`LocalMetricFrame`, `GeoConverter.GetMetersPerPixel`,
  `MapEditService` metre offsets, Web Mercator) use WGS84 semi-major `6378137.0`. Tests pin both (111195 m/degree vs
  0.0000179663057 degrees for 2 m at equator).
- **Coordinate ordering**: `GeoPoint(Longitude, Latitude)`, `GeoBounds(MinLon, MinLat, MaxLon, MaxLat)`,
  GeoJSON `[lon, lat]`, pixel `(X = east, Y = south)`, `PixelXYToLatLon` returns `(Lat, Lon)`, `LatLonToTileXY` returns
  `(TileX, TileY)`; `TileRenderLayout` `centerPixel*` are world pixels; `LocalPoint(X east, Y north)`.
- **Closed rings**: general closed ring = `count > 2 && first == last`; OSM closed-way / polygon detection = `count > 3 &&
  first == last`; relation outer rings require `count > 3 && first == last`. Closing duplicate is skipped by
  `SharedVertexLocator`/`VertexShareIndex`, `FeatureMeasurementService.CountVertices`, `AreaSquareMeters` (when closed), and reused
  as first node id in way reconciliation.
- **Temporary ids**: negative, allocated downwards, normalized to `min(-1, minNegative - 1)`; pruning treats `< 0` as temporary.
  Positive ids are persisted OSM ids and are never reassigned.
- **Dirty vs revision**: `Revision` counts content mutations (including preview edits with `markDirty: false` and draft-line
  insert/remove); `IsDirty` is per layer, OR-ed by document, restored by command undo; `MarkClean`/`MarkSaved` only clear the
  active layer's flag.
- **Feature id uniqueness**: `CaptureOsmHistory` (non-compact), `FeatureFilterService.EvaluateAll` and
  `MapDataLayer.CreateSnapshot`-style `ToDictionary(feature => feature.Id)` throw on duplicate feature ids within a layer.
  `MapEditDataset.AddFeature` does not check id uniqueness (only object presence).

---

## 8. Port notes (Swift / ObjC, macOS 10.13)

### 8.1 Suggested module split

`WOSMCore` (pure Swift, `Foundation` only — no AppKit; unit-testable without UI):
- Models: `GeoPoint`, `GeoBounds`, `OsmDataset` + primitives, `MapFeature` + metadata, `MapDocument`, `MapDataLayer`,
  `MapFeatureSpatialIndex`, `FeatureFilterDefinition/Result`, `ValidationIssue` + enums, `TagPreset` family, `MapLayerKind`.
- Pure math/layout: `GeoConverter`, `GeoMeasurement`, `FeatureMeasurementService`, `LocalMetricFrame`, `TileRenderLayout`,
  `DocumentExportPathService`, `SharedVertexLocator`, `VertexShareIndex` + `SharedVertexFollowers`, `OsmNodeReferenceMatcher`.
- Editing: `MapEditDataset`, `EditorSession`, `EditCommandStack` + commands, `SelectionService`, `OsmDocumentSync`
  (pure Swift; it only touches model objects).
- `MapDisplayTransform` as a thin Swift type over a `ProjectionTransforming` protocol; projections themselves native.

`WOSMNative` (ObjC / ObjC++):
- `ProjectionService` backing: no ProjNet on macOS. Preferred: link a static/vendored **PROJ** (C API; `proj_create_crs_to_crs` /
  `proj_create` with `+proj=longlat +datum=WGS84` and the WKT strings in §2.2) behind an ObjC wrapper; the wrapper must implement
  the normalization/alias table and error-message contracts in §2.2 (they are user-visible and pinned).
  Minimal alternative (if avoiding PROJ): implement inverse/direct **ellipsoidal Mercator (1SP)** for `cgcs2000:mercator` and
  **Transverse Mercator** (UTM, k0 = 0.9996, FE = 500000, lat0 = 0, CM 9°/15°) on GRS80/CGCS2000, spherical Web Mercator
  (`R = 6378137`, or `ProjNet`'s WebMercator), and identity datum shifts for geographic ids (`TOWGS84[0,0,0,0,0,0,0]`).
  Tests pin only: CGCS2000 Mercator `(0,0)→(0,0)`, ETRS89 UTM33N `(391779.26,5820072.16)→(13.405,52.52)`, Web Mercator round trip.
- Any WKT-based custom projection must reproduce ProjNet parsing errors as `InvalidDataException` equivalents with the exact
  messages in §2.2.
- WPF/UI adapters that are out of `WOSMCore`: `MapCoordDisplay` → AppKit `NSView` (or `NSTextField` strip) implementing the
  `MapCoordDisplaying` protocol; `VertexHit.ScreenPoint` → `CGPoint`; `System.Windows.Size/Rect` → `CGSize/CGRect`.
- Keep OSM XML/PBF, GeoJSON, Shapefile, KML/GML/GPX codecs and network/OAuth in their own native/codec modules (separate specs);
  they consume the model types from `WOSMCore`. Use system `libxml2`/`FoundationXML` and a C protobuf reader or vendored
  library for PBF.

### 8.2 macOS 10.13 constraints

- Embed the Swift standard library (`ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES = YES`); no Swift concurrency runtime on 10.13.
  **Do not use** `async`/`await`, `Task`, `actor`, `@MainActor`, `Combine`, `SwiftUI`, `async` URLSession APIs.
  Use GCD (`DispatchQueue.main.async` / background queues), completion handlers/delegates, `NSNotificationCenter`, KVO, AppKit.
- Avoid APIs newer than 10.13: `UniformTypeIdentifiers`/`UTType` (macOS 11), `NSColor.controlAccentColor` (10.14), Dark Mode
  appearance APIs (10.14), diffable data sources (10.15/10.16), `URLSessionWebSocketTask` (10.15), SwiftUI/Combine (10.15).
  Guard anything 10.14+ with `if #available(macOS 10.14, *)` or omit.
- Architecture: macOS 10.13 is Intel-only. Building `arm64` with deployment target 10.13 is not supported by the linker.
  Either (a) ship `x86_64` (min 10.13; runs on Apple Silicon under Rosetta), or (b) build two slices — `x86_64` min 10.13 and
  `arm64` min 11.0 — and `lipo` them (universal binary then requires 11.0 on arm64, 10.13 on Intel). Choose per distribution.
- Avoid `Result`-only patterns? `Result` is Swift 5 stdlib (fine). Foundation `JSONEncoder`/`JSONDecoder`/`NumberFormatter`/
  `DateFormatter` exist; no `FormatStyle` (macOS 12).
- Use `os_log`/`Logger` is macOS 11 (`os.Logger`) → use `os_log` C API or `NSLog`/custom logger on 10.13.

### 8.3 Hazards and parity traps

1. **`double.Epsilon`** is `Double.leastNonzeroMagnitude`. All `abs(x) < double.Epsilon` / `<= double.Epsilon` guards are
   effectively `x == 0` checks.
2. **Formatting**: C# `F1/F0/F2` plus explicit `MidpointRounding.AwayFromZero` threshold checks produce the pinned strings
   (`"100 m"`, `"1.00 km"`, `"100.00 ha"`). Reproduce threshold logic with half-away-from-zero rounding on the stated
   precision, and locale decimal separators via `NumberFormatter` (tests: invariant and `de_DE`). `MapCoordDisplay` DMS seconds
   `00.0` rounding can print `60.0″` without carrying to minutes; replicate or document as a known quirk.
3. **String comparison**: ordinal tag keys/ids vs Swift canonical String equality; `OrdinalIgnoreCase` roles/types vs locale-aware
   comparisons. Projection aliases are trimmed + ASCII case-insensitive.
4. **Reference identity**: `MapFeature`, `MapDataLayer`, `MapEditCommand` histories and `SelectionService` use object identity;
   Swift classes must not be value-compared. `MapEditDataset.AddFeature` rejects duplicates by object, not id.
5. **`GeoPoint` dictionary semantics**: .NET treats NaN == NaN and ±0 equal; Swift `Double` NaN is not `==` itself. Use a
   canonical `GeoKey` if any NaN/invalid point can reach a dictionary (`NodeCoordinateIndex`, `VertexShareIndex`,
   `MapFeatureSpatialIndex` cells use ints, `AreaSquareMeters` distinct check). Normal code paths use valid points only.
6. **Stale caches**: any direct mutation of `Parts`, `Features`, or `DataLayers` must be followed by `InvalidateGeometry()` /
   `InvalidateSpatialIndex()`. Prefer all edits through `MapEditDataset` (which invalidates and bumps Revision).
7. **Spatial index edge semantics**: `Query(invalid viewport)` and `Query(viewport covering > 65,536 cells)` return **all**
   features unfiltered; invalid-bounds features are excluded for valid viewports; hidden features are not filtered by the index.
8. **Deferred queries**: `MapDocument.QueryFeatures` and `MapDataLayer.QueryFeatures` return lazy sequences; `MapFeature.Points`
   is lazy. Materialize when crossing threads or mutating collections.
9. **Projection fallback**: unknown projection ids silently normalize to `epsg:4326`; `MapDisplayTransform.Create` returns the
   `Identity` singleton for null options / WGS84 with zero offsets; non-identity transforms clamp latitude to ±85.05112878 and
   longitude to ±180 in **both** directions and return `(NaN, NaN)` for non-finite results.
10. **Two radii** (§7); **longitude/latitude ordering** everywhere; **pixel Y down**; `PixelXYToLatLon` returns `(Lat, Lon)`.
11. **`OsmDocumentSync` ordering matters**: replicate rank table (0..5), the closing-vertex-first rule in `ReconcileWayNodes`, the
    "POI creates its own node even if coincident" rule, "matched node moves only when edited vs original/ref", "unmatched point
    joins node indexed at exact coordinate", pruning sets (`referencedBeforeEdits` from ways only, including baseline
    `OriginalOsm`), and relation geometry validation throws. The 20 cases in §4.9 are the parity suite; keep them verbatim.
12. **Compact vs full OSM history**: `MarkClean(compactOsmHistory: true)` stores `_originalOsm = Osm` (same object) and history
    features with empty `Parts`; this changes `HasOriginalVertexCount` (always true) and `HasRelationGeometryChange` baseline
    derivation. Preserve the `OriginalOsm` aliasing identity semantics only if needed; what tests require is: after OSM import,
    `OriginalOsm` equals/represents the same dataset content and `OriginalFeatures` entries have empty `Parts`.
13. **`EditorSession` draft line** is a real feature inserted into the active layer at draft start (revision increments, dirty stays
    false) and removed/re-added through `AddFeatureCommand` on finish; `FinishDraftLine` discards drafts (returns null) for
    insufficient geometry and leaves the draft removed. `RemoveLastDraftLinePoint` leaves an empty-part draft in place.
14. **`MapDocument` proxying**: `Name/SourcePath/SourceFormat` proxy the active layer; `IsDirty` setter affects only the active
    layer while the getter is OR across layers; `MarkClean`/`MarkSaved` clear `IsSelected` on every feature but only clear dirty on
    the active layer; switching `ActiveDataLayer` must validate membership (throw) and sync metadata.
15. **`.NET Path` parity**: implement `CreateDefaultFileName/CreateSiblingPath/CreateParentPath` with exact .NET rules
    (lexical `GetFullPath` resolves relative paths against the process current directory — for a GUI app, resolve relative source
    paths against the document directory first or keep absolute paths; test only uses absolute temp paths and relative `data/city.osm`
    for the default-name test). Preserve `SourcePath ?? Name` (empty non-null `SourcePath` shadows `Name`), fallback to `Name` in
    `CreateSiblingPath`, `"map"` fallback, and `Directory.GetParent` returning nil at root.
16. **Thread confinement**: UI-thread ownership for all mutable models; snapshot for background work; never call `Synchronize`
    on a live document from a background thread (see §6 live-save hazard).
17. **Events and `@escaping`**: `SelectionService.Changed`/`EditCommandStack.Changed` are simple synchronous notifications; expose
    as delegate closures/NotificationCenter on the main thread. Keep callbacks escaping-free or synchronous to avoid retain cycles
    between editor session, selection service, and document.

### 8.4 Test parity checklist (already in C#; mirror as XCTest in `WOSMCoreTests`)

- `GeoConverterTests`: clamp, tile counts, tile XY, meters-per-pixel, pixel round trip.
- `GeoMeasurementTests`: distance, bearing, length, area, format length/area (incl. de-DE), feature measurement aggregation.
- `TileRenderLayoutTests`: request ordering, contains, placement (both overloads), visible range, snap, coverage.
- `DocumentExportPathServiceTests`: default file name, sibling, parent, null source.
- `SharedVertexLocatorTests` + `VertexShareIndexTests`: all cases in §3.3.
- `OsmDocumentSyncTests`: all 20 cases in §4.9; plus serializer cases pinning reversed ways, compact baseline, shared-node move, and
  inserted-point node reuse.
- `SpatialDataServiceTests` projection/display subset: CGCS2000 Mercator, ETRS89 UTM33N, Web Mercator import, reversible metric offset.
- `VectorRenderPlannerTests` spatial-index subset: dense local cells, viewport culling, multi-cell dedupe.
- `MapEditServiceTests` editing subset: draft line lifecycle (all 6 cases), command undo/redo, dirty/revision, bounds invalidation,
  layer routing, hidden flags, OSM metadata undo, `MoveVertex` ring closure.
- `FeatureFilterServiceTests`, `ValidationServiceTests`, `PresetToolbarServiceTests`: model semantics and equality/concrete outputs.
- `MapDataLayerSelectionServiceTests`, `EditCommandStackHistoryTests`, `OsmChangeSerializerTests` (selected): document metadata
  proxying, per-layer dirty behavior, snapshot isolation, history navigation.
- No existing tests: `SelectionService`, `MapCoordDisplay`, `GeoBounds` unit-level, `OsmNodeReferenceMatcher` directly,
  `MapLayerKind`; add focused XCTests for these when porting (especially `MapCoordDisplay.FormatCoordinates` outputs and
  `SelectionService.Set` change notification). 
