# 02 — Editing, Topology, Validation, and Interaction

Audience: Swift/Objective-C implementers of WOSM for macOS. The C# source is
normative unless a section is marked **macOS port decision**. Deployment target
is **10.13 High Sierra**: no `async`/`await`, Combine, SwiftUI, actors,
`@MainActor`, property wrappers, `Result` (Swift 4.2), or APIs newer than 10.13.

Source files covered (`src/WPF-OpenStreetmap-Editor/`):
`Services/{MapEditService,EditCommands,EditCommandStack,MapEditDataset,EditorSession,TopologyEditService,VertexEditService,NodeJoinService,GeometryAlignService,BuildingRectangleService,BezierPenPath,BezierAnchor,DrawSnapService,VectorMapInteraction,EditKeyboardCommandParser,SimilarFeatureSelector,FeatureMeasurementService,GeoMeasurement,TopologyValidationRules,TopologyValidationSupport,ValidationService,ValidationRules,FeatureFilterService,FeatureSearchService,ReferenceImageGeometry,MapFeatureLabeler,RelationEditCommands,PatchFeaturesAttributesCommand,SetFeaturesAttributesCommand,VertexShareIndex,SharedVertexLocator,LocalMetricFrame,GeoConverter,MapDisplayTransform}.cs`,
`Models/{MapFeature,MapDocument,OsmDataset,GeoPoint,ValidationIssue,FeatureFilterDefinition}.cs`,
`MainWindow.{xaml.cs,VertexEditing,BuildingTool,PenTool,SelectionTools}.cs`, matching tests.

Conventions:

- **Behavior** = normative C#, including quirks (many are pinned by tests).
- Coordinates are `(Longitude, Latitude)` degrees (WGS84). Screen pixels grow
  **downward** (WPF); set `NSView.isFlipped = true` so screen math ports as-is.
- "Closed ring" = `part.count > 2 && part[0] == part[last]` with exact
  `GeoPoint` equality (`NaN != NaN`, `-0.0 == 0.0`).
- Pixel tolerances are **screen pixels at current zoom** unless named `Meters`.
- **C# `double.Epsilon` is ~4.94e-324**, not machine epsilon. Every
  `<= double.Epsilon` check in source means "effectively zero". In Swift use
  `Double.leastNonzeroMagnitude` (or `== 0`), never `Double.ulpOfOne`.

---

## 1. Shared model and geometry primitives

- `GeoPoint(Lon, Lat)` record struct; `IsValid` = both finite, lon ∈ [-180,180],
  lat ∈ [-90,90]; exact value equality used as dictionary keys.
- `GeoBounds(MinLon,MinLat,MaxLon,MaxLat)`: `IsValid` finite and ordered;
  `Center` midpoint; `Intersects` inclusive; `FromPoints` skips invalid points
  and returns all-`NaN` when empty.
- `MapFeature` (class; reference identity matters): `Id` default = lowercase
  32-hex GUID `"N"`; `GeometryType ∈ Point|LineString|Polygon`; `Parts`;
  `Attributes` ordinal dictionary (C# order = insertion order in practice;
  label fallback, paste, search depend on it); `Osm: OsmFeatureMetadata?`
  (`PrimitiveType ∈ Node|Way|Relation, Id, Version, NodeReferences:
  [OsmNodeReference(Id, Version, Point)]`); `IsHidden`; `IsSelected`; cached
  `Bounds`/`CoordinateCount` (call `InvalidateGeometry()` after editing parts).
- `MapDocument`: `DataLayers` (≥1), `ActiveDataLayer`; `Features/Osm/
  OriginalFeatures` forward to active layer; `Revision++` on every
  `MarkContentChanged`; `IsDirty` = any layer dirty. `MapDataLayer`: `Features`,
  `Osm`, `IsVisible`, `Opacity`, `IsDirty`, `QueryFeatures(viewport)`.
- `OsmDataset`: `Nodes/Ways/Relations` keyed by `Int64`; `NextNodeId/WayId/
  RelationId` start `-1` and decrement for temporary negative ids;
  `CreateNode/CreateWay/CreateRelation` allocate `NextX--`, version 1, copy tags;
  `NormalizeTemporaryIds()` resets each counter to
  `min(-1, minExistingNegativeId − 1)` (or `-1`).
- `OsmNode(Id,Version,Point,Tags)`, `OsmWay(Id,Version,NodeIds,Tags)`,
  `OsmRelation(Id,Version,Members,Tags)`, `OsmRelationMember(Type,Id,Role)`.
- `MapEditDataset`: wraps optional `MapDocument`; every mutation bumps
  `Revision`, invalidates layer + document spatial indexes, and sets the owning
  layer dirty when `markDirty: true`.

**LocalMetricFrame** (equirectangular around origin; accurate within km):
`EarthRadiusMeters = 6378137.0`; `mLat = R*π/180`;
`mLon = mLat * cos(clampLatitude(origin.Lat))`; `Project` → `(Δlon*mLon,
Δlat*mLat)` (X east, Y north); `Unproject` clamps lon to [-180,180], lat to
±85.05112878, lon offset 0 if `|mLon| <= eps`; `GetDelta(start,end)` projects
differences. **Discrepancy to preserve:** `LocalMetricFrame`/`MapEditService`
and `GeoConverter.GetMetersPerPixel` use `6378137.0`, while `GeoMeasurement`,
`TopologyEditService` simplification, and `TopologyValidationSupport` use mean
radius `6371008.8`.

**GeoConverter**: `TileSize 256`, `MaxLatitude 85.05112878`, zooms 0..22;
`ClampLatitude`; `GetTileCount(z) = 1 << z`; Web Mercator
`LatLonToPixelXY`/`PixelXYToLatLon`/`LatLonToTileXY`;
`GetMetersPerPixel(lat,z) = 2π*6378137*cos(lat)/(256*2^z)`.

**MapDisplayTransform**: document→display CRS projection + `(OffsetX,OffsetY)`
in display CRS units, and inverse; identity short-circuits when WGS84 and both
offsets `< double.Epsilon`; invalid points pass through; results clamped to
valid lon/lat, non-finite → `(NaN,NaN)`. All interaction code applies
`DocumentToDisplay` before Web Mercator and `DisplayToDocument` after inverse.

**GeoMeasurement** (earth radius `6371008.8`): haversine `DistanceMeters`;
`BearingDegrees` 0=N, 90=E, in [0,360); `LengthMeters` = sum consecutive
distances (no implicit close); `AreaSquareMeters` = Chamberlain–Duquette
`|Σ Δλ(prev→next)*sin(lat_i)| * R²/2`, open/closed, any winding, 0 if <3
distinct vertices (closing duplicate excluded), antimeridian unsupported.
`FormatLength(m)` (supplied provider, default current culture): if
`round(m,1,awayFromZero) < 100` → `F1 m`; else if
`round(m,0,awayFromZero) < 1000` → `F0 m`; else `F2 km`. Examples (invariant):
`99.96→"100 m"`, `999.6→"1.00 km"`, `12.34→"12.3 m"`, `12345678→"12345.68 km"`.
`FormatArea(m²)`: `round(m²,0,away)` < 10,000 → `F0 m²`; < 1,000,000 → `F2 ha`
(÷10,000); else `F2 km²` (÷1,000,000). `9999.4→"9999 m²"`,
`999999→"100.00 ha"`, `1234567→"1.23 km²"`; de-DE yields `12,3 m`, `1,23 km²`.

**MapEditDataset helpers**: `AddFeature` fails if feature already in any layer;
inserts into active layer at `clamp(index ?? count)`. `RemoveFeature` finds its
layer. `RemoveFeatures` dedups, keeps index ≥ 0, orders by `(layer.Id, index)`
(string ordinal), removes descending per layer; returns `FeaturePlacement`s;
empty → no mutation. `RestoreFeatures` iterates placements by index ascending,
skips present features, uses recorded layer or active layer, inserts at clamped
index. `SetFeatureHidden` defaults `markDirty:false`. `AppendPoint` returns new
index or null. `RemovePointAt`, `ReplaceParts` deep-copy parts and invalidate.
`CaptureDirtyState`/`RestoreDirty` snapshot per-layer `IsDirty`.
`MarkContentChanged(feature(s), markDirty)` bumps revision and dirties owning
layer(s).

---

## 2. Undo/redo command framework

`IEditCommand { Description; bool Execute(dataset); void Undo(dataset) }`.
Failed `Execute` returns `false`, must leave the document unchanged (capture
dirty state first; restore on failure), and is not pushed.

`EditCommandStack(dataset)`: `_history`, `_position`; event `Changed`.
`CanUndo = position > 0`, `CanRedo = position < count`, `UndoDescription/
RedoDescription` peek adjacent command. `History` yields
`EditHistoryEntry(Position = index+1, Description, IsApplied = index < position)`.
`Execute`: on success truncate `[position, count)` (discard redo branch), append,
`position++`, fire `Changed`. `Undo`: undo `history[position-1]`, `position--`,
fire. `Redo`: execute `history[position]`; false → fire `Changed`, return false
(position unchanged); true → `position++`, fire. `MoveToHistoryPosition(t)`:
`t ∈ [0,count]` else `ArgumentOutOfRangeException`; undo/redo until there,
return false if a step fails. `Clear`: empty history/position if non-empty, fire.

`EditorSession`: owns `Dataset`, `CommandStack`, `DraftLine` (a `MapFeature`
temporarily in the active layer with `markDirty:false` so it renders/selects
without dirtying). `ReplaceDocument` cancels draft, swaps document, clears
history. `AddDraftLinePoint` ignores invalid points, lazily creates a
`LineString` with one empty part, adds (not dirty), appends (not dirty).
`RemoveLastDraftLinePoint` pops. `CancelDraftLine` removes draft. `FinishDraftLine`
detaches/removes draft (not dirty), then: `SinglePoint` with 1 point → Point;
`ClosedRing` needs ≥3 distinct points else returns null (draft lost), appends
first if needed, → Polygon; `Line`/default needs ≥2 points else null; executes
`AddFeatureCommand(completed, rememberedIndex)` and returns it on success.
MainWindow default completion is `SinglePoint`; if the first vertex was snapped
it downgrades to `Line` (single snapped click adds nothing).

Command inventory (descriptions verbatim; every command captures dirty state
and restores on Undo and on failed Execute):

| Command | Description | Preconditions / effect | Undo |
| --- | --- | --- | --- |
| `AddFeatureCommand(feature, index?)` | `Add feature` | Fails if present anywhere. Adds to active layer. | Remember current index, remove, restore dirty; redo re-inserts at index. |
| `AddFeaturesCommand(features, index?)` | `Add features` | Start = clamp(index ?? count), consecutive offsets; skips failures; none added → restore dirty, false. | Remove added, restore dirty; redo reuses placements, records actual index/layer. |
| `RemoveFeaturesCommand(features)` | `Remove features` | Document exists; false if none present. | `RestoreFeatures(placements)` (original order/layers), restore dirty. |
| `SetFeatureHiddenCommand(features, isHidden)` | `Hide features` / `Show features` | Only present features whose flag differs; false if none. Never dirties document. | Restore previous flags; restore dirty. |
| `SetFeatureAttributesCommand(feature, tags)` | `Update feature tags` | Present and changed. Ctor replaces all tags; `CreatePatch(feature, [(key, value?)])` sets non-null, removes null, ignores blank keys. | Restore exact previous tags, `MarkContentChanged(feature)`, restore dirty. |
| `SetFeatureOsmMetadataCommand(feature, metadata?)` | `Update OSM metadata` | Present and metadata differs (primitive,id,version,reference sequence). | Restore cloned previous, mark changed, restore dirty. |
| `SetFeaturePartsCommand(before[], after[])` | `Update feature geometry` | True only if some `after` feature is in doc and parts differ from matching `before` (deep-cloned at construction). | Apply `before` (`ReplaceParts`, `markDirty:false`), restore dirty. |
| `AppendFeaturePointCommand(feature, partIndex, point, addFeatureIfMissing, featureIndex?)` | `Append feature point` | Optionally adds feature; fails if part invalid (removes provisional feature). | Remove appended point; remove provisional feature; restore dirty. |
| `PatchFeaturesAttributesCommand(features, patch)` | `Update feature tags` | Blank keys dropped. Applies to present distinct features that change; false if none. `CreatePerFeature` dedups by feature (first wins). | Restore each changed feature's exact previous tags, mark changed, restore dirty. |
| `SetFeaturesAttributesCommand(features, attributes)` | `Paste feature tags` | False if doc missing or attributes empty; merges keys into each changed present feature (never removes other keys). | Restore exact previous tags, restore dirty. |
| `SetRelationMembersCommand(feature, members)` | `Edit relation members` | Document.Osm, feature.Osm, relation exist; false if members equal. Sets members and re-syncs feature geometry. | Restore members, parts, geometry type; `MarkContentChanged(markDirty:false)`; restore dirty. |
| `CreateRelationCommand(members, tags)` | `Create relation` | Requires document.Osm. Allocates negative relation id; adds renderable feature if any and exposes `CreatedFeature`; returns true. | Remove created feature + relation; restore dirty. Temp id counter not rolled back. |
| `TopologySnapshotCommand` (private) | `Reverse line`, `Simplify geometry`, `Split line`, `Combine lines` | Layer in doc; layer feature list reference-equal to build-time list; each captured feature's parts/metadata match; `layer.Osm` deep-equals build-time Osm. | Clear features, re-add `beforeFeatures` (same instances), overwrite captured parts/`Osm` metadata, set `layer.Osm` to clone of `beforeOsm`, invalidate, `Revision++`, layer dirty, restore dirty. |

Rules: undo snapshots hold live `MapFeature`/`MapDataLayer` references. A save
can mark clean between execute and undo; undo then leaves it clean. Pushing a
new command after Undo discards redo. MainWindow Undo first discards an
unfinished draft line, pen path, or building rectangle; Redo ignored while a
draft exists. After undo/redo selection is pruned to remaining features.

---

## 3. Geometry edit primitives (`MapEditService`)

Pure functions (never mutate inputs); offsets clamp lon to [-180,180], lat to
±85.05112878.

- `CopyFeatures` → deep clones with **same** Id, Osm, attributes, flags.
- `CreatePasteTags(features)` → merge attributes in iteration order: first value
  wins; a later different value removes the key and marks it conflicted
  forever. Result = non-conflicted keys (`{amenity:bench, name:North}` +
  `{amenity:bench, name:South, surface:wood}` → `{amenity:bench, surface:wood}`).
- `CreateNewCopies(features, reservedIds, Δlon, Δlat)`: new random Guid id until
  unused (adds to reserved set); parts offset+clamped; attrs copied; `Osm = nil`;
  `IsHidden = false`; `IsSelected = false`. Paste offset =
  `ScreenToGeo(center+(24,24)) − ScreenToGeo(center)` at current zoom, multiplied
  by paste count; Duplicate uses multiplier 1.
- `GetGeometryCenter(features)` → bounds centre or `(NaN,NaN)`.
- `MoveParts(parts, Δlon, Δlat)`, `MovePartsByMeters(parts, east, north,
  refLat)`: `Δlat = north/R*180/π`; `Δlon = east/(R*cos(refLat))*180/π` (0 if
  `|R cos| <= eps`); R = 6378137. `(2 m, 2 m, lat 0)` → `1.79663057e-5°` both.
- `RotateParts(parts, center, deg)`: frame at center; rotate
  `(x cos − y sin, x sin + y cos)` (positive = CCW, east→north); unproject.
  `(1,0)` by 90° about origin → `(0,1)`, `(0,1)` → `(-1,0)`. At lat 70,
  `(12.001,70)` → lat `70 + 0.001*cos 70°`, lon `12`. Interactive drag:
  `angleDegrees = -screenAngle*180/π` (clockwise drag = negative geographic);
  typed `r<deg>` applies `+deg`.
- `MoveVertex(parts, part, idx, point)`: invalid point/index → unchanged copy.
  For a closed ring, moving first or last index updates both ends.
- `ExtrudeSegment(parts, part, start, end, Δlon, Δlat)`: valid
  `0 <= start < end < count`; inserts `[offset(start), offset(end)]` at index
  `end` → `[..., origStart, offStart, offEnd, origEnd, ...]`. Ring
  `(0,0),(2,0),(2,2),(0,2),(0,0)`, seg 0→1, offset (0,-1) →
  `(0,0),(0,-1),(2,-1),(2,0),(2,2),(0,2),(0,0)`.
- `ExtrudeSegmentByMeters(..., east, north, refLat)` converts then extrudes.
- `ExtrudeSegmentNormalByMeters(..., distance)`: `refLat = avg endpoint lat`;
  metric segment vector `(east,north)`; normal `(-north, east)/len`
  (geographic left normal: east-pointing → north); zero-length → unchanged copy.
- `AddInnerSquareRingByMeters(parts, side)`: `side <= 0` or invalid bounds →
  copy; else appends a closed 5-point axis-aligned square (lon/lat) of `side`
  metres centred on the bounds centre, order SW→SE→NE→NW→SW (not clipped to
  existing rings).

**`OrthogonalizeParts`** (returns new parts; one shared frame + angle):

1. Copy; no parts → `[]`; no points → copies.
2. `frame = LocalMetricFrame(centroid of all points)` (closing duplicates
   included).
3. Dominant direction mod 90°: for each part, each consecutive segment
   `i=1..count-1` (closing segment included), skip zero length, `θ = atan2(dy,dx)`,
   accumulate `(cos 4θ, sin 4θ) * length`. Both sums `<= eps` → angle 0; else
   `angle = normalize(atan2(y,x)/4)` into `(-π/4, π/4]` ± π/2.
4. Per part: `isClosed`; `n = count-1` if closed else count; require
   `n >= 3` closed / `>= 2` open else return copy. `origin = frame.Project(
   centroid of the n vertices)`. Local points = project, subtract origin, rotate
   by `-angle` (`x' = x cos + y sin`, `y' = -x sin + y cos`). Build spans
   (`n` closed incl. last→first; `n-1` open): horizontal iff `|dx| >= |dy|`,
   value = midpoint of constant axis. Vertices: closed = intersection of
   incoming `(i-1+n)%n` and outgoing `i`; open endpoints = projected onto their
   single span; open interiors = intersection. Intersection: perpendicular
   (H,V) → `(V.value, H.value)`; both H → `(orig.x, avg(y))`; both V →
   `(avg(x), orig.y)`. Rotate by `+angle`, add origin, unproject. Closed parts
   append a copy of new first vertex.
5. Tests: every corner dot product ≤ 1e-10 in local frame, closure preserved,
   input unchanged (also at lat 70).

---

## 4. Vertex editing, node joining, shared-vertex propagation

**`VertexEditService`** (deep-copies; invalid indices/points → copy or null):

- `IsClosedRing(part)`: `count > 2 && first == last`.
- `InsertVertex(parts, part, segStart, point)`: invalid point/part or
  `segStart ∉ [0, count-1)` → unchanged copy; else insert at `segStart+1`.
  `[A,B,C]` seg 1 → `[A,B,X,C]`; `[A,B,C,D,A]` seg 3 → `[A,B,C,D,X,A]`.
- `RemoveVertex(parts, part, idx)` → `null` if invalid; closed ring needs
  `count >= 5` (else null): removing 0 or last removes both duplicates and
  re-closes with new first (`[A,B,C,D,A]` idx 0 or 4 → `[B,C,D,B]`); interior
  removes at idx (`[A,B,D,A]` after idx 2). Open needs `count >= 3` (else null):
  `[A,B,C]` idx 1 → `[A,C]`. `[A,B]`/`[A,B,C,A]` → null for any idx.
- `CloseRing(parts, part)`: invalid, `<3`, or already closed → copy; else append
  `part[0]`.
- MainWindow delete-vertex: only when pointer over map, a vertex is hovered,
  and no transform is active. Targets = `SharedVertexLocator` over intersecting
  features excluding Point features; grouped by feature; remove descending
  `(part, idx)`; if any returns null, abort whole delete with message
  `Main.Vertex.DeleteWouldCollapse` and no command. One `SetFeaturePartsCommand`.

**`SharedVertexLocator.FindTargets(features, VertexHit)`** (union of node id and
coordinate matches; invalid hit → `[]`):

1. `TryGetOsmNodeId(feature, idx)`: `Osm.PrimitiveType == Node` → always
   `Osm.Id`. `Way` → only if `Parts.count > 0`, `NodeReferences.count ==
   Parts[0].count`, idx in range, and `NodeReferences[idx].Point == Parts[0][idx]`;
   else false (stale refs after insert/remove are never trusted). Other types →
   false.
2. Node-id matches, in feature order: point features whose `Osm` node id equals
   `nodeId` → `(0,0)`; ways' **part 0 only**, indices `0..<count` (closing dup
   excluded) with aligned node id.
3. Coordinate matches: all parts, indices `0..<count` (closing dup excluded),
   exact equality.
4. Append normalized hit vertex (closing duplicate index → 0) if unseen.
5. Dedup by `(feature identity, part, idx)`; order: node-id, coordinate, self.

`VertexShareIndex.Build(features)` immutable snapshot: coordinates (all parts,
closing dup excluded) and node ids (part 0 only, aligned) → targets;
`FindTargets(point, nodeId?)` returns node-id matches then coordinate matches,
deduped.

**`SharedVertexFollowers`** (whole-feature transforms: move, rotate, align,
mirror, distribute, create circle, orthogonalize):

- Start of transform (before preview): build index from features whose bounds
  intersect edited bounds (or all features when bounds invalid/layer hidden).
  `FindFollowerFeatures`: scan every part/vertex of edited before-states
  (`nodeId` only part 0 when aligned), collect features not in edited set,
  first-seen order.
- `CreateFollowerStates(index, before, after, followerOriginals)`: copy
  followers' parts; for each edited feature with matching `after` and equal
  part count, each part with equal vertex count, each index where
  `before[i] != after[i]`: find targets of the old point (node id + old
  coordinate), skip edited/unknown features, apply `MoveVertex` to follower
  (keeps rings closed). Parts with changed vertex counts are skipped.
  Displacements accumulate across multiple moved points. Create Circle changes
  vertex counts, so MainWindow refuses it when any follower exists
  (`Main.Align.SharedNodesUnsupported`).
- Commit: one `SetFeaturePartsCommand` with edited features then follower
  originals as before/after. Drag previews followers with
  `ReplaceParts(markDirty:false)`; cancel restores. Vertex drag bypasses
  follower logic and moves all `SharedVertexLocator` targets directly.

**`NodeJoinService.JoinPointsToWays(points, candidates, projection,
segmentTolerance)`** (key `J`; MainWindow passes 14 px): points must be Point
features with exactly 1 part/1 point; candidates filtered to non-Point;
`working` starts as candidate list. For each point in order: snap via
`DrawSnapService.FindSnapTarget(working, screen, projection, vertexTolerance: 0,
segmentTolerance)`; require `Segment`; resolve copy→original; capture way
`before` on first touch; take pending `after` parts (or before); apply
`InsertVertex(parts, snap.PartIndex, snap.PointIndex, snap.Point)`; update
pending after; record point before and after `[[snap.Point]]`; replace the way
in `working` with a working copy carrying the new parts (so later points snap
to inserted vertices and segment indices stay valid). Return
`Before = wayBefore.values (first-touch order) + pointBefore (input order)`,
`After = wayAfter.values + pointAfter`, `JoinedCount = pointAfter.count`. No
ids allocated; sync merges coincident coordinates into one node. No snaps → both
lists empty. Test: 2 points near segment → count 2, way 4 points, inserted order
matches points, originals untouched.

---

## 5. Topology edit commands (`TopologyEditService`)

Factories return `TopologyEditCommandResult(Command, Error)` (`IsSuccess =
Command != nil`); all publish the private `TopologySnapshotCommand`. Common
preconditions: correct geometry type (line ops: `"The feature must be a line."`;
others `"Unexpected geometry type."`), feature in a dataset layer (`"The feature
does not belong to the edit dataset."`), single part (`"Multipart features are
not supported by this topology operation."`).

`TryGetWay(feature, osm, points, requireDataset)`: untracked feature
(`Osm == null`) passes with no OSM changes. Otherwise must be Way with
`NodeReferences.count == points.count` and reference points sequence-equal to
geometry (`"The feature does not have an exact OSM way-to-vertex mapping."`); if
dataset exists, `Ways[osmId]` must exist with `NodeIds` equal to reference ids
(`"The feature and underlying OSM way are out of sync."`), and every referenced
node must exist at the same coordinate (`"The OSM node coordinates are missing
or out of sync with the feature."`). If `osm == null` and `requireDataset` →
`"The OSM dataset is required to preserve topology for this operation."`.
MainWindow calls `EnsureTopologyMappingCurrent`: if any selected tracked way's
references are not aligned to its geometry, run a full document sync first.

### 5.1 Reverse line — `CreateReverseLineCommand(dataset, feature)`

Single-part LineString, ≥2 vertices (`"A line must contain at least two
vertices."`); `afterOsm = layer.Osm?.Clone()`; `TryGetWay(requireDataset:false)`
(with tracked feature and no dataset, only metadata refs reverse). Reverse
points; reverse `NodeReferences`; if way exists reverse its `NodeIds` in
`afterOsm`. Description `Reverse line`. No node changes.

### 5.2 Simplify — `CreateSimplifyCommand(dataset, feature, toleranceMeters)`

Menu passes `1.0` m. Checks in order: finite tolerance `> 0` (`"Tolerance must
be a finite value greater than zero meters."`); LineString/Polygon only (`"Only
lines and polygons can be simplified."`); single part in dataset; polygon must
be closed with `count >= 4` (`"A polygon must be a closed ring with at least
three distinct vertices."`); line needs ≥3 points (`"A line needs an interior
vertex to simplify."`).

Distance (m): mean latitude of point/start/end; `MetersPerDegree =
6371008.8*π/180`; east with `cos(meanLat)`; project onto segment clamped
[0,1]; zero-length → distance to start. Douglas–Peucker: if `end <= start+1`
stop; pick interior max distance (strict `>`, first max wins); if
`max <= tolerance` stop; else keep it and recurse both halves; endpoints always
kept. Open: anchors 0, last. Closed (`unique = count-1`): anchors 0 and unique
index in `1..unique-1` maximizing squared projected distance from vertex 0
(`(Δlon cos lat0)² + Δlat²`, first max wins); simplify `[0,second]`, then
wrapped `points[second...unique-1] + points[0]`, merging interior flags;
closing duplicate always kept. Result kept indexes ascending.

Failures: all kept → `"No vertices are within the requested tolerance."`;
polygon kept < 4 → `"Simplification would collapse the polygon."`. Tracked
features require dataset; removed node ids = references at removed indexes; if
any has tags or is a `Node` relation member → `"Simplification would remove a
tagged node or a node used by a relation."`; else filter way `NodeIds` and
metadata `NodeReferences`. Description `Simplify geometry`. Removed nodes are
not deleted here (pruned by sync, §5.5).

### 5.3 Split line — `CreateSplitLineCommand(dataset, feature, vertexIndex)`

Interior vertex only (`0 < vertexIndex < count-1`) else `"The split vertex must
be an interior vertex."`. `first = points[0...i]`, `second = points[i...]`
(shared vertex in both); each needs ≥2 distinct points else `"Splitting at this
vertex would create a collapsed line."`; `afterOsm = clone`; `TryGetWay(
requireDataset: feature.Osm != nil)`. Tracked: split references likewise;
original way `NodeIds = first ids`; new way id = `min(-1, NextWayId)`,
decremented while colliding; `NextWayId = id-1`; new `OsmWay(id, version 1,
second ids, copy of original way tags)`; new metadata `(Way, id, 1,
secondReferences)`; for every relation, scan members backwards and after each
`Way` member matching the original way id insert a copy with `Id = newWayId`
(same role). New `MapFeature` (random Guid id): LineString, `[second]`, attrs
copied, new metadata (nil if untracked), inserted at `originalIndex+1`.
Description `Split line`. No node creation/deletion; both ways share split node.

### 5.4 Combine lines — `CreateCombineLinesCommand(dataset, first, second)`

Same instance → `"Select two different lines."`; both single-part LineStrings in
same layer (`"Both lines must belong to the same data layer."`); both open and
≥2 points (`"Only open lines with at least two vertices can be combined."`);
equal attributes (`"The lines must have equal tags."`). Shared endpoints =
distinct intersection of the two endpoint sets; exactly 1 else `"The lines must
share exactly one endpoint."`. Orient first to end at shared, second to start at
shared. Exactly one tracked → `"An OSM way cannot be combined with an untracked
line."`. Both tracked: `TryGetWay(requireDataset:true)` both; way tags equal
else `"The underlying OSM ways have different tags."`; neither way a Way member
of any relation else `"Ways used by relations cannot be combined safely."`;
shared endpoint reference ids must match else `"The shared coordinate refers to
different OSM nodes."`. Combined = oriented first + oriented second skipping its
first point (references likewise); set `afterOsm.Ways[first].NodeIds` and
remove second way. `afterFeatures = layer.Features` minus second; first metadata
= clone with combined refs. Description `Combine lines`. No node creation;
unreferenced nodes pruned by sync.

### 5.5 Node lifecycle and orphan-node cleanup

Editor services allocate **no** OSM nodes and delete **no** OSM nodes; Split
allocates a temporary way, Combine drops a way from the working dataset. Nodes
are created/removed by `OsmDocumentSync.Synchronize` (save/upload/validator
snapshot/on-demand topology precondition):

- Temporary ids are negative and re-normalized; unreferenced temporary
  objects not backed by a document feature are removed
  (`PruneUnreferencedTemporaryObjects`).
- Untracked new point → new node; new line/ring → nodes, **reusing** any
  existing dataset node at the same coordinate (`GetOrCreateNode`); closed ring
  reuses first node id for closing.
- Tracked ways: edited vertices matched to old references; matched nodes move
  only if the point moved; unmatched points reuse/create nodes by coordinate.
- Deleted node feature: delete node if unreferenced, else clear tags, remove
  relation node memberships. Deleted way/relation: remove object + relation
  memberships.
- Detached-node pruning: nodes referenced by a way at the clean baseline or at
  sync start, now unreferenced, not represented by a node feature, and
  untagged, are removed (JOSM-like after combine/simplify/delete). Pre-existing
  orphans are untouched; relation-only members are never pruned.

---

## 6. Vertex alignment tools (`GeometryAlignService`)

All return `GeometryEditResult(Parts, Error)`; never mutate inputs. Per-part
processing in a `LocalMetricFrame` centred on the **vertex centroid** (closing
duplicate excluded). Closed rings exclude the closing vertex and re-append a
copy of the first result vertex. `TransformParts`: empty parts list →
`"The geometry has no parts."`; empty part → `"The geometry has no vertices."`.

| Tool | Rules | Algorithm | Errors |
| --- | --- | --- | --- |
| `AlignInCircle` | ≥3 distinct vertices | Center = centroid of local vertices; radius = mean distance; any vertex `<= eps` from center fails; scale every vertex radially to radius (angle kept). | `Aligning in a circle needs at least three distinct vertices.`, `A vertex lies at the circle center and has no direction to move along.` |
| `AlignInLine` | Open only; ≥3 vertices | Endpoints untouched. Direction first→last (zero length fails). Interior vertices orthogonally projected onto that line. | `Aligning in a line needs an open line; orthogonalize areas instead.`, `Aligning in a line needs at least three vertices.`, `The first and last vertices coincide, so the line has no direction.` |
| `DistributeVertices` | Open only; ≥3 vertices | Endpoints fixed; interior i at `start + (end-start)*i/(count-1)` in local frame (equal spacing on chord). | `Vertices can only be distributed along an open line.`, `Distributing vertices needs at least three vertices.` |
| `Mirror(parts, axis)` | Any; **one shared frame/axis for all parts**; range `<= eps` → copies; single vertex unchanged | Origin = centroid of all points. `Vertical` flips X (east–west), `Horizontal` flips Y: `x' = (minX+maxX)−x`. Involution. | `The geometry has no vertices.` (also for empty input) |
| `CreateCircle(parts, minimumVertexCount = 16)` | `<3` throws `ArgumentOutOfRangeException` | See below. | See below. |

`CreateCircle`: `distinct` = distinct local points. `<2` → `"Creating a circle
needs at least two distinct vertices."`. 2 → diameter (center midpoint, radius
half distance; with 16, vertex 0 = first, vertex 8 = second). ≥3 → Kåsa
least-squares fit minimizing `Σ(x²+y²+Dx+Ey+F)²`: accumulate `sx,sy,sxx,syy,sxy,
sxz,syz,sz` (`z=x²+y²`); `det = |sxx sxy sx; sxy syy sy; sx sy n|`; singular if
`|det| <= 1e-9 * max(sxx+syy, eps)²` → `"The vertices are collinear, so no
circle passes through them."`; center `(-D/2,-E/2)`, `r² = cx²+cy²−F` (`<= eps`
→ collinear error), `r = √r²`. Any vertex `<= eps` from center → `"A vertex
lies at the circle center and has no direction to move along."`. Winding:
signed area `< 0` = clockwise. Sort distinct by `±atan2(y-cy,x-cx)` (CW
negates), rotate so `distinct[0]` first. `step = 2π/minimumVertexCount`. For
each kept vertex emit its circle point, then gap to next kept vertex (normalized
in travel direction): `gap >= 2π - 1e-9` → 0; `subdivisions = max(1, ceil(gap/
step - 1e-9))`; insert `k=1..subdivisions-1` at `angle ± gap*k/subdivisions`.
Closed output. Square with 16 → 17 points (4 gaps × 4 subdivisions + closing).
Arc of radius 50 recovers radius 50 ±1e-3. `AngleTolerance = 1e-9`.

---

## 7. Building rectangle and Bézier pen tools

**`BuildingRectangleService`** (internal; `MinimumDimensionMeters = 0.01`).
`TryCreateRectangle(first, second, pointer, out rect)`: all points valid else
false/empty; frame at first; `edge = second - first`; `|edge| < 0.01` → false;
`depth = ((p.x-f.x)*(-ey) + (p.y-f.y)*ex)/|edge|` (signed distance along left
normal `(-ey, ex)/|edge|`); `|depth| < 0.01` → false;
`third = second + normal*depth`, `fourth = first + normal*depth`;
`rect = [first, second, third, fourth, first]`. Pointer's perpendicular distance
is independent of position along the edge; negative depth flips sides. Test:
edge (0,0)→(20,0) m, pointer (7,5) → `[(0,0),(20,0),(20,5),(0,5),(0,0)]`;
pointer (12,-6) → depth -6; pointers (-30,4)/(90,4) give identical rects;
edge (6,8), pointer (-1.8,7.6) → 6 m sides, right angles; identical corners,
0.005 m edge, collinear pointer, NaN → false/empty.

**`BezierAnchor(Point, HandleIn?, HandleOut?)`**: `IsCorner` = both nil;
`Corner(p)`; `Symmetric(p, out)` sets `in = 2p − out` (mirror through anchor).

**`BezierPenPath`**: mutable anchors; `Anchors` live read-only view; `Count`,
`IsEmpty`; `AddCorner`; `AddSmooth(p, out)`; `SetLastHandle(out)` (equal to
anchor → Corner; throws `InvalidOperationException` when empty);
`RemoveLast() -> Bool`; `Clear()`.

- `Flatten(tolerance, closed = false)`: tolerance finite `> 0` else
  `ArgumentOutOfRangeException`; `<2` anchors → anchor points as-is; else start
  with anchor 0 and append cubic `(start.Point, start.HandleOut ?? start.Point,
  end.HandleIn ?? end.Point, end.Point)` per pair, skipping consecutive
  duplicates; if closed append last→first segment using last `HandleOut` and
  first `HandleIn`. Two corners → straight line; coincident collapse.
- `FlattenPending(pointer, tolerance)`: `[]` if empty; else
  `FlattenCubic(last.Point, last.HandleOut ?? last.Point, pointer, pointer,
  tolerance)`.
- `FlattenCubic(p0,c1,c2,p3,tol)`: frame at p0; de Casteljau recursion; max
  depth **12** (worst case 4097 points at tol 1e-9; test pins this). Flat iff
  **both** control points within tol of the chord **segment** (clamped
  projection; overshoot forces split). Endpoints returned verbatim; interior
  points unprojected; straight cubic → `[p0,p3]`. Samples lie on the curve;
  polyline stays within tol + 1e-6. Tighter tolerance → more points.
- MainWindow pen constants: drag threshold **4.0 px**; flatten tolerance
  `clamp(1.5 * GetMetersPerPixel(centerLat, zoom), 0.2, 25.0)` m (1.5 px);
  anchor hit distance = `DrawSnapService.DefaultVertexTolerance` (12 px).

**Pen mode (`Pen`) state machine**: state `_penPath`, `_penSnap`,
`_penPointerGeo`, `_penClosingHover`, `_penDragging`, `_penPressPosition`,
`_penFirstAnchorSnapped`. Hover: closing hover when `Count >= 3` and pointer
within 12 px of anchor 0 (suppresses snap); else general snap on visible
candidates. Preview = committed flatten + pending segment to
`closingHover ? anchor0 : snap?.Point ?? pointer`. Left down: double-click →
finish; closing hover → finish closed; within 12 px of last anchor → finish;
else resolve snap (segment snap inserts vertex into target first), record
first-anchor-snapped when empty, `AddCorner(point)`, begin drag, capture mouse.
Mouse move with button down: moved ≥4 px → `SetLastHandle(pointerGeo)`, else
anchor point; clear snap/closing. Mouse up: end drag, release; moved <4 px →
`SetLastHandle(anchor.Point)`. Backspace: remove last anchor, end drag.
Finish: single anchor → Point only if first anchor was **not** snapped, else
nothing; `>=2` anchors → flatten; `>=2` points → Polygon if closed and ≥3
distinct points else LineString; execute `AddFeatureCommand`, select, reset.
Mode change finishes; Esc cancels. Undo with unfinished path discards it first.

**Building mode (`BuildBuilding`)**: state `_buildingFirstCorner`,
`_buildingSecondCorner`, `_buildingSnap`, `_buildingPointerGeo`. Snap active
only until second corner. Click 1 resolves snap → first; click 2 resolves snap,
rejects edge `<0.01 m` (stays waiting) → second; click 3 uses hover pointer
depth; success commits Polygon 5-point rectangle, attrs `{"building":"yes"}`,
`AddFeatureCommand`, select, reset. Double-click ignored. Backspace removes
second then first corner. Enter attempts finish, resets on failure. Esc/mode
change cancels.

---

## 8. Snapping, hit testing, projection, queries

**GeoViewportProjection**: `Create(centerLat, centerLon, zoom, viewport,
panX=0, panY=0, displayTransform=Identity)`. Center pixel from
`LatLonToPixelXY`. `GeoToScreen(p)`: `d = DocumentToDisplay(p)`; world pixel;
`(viewport.w/2 + px − centerPx + panX, viewport.h/2 + py − centerPy + panY)`.
`ScreenToGeo` inverse + `DisplayToDocument`. No lon wrapping.

`VectorMapInteraction` statics: `GeoToScreen`, `ScreenToGeo`,
`GetViewportBounds`, `ScreenRectToGeoBounds` (normalizes corners),
`ToDisplayBounds` (4 corners + center), `GetCenterAfterPan(center, drag, zoom)`
(center pixel − drag, clamped to world; `(0,0)`, drag `(256,0)`, zoom 2 → lon
-90), `GetCenterAfterZoom(center, oldZoom, newZoom, anchor, viewport)` (keeps
geo under anchor; 1e-8 round-trip), `GetFitZoom(bounds, viewport, maxZoom,
transform)` (try maxZoom..0; first where displayed bounds pixel w and h each
`<= 0.85 * viewport`; invalid → 0; MainWindow passes `min(22,20)`),
`ConsumeMouseWheelDelta(ref rem, delta)` (120/step, signed truncating division;
`0+60→(0,60)`, `60+60→(1,0)`, `0-240→(-2,0)`, `90-120→(0,-30)`).

Hit/selection queries (skip hidden; optional transform/pan forwarded; tolerance
inclusive `<=`):

| Function | Default tol | Algorithm |
| --- | --- | --- |
| `HitTest(features, screenPoint, ...)` | `8` | Rank 0: point-feature vertices (distance to point). Rank 1: any segment of line/polygon (distance to segment). Rank 2: polygon ring contains pointer (even-odd in screen space, distance 0). Best = lowest rank, then smallest distance; ties favor the **later** feature (`distance > best` rejects only strictly larger). Holes are ignored (any part containing → hit). |
| `HitTestVertex(features, ...)` | `8` | Skips point features; all parts; closing duplicate excluded. Nearest within tol; `<=` so later wins ties. `VertexHit(feature, part, idx, screenPoint)`. |
| `HitTestSegment(features, ...)` | `8` | Skips point + hidden. Segment `(i-1,i)` of all parts. Nearest within tol; `<=` tie. `SegmentHit(feature, part, startIdx, endIdx, startScreen, endScreen)`. |
| `FindWithin(features, screenRect, ...)` | — | Visible features with **any vertex** inside rect; input order; no edge-crossing test. |
| `FindNear(features, screenPoint, ...)` | `12` | Visible, deduped, input order. Prefilter by feature's cached bounds (4 corners projected, inflated by tol) containing pointer. Hit if point within tol, any segment within tol, or polygon contains pointer. |

MainWindow radii: feature `HitTest` **10** px (select, hover, magic wand;
selected-feature drag start uses default 8 on rendered plan); vertex hover
**12**; vertex drag start **16** (or current hovered vertex); segment/extrude
**14**; quick-select brush **20** default (6..80, `[`/`]` ±4); insert-vertex
segment tol **10**; join-node segment tol **14**; reference-image corner hit
**12**.

**DrawSnapService**: `SnapTarget(Kind Vertex|Segment, Feature, PartIndex,
PointIndex, Point, ScreenPoint)`; `DefaultVertexTolerance = 12`,
`DefaultSegmentTolerance = 8`. `FindSnapTarget(candidates, screenPoint,
projection, vertexTolerance=12, segmentTolerance=8, excludedFeature=nil)`: skip
hidden + excluded. Per feature (order matters; `<=` later wins) per part:
`vertexCount = closedRing ? count-1 : count`; iterate `i=0..<count`, project
once; vertex candidate only if `i < vertexCount` within vertex tol; segment
candidate if `i > 0` and feature is not Point: project pointer onto screen
segment (clamped t), within segment tol → `PointIndex = i-1`, `Point =
ScreenToGeo(snappedScreen)`, `ScreenPoint = snappedScreen`. Return best vertex
if any, **else** best segment. Closing ring vertex participates only as segment
end (click near it snaps to index 0, which was tested at `i=0`). Vertex within
tol always beats any closer segment (test: vertex 6.7 px vs segment 3 px →
Vertex); 30 px away → null, `segmentTolerance 40` → Segment. Draw/pen/building
use `FindSnapTarget(visible plan features, pointer, projection,
excludedFeature: draft)`; Draw first checks draft's last vertex then first
vertex within 12 px (finish/close).

**MapFeatureLabeler.GetLabels(feature)** → 0..2 `(Text, Kind Name|Ref)`:
`NameKeys` order `name, name:zh, name:zh-Hans, name:en, official_name,
short_name, brand, operator, alt_name, loc_name`; exact key first, then
case-insensitive scan; fallback = first attribute whose key starts `name:`
(ignore case) with suffix length 2..12 of ASCII letters/digits/`-`/`_` and
non-blank value (insertion order). Road = any key equals `highway` (ignore
case). If road, `RoadRefKeys` order `ref, int_ref, nat_ref, national_ref,
reg_ref, regional_ref, prov_ref, province_ref, county_ref, local_ref,
route_ref, unsigned_ref, destination:ref, ref:CN:national, ref:CN:provincial,
ref:CN:county, ref:cn:national, ref:cn:provincial, ref:cn:county` (same
lookup; localized fallback applies, but is suppressed when equal to Name).
Values trimmed, blank ignored; Ref omitted if equal to Name ignoring case;
order Name then Ref.

**FeatureSearchService**: split query on Unicode whitespace; empty → no terms →
match all. All terms AND. Term matches if: `Id` contains; geometry type name
contains (`Point`/`LineString`/`Polygon`); visibility exact (`hidden` if
hidden else `visible`); OSM metadata contains primitive name, id, `type/id`
(lowercase type), `v{version}`; if term has `=`: split at first `=`, any
attribute with key contains keyTerm AND value contains valueTerm; else any
attribute key or value contains term. All substring checks ordinal ignore case.
Examples: `CENTRAL`→name; `polygon`; `local-cafe`; `amenity=cafe` excludes
`name=Cafe Road`; `line orchard` both; `way/42 hidden`, `visible`.

**FeatureFilterService** (no production callers; keep as library):
`Evaluate(feature, filters)`: enabled filters in order; `match = Matches(feature,
query)`, invert if `IsInverse`; on match collect id and OR `Hide`/`Dim` flags.
No matches → shared `FeatureFilterResult.Visible` (same instance). `EvaluateAll`
snapshots filters; dictionary keyed by `feature.Id` (duplicate ids throw).
`FeatureFilterDefinition(Id, Query, IsEnabled=true, IsInverse=false, Effect
Hide|Dim)`.

**FeatureMeasurementService.Measure(features)** → `(FeatureCount, VertexCount,
LengthMeters, AreaSquareMeters)`: vertex count excludes closing duplicate only
when `count > 2 && first == last`. Line: `LengthMeters(part)` summed. Polygon:
perimeter per ring = `LengthMeters(ring) + distance(last,first)` if not closed;
area sign + for part 0, − for later parts (holes), **except** when
`Osm.PrimitiveType == Relation` (all parts outer, all +); total area
`max(0, sum)`. Point: counts only. Test: point + 3-pt line + polygon(10,000 m²
outer, 400 m² inner) → vertices 1+3+4+4 = 12, area 9600 ±100. Open square ring
perimeter 400, vertices 4. Inverted rings → area 0. Status joins non-zero parts
with two spaces using `Main.Measure.Length/Area/Vertices` (`{0:N0} vertices`).

**ReferenceImageGeometry**:

- `IsValidQuadrilateral(corners)`: exactly 4 valid points; project at zoom 20.
  For each i: shoelace accumulate `xi*y(i+1) − x(i+1)*yi`; cross of consecutive
  edges; reject `|cross| <= 1e-6` or sign change (non-convex). Require
  `|area| > 1e-6` and diagonals (0-1 vs 2-3) and (1-2 vs 3-0) not properly
  intersecting (`abC*abD < 0 && cdA*cdB < 0`).
- `CreateDefaultCorners(centerLat, centerLon, zoom, viewport, transform,
  aspectRatio=1.0)`: invalid aspect → 1; width `0.6*w`, height `width/aspect`;
  if height > `0.6*h` clamp height and recompute width; centre; corners TL, TR,
  BR, BL via `ScreenToGeo(pan 0, transform)`; `[]` if invalid.
- `ToScreenPoints(corners, transform, zoom, centerPxX, centerPxY, vw, vh)`:
  `(v/2 + pixel − centerPixel)`; `[]` unless 4 corners.
- `CreateTriangleTransform(srcO, srcX, srcY, dstO, dstX, dstY)` →
  `Matrix(m11,m12,m21,m22,offsetX,offsetY)` WPF row-vector; throws
  `ArgumentException` if source determinant == 0.
- `ScaleFromOppositeCorner(corners, idx, pointer, minimumScale=0.01)`: anchor
  `(idx+2)%4`; `v = corner-anchor`; `scale = max(dot(pointer-anchor,v)/|v|²,
  0.01)`; all corners `anchor + (c-anchor)*scale`; `[]` if bad count/index or
  `|v|² <= 1e-12`.
- `FindCornerIndex(corners, point, hitRadius)`: first with `dist² <= r²` else
  -1; `ContainsPoint`: even-odd, false for <3 points.
- MainWindow: corner radius 12 px; Shift+corner scales from opposite; drag
  inside quad in Pan mode moves all corners (lon pixel wraps mod worldSize, lat
  pixel clamped); every update requires valid quad; settings-save failure on
  drag end restores original corners.

---

## 9. `EditKeyboardCommandParser` and shortcuts

Strip **all** whitespace, lowercase; empty → false. First char: `a`
(DrawLine, only `"a"`), `r` (Rotate), `m` (Move), `e` (Extrude). Number token:
optional `+`/`-`, digits, optional `.` + digits; at least one digit; parsed
`double.TryParse(Float, Invariant)` (accepts exponent, `5.`, `.5`, `NaN`,
`Infinity`; source does not reject non-finite rotate values). Restrict digit
scan to ASCII in the port (keyboard input is ASCII).

- `r` alone → Rotate, degrees nil; `r<number>` → degrees = entire remainder
  (`r 20`, `r-15.5`, `r+20`, `r1e2`).
- `m` alone → Move no distance; else one or more `<axis><number>[dm]`, axis
  `x` (east) or `y` (north), values accumulate; optional lowercase literal
  `dm` after any number; other chars → false; `HasMoveDistance = true` even
  when sum is 0.
- `e` alone → Extrude Free; `e` + `x`|`y`|`s` → X|Y|Segment; `ess` →
  InnerSquare. Trailing number must consume whole remainder (no `dm` suffix:
  `ex10dm` invalid). No number → mode only (`HasExtrudeDistance=false`).
- Units: rotate degrees; move X/Y **decimeters** (1 dm = 0.1 m); extrude
  distance dm; inner-square side dm, `abs` applied, default 10 dm = 1 m.

| Input | Result | Input | Result |
| --- | --- | --- | --- |
| `a` | DrawLine | `m x 2` | Move east 2, north 0, has=true |
| `r` / `r 20` / `r-15.5` | Rotate nil / 20 / -15.5 | `mx20y20` | Move (20, 20) |
| `m` | Move has=false | `m y-3 x4dm` | Move east 4, north -3 |
| `e` | Extrude Free, no dist | `ex`, `ey`, `es`, `ess` | X/Y/Segment/InnerSquare, no dist |
| `ex10` | Extrude X, 10 dm | `ey-5` | Extrude Y, -5 dm |

Typing in MainWindow: buffer `_keyboardEditCommand`. Plain `A` starts DrawLine
with buffer `"a"`; `R` begins rotation and sets buffer `"r"` only if rotation
started; `M` begins move, buffer `"m"` only if move started; `E` enters Extrude
with buffer `"e"`. While buffer non-empty, digits/`x`/`y`/`s`/`d`/`m`/`e`/
space/`.`/`-`/`+` append (numpad digits too). Backspace removes last char
(consumed). Pressing `r` with buffer exactly `"r"` (or `m` with `"m"`, `e` with
`"e"`) parses/applies immediately. Pressing `R` with active rotation (or `M`
moving, `E` extruding) applies/commits. `Enter`: if buffer non-empty, clear and
parse (parse failure only refreshes UI); apply: DrawLine → finish draft; Rotate
with degrees → begin rotation if needed, `ScreenAngleRadians = -deg*π/180`,
rotate selected by `+deg`, commit forced; Rotate without → commit; Move with
distance → begin move if needed, reference lat = bounds centre of original
selection (invalid → cancel/false), `MovePartsByMeters(dm/10)`, commit forced;
Move without → commit; Extrude Free → mode Extrude; InnerSquare → side
`abs(dist)` or 10 dm, add inner square to every selected polygon via one
`SetFeaturePartsCommand`; X/Y/Segment with distance → segment = hovered via
`HitTestSegment(tol 14)` else first segment (part 0, 0→1) of first selected
feature; X: `ExtrudeSegmentByMeters(dm/10, 0, boundsCenterLat)`; Y:
`(0, dm/10, boundsCenterLat)`; Segment: `ExtrudeSegmentNormalByMeters(dm/10)`
(left normal); select target feature; one `SetFeaturePartsCommand`; X/Y/Segment
without distance → set pending constraint (X→Horizontal, Y→Vertical,
Segment→SegmentNormal), mode Extrude. If buffer empty: commit active rotation/
move/vertex move/extrude, else finish draft/pen/building by mode.

Interactive segment-extrude constraint: Horizontal zeroes Δlat; Vertical zeroes
Δlon; SegmentNormal constrains pointer delta to the screen-space normal
`(-dy,dx)/|d|` of the clicked segment and derives lon/lat from that constrained
point. Commit thresholds: rotation `|screenAngle| >= 0.01°`; move/vertex
move/extrude pointer travel `>= 0.5 px`; forced typed commands bypass; below
threshold restores geometry and pushes no command.

Shortcuts (port `Ctrl` → `Cmd`): `Ctrl+O/N/S/Shift+S/E/Alt+D/F` open/new/save/
save-as/export GPX/export parent/focus search; `Ctrl+C/V/Shift+V/T`, `Shift+R`
copy/paste/paste tags/edit tags/paste tags from previous single selection;
`Ctrl+Z`, `Ctrl+Y`, `Ctrl+Shift+Z` undo/redo; `Ctrl+D`, `Ctrl+Shift+D`
duplicate; `Ctrl+Shift+Down/Up` OSM download/upload plug-in; `Shift+F`,
`Ctrl+Shift+F` fast DrawLine/toggle follow viewport; `F1` help; `` ` ``
reorder imagery; `Backspace` pop draft vertex/pen anchor/building corner/buffer
char; `S`, `V`, `A`, `B`, `W`, `Shift+W` Select/BoxSelect/DrawLine/Pen/
MagicWand/QuickSelect; `R`, `M`, `E` typed rotation/move/extrude; `Q`
orthogonalize; `Insert` node at centre; `Delete` hovered vertex else delete
selected (confirm); `H` hide selected; `P` split, `C` combine, `J` join nodes;
`O` align circle, `Shift+O` create circle, `L` align line, `Shift+B` distribute,
`Shift+M` mirror east–west; `Esc` cancel interaction; `+`/`=`/Add, `-`/Subtract,
`PageUp`, `PageDown` zoom; `[`/`]` brush size in QuickSelect. Plain keys
ignored while editable text input or the tag editor has focus (only Ctrl passes
in tag editor).

---

## 10. Interaction state machine (MainWindow)

`EditorMode`: `Pan, Select (initial), BoxSelect, DrawLine, Rotate, Move,
VertexMove, Extrude, Pen, BuildBuilding, MagicWand, QuickSelect`.
`SetEditorMode`: leaving Rotate/Move/VertexMove/Extrude commits active
transform; leaving DrawLine finishes draft + clears hover; leaving Pen finishes
path + clears hover; leaving BuildBuilding **resets** building tool (discards
partial); leaving QuickSelect ends stroke; then updates toolbar button, status
`Main.Mode.*`, cursor, measurement status.

Hover: on mouse move in select-like modes, `HitTestVertex(selection ∪
visiblePlan, tol 12)` first, else `HitTest(visiblePlan, tol 10)`. Cursor:
vertex → SizeAll, feature → Hand, else mode cursor. Hovered vertex appends
`Main.Status.VertexHint`. Draw/pen/building hover clears lingering select hover.

**Left down priority**: (1) active rotation → commit; (2) feature move →
commit; (3) vertex move → commit; (4) segment extrude → commit; (5) `_isPanning`
→ consume; (6) `TryBeginReferenceImageDrag` (selected visible reference image;
corner ≤12 px, or Pan mode inside quad) → capture/consume; (7) by mode:
- Select: double-click `TryInsertVertexAt` (segment snap tol 10, must be Segment; inserts vertex, selects feature) → `TryBeginVertexMove` → if not Shift `TryBeginSelectedFeatureDrag` (`HitTest` plan tol 8, hit must be selected) → `SelectFeatureAt(extend=Shift)`.
- BoxSelect: record start, zero rect, capture. DrawLine: `HandleDrawClick(position, clickCount)`. Pen: `HandlePenMouseDown`. BuildBuilding: `HandleBuildingMouseDown`.
- MagicWand: `SelectSimilarAt(extend=Shift, contiguous=!Ctrl)`. QuickSelect: `BeginQuickSelectStroke(subtract=Alt)`.
- Extrude: `TryBeginSegmentExtrude` (`HitTestSegment` tol 14; selects feature; consumes pending constraint) else `SelectFeatureAt(extend=Shift)`. Pan/default: `BeginPan(Left)`.
- `SelectFeatureAt`: `HitTest` visible candidates tol 10; miss clears unless Shift; Shift toggles; else replaces.

**Right down**: cancel active rotation/move/vertex-move/extrude; if box
selection, panning, pen drag, or quick-select stroke active → consume; else
`BeginPan(Right)`.

**Mouse move**: update pointer status; reference-image drag → update; active
rotation → clear hover + update; feature move; vertex move; segment extrude;
box selection → resize rect; if not panning → mode hover (DrawLine/Pen
(`leftButton == Pressed`)/BuildBuilding/QuickSelect/default `UpdateMapHover`),
then update reference-image cursor; if panning → clear hover,
`panOffset = pos − panStart`, re-apply layer transforms, schedule pan prefetch
render when moved ≥ 192 px and ≥ 140 ms since last prefetch (active visible tile
layer only).

**Mouse up**: Left: reference-image drag end; feature move commit; vertex move
commit; segment extrude commit; box selection → hide rect, release, apply
selection (rect w/h ≥ 2; visible features with any vertex inside; Shift adds);
Pen drag end; QuickSelect stroke end (sync panels once); else `EndPan(Left)`.
Right: `EndPan(Right)`. `EndPan`: only matching active button; release capture;
if pan offset `(0,0)` stop; else `newCenterPx = clamp(oldCenterPx − panOffset,
0, worldSize)` (`256*2^zoom`), `PixelXYToLatLon`, zero offsets, re-apply, render.
Offsets always reset in `finally`. Wheel ignored during transforms; `delta>0`
zoom+1 else zoom−1 (min 0), zoom anchored at pointer, debounced.

**Transient states**:
- Rotation (`_featureRotation`): non-empty selection; center = bounds centre (must be valid); captures originals, followers, pointer angle. Preview `ReplaceParts` (not dirty) + follower preview; cancel restores both; commit if threshold via `ExecuteTransformWithFollowers` else restore; restores previous mode (Select if previous was Rotate).
- Feature move (`_featureMove`): captures originals, followers, press pointer/geo; preview offsets parts by `pointerGeo − startGeo` + follower preview; commit builds one `SetFeaturePartsCommand` including followers.
- Vertex move (`_vertexMove`): hit = `_hoveredVertex` or `HitTestVertex(tol 16)`; selects hit feature; targets = `SharedVertexLocator` over features intersecting a zero-size bounds at hit; original states = distinct target features; preview applies `MoveVertex` for every target of each feature; commit one `SetFeaturePartsCommand`.
- Segment extrude (`_segmentExtrude`): hit feature original state, hit, press pointer/geo, constraint; preview Δ = pointerGeo − startGeo, apply constraint, `ExtrudeSegment(originalParts, ...)` not dirty; commit threshold.
- Box selection; pan (`_panOffsetX/Y` applied by projections during drag); reference-image drag (corner index or whole-image move); draft hover (`_drawSnap`, `_drawPointerGeo`, `_draftFirstVertexSnapped`).
- Quick-select stroke: samples with `steps = max(1, ceil(dist / max(1, radius/2)))`; each sample `FindNear(tol = radius)` adds/removes in live selection; `Selection.Set` bumps selection revision and redraws vector layer only; panels sync at stroke end; brush circle overlay hidden off-map.

**DrawLine**: hover: snap = draft endpoint snap (last vertex, then first, each
≤12 px) else `FindSnapTarget(visible, excluded: draft)`; pointer geo from
`ScreenToGeo`; status `Main.Measure.DrawSegment` (length, bearing, total incl.
pending) or `Main.Measure.DrawHint`. Click: double-click → finish `SinglePoint`;
draft self-snap: index 0 with ≥3 vertices → finish `ClosedRing`, else finish
`SinglePoint`; else resolve snap (none → pointer geo; vertex → point; segment →
insert vertex into that feature via `SetFeaturePartsCommand` then use point).
Set first-vertex-snapped when draft empty; append (draft selected; optional
viewport follow). Backspace pops; if draft empties, cancel + clear selection.
Mode change finishes; Esc cancels.

**CancelActiveInteraction (Esc)**: cancel active transform if any; else clear
buffer, box rect, pan offsets, release capture, re-apply transforms, cancel
draft line (clears selection), cancel pen path, cancel building rectangle, set
Select.

**Tool guards**: `ApplyGeometryEdit` (align/mirror/create-circle) refuses during transforms, finishes draft, selects non-Point selected features in doc order (none → `Main.Topology.SelectOne`), captures before + followers, refuses Create Circle if followers exist (`Main.Align.SharedNodesUnsupported`), runs tool per feature (failure shows error and aborts all), commits one `SetFeaturePartsCommand` with followers. Orthogonalize has the same guards, always transforms, commits with followers. Reverse/Split/Combine/Simplify: ensure mapping current; errors shown modally titled `Main.Menu.Topology`; execute, prune selection, refresh; Split needs hovered vertex on the single selected feature (`HoverVertex`); Combine exactly 2 (`SelectTwo`); Reverse/Simplify exactly 1 (`SelectOne`). Delete selected: confirm (`Main.DeleteSelectedConfirm`, Yes/No default No), cancel draft, `RemoveFeaturesCommand`, clear selection. Join nodes: needs selected point (`SelectNodes`); 0 joined → `NoWayNearby`; commits `SetFeaturePartsCommand(Before, After)`.

---

## 11. `SimilarFeatureSelector`

`PrimaryKeys` priority: `highway, railway, waterway, aeroway, aerialway,
building, landuse, natural, leisure, amenity, shop, tourism, man_made, power,
barrier, boundary, place, public_transport, route, historic, office, craft,
emergency, military`. `GetPrimaryTag` = first present.

`AreSimilar(a,b)`: geometry type equal. Both lack primary tag → full attribute
maps equal (count + every key/value ordinal). Otherwise both must have primary
tags with equal key and value (ordinal); other tags ignored.

`SelectSimilar(seed, candidates, contiguous)`: result `[seed]`, seen `{seed}`;
append candidates in order skipping hidden, non-similar, seen. Non-contiguous →
return. Contiguous point seed → `[seed]`. Contiguous: `VertexShareIndex` over
similar list; BFS from seed in discovery order; for each feature/part/vertex
compute nodeId (part 0 only when aligned) and enqueue unseen targets of
`FindTargets(point, nodeId)`; non-similar/hidden never bridge. Example chain
`a-b-c-footway-d`: contiguous from `a` → `[a,b,c]`; non-contiguous from `c` →
`[c,a,b,d]`; hidden `b` → contiguous `[a]`, all `[a,c,d]`; shared OSM node id
connects drifted coordinates; point seed contiguous `[seed]`. Magic wand: seed
= `HitTest(tol 10)`; `SelectSimilar(seed, document.Features, !Ctrl)`; Shift
unions; empty seed clears unless Shift.

---

## 12. Validation (`ValidationService`, rules)

`ValidationContext(Features, OsmDataset?)`; `IValidationRule { Id; Validate }`.
Default rules in order: `TagValidationRule`, `GeometryValidationRule`,
`RelationValidationRule`, `DuplicateNodeValidationRule`,
`UntaggedObjectValidationRule`, `HighwayConnectivityValidationRule`.
`Validate` collects issues and sorts by severity **descending** (`Error >
Warning > Information`), then `RuleId` ordinal, `Target.Type`, `Target.Id`
ordinal (note: issue RuleId, not rule Id). `ValidateFeatures` no dataset;
`ValidateDataset` empty features. Targets: `Feature(id)`, `Node(id)`,
`Way(id)`, `Relation(id)` (ids invariant decimal).

`ShouldValidateFeature(feature, dataset)`: false only when `feature.Osm` and
`dataset` exist and the dataset contains that primitive id; otherwise true
(prevents duplicate reporting when a dataset copy is validated).

Messages are **literal English** (no resource keys). Fixes are non-mutating
suggestions; DataValidator applies: `RemoveTag` →
`SetFeatureAttributesCommand.CreatePatch(feature, [TagKey: nil])`;
`RemoveConsecutiveDuplicatePoints` → keep index 0 and any point differing from
previous, per part, via `SetFeaturePartsCommand` (no-op if unchanged);
`ClosePolygon` → append first point when part non-empty and not closed per part
(no-op if unchanged). Validator runs `Synchronize` on a document snapshot so new
features have OSM ids; fixes resolve target to live document feature and are
applied through the editor.

| Rule ID | Severity | Condition | Target | Message | Fix |
| --- | --- | --- | --- | --- | --- |
| `tag.invalid-key` | Error | key null/whitespace, contains `=`, or control char | each validated feature; every dataset node/way/relation | `Tag key is empty or contains a forbidden character.` | RemoveTag, `Remove the invalid tag.`, TagKey=key |
| `tag.empty-value` | Warning | value null/whitespace | same | `Tag '{key}' has an empty value.` | RemoveTag, `Remove the empty tag.`, TagKey=key |
| `geometry.insufficient-points` | Error | feature: no parts or any part below min (Point 1 / Line 2 / Polygon 4); way: node refs below 4 (area) or 2 | feature / way | `{GeometryType} geometry does not contain enough points.` / `Way does not contain the minimum {min} node references.` | none |
| `geometry.unclosed-polygon` | Error | Polygon part non-empty and first != last; area way non-empty refs first != last | feature / way | `Polygon ring is not closed.` / `Area way is not closed.` | ClosePolygon (`Append the first point to close the polygon.` / `Append the first node reference to close the area.`) |
| `geometry.consecutive-duplicate-points` | Warning | adjacent equal points / node ids | feature / way | `Geometry contains consecutive duplicate points.` / `Way contains consecutive duplicate node references.` | RemoveConsecutiveDuplicatePoints (`Remove consecutive duplicate points.` / `...node references.`) |
| `geometry.self-intersection` | Error | non-adjacent segments intersect (touching counts; polygon treated closed; skip adjacent + segment 0 vs last when closed) | feature / way (way only when all node ids resolve) | `Geometry intersects itself.` / `Way intersects itself.` | none |
| `relation.missing-member` | Error | member id absent | relation | `Relation member {type}/{id} does not exist.` (lowercase type) | none |
| `relation.duplicate-member` | Warning | full member record (type,id,role) repeats; one issue per group | relation | `Relation contains duplicate member {type}/{id}.` | none |
| `relation.invalid-multipolygon-role` | Error | tag `type=multipolygon` (ignore case) and member not Way or role not `""/outer/inner` | relation | `Multipolygon member {type}/{id} has invalid role '{role}'.` | none |
| `topology.duplicate-nodes` | Warning | ≥2 validated point features share `Parts[0][0]`; or ≥2 dataset nodes with valid point share exact coordinate | first feature / `Node(ids[0])` (ids sorted) | `{n} point features share the same position.` / `{n} nodes share the same position ({ids}).` | none |
| `topology.untagged-way` | Warning | feature: non-Point, attrs empty, Osm nil or Way, validated, not a relation Way member; way: tags empty, not relation Way member | feature / way | `Way has no tags and is not a member of any relation.` | none |
| `topology.untagged-node` | Warning | node tags empty, not in any way `NodeIds`, not relation Node member | node | `Node has no tags and is not referenced by any way or relation.` | none |
| `topology.way-end-near-highway` | Warning | see below | Way(highway) | `Highway end node {nodeId} is {dist:0.0} m from highway way {wayId}; possibly missing connection.` (invariant) | none |
| `topology.crossing-highways` | Warning | see below | Way(lower id) | `Highway way {lower} crosses highway way {upper} without a shared node.` | none |

Notes: `ids` = first 5 sorted ids joined `", "`, then `", …"` if more (e.g.
`3 nodes share the same position (1, 2, 3).`, `7 nodes share ... (1, 2, 3, 4,
5, …).`). Groups of 1 ignored; distinct coordinates not grouped. `IsArea`:
`area` tag present → value equals `yes` (ignore case); else any of `building,
landuse, leisure, amenity, shop, place, boundary` with value != `no` (ignore
case). Geometry cross product uses raw lon/lat with `Epsilon = 1e-12` and strict
opposite signs. `topology.untagged-node` counts relation member nodes as
referenced. Test: 7 duplicate nodes, untagged way 10 vs relation-member way 12,
untagged node 4 vs relation member node 5.

Routable highways (ordinal): `motorway, motorway_link, trunk, trunk_link,
primary, primary_link, secondary, secondary_link, tertiary, tertiary_link,
unclassified, residential, service, living_street, track, path, footway,
cycleway, bridleway, pedestrian, steps, road`.

`way-end-near-highway`: needs dataset. Collect routable ways whose nodes all
resolve and are valid and point count ≥2. `SegmentGrid` (`CellSizeDegrees =
0.0005`, ~55 m; segment added to every cell its bbox touches; query returns each
segment once) over non-zero-length segments of those ways. Reference count per
node across **all** dataset ways (so closed/looping ways referencing a node
twice never count as dangling). For each first/last endpoint with count == 1:
skip affirmative `noexit` (value != `no`, ignore case); query segments within
`BoundsAround(point, 5.0 m)` (lon delta = lat delta / max(cos lat, 0.01));
consider only different way id, not sharing exact endpoint coordinate, same
level (`layer` int invariant default 0; neither affirmative `bridge`/`tunnel`);
distance to segment (mean lat, R 6371008.8) `<= 5.0`; report nearest. Test:
road (0,0)→(100,0) m, spur (50,-50)→(50,-2) m → `... is 2.0 m from highway way
100; possibly missing connection.`; spur ending at (50,0) → `0.0 m` (end-node
issue, not crossing); `noexit=yes`, bridge/layer mismatch, shared node, 20 m
away, non-routable `platform` → none.

`crossing-highways`: each pair of segments from different routable ways (index
`second > first`; skip same way, different level); proper crossing =
`OppositeSigns(cross(a,b,c), cross(a,b,d)) && OppositeSigns(cross(c,d,a),
cross(c,d,b))` (1e-12 threshold; touching excluded); dedup per unordered way
pair; report once with sorted ids. `bridge=yes`, `tunnel=culvert`, `layer=-1`
suppress; `bridge=no` does not. Performance test: 2000 random segments < 5 s.

---

## 13. Relation editing (`RelationEditService`, commands)

`ToMemberType`/`ToPrimitiveType` map enums (unknown primitive → nil; unknown
member → Node). `MembersEqual` = count + every record equal. `SyncRelationFeature
Geometry(dataset, relation, feature)`: `featureFrom = OsmDocumentSync.
CreateRelationFeature(dataset, relation)`; if non-nil replace `Parts` with its
parts and set `GeometryType = Polygon`; if nil clear `Parts` and leave type
unchanged; invalidate. `CreateRelationFeature`: only area relations (see
multipolygon rules); parts = for each member in order: Way, role not `inner`
(ignore case), way exists, resolved points count > 3 and closed; attributes =
relation tags; `Id = "osm-relation-{id}"`, Osm = `(Relation, id, version)`;
nil if no parts.

`SetRelationMembersCommand` (see §2): requires document.Osm + feature.Osm +
relation; false when members unchanged; adds second outer → 2 parts; undo
restores members (incl. inner), 1 part, geometry type, dirty. `CreateRelation
Command`: requires document.Osm; `type=multipolygon` with two closed outer ways →
relation + 2-part feature added; `type=route` node member → relation, no
feature; no Osm → false; undo removes both.

---

## 14. Observable test expectations (pinned)

(All in `tests/.../Services/`.)

| Test | Input → expected |
| --- | --- |
| `EditCommandStackHistoryTests` | Two adds → position 2; history `[(1,"Add feature",true),(2,"Add feature",true)]`; move to 0 empties features and all entries false; move to 2 restores; execute after undo discards redo (count 2, pos 2, `CanRedo` false); move to 1 on empty throws. |
| `MapEditServiceTests` | Copies: same id/Osm/hidden/selected, offsets, attrs distinct; paste tags drop `name`; add/remove/hide/multi-layer undo-order/dirty-state as §2–3; RotateParts, MoveMeters, MoveVertex ring, ExtrudeSegment (7 pts), inner square (2 parts, 5 pts), Orthogonalize right angles; draft finish cases (line/polygon/2 distinct fail/point/line with 1 pt null); `ReplaceParts(markDirty:false)` bumps revision to 1, clean. |
| `TopologyEditServiceTests` | Reverse `[P0,P1,P2]` ids `[10,11,12]` → `[2,1,0]`/`[12,11,10]` + undo. Simplify line tol 1 m → endpoints; polygon 6 pts → 5 closed; tagged middle node → `"tagged node"` error. Split at 1 with temp way -1 → new id -2, ways[100] `[10,11]`, relation gains member with new id; undo restores. Combine removes way 101/nodes `[10,11,12]`; undo restores 2 features + way 101; relation-member way → `"relations"` error. |
| `VertexEditServiceTests` | §4 cases: insert open seg 1 / ring seg 3 / invalid copies; remove interior/0/4/open/too-short/null; close ring; no input mutation. |
| `NodeJoinServiceTests` | 2 points → count 2, way 4 pts, insertion order follows points, point geometry updated, way unchanged; far point + non-point → count 0, empty lists. |
| `GeometryAlignServiceTests` | Circle: mean radius, angles 1e-9, closed; 2 distinct fails `three distinct`. Line: endpoints unchanged, interiors on chord (1e-6 m); ring → `open line`; 2 pts → `three vertices`. Distribute equal spacing, chord; ring rejected. Mirror bbox reflection, involution 1e-9, shared axis for hole, single vertex unchanged. CreateCircle square → 17 closed on radius incl. corners, equal spacing; arc radius 50 ±1e-3; collinear fails; 2 pts diameter with ring[8]=second; duplicate fails; min count 2 throws; empty fails; no mutation. |
| `BuildingRectangleServiceTests` | §7 cases (perpendicular rect, signed depth, parallel pointer, rotated edge, degenerate false/empty). |
| `BezierPenPathTests` | Straight cubic `[A,C]`; overshoot >2; arc within tol+1e-6 / on-curve 1e-3; tighter → more; 1e-9 → 4097; flatten 2 corners `[A,B]`, curved spans, closed return, dedup, <2 anchors; SetLastHandle mirror & corner restore & empty throws; RemoveLast/Clear/live view; FlattenPending; invalid tolerance throws in all three entry points. |
| `DrawSnapServiceTests` | §8.3 (vertex beats closer segment, nearest vertex/segment, point, round-trip 1e-6, closing vertex → 0, hidden/excluded, tolerance). |
| `SimilarFeatureSelectorTests` | §11 cases (primary priority, similarity, chain, hidden bridge, OSM node drift, point seed). |
| `VectorMapInteractionTests` | Display offset round-trip 1e-8; hit with transform and pan `(36,-24)`; point beats polygon; vertex/segment indices; FindNear cases (vertex, along segment 6 px, polygon interior, 20 px out, hidden, duplicate-order); rect normalization; wheel cases; pan centre -90; zoom anchor 1e-8. |
| `EditKeyboardCommandParserTests` | §9 table (`r 20`, `r-15.5`, `m x 2`, `mx20y20`, `m y-3 x4dm`, `ex`, `ey`, `es`, `ess`, `ex10`, `ey-5`, `a/r/m/e`). |
| `ValidationServiceTests` | `bad=key` invalid-key + `name=" "` empty-value (feature unchanged); short line, duplicate line, bow-tie polygon unclosed+self-intersection; area way crossing → unclosed+self-intersection; relation → missing-member, 3 invalid-multipolygon-role, 1 duplicate-member; mirrored feature suppressed (Node target only); injected rule works. |
| `TopologyValidationRulesTests` | Exact messages `"3 nodes share the same position (1, 2, 3)."`, `"7 nodes ... (1, 2, 3, 4, 5, …)."`; point-feature coincidence target = first feature; feature coinciding with node ignored; untagged way/node targets; highway cases above incl. `2.0 m` and `0.0 m`; crossing target `"100"`; levels; no-dataset skip; 2000 segments < 5 s; default service includes 3 topology rules. |
| `RelationEditCommandsTests` | §13 cases. |
| `FeatureFilterServiceTests` | `amenity=cafe` Dim + `corner` Hide → hidden+dim, ids `["poi","named"]`; inverse + disabled → hidden only `["non-buildings"]`; no match returns same `Visible`; EvaluateAll by id. |
| `FeatureSearchServiceTests` | §8.5 examples. |
| `ReferenceImageGeometryTests` | Rectangle valid, crossed/concave/invalid coord/collinear invalid; aspect 2.0 preserved (1e-6) at zoom 12 1000×800; triangle transform 1e-8; scale-from-opposite cases incl. rotated + clamped no-flip; corner hit index 2 at radius 8; ContainsPoint. |
| `GeoMeasurementTests` | 1° lat ≈ 111195 m; 1° lon half at 60°; bearings 0/90/180/270; lengths; 100 m square area ≈ 10000 ±100 at lat 0/50; closure/winding ignored; <3 distinct → 0; format cases §1.5; Measure totals/vertices/area 9600, open ring 400, inverted 0, empty zeros. |
| `MapFeatureLabelerTests` | name; road name+ref order; ref-only; case-insensitive key; `name:zh`; `ref:CN:national/provincial/county`, `unsigned_ref`. |
| `PatchFeaturesAttributesCommandTests` | Set/remove/undo/redo; no-op false; blank keys; out-of-document skipped; per-feature patch one history entry. |
| `VertexShareIndexTests` / `SharedVertexLocatorTests` | Index lookup `(10,20), node 2` → 3 targets in order; followers exclude edited; ring closure maintained; changed vertex count skipped; stale-ref audit (`[p0,moved,p3]`, never index 2); `TryGetOsmNodeId` false after edit/insert; node-id drift to point feature; closing idx → 0; self included; invalid index empty. |

---

## 15. Port notes (Swift / Objective-C)

### 15.1 Types and modules

- `WOSMCore` (pure Swift): `GeoPoint`, `GeoBounds`, `MapFeature`,
  `MapDocument`, `MapDataLayer`, `OsmDataset`/`OsmNode`/`OsmWay`/`OsmRelation`,
  `GeoConverter`, `MapDisplayTransform`, `GeoMeasurement`.
- `WOSMEdit` (pure Swift): `EditCommand` protocol, `EditCommandStack`,
  `MapEditDataset`, `EditorSession`, commands, `MapEditService`,
  `VertexEditService`, `SharedVertexLocator`, `VertexShareIndex`,
  `SharedVertexFollowers`, `NodeJoinService`, `TopologyEditService`,
  `GeometryAlignService`, `BuildingRectangleService`, `BezierPenPath`,
  `DrawSnapService`, `GeoViewportProjection`, `VectorMapInteraction`,
  `EditKeyboardCommandParser`, `SimilarFeatureSelector`,
  `FeatureSearchService`, `FeatureFilterService`, `FeatureMeasurementService`,
  `MapFeatureLabeler`, `ReferenceImageGeometry`, validation rules,
  relation commands.
- `WOSMApp` (AppKit): map view, event dispatch, main window controller,
  toolbar/status/history/validator UI.

```swift
struct GeoPoint: Hashable { var longitude: Double; var latitude: Double }
final class MapFeature {
    let id: String; var geometryType: MapGeometryType
    var parts: [[GeoPoint]]; var attributes: [String: String]
    var osm: OsmFeatureMetadata?; var isHidden = false, isSelected = false
    func invalidateGeometry()
}
protocol EditCommand: AnyObject {
    var description: String { get }
    func execute(_ dataset: MapEditDataset) -> Bool
    func undo(_ dataset: MapEditDataset)
}
```

Use `CGPoint`/`CGSize`/`CGRect` for screen types in `GeoViewportProjection` and
`VectorMapInteraction`; keep geometry in `Double`. Keep `MapFeature`/
`MapDataLayer` as classes with identity `Hashable` (`ObjectIdentifier`) so
`Set` matches C# reference equality. `GeoPoint` synthesized `Hashable` matches
C# record-struct semantics; never use tolerance where source uses `==`. Replace
`Changed` event with a closure (`onChanged`) or `NotificationCenter`. Expose
`Description` and validation messages verbatim. Use ObjC/AppKit for events,
menus, `NSPasteboard` (feature clipboard in an internal store, not archived
model objects), and any `@objc` bridge (`NSObject` subclasses); keep model and
commands Swift.

### 15.2 macOS 10.13 constraints

- GCD (`DispatchQueue`/`OperationQueue`) for background sync/validation/
  topology; hop to main for UI. No Swift concurrency.
- Embed Swift runtime: `ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES = YES`,
  `LD_RUNPATH_SEARCH_PATHS = @executable_path/../Frameworks`; Xcode 10.1
  (Swift 4.2) or Swift 5 targeting 10.13 with stdlib embedding.
- Avoid APIs after 10.13: SF Symbols (`NSImage(systemSymbolName:)`, 11+), dark
  mode appearance (10.14+), unified compact toolbar (11+), diffable table views
  (11+). Use `NSToolbar`, asset catalogs, `NSTrackingArea` (10.5+), `NSCursor`,
  `NSMenu`.
- Map view: `NSView` subclass, `isFlipped = true`, `acceptsFirstResponder =
  true`, tracking area `.activeInKeyWindow/.mouseMoved/.inVisibleRect`, overrides
  `mouseDown/mouseDragged/mouseUp/rightMouseDown/rightMouseUp/scrollWheel/
  keyDown/mouseMoved/mouseExited`; convert `NSEvent.locationInWindow` with
  `convert(_:from:)`.
- Key mapping: `Ctrl` → `.command`, Alt → `.option`; plain-letter shortcuts only
  when first responder is not a text editor; `Backspace` keyCode 51, forward
  delete 117, Return 36 / numpad Enter 76, Esc 53. Map keyCodes/characters, not
  WPF `Key`. Wire `Cmd+Z` etc. in menus too.
- Wheel: trackpad deltas are precise/continuous; `ConsumeMouseWheelDelta`
  accumulates partial deltas into 120-unit steps, while MainWindow's wheel
  handler currently zooms one level per event. Decide trackpad behavior
  explicitly (recommend accumulating to one step per 120 units) and scale using
  `hasPreciseScrollingDeltas`.
- Formatting: `NumberFormatter`/`String(format:locale:)` to reproduce
  `FormatLength`/`FormatArea` and localized `Main.Measure.*`; invariant locale
  for rule messages.
- Modal errors: `NSAlert` titled `Main.Menu.Topology`; confirmation
  `NSAlert` for feature deletion.

### 15.3 Value/reference and parity hazards

1. **`double.Epsilon`** — as in conventions; replace every `<= eps` with
   `== 0`/`leastNonzeroMagnitude`.
2. **Identity sets** — `Set<MapFeature>`, `ReferenceEquals`, `DistinctBy`,
   command snapshot matching rely on reference identity; never make `MapFeature`
   a struct or value-Hashable. `VertexEditTarget` identity =
   `(feature, part, idx)`.
3. **Snapshots** — undo stores live feature references and deep-copied parts/
   tags; Swift arrays are COW so copying nested arrays is cheap but make
   structural copies (`parts.map { $0 }`) where C# does `.ToList()`. Never share
   mutable inner buffers.
4. **Dictionary order** — C# insertion order is observable (`CreatePasteTags`,
   label `name:*` fallback, tag edits, pre-sort validation order); Swift
   `Dictionary` is unordered. Use ordered pairs (+ index map) for
   `MapFeature.attributes`, or sort where order is irrelevant. Tag equality is
   order-insensitive.
5. **Stable sorts** — LINQ `OrderBy`/`ThenBy` are stable; Swift `sorted` is not
   guaranteed. Add an index tiebreaker for validation ordering, placements,
   feature restore, and any source-order-dependent output.
6. **Snapshot-command preconditions** — keep the original feature array;
   structural Osm equality compares 3 counters + 3 map counts + every node
   (version, point, tags), way (version, nodeIds, tags), relation (version,
   members, tags). Undo replaces `layer.osm` with a clone (external references
   become stale, as in C#).
7. **Closed-ring rule** — centralize `isClosedRing`; almost every edit excludes
   the duplicate vertex for counts/snapping/hit tests and re-appends the first
   point after mutation.
8. **Sentinel values** — `GeoBounds` empty = all NaN; `GetGeometryCenter`
   invalid = `(NaN,NaN)`; check `IsValid` rather than nil; avoid min/max with
   NaN.
9. **Affine matrix** — WPF `Matrix(m11,m12,m21,m22,offsetX,offsetY)` is
   row-vector; `CGAffineTransform(a: m11, b: m12, c: m21, d: m22, tx: offsetX,
   ty: offsetY)` matches (`x' = a*x + c*y + tx`, `y' = b*x + d*y + ty`).
10. **Keyboard parser** — implement the scanner explicitly (Swift `Double(_:)`
    edge cases differ for `"5."`, `"+.5"`, `"NaN"`, `"Infinity"`; C# accepts
    them). Strip whitespace, lowercase, ASCII digits. Source accepts non-finite
    rotate values; optionally harden and document divergence.
11. **Search whitespace** — C# splits on all Unicode whitespace and trims; use
    `split(whereSeparator: { $0.isWhitespace })`.
12. **Ids** — uppercase/lowercase: C# `"N"` is lowercase 32 hex; Swift
    `UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()`.
    Clipboard keeps id; copies get new ids; `EvaluateAll` throws on duplicate
    ids.
13. **Threading** — commands/previews/undo are main-thread in WPF; confine
    mutations to main or snapshot first. `VertexShareIndex` is immutable
    per-transform; rebuild after edits.
14. **Quirks to keep (or consciously change)** — `HitTest` ignores holes and
    ties favor later features; `FindWithin` uses vertices only; `FindNear`
    polygon test includes closing duplicate and holes; snap ties favor later
    items; inner-square ring centred on bbox (not clipped); orthogonalize uses
    global centroid for frame/angle, part centroid for origin; AlignInCircle
    uses centroid+mean radius (CreateCircle fits Kåsa); CreateCircle vertex
    count is a minimum density; interactive SegmentNormal constrains screen
    perpendicular while typed `es<d>` uses geographic left normal (east-pointing
    positive → north); typed `r<deg>` is CCW while clockwise drag is negative;
    rotate center and move reference latitude come from selection bounds centre;
    Split inserts feature after original and duplicates relation members after
    each match; Combine refuses relation ways; Simplify menu tolerance 1.0 m;
    `GetPointerGeo` omits pan offsets (zero during transforms); reference image
    translation wraps longitude pixels and clamps latitude pixels; reference
    image drag restores corners if settings save fails.
15. **Localization keys used by this feature** (`Strings.en.xaml`):
    `Main.Mode.Pan/Select/BoxSelect/DrawLine/Rotate/Move/Extrude/Pen/
    BuildBuilding/MagicWand/QuickSelect`, `Main.Topology.Reverse/Split/Combine/
    Simplify/SelectOne/SelectTwo/HoverVertex/JoinNodeToWay/DeleteVertex/
    SelectNodes/NoWayNearby`, `Main.Align.Circle/Line/Distribute/Mirror/
    CreateCircle/SharedNodesUnsupported`, `Main.Vertex.HoverToDelete/
    DeleteWouldCollapse`, `Main.Measure.Length/Area/Vertices/DrawHint/
    DrawSegment/PenHint/BuildingHint`, `Main.Status.VertexHint/Coordinates/
    QuickSelectHint`, `Main.DeleteSelectedConfirm/Title`, `Main.History.Title`,
    `Main.Menu.Topology`. Validation messages are literal English.
