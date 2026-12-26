# 04 — Spatial formats, projections, saving, backups and `.osc` serialization

Porting specification for the data-I/O half of WPF-OpenStreetmap-Editor (`Services/` + `Models/`) to
WOSM for macOS (Swift 5.9+, ObjC/C helpers in `WOSMNative`, deployment target macOS 10.13).

Read this together with the already-ported models in `Sources/WOSMCore/Models/` (`GeoPoint.swift`,
`OsmDataset.swift`, `MapFeature.swift`, `MapDocument.swift`) and `Sources/WOSMCore/Geo/` (`GeoConverter.swift`,
`ProjectionService.swift` — which already defines `ProjectionDefinition`, `SpatialImportOptions`, `ProjectionError`,
`ProjectionService`, a WKT1 parser and the built-in projections — and `MapDisplayTransform.swift`). Reuse those;
section 11 lists what is still missing.
All error strings below are copied verbatim from the C# code. Most C# format errors are hard-coded Chinese
strings (not resource keys); three in `ProjectionService` are English. Proposed localization keys follow the
existing `Module.Name` convention in `Sources/WOSMCore/Resources/Localization/en.json`; English text in the
tables is the proposed `en.json` value.

---

## Contents

1 Data-model contract · 2 `SpatialDataService` pipeline · 3 Import formats · 4 Export formats · 5 OSM sync ·
6 `.osc` serializer · 7 Projections · 8 Paths/save/backup/atomic/reference images · 9 Tests and error keys ·
10 Port notes · 11 Suggested Swift types.

## 1. Internal data-model contract

### 1.1 `GeoPoint` / `GeoBounds`
- `GeoPoint(longitude, latitude)` in degrees. `IsValid` = both finite, lon in [-180, 180], lat in [-90, 90].
- `GeoBounds(minLon, minLat, maxLon, maxLat)`: `IsValid` = all finite and min <= max; `Center`; `Intersects`
  is inclusive on edges; `FromPoints` ignores invalid points and returns all-NaN bounds when none are valid.
- Swift port already exists (`GeoPoint.swift`); equality is value equality (`-0.0 == 0.0`, `NaN != NaN`).
  Exact-coordinate matching in sync (`NodeCoordinateIndex`, `OsmNodeReferenceMatcher`) uses this equality.

### 1.2 `MapFeature` and OSM metadata
- Fields: `Id` (32-char hex GUID by default), `GeometryType` (Point | LineString | Polygon), `Parts: [[GeoPoint]]`
  (Point: one part with one point, or one 1-point part per point for MultiPoint; LineString: one part per line;
  Polygon: part 0 = outer ring, parts 1..n = inner rings), `Attributes: [String: String]` (ordinal keys),
  `Osm: OsmFeatureMetadata?`, `IsHidden`, `IsSelected`.
- `OsmFeatureMetadata { PrimitiveType (node|way|relation), Id: Int64, Version: Int, NodeReferences: [OsmNodeReference] }`;
  `OsmNodeReference { Id, Version, Point }`. Only way features carry `NodeReferences`; relation features carry none.
- `Bounds` / `CoordinateCount` are cached; call `InvalidateGeometry()` after mutating `Parts`. Swift class exists
  with the same API (`invalidateGeometry()`).
- Geometry type is *derived* for OSM ways: Polygon iff `points.count > 3 && points[0] == points.last`, else
  LineString. A closed 3-node loop stays LineString.

### 1.3 `OsmDataset`
- Dictionaries keyed by OSM id: `Nodes`, `Ways`, `Relations`. Positive ids are server ids; negative ids are
  temporary ids assigned locally (`NextNodeId/NextWayId/NextRelationId`, all start at -1 and decrement).
- `CreateNode/CreateWay/CreateRelation` allocate `Next*Id--` and store in the dictionary; tags are copied.
- `NormalizeTemporaryIds()`: `NextX = min(-1, min(negative keys in X) - 1)` (or -1 when no negative keys), per type.
- `Clone()` deep-copies dictionaries and reset counters (counters copied as-is).
- Invariant used everywhere: a way's `NodeIds` may reference negative node ids (created in the same sync); a
  relation's `Members` may reference negative ids of any type. Temporary ids are resolved by the OSM API diffResult.

### 1.4 `MapDataLayer` / `MapDocument`
- Layer fields relevant here: `Id`, `Name` (default "Untitled map"), `SourcePath`, `SourceFormat`, `Features`,
  `Osm`, `IsDirty`, `DownloadBounds` (OSM XML `<bounds>`, otherwise nil), `OriginalFeatures`, `OriginalOsm`.
- `MapDocument` proxies `Name/SourcePath/SourceFormat/Features/Osm/IsDirty/OriginalFeatures/OriginalOsm` to the
  active layer; `ActiveDataLayer` setter validates membership; `Features` getter returns the live array/list.
- `MarkClean(updateOsmHistory = true, compactOsmHistory = false)`: if updating, the active layer snapshots the OSM
  baseline — compact mode (used by OSM imports): `OriginalFeatures` = only features with `Osm != nil`, each a
  metadata-only `MapFeature { Id, GeometryType, Osm }` (no parts/attributes), and `OriginalOsm = Osm` (same object);
  full mode: deep clone of every feature and of `Osm`. Then clears selection and clears `IsDirty`.
- `MarkSaved()`: clears selection and `IsDirty` only — it does **not** touch the OSM baseline. Saving a document
  never resets pending OSM changes (test `SaveAsync_OsmXmlDoesNotResetUploadBaseline`).
- `CreateSnapshot(activeLayer?)`: detached deep clone of all layers with the chosen layer active; used by
  `WriteSnapshotAsync` and `OsmChangeSerializer.Build` so previews/saves never observe later edits.
- `AddDataLayer(layer)` appends, invalidates spatial index and bumps `Revision`.

> **Port note (ordering).** C# `Dictionary` enumerates in insertion order (until removals); Swift `Dictionary`
> is hash-ordered. Anywhere the original depends on enumeration order, keep an explicit ordered key list or sort
> deterministically: `OsmDocumentSync.NodeCoordinateIndex` ("first node keeps the coordinate"), the stable feature
> ordering in `OrderFeaturesForSync`, and `CreateDatasetFromFeatures`. Swift `sorted(by:)` is not stable — decorate
> with the source index when the original uses LINQ `OrderBy`.

---

## 2. `SpatialDataService` pipeline

### 2.1 Import
`ImportAsync(path, options?, progress?, ct)` runs on a background task; synchronous Swift equivalent is
`importDocument(at:options:progress:)` called from a background queue.

1. `ResolveInputPath(path)`: absolute path; missing → `FileNotFoundException("地图数据文件不存在。", fullPath)`.
   If extension is `.dbf` or `.shx` (case-insensitive), switch to the same-stem `.shp`; missing →
   `FileNotFoundException("导入 DBF 或 SHX 时需要同名的 SHP 文件。", shapePath)`. Returns the `.shp` path.
2. `DetectFormat(fullPath)` (extension lower-cased, invariant):

   | Extension | `SpatialFileFormat` | Read | Write |
   | --- | --- | --- | --- |
   | `.osm` | `OsmXml` | yes | yes |
   | `.pbf` | `OsmPbf` | yes | no |
   | `.shp`, `.dbf`, `.shx` | `Shapefile` | yes | no |
   | `.geojson`, `.json` | `GeoJson` | yes | yes |
   | `.gml` | `Gml` | yes | yes |
   | `.kml` | `Kml` | yes | yes |
   | `.kmz` | `Kmz` | yes | no |
   | `.gpx` | `Gpx` | yes | yes |
   | anything else | — | `NotSupportedException("不支持的数据格式：{ext}")` | same |

   `.osc` is **not** a `SpatialFileFormat`: `SaveAsync("x.osc")` throws `不支持的数据格式：.osc`; `.osc` is only
   produced by `OsmChangeSerializer` / CLI.
3. Dispatch to the format reader (section 3). Readers construct an empty `MapDocument`.
4. Post-process in this order: `SourcePath = fullPath`; `SourceFormat = format`; `Name = fileName(fullPath)`;
   `MarkClean(compactOsmHistory: format is OsmXml or OsmPbf)`. Result: `IsDirty == false`, selection cleared.

Open dialog filter (`OpenFileFilter`, Windows syntax; macOS: NSOpenPanel `allowedFileTypes`):
`osm, pbf, shp, dbf, shx, geojson, json, gml, kml, kmz, gpx`. Save dialog filter (`SaveFileFilter`):
`geojson, osm, gpx, kml, gml`.

### 2.2 Save / snapshot
- `SaveAsync(document, path, ct)`: `fullPath = GetFullPath(path)`; `format = DetectFormat(fullPath)`;
  `AtomicFile.Write(fullPath, temp => WriteFormat(document, temp, format, ct))`; on success sets
  `SourcePath`, `SourceFormat`, `Name = fileName(fullPath)` and calls `MarkSaved()` (section 1.4).
- `WriteSnapshotAsync(document, path, ct)`: full path + format, then writes `document.CreateSnapshot()` with
  `markSaved: false`. The original document is completely untouched (test: `WriteSnapshotAsync_GeoJson*`).
- `WriteFormat`: `GeoJson`, `OsmXml`, `Gpx`, `Kml`, `Gml` implemented. Any other detected format →
  `NotSupportedException("PBF、Shapefile 和 KMZ 当前只支持导入；请另存为 GeoJSON、OSM、GPX、KML 或 GML。")`.
- CLI `convert` resolves the output path first, imports, calls `SaveAsync`, prints
  `Converted {N} features to {path}.` using invariant `N0`-style grouping (test: "Converted 1 features").

### 2.3 Limits (read carefully — docs and code disagree)

| Limit | Code default | Where enforced |
| --- | --- | --- |
| Max features | **1,000,000** (`SpatialImportOptions.MaxFeatures`, `CliCommandLine.MaxFeatures`) | `AddFeature` in each reader |
| Max coordinates | **8,000,000** (`MaxCoordinates`) | per-coordinate counters (see per format) |
| OSM XML/PBF node cap | `MaxCoordinates` (counts stored nodes, not way vertices) | node branch before inserting |
| OSM API response | **128 MiB** (`OsmApiClient.MaximumDownloadBytes`) | map + primitive downloads (Content-Length and streaming) |
| KMZ contained KML | **64 MiB uncompressed** (`XmlSpatialFormats.MaxCompressedKmlBytes`) | zip entry `Length` before reading |
| XML DOM loads (KML/GML/GPX) | **256 MiB characters** (`MaxCharactersInDocument`) | `XmlReaderSettings` |
| SHP counts | each count 0..10,000,000 | `ReadNonNegativeCount` |
| Reference image/PDF | **250 MiB** input, max decoded edge **4096 px** | `ReferenceImageLayerService` |

`docs/map-data.md` states "250,000 features and 2,000,000 coordinates"; no code path sets those values — the
shipped GUI, CLI and service defaults are 1,000,000 / 8,000,000. The CLI exposes `--max-features` and
`--max-coordinates` (positive ints). Port the code defaults; treat the doc figures as a product question.
128 MB appears only for OSM **API downloads** (bodies over 128 MiB → `SpatialDataLimitException`, see
`OsmApiClient`: "OSM 下载响应超过 128 MB 安全上限，请缩小框选区域。" / "OSM 成员下载响应超过 128 MB 安全上限。"), not for local files.

### 2.4 Progress
`SpatialImportProgress(FeaturesRead: Int, Stage: String)`; `Report` only at intervals noted per format.
Feedback stages (translate; C# Stage strings): "正在读取 GeoJSON" (Reading GeoJSON), "正在读取 OSM XML",
"正在读取 OSM PBF", "正在读取 OSM 成员" (relation member download), "正在读取 Shapefile", "正在读取 KML",
"正在读取 GML", "正在读取 GPX". GUI formats them with `Main.Status.ImportProgress = "{0}: {1:N0} features"`.

### 2.5 Error taxonomy and keys
C# types: `SpatialDataLimitException : IOException`, `InvalidDataException`, `NotSupportedException`,
`FileNotFoundException`, `ArgumentException`, `FormatException`/`OverflowException` (leaked by a few parsers).
Swift: one `SpatialDataError: Error, LocalizedError` enum with associated values:
`limitFeatures(Int)`, `limitCoordinates(Int, unit:)`, `unsupportedFormat(String)`, `fileNotFound(path:message:)`,
`invalidData(message:)`, `projectionWktParse`, `shapeType(Int)`, etc. Full catalog in section 9.1.

---

## 3. Import formats

Every reader ends with features appended in the order described below; readers never set `SourcePath`, `Name`,
`IsDirty` (the service does). A feature is only appended when it has at least one part; validity/limit checks
differ per reader (noted).

### 3.1 OSM XML (`.osm`)

**Pass 1 — `<bounds>` (`ReadDownloadBounds`, file input only).** `XmlReader` with `DtdProcessing.Prohibit`,
`XmlResolver = null`. Scan elements in document order until the first `node`, `way` or `relation`; if a `bounds`
element appears first, read `minlon`, `minlat`, `maxlon`, `maxlat` (invariant `NumberStyles.Float`); all four
must exist and produce a valid `GeoBounds`, else `null`. Stores result in `ActiveDataLayer.DownloadBounds`.
The byte-array overload (`ReadXml(byte[])`, used when importing downloaded relation members) has no bounds pass.

**Pass 2 — streaming assembly.** C# uses `OsmSharp.XmlOsmStreamSource`; items arrive as node/way/relation in
document order. Shared assembler (section 3.1.1) used verbatim for PBF.

| Item | Acceptance | Stored as |
| --- | --- | --- |
| Node | has `id`, `lon`, `lat` | check `dataset.nodes.count >= MaxCoordinates` **before** validating coordinates → limit error; parse `GeoPoint(lon, lat)`; if `!IsValid` skip entirely; `Version = version ?? 1`; tags copied |
| Way | has `id` and `nd` count > 1 | `Version = version ?? 1`; `NodeIds` in order; tags copied (dropped if < 2 nd refs) |
| Relation | has `id` | `Version = version ?? 1`; members converted (node/way/relation; unknown member types skipped, `role ?? ""`); tags copied |

Node tags: a node with `tags.count > 0` becomes a feature now (in file order), via `CreateNodeFeature`; untagged
nodes remain dataset-only. Ways and relations are resolved **after** the stream ends, so node ordering in the
file does not matter (test: way before nodes).

Progress: every 10,000 stream items, report `(features.count, "正在读取 OSM XML")`.

Errors: `SpatialDataLimitException("OSM 文件超过安全导入上限 {MaxCoordinates:N0} 个节点。请下载或裁剪更小的区域。")`;
`SpatialDataLimitException("OSM 文件超过安全导入上限 {MaxFeatures:N0} 个要素。请下载或裁剪更小的区域。")`.

#### 3.1.1 Shared feature construction (`OsmDocumentSync.Create*Feature`)
- **Node** → `MapFeature(id: "osm-node-{id}", .point, parts: [[point]], attributes: tags, osm: Node(id, version))`.
- **Way** (iterated by id ascending): resolve points by looking up each `nd` in `dataset.nodes` (missing ids are
  skipped, not an error). If resolved points < 2 → `document.SkippedFeatureCount++`, no feature (the way stays in
  the dataset). Else `MapFeature(id: "osm-way-{id}", type: polygon iff count > 3 && first == last else lineString,
  parts: [points], attributes: way tags, osm: Way(id, version, nodeReferences))` where `nodeReferences` =
  resolved `(nodeId, nodeVersion, point)` pairs in way order.
- **Relation** (iterated by id ascending): only when tag `type` is `multipolygon` or `boundary` (case-insensitive).
  Parts = for each member where `type == way`, role is not `inner` (case-insensitive), way exists, and resolved
  way points satisfy `count > 3 && first == last`: append those points as one ring. If no part qualifies → no
  feature (not counted as skipped). Else `MapFeature(id: "osm-relation-{id}", .polygon, parts: rings,
  attributes: relation tags, osm: Relation(id, version))`. Inner rings are **not** imported; multipolygon
  member ways that aren't closed outer rings are dropped from the feature.
- After construction: `dataset.NormalizeTemporaryIds()`. Feature order: tagged nodes (file order), ways (id asc),
  relations (id asc). `SkippedFeatureCount` counts only ways with < 2 resolved points.

#### 3.1.2 Tests
- `ImportAsync_OsmXmlResolvesWaysAndMetadata`: node 1 (v2, tagged bench), nodes 2-3 untagged, way 10 (v4, 3
  nodes, highway=service) → 2 features (Point id 1, LineString way id 10, v4, 3 points); `OriginalOsm === Osm`;
  every `OriginalFeatures` value has empty `Parts` (compact baseline).
- `ImportAsync_OsmXmlResolvesWayGeometryWhenNodesAppearAfterWay`: way listed before its nodes still resolves.
- `ImportAsync_OsmXmlPreservesRelationsInDataset`: 3 nodes, closed way 10 (1,2,3,1), relation 20 (v3, member way
  10 role "outer", type=multipolygon) → dataset has 3 nodes, 1 way, 1 relation; relation member preserved;
  `SkippedFeatureCount == 0`; a relation feature exists.
- `OsmXmlRoundTrip_PreservesDownloadedBounds`: `<bounds minlat=1.2 minlon=103.7 maxlat=1.4 maxlon=104.0>` survives
  import → save → re-import.

### 3.2 OSM PBF (`.pbf`)

Import-only. C# uses `OsmSharp.PBFOsmStreamSource`; same item fields and the same assembler as 3.1.1 (with stage
"正在读取 OSM PBF"); no download bounds (`DownloadBounds` stays nil). Test:
`ImportAsync_OsmPbfResolvesWayGeometry` (nodes 1,2 + way 10 written by OsmSharp's `PBFOsmStreamTarget` → one
LineString feature, osm id 10, second point (103.9, 1.4)).

PBF decoding contract for the native port (proto2 wire format; implement minimal reader in C/ObjC in
`WOSMNative`, see section 10):

| Message | Fields used |
| --- | --- |
| File framing | repeating: 4-byte BE `BlobHeader` length (≤ 64 KiB), `BlobHeader`, `Blob` of `datasize` bytes |
| `BlobHeader` | `type` (1, string: `"OSMHeader"` / `"OSMData"` / `"OSMHistory"`), `datasize` (3, int32) |
| `Blob` | `raw` (1, bytes), `raw_size` (2, int32), `zlib_data` (3, bytes). Reject lzma (4), bzip2 (5), lz4 (6), zstd (7) and blobs > 32 MiB |
| `HeaderBlock` | `required_features` (4, repeated string): reject unknown entries; accept `OsmSchema-V0.6`, `DenseNodes`; `optional_features` (5) ignored; `bbox`, `writingprogram`, `source` ignored |
| `PrimitiveBlock` | `stringtable` (1), `primitivegroup` (2, repeated), `granularity` (17, default 100), `lat_offset` (19, default 0), `lon_offset` (20, default 0); `date_granularity` unused |
| `StringTable` | `s` (1, repeated bytes → UTF-8 strings); index 0 is the empty string |
| `PrimitiveGroup` | `nodes` (1), `dense` (2), `ways` (3), `relations` (4); changesets (5) ignored |
| `Node` | `id` (1, sint64), `keys` (2, packed uint32), `vals` (3, packed uint32), `info` (4), `lat` (8, sint64), `lon` (9, sint64) |
| `DenseNodes` | `id` (1, packed sint64, **delta**), `lat` (8, packed sint64, delta), `lon` (9, packed sint64, delta), `keys_vals` (10, packed int32), `info` (5) optional |
| `Way` | `id` (1, int64), `keys` (2), `vals` (3), `info` (4), `refs` (8, packed sint64, **delta**) |
| `Relation` | `id` (1, int64), `keys` (2), `vals` (3), `info` (4), `roles_sid` (8, packed int32), `memids` (9, packed sint64, **delta**), `types` (10, packed enum: 0 node, 1 way, 2 relation) |
| `Info` | `version` (1, int32, default 1), `visible` (6, bool, default true) |

Rules: `lat = 1e-9 * (lat_offset + granularity * lat)` (same for lon, with `lon_offset`); tags = pairs
`(stringtable[keys[i]], stringtable[vals[i]])`; for `DenseNodes`, `keys_vals` is `k,v,k,v,0` per node in order
(an empty `keys_vals` means no tags for any node), `Info` is delta-encoded when present; missing `Info` →
version 1. Skip nodes with missing lat/lon or with `visible == false`; same for ways/relations. Feed resulting
nodes/ways/relations into the 3.1.1 assembler (ways/relations resolved after the stream, so PBF block ordering
is irrelevant). Enforce the same `MaxCoordinates`/`MaxFeatures` limits in the assembler.

### 3.3 Shapefile (`.shp` + optional `.dbf`, `.cpg`, `.prj`; `.shx` only for input resolution)

**Companion lookup (`FindCompanion(path, ".ext")`)**: first `ChangeExtension(path, ".ext")`; if missing, list the
directory (non-recursive) and take the first file whose stem matches the SHP stem case-insensitively and whose
extension matches case-insensitively. `.shx` content is never parsed. Missing `.dbf` → no attributes; missing
`.cpg` → Latin-1; missing `.prj` → configured import projection.

**DBF (`ReadDbf`, little-endian)**:
- Header (32 bytes): byte 0 version (ignored), 3 bytes date, `recordCount` int32 @4, `headerLength` uint16 @8,
  `recordLength` uint16 @10. Validation: file length < 32 → `InvalidDataException("DBF 文件头无效。")`;
  `recordCount < 0 || headerLength < 33 || recordLength < 1 || headerLength > fileLength` →
  `InvalidDataException("DBF 文件头包含无效长度。")`.
- Field descriptors from offset 32 until `headerLength`: 32-byte entries `[name 11 bytes][type 1][4 skip][length 1]
  [decimalCount 1][14 skip]`; first byte `0x0D` terminates. Name = ASCII, trailing `\0`/space trimmed. Type and
  decimal count are parsed but unused — **every** field is read as text.
- Encoding: `.cpg` companion text trimmed → code page by name (`Encoding.GetEncoding` after registering
  `CodePagesEncodingProvider`; e.g. `UTF-8`, `1252`, `GBK`, `936`, `ISO-8859-1`). Unsupported name →
  `InvalidDataException("DBF 的 CPG 文件指定了不支持的编码“{name}”。")`. No `.cpg` → Latin-1 (ISO-8859-1, strict
  0x00-0xFF mapping), the DBF language-driver byte is ignored.
- Records from `headerLength`: up to `recordCount` records while `position + recordLength <= fileLength`.
  First byte `'*'` marks deleted; each field = `length` bytes decoded and trimmed of `\0` and space on both
  ends; non-deleted non-empty values stored under the field name. If consumed bytes < `recordLength`, skip the
  remainder. A deleted record still occupies a slot in the returned array with an empty dictionary (keeps SHP
  record alignment).

**SHP (`Read`)**:
- Header: file length < 100 or first int32 big-endian != 9994 → `InvalidDataException("SHP 文件头无效。")`. Seek 100.
- Records while `position + 8 <= fileLength`: `recordNumber` int32 BE, `contentBytes = contentLengthWords * 2`
  (checked overflow), invalid when `< 4` or beyond EOF → `InvalidDataException("SHP 记录 {recordNumber} 的长度无效。")`.
  Read content; attributes = DBF record at `recordIndex` (record index increments for every record, including
  null shapes) or `{}` when DBF is shorter. All SHP numeric fields are little-endian.
- Geometry by first int32 of content (`shapeType`):
  - `0` (Null) → no feature (not counted).
  - `1`, `11`, `21` (Point, PointZ, PointM) → read `x`, `y` → Point `shape-{recordNumber}` with one 1-point part.
  - `8`, `18`, `28` (MultiPoint*) → skip 32-byte bbox, `numPoints` (`ReadNonNegativeCount`), then `numPoints`
    `x,y` pairs → **Point** feature with one 1-point part per point.
  - `3`, `13`, `23` (PolyLine*) → LineString; `5`, `15`, `25` (Polygon*) → Polygon. Skip 32-byte bbox,
    `numParts`, `numPoints` (both non-negative; else `InvalidDataException("SHP {点|分段}数量无效。")`, max
    10,000,000). If either is 0 → no feature. Read `numParts` int32 starts: each must be `>= 0`, `< numPoints`
    and strictly increasing → else `InvalidDataException("SHP 分段索引无效。")`. Read all `x,y` points; part `i`
    = points `parts[i] ..< parts[i+1]` (or `numPoints` for the last).
  - Any other `shapeType` → `NotSupportedException("暂不支持 Shapefile 几何类型 {shapeType}。")`.
  - Z/M arrays and measures are ignored (only XY are read; Z/M shapes share the XY layout).
- Coordinates are counted per point read (`++coordinateCount > MaxCoordinates` →
  `SpatialDataLimitException("Shapefile 超过安全导入上限 {MaxCoordinates:N0} 个坐标。")`) and transformed on read.
  Feature count check on append: `SpatialDataLimitException("Shapefile 超过安全导入上限 {MaxFeatures:N0} 个要素。")`.
  Progress every 1,000 records: `(features.count, "正在读取 Shapefile")`.
- Geometry rings are taken verbatim from parts (no orientation/closure normalisation, no hole classification);
  attributes dictionary is shared with the feature (copy on write in Swift value semantics).

**Projection transform**:
- `.prj` exists → read its text (WKT), parse via the projection engine, transform SHP `(x, y)` → WGS 84
  `(lon, lat)`, validate each result with `ProjectionService.ValidatePoint`. Parse/transform construction errors
  (anything other than `InvalidDataException`) → `InvalidDataException("无法解析 Shapefile 的 PRJ 坐标系。", inner)`.
- No `.prj` → `ProjectionService.CreateImportTransform(options)` (options source projection; WGS 84 by default).

**Tests**: `ImportAsync_ShapefileCompanionSelectionLoadsShapeAndDbf` (.dbf and .shx inputs load `map.shp` +
`map.dbf`; feature (103.8, 1.3) with `NAME=Central`); `ImportAsync_ShapefileWithoutPrjUsesConfiguredProjection`
(Web Mercator metres of (10, 20) → lon 10, lat 20 ±1e-6). Minimal synthetic SHP/DBF layouts are in
`SpatialDataServiceTests.WritePointShapefile` / `WriteDbf`.

### 3.4 GeoJSON (`.geojson`, `.json`)

C# `System.Text.Json` with `AllowTrailingCommas = true`, `CommentHandling = Skip`; whole file loaded into a
`JsonDocument`. Transform = `ProjectionService.CreateImportTransform(options)` (source projection applies to
**all** GeoJSON coordinates). Root dispatch:
- `type == "FeatureCollection"` and `features` present → read each feature in array order.
- `type == "Feature"` → read it with index 0.
- anything else → treat the root as a geometry with id `"geometry-0"` and empty attributes.

Feature handling: `geometry` missing or null → skip (index still advances). `properties` object → attributes:
string → itself, null → `""`, every other JSON value → its raw JSON text (`GetRawText()`, e.g. `123`, `true`,
`[1,2]`, `{"a":1}`). Feature `id` present → same value-to-string conversion (numbers become raw text);
missing → `feature-{index}`. Every created feature gets its own attributes dictionary.

Geometry mapping:

| GeoJSON geometry | Result |
| --- | --- |
| `Point` | 1 feature, Point, `parts = [[p]]`, id = feature id |
| `MultiPoint` | 1 feature, Point, one 1-point part per point, same id |
| `LineString` | 1 feature, LineString, `parts = [line]` |
| `MultiLineString` | 1 feature, LineString, one part per line |
| `Polygon` | 1 feature, Polygon, one part per ring (first = outer, rest = holes) |
| `MultiPolygon` | one Polygon feature **per polygon**, ids `{id}-0`, `{id}-1`, …; rings = parts; attributes copied |
| `GeometryCollection` | each child geometry recursed with id `{id}-{childIndex}` (counter per collection, attributes copied); child geometries may themselves be collections/multi |

Coordinates: `ReadPoint` requires a JSON array of at least 2 numbers → else
`InvalidDataException("GeoJSON 坐标必须至少包含经度和纬度。")`; `[lon, lat]` order; altitude (3rd) ignored;
each point increments the counter before transforming (`count > MaxCoordinates` →
`SpatialDataLimitException("文件超过安全导入上限 {MaxCoordinates:N0} 个坐标。请先裁剪数据范围后重试。")`) and is
transformed + range-validated (`ValidatePoint` throws English invalid-data error if the result is out of range).
Append: drop features with 0 parts; `features.count >= MaxFeatures` →
`SpatialDataLimitException("文件超过安全导入上限 {MaxFeatures:N0} 个要素。请先裁剪数据范围后重试。")`.
Progress every 1,000 features: `(features.count, "正在读取 GeoJSON")`.

Ignored: `crs`, `bbox`, feature `type`/missing `type`, `properties` value types beyond stringification. No
coordinate validation of ring closure or minimum point counts.

Tests: `ImportAsync_GeoJsonReadsSupportedGeometryAndProperties` (Point/LineString/Polygon + `name` property,
`IsDirty == false`); `ImportAsync_GeoJsonTransformsConfiguredProjectedCoordinates` (Web Mercator metres of
(10, 20) → lon 10, lat 20 ±1e-6); `ImportAsync_StopsAtConfiguredCoordinateLimit` (LineString of 3 points with
`MaxCoordinates = 2` throws `SpatialDataLimitException`); `SaveAsync_GeoJsonRoundTripsDocument`.

### 3.5 GML (`.gml`)

Whole file loaded into a DOM (`LoadXml`, section 3.9). Transform = `CreateImportTransform(options)` applied to
**every** coordinate (identity for WGS 84). Geometry discovery: elements whose local name is in
`{Point, LineString, Curve, Polygon}` and which have no ancestor with a local name in that set (so geometry
nested under `MultiGeometry`-style containers is still found; geometry nested inside another geometry is not).
Document order. Per geometry:

- **Attributes** (`ReadGmlProperties`): container = grandparent of the geometry element (`geometry.parent.parent`);
  take the container's direct child elements that have no child elements and do not contain the geometry; key =
  local name, value = element text verbatim (not trimmed). No container → `{}`. (Layout
  `<featureMember><feature><geometry><Point/></geometry><name>x</name></feature></featureMember>` yields
  `name=x`; without the `<geometry>` wrapper the container is `<featureMember>`, and without that it is the root.)
- **Coordinates** (`ReadGmlCoordinates`): first descendant-or-self (document order) with local name `pos`,
  `posList` or `coordinates`; none → `[]`.
  - `coordinates` (GML 2): split text on whitespace, then each token on `;`, then each tuple on `,`; tuples with
    < 2 values are skipped; `double.Parse(values[0], Invariant)` = x, `values[1]` = y; always lon/lat order.
  - `pos` / `posList` (GML 3): split text on whitespace, parse every token with invariant `double.Parse`.
    `dimension` = `srsDimension` on the coordinate element or any ancestor-or-self (first found), default 2
    (values < 2 → 2); stride through the numbers by `dimension`, reading 2 values per position (extra ordinates
    ignored). `latitudeFirst` = any `srsName` attribute on the geometry or its ancestors contains `"::4326"`
    (case-insensitive; e.g. `urn:ogc:def:crs:EPSG::4326`; plain `EPSG:4326` is **not** lat-first). lat-first swaps
    the two values.
  - Every parsed point: transform(x, y) → `CheckPoint` validates range (`InvalidDataException("空间数据包含超出经纬度范围的坐标。")`)
    and increments the counter (`SpatialDataLimitException("文件超过安全导入上限 {MaxCoordinates:N0} 个坐标。")`).
- **Geometry**:
  - `Point`: first coordinate; if any → Point feature id `gml-{n++}`.
  - `LineString`, `Curve`: if > 1 point → LineString `parts = [line]`, id `gml-{n++}`.
  - `Polygon`: all descendant elements named `LinearRing` or `Ring` (any depth, document order), coordinates of
    each, keep rings with > 2 points; if any → Polygon with parts = rings in order (first outer, rest inner),
    id `gml-{n++}`. Nesting in `exterior`/`interior` is not inspected.
- Progress: after each geometry, when `features.count % 1000 == 0` report `(features.count, "正在读取 GML")`.
- Errors: malformed numbers leak `FormatException` from `double.Parse` (map to invalid-data in Swift); duplicate
  property local names hit `ToDictionary` (`ArgumentException`).

Test: `ImportAsync_XmlPointFormatsReadPoint("map.gml", ...)` — `<FeatureCollection><featureMember><feature><geometry><Point><pos>103.8 1.3</pos></Point>...` → Point (103.8, 1.3).

### 3.6 KML (`.kml`) and KMZ (`.kmz`)

**KMZ**: open zip; first entry whose `FullName` ends with `.kml` (case-insensitive, nested paths allowed); none →
`InvalidDataException("KMZ 包中没有 KML 文件。")`. Entry `Length` (uncompressed) > 64 MiB →
`SpatialDataLimitException("KMZ 中的 KML 文件超过 64 MB 安全上限。")`. Stream the entry into the KML reader.
No projection transform (KML is always lon/lat). Test: `ImportAsync_KmzReadsContainedKml` (`doc.kml`).

**KML** (`ReadKmlStream`, DOM via `LoadXml`): namespaces ignored (local names only).
- Iterate all descendants named `Placemark` (document order). Attributes = first direct child element with local
  name in `{name, desc, description, type}` (one per name) whose text is not whitespace; key = that local name
  (so both `desc` and `description` can appear).
- Geometry elements: descendants of the placemark named `Point`, `LineString` or `Polygon` that have no ancestor
  (other than the placemark) with one of those names. Geometry inside `MultiGeometry` is found; geometry nested
  inside another geometry is excluded. Each geometry produces its own feature (attributes copied), ids
  `kml-{index++}` where the counter increments only on accepted features.
- Coordinates = text of the first descendant-or-self element named `coordinates`. Split on whitespace; each token
  split on `,`; need ≥ 2 values; `[0]` = longitude, `[1]` = latitude (altitude ignored); invariant parse failure
  or < 2 values → `InvalidDataException("KML 包含无效坐标。")`. (A space after a comma splits into two tokens and
  fails.) Empty/missing → `[]`.
  - `Point`: if ≥ 1 point → Point, `parts = [[first]]`.
  - `LineString`: if > 1 point → LineString, `parts = [points]`.
  - `Polygon`: descendant `LinearRing` elements (document order), each read via `coordinates`, keep rings with
    > 2 points; if any → Polygon, `parts = rings` (first outer, rest inner). `outerBoundaryIs`/`innerBoundaryIs`
    are not inspected.
- Each point goes through `CheckPoint` (range error "空间数据包含超出经纬度范围的坐标。"; coordinate limit
  "文件超过安全导入上限 {MaxCoordinates:N0} 个坐标。"); feature append limit "文件超过安全导入上限 {MaxFeatures:N0} 个要素。".
  `ExtendedData`, `TimeStamp`, `Style` are ignored. Progress: after each placemark,
  `(features.count, "正在读取 KML")`.

Test: `ImportAsync_XmlPointFormatsReadPoint("map.kml", ...)` → Point (103.8, 1.3), attribute `name = "A"`.

### 3.7 GPX (`.gpx`)

DOM via `LoadXml`; namespace-agnostic local names; no transform. Three passes in this fixed order (regardless of
document interleaving), sharing one `index` counter and one coordinate counter:

1. `wpt` descendants: attributes `lon`, `lat` parsed with invariant `NumberStyles.Float`; failure →
   `InvalidDataException("GPX 包含无效经纬度。")`; `CheckPoint` (range, coordinate limit). Feature
   `gpx-waypoint-{index++}`, Point, `parts = [[point]]`, attributes = `ReadCommonXmlAttributes` (direct children
   `name`, `desc`, `description`, `type` — first non-whitespace each).
2. `rte` descendants: direct child `rtept` elements → points (same attribute rules); < 2 points → skip silently
   (no feature, no index increment); else `gpx-route-{index++}`, LineString, `parts = [points]`, attributes from
   the `rte` element.
3. `trk` descendants: direct child `trkseg` elements → direct child `trkpt` points; keep only segments with > 1
   point; none left → skip; else `gpx-track-{index++}`, **LineString** with one part per kept segment (multipart),
   attributes from the `trk` element. Progress after each accepted track: `(features.count, "正在读取 GPX")`.

`ele`, `time`, `sym`, extensions are ignored; `name` is stored as text verbatim. Limits: coordinate error
"文件超过安全导入上限 {MaxCoordinates:N0} 个坐标。", feature error "文件超过安全导入上限 {MaxFeatures:N0} 个要素。".
Test: `ImportAsync_XmlPointFormatsReadPoint("map.gpx", ...)` → Point (103.8, 1.3), `name = "A"`.

### 3.8 `LoadXml` (KML, KMZ, GML, GPX)
`XmlReaderSettings { DtdProcessing = Prohibit, XmlResolver = null, MaxCharactersFromEntities = 0,
MaxCharactersInDocument = 256 MiB }` → `XDocument.Load(LoadOptions.None)`. In Swift: `XMLParser` with
`shouldResolveExternalEntities = false`, `shouldProcessNamespaces = true`, reject `<!DOCTYPE`/entity declarations,
build a lightweight element tree (localName, namespaceURI, attributes, children, text) or stream with the same
ancestor/descendant semantics. Whole-file DOM cost is bounded by the 256 MiB character limit + element/coordinate
limits.

---

## 4. Export formats

All writers: path is the temp file from `AtomicFile`; encoding UTF-8 **without BOM**; `Indent = true`
(XmlWriter default: 2 spaces, newline = platform newline; JSON writer default: 2 spaces, no trailing newline).
Order of features = `document.Features` order. `OsmSpatialFormat.WriteXml` uses the **live** document (runs
`OsmDocumentSync.Synchronize` and mutates `document.Osm` and `feature.Osm`/geometry); the other writers only read.

### 4.1 OSM XML (`OsmSpatialFormat.WriteXml`)
1. `dataset = OsmDocumentSync.Synchronize(document)` (section 5).
2. XML declaration `<?xml version="1.0" encoding="utf-8"?>`, root `<osm version="0.6" generator="WPF-OpenStreetmap-Editor">`.
3. Optional `<bounds minlat minlon maxlat maxlon>` if `ActiveDataLayer.DownloadBounds?.IsValid == true`
   (attribute order exactly as listed; `R` invariant doubles).
4. Nodes sorted by `Id` ascending (negative temp ids first: e.g. -3, -2, -1): `node` with `id`, `version`,
   `lat`, `lon` (`R` invariant), then `<tag k v>` sorted by key ordinal. No `changeset`/`timestamp`/`uid`.
5. Ways sorted by `Id` ascending: `way` `id`, `version`, `<nd ref>` in `NodeIds` order, tags sorted.
6. Relations sorted by `Id` ascending: `relation` `id`, `version`, `<member type ref role>` in member order,
   tags sorted.
7. Attribute/string escaping is standard XML (XmlWriter). Cancellation checked per primitive.

Round-trip caveats: untagged nodes are written because they live in `dataset.Nodes` (including nodes referenced
only by ways); ways with < 2 nd refs are not re-imported; relation membership of non-way members is preserved in
the dataset and rewritten, but only closed outer way members become a feature.

Test: `SaveAsync_OsmXmlWritesDatasetRelations` (relation 20 v3, member `way 10 role route`, tag `type=route`
→ exact attributes); `SaveAsync_OsmXmlReusesOriginalWayNodesAfterInsertedPoint` (way with node refs 1,2,3 plus one
inserted point → one new negative-id `<node>`, way refs `[1, created, 2, 3]`).

### 4.2 GeoJSON (`GeoJsonSpatialFormat.Write`)
`Utf8JsonWriter { Indented = true }`; root object keys in order `type: "FeatureCollection"`, `features: [...]`.
Per feature, keys in order `type: "Feature"`, `id` (string), `properties` (object, keys sorted ordinal, all
values strings), `geometry`. Geometry object: `type` then `coordinates`.

| `GeometryType` | Parts | Output |
| --- | --- | --- |
| Point | 1 | `"Point"`, `[lon, lat]` (first point of part 0) |
| Point | >1 (or 0) | `"MultiPoint"`, `[[lon,lat], ...]` (first point of each part) |
| LineString | 1 | `"LineString"`, `[[lon,lat], ...]` |
| LineString | >1 (or 0) | `"MultiLineString"`, array of lines |
| Polygon | any | `"Polygon"`, array of rings (part 0 outer, rest inner) — **never** `MultiPolygon` |

Numbers are written shortest-round-trip (invariant). No features/geometry omitted; no CRS. Default .NET encoder
escapes non-ASCII and HTML-sensitive characters (`\uXXXX`); writing raw UTF-8 is semantically equivalent and
acceptable — note it if golden files are compared. Port-side asymmetry: a document with several polygon parts
writes one `Polygon` with several rings (re-import yields one Polygon with the same parts, so parts survive, but
the "outer vs holes" meaning is unchanged); `MultiPolygon` input splits into features and never re-merges.

### 4.3 KML (`XmlSpatialFormats.WriteKml`)
`<kml xmlns="http://www.opengis.net/kml/2.2"><Document>` → one `<Placemark>` per feature:
- `<name>` only when `attributes["name"]` exists. No other tags, no id, no description, no ExtendedData.
- Geometry: if `parts.count > 1 && geometryType != .polygon` wrap in `<MultiGeometry>`; then
  - Point: one `<Point><coordinates>lon,lat</coordinates></Point>` per non-empty part (first point only).
  - LineString: one `<LineString><coordinates>lon,lat lon,lat ...</coordinates></LineString>` per part.
  - Polygon: one `<Polygon>` with `<outerBoundaryIs><LinearRing><coordinates>…` for part 0 and
    `<innerBoundaryIs><LinearRing><coordinates>…` for each further part. No rings → `<Polygon>` with no boundary.
- Coordinates formatted `lon,lat` (`R` invariant) joined by single spaces.

### 4.4 GPX (`XmlSpatialFormats.WriteGpx`)
Root `<gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1" creator="WPF-OpenStreetmap-Editor">`. Per
feature: Point features → for each non-empty part one `<wpt lat lon>` (first point) with optional `<name>` if
`attributes["name"]` exists. Every non-point feature (LineString **and Polygon**) → `<trk>` with optional
`<name>`, then one `<trkseg>` per part with `<trkpt lat lon>` (no per-point name). All other attributes dropped.

### 4.5 GML (`XmlSpatialFormats.WriteGml`)
Root `<FeatureCollection xmlns="http://www.opengis.net/gml/3.2">`; per feature
`<featureMember><feature xmlns="urn:wpf-openstreetmap-editor" id="{feature.Id}">` + geometry (prefix `gml:`,
namespace `http://www.opengis.net/gml/3.2` declared on the geometry element):
- Point: `gml:Point` / `gml:pos` = first point of flattened parts.
- LineString: `gml:LineString` / `gml:posList` = **all parts concatenated** into one list (multipart structure lost).
- Polygon: `gml:Polygon` with `gml:exterior` (part 0) and `gml:interior` (parts 1..n), each `gml:LinearRing` /
  `gml:posList`.
- Positions formatted `lon lat` (`R` invariant), joined by single spaces. Attributes are **not** exported.

### 4.6 Lossiness summary

| Output | Dropped / changed |
| --- | --- |
| OSM XML | none for OSM data; non-OSM features are converted to OSM primitives by sync; multipart non-relation features get no OSM metadata (written as nothing) |
| GeoJSON | geometry-type distinctions Point/MultiPoint, Line/PolyLine collapse into parts; MultiPolygon not recreated; all attributes kept as strings |
| KML | all attributes except `name`; polygon rings mapped to outer/inner; multipart points/lines wrapped in MultiGeometry |
| GPX | all attributes except `name`; polygons become tracks; multipart tracks re-import as one LineString with parts |
| GML | all attributes; line parts flattened; geometry type Multi* not represented |

Writers supported by `SaveAsync`: only `.geojson/.json`, `.osm`, `.gpx`, `.kml`, `.gml` (others throw, section 2.2).

---

## 5. OSM synchronization (`OsmDocumentSync`)

Required by OSM XML save and `.osc` build. C# file: `Services/OsmDocumentSync.cs` plus
`Services/OsmNodeReferenceMatcher.cs`. All functions are synchronous.

### 5.1 Public helpers
- `CreateNodeFeature(node)` / `CreateWayFeature(dataset, way)` / `CreateRelationFeature(dataset, relation)` —
  section 3.1.1 (way/relation return `nil` when not renderable).
- `CreateNodeReferences(dataset, nodeIds)` — resolved `OsmNodeReference`s (missing nodes skipped).
- `CreateDatasetFromFeatures(features)` — rebuilds a dataset from feature metadata only: node features → nodes
  (from part 0 point), way features → ways from `NodeReferences` (+ `TryAdd` their nodes, first wins),
  relation features → relations with **empty Members** and attributes as tags. `NormalizeTemporaryIds()` at end.
  Used as the "original" dataset when `OriginalOsm` is nil.

### 5.2 `Synchronize(document) -> OsmDataset`
1. `dataset = document.Osm?.Clone() ?? OsmDataset()`; `NormalizeTemporaryIds()`.
2. `referencedBeforeEdits` = node ids referenced by ways in `dataset` ∪ ways in `document.OriginalOsm` (if any).
3. `ApplyDeletedFeatures`: for each `OriginalFeatures` entry whose `Id` is no longer in `document.Features` and
   has `Osm` metadata: delete that primitive from `dataset`:
   - Node: if referenced by any way or relation node-member → clear its tags only; otherwise remove the node.
     Then remove node members referencing it from all relations.
   - Way: remove the way; remove way members referencing it from all relations.
   - Relation: remove the relation; remove relation members referencing it.
4. Build `NodeCoordinateIndex` from remaining `dataset.Nodes` (first node per exact `GeoPoint` wins).
5. Process features in **stable** priority order:

   | Priority | Feature |
   | --- | --- |
   | 0 | `Osm.PrimitiveType == node` |
   | 1 | no `Osm` and `GeometryType == point` (new POIs) |
   | 2 | `Osm.PrimitiveType == way` and "original vertex count unchanged" (original missing, or not both single-part, or same part-0 count) |
   | 3 | `Osm.PrimitiveType == way` with changed vertex count (inserted/removed points) |
   | 4 | `Osm.PrimitiveType == relation` |
   | 5 | everything else (new lines/polygons) |

   For each feature:
   - **No `Osm` metadata → create**: Point (single part, ≥1 point) always creates a *new* node (`CreateNode`,
     temp id) even if another node sits at the same coordinate (two POIs at one coordinate stay distinct; the
     new node is added to the coordinate index so later new ways reuse it). Non-point requires
     `parts.count == 1 && parts[0].count >= 2` (else skip, no metadata); creates/reuses nodes per point
     (`GetOrCreateNode`: coordinate-index hit → that node id, else `CreateNode`); closed ring
     (`count > 2 && last == first`) reuses the first node id; then `CreateWay`; metadata gets temp ids and
     `NodeReferences`.
   - **Node**: if node id exists in dataset → `nodeIndex.Move(node, newPoint)`; else create node with metadata
     id/version. `node.Tags = feature.attributes`.
   - **Way** (requires single part, ≥ 2 points): ensure way exists in dataset (create if absent using metadata
     id/version). Original references = original feature's `Osm.NodeReferences` if non-empty, else the feature's
     current `Osm.NodeReferences` if non-empty, else references built from the dataset way's refs. Original points
     = original feature's single part if available. `way.NodeIds = ReconcileWayNodes(...)` (below);
     `way.Tags = attributes`; refresh `feature.Osm.NodeReferences`.
   - **Relation**: ensure relation exists; `relation.Tags = attributes`; geometry is only reconciled if it
     changed (compare `feature.Parts` with the original feature's parts if original has parts, otherwise with
     `CreateRelationFeature(dataset, relation)` parts). When changed: editable outer ways = members with
     `type == way`, role not `inner` (case-insensitive), existing way, resolved points `count > 3 && closed`.
     If `feature.Parts.count != outerWays.count` → `InvalidDataException("Relation {id} geometry has {N} editable
     parts but {M} outer way members.")`. For each part `i`: must have `count >= 4 && first == last` else
     `InvalidDataException("Relation {id} part {i+1} must be a closed ring.")`; reconcile outer way `i`'s node ids
     using that way's current references and the original feature's part `i` if present. Member list itself is not
     modified.
6. `ReconcileWayNodes(dataset, nodeIndex, points, originalPoints, originalReferences)`:
   - `matches = OsmNodeReferenceMatcher.MatchEditedWay(points, originalReferences)`:
     - same counts → try `TryMatchReorderedPoints` (exact coordinate multiset permutation, e.g. reversed way);
       if it matches, use it; otherwise pair by index with the original references.
     - otherwise `MatchWithIndexes`: greedy in-order exact-coordinate matching (queue of original indexes per
       point, monotonic original index), then `MatchUnanchoredGaps`: between two matched anchors, if the number of
       unmatched new points equals the number of unmatched original references, pair them in order (keeps a
       dragged vertex as a modify); unequal gaps stay unmatched (insert/remove ambiguity → new node + old pruned).
   - For each new point `i`: closing point (`i == last && count > 2 && point == points[0] && firstNodeId != nil`)
     reuses `firstNodeId`; matched reference → use `reference.Id` (create dataset node from the reference if it
     is missing), and if the point differs from the original (original point at `match.OriginalIndex` when
     available, else `reference.Point`) → `nodeIndex.Move(node, point)`; unmatched → `GetOrCreateNode`.
7. `PruneUnreferencedTemporaryObjects`: drop negative-id relations not owned by a current relation feature; drop
   negative-id ways not owned by a current way feature; remove negative-id relation members whose target no
   longer exists; drop negative-id nodes not owned by a node feature and not referenced by any way or relation
   node-member.
8. `PruneNodesDetachedByEdits`: for each id in `referencedBeforeEdits`: if still referenced by a way or relation
   node-member, or owned by a node feature, or missing from dataset, or `node.Tags.count > 0` → keep; else remove.
   (Nodes never referenced before the edit — pre-existing orphans — are untouched. Relation-only member nodes are
   not in `referencedBeforeEdits`, so deleting a relation never deletes them; deleting a way deletes its exclusive
   untagged nodes like JOSM.)
9. `NormalizeTemporaryIds()`.
10. `RefreshFeatureGeometries`: node → `parts[0][0] = node.Point`; way → rebuild `parts = [resolved points]` when
    ≥ 2, set GeometryType (polygon iff > 3 && closed), refresh `NodeReferences`; relation → replace `parts` from
    `CreateRelationFeature` if non-nil (type and tags untouched). Invalidate feature geometry caches.
11. `document.Osm = dataset`; invalidate spatial indexes.

Node identity rule for new geometry: only exact `GeoPoint` equality (bit-for-bit coordinates, i.e. snapped
vertices) connects new geometry to existing nodes. A moved node never merges with another node already at the
target (`NodeCoordinateIndex.Move` only removes its own coordinate entry and `Add` uses `TryAdd`).

Tests (`OsmDocumentSyncTests`, all against `Synchronize`/`Build`): new line starting on existing node reuses it;
two new lines sharing endpoint share one node; inserted vertex and new line at same point share one node;
new way vertex on tagged point feature uses the POI's node; two POIs at same coordinate stay distinct; new way
through new point uses the POI node regardless of feature order; moving a shared node from both ways keeps one
node; moved node does not merge with occupied target; untouched import leaves ids/versions/tags unchanged
(`NextNodeId == -1`); deleting a way removes only its exclusive untagged nodes (2 deletes, 0 create/modify);
pre-existing unreferenced node 99 is kept; modifying an unrelated node doesn't rewrite a relation with
members outside the download; deleting a relation keeps untagged member node; removing a middle vertex deletes
its untagged node; node detached in dataset since baseline is removed; "join POI to inserted way vertex" shares
the node; moved vertex after insert keeps its node; move next to insert creates a new node and prunes the old
one; dragged junction after insert stays shared regardless of order; restoring a deleted way recreates its nodes
with original ids/versions and yields 0 changes.

---

## 6. OSM change serializer (`OsmChangeSerializer`, `.osc`)

`.osc` is OSM API 0.6 `osmChange` XML. Used for CLI previews, GUI upload previews, and actual uploads. It is not
handled by `SpatialDataService.DetectFormat`/`SaveAsync`.

### 6.1 `Build(document, changesetId) -> OsmChangeBuildResult`
1. Validate every feature (before any work): relation features are exempt; otherwise `parts.count != 1` →
   `InvalidDataException("Feature {id} has multipart geometry. Split it before uploading to OSM.")`; minimum
   points 1 (Point) or 2 (others) and every point `IsValid` → else `InvalidDataException("Feature {id} has invalid geometry.")`.
2. `projection = document.CreateSnapshot()`; `current = OsmDocumentSync.Synchronize(projection)` (never mutates
   the caller's document — test `Build_DoesNotMutateDocumentWhenPreviewCreatesOsmIdentity`).
3. `original = document.OriginalOsm?.Clone() ?? CreateDatasetFromFeatures(document.OriginalFeatures.Values)`.
4. Compose `<create>`, `<modify>`, `<delete if-unused="true">`:
   - **create**: `current.Nodes` with `id < 0`, ordered by id ascending (most negative first, i.e. reverse of
     creation order), then `current.Ways` id < 0 (asc), then `current.Relations` id < 0 (asc). Ways reference
     negative node ids; relation members may reference negative ids.
   - **modify**: `current` primitives with `id >= 0` that are missing from `original` **or** differ. Equality
     includes `Version`, so a version bump alone is a modify. Node: `Version` + `Point` + tags; Way: `Version` +
     ordered `NodeIds` + tags; Relation: `Version` + ordered `Members` (type, id, role) + tags. Ordered by id
     ascending per type (nodes, ways, relations).
   - **delete**: `original` relations not present in `current` (id descending), then ways (desc), then nodes
     (desc). Only `id`, `version`, `changeset` attributes (no geometry/tags/nd/member). Always
     `if-unused="true"` on the `delete` element.
5. Root `<osmChange version="0.6" generator="WPF-OpenStreetmap-Editor">`; append `create`, `modify`, `delete`
   only when non-empty, in that order. XML document with declaration `1.0`, `utf-8`; C# `XDocument.ToString()`
   formatting (2-space indent, `<node ... />` for empty elements, declaration line). Whitespace is not significant
   to the API; tests parse XML.

Primitive serialization (attribute order as written):

```xml
<node id="-1" version="1" changeset="99" lat="3" lon="3"><tag k="highway" v="service" /></node>
<way id="10" version="4" changeset="99"><nd ref="1" /><nd ref="-2" /><tag k="highway" v="service" /></way>
<relation id="20" version="3" changeset="99"><member type="way" ref="10" role="outer" /><tag k="type" v="multipolygon" /></relation>
<delete if-unused="true"><node id="7" version="2" changeset="99" /></delete>
```

- Node: `id`, `version`, `changeset`, `lat`, `lon` (`R` invariant), then tags.
- Way: `id`, `version`, `changeset`, `<nd ref>` in order, then tags.
- Relation: `id`, `version`, `changeset`, `<member type ref role>` in order (role always written, may be `""`),
  then tags.
- Tags (`AddTags`, used only here): skip keys starting with `_` and empty keys; sort by key ordinal ascending;
  `k`, `v` attributes; XML-escaped by the XML serializer (element text is not used).
- `version` is the current object's version (1 for newly created).

Result (`OsmChangeBuildResult`): `Xml`, `CreateCount`, `ModifyCount`, `DeleteCount`, `TotalCount`,
`References: [OsmObjectReference(Type: String, OldId, Feature)]` (each projection feature with `Osm != nil`
paired to the source `document` feature by `Id`; `Feature` is the source object, `OldId`/`Type` come from the
projection's metadata), `WayNodePlans: [OsmWayNodePlan(Feature, NodeIds)]` (projection way features mapped to
source features with the synchronized way's node id list; used after chunked upload to refresh
`NodeReferences`), `Dataset` (clone of `current`).

### 6.2 `ApplyDiffResult(document, build, responseXml)`
- Parse response root children: elements with `old_id`, `new_id`, `new_version` (invariant integer) →
  `mappings[(localName, old_id)] = (new_id, new_version)`; others ignored.
- Re-parse `build.Xml`; every descendant node/way/relation must have `id` and a mapping for `(type, id)` → else
  `InvalidDataException("OSM API diffResult did not include {type} {id}; changes were not marked as uploaded.")`
  (missing id → "OSM change object is missing an ID.").
- `dataset = build.Dataset.Clone()`; apply mappings: for each type, rename dictionary keys (old → new), set node's
  id/version; then rewrite every way `NodeIds` and relation member ids through the node/way/relation maps;
  `NormalizeTemporaryIds()`; any leftover negative id → `InvalidDataException("OSM API did not return a mapping for new node {id}.")`
  (analogous messages for way/relation).
- `document.Osm = dataset`; update feature metadata via `build.References` (mapped → new id/version; unmapped →
  keep old id, take version from dataset primitive, else existing metadata version) creating fresh
  `OsmFeatureMetadata` (type, id, version; **NodeReferences cleared**, then re-filled for ways below).
- `UpdateFeatureMetadata`: for each feature with `Osm`: if mapping exists update id/version; then reload from
  dataset: Node → version, `parts[0][0] = node.Point`, attributes = node tags, invalidate geometry; Way → version,
  `NodeReferences = CreateNodeReferences(dataset, way.NodeIds)`, rebuild `parts` (single part) and GeometryType
  when ≥ 2 refs, attributes = way tags; Relation → version, attributes = relation tags (geometry untouched).
  Finally invalidate spatial index and `document.MarkClean()` (full baseline snapshot, `IsDirty = false`).
- Test: `ApplyDiffResult_AssignsCreatedOsmIdentityAndMarksClean` (temp node mapped to 123 v1 → `feature.Osm`
  123/1, not dirty).

### 6.3 Partial uploads (`ApplyPartialDiffResult`)
Used by chunked upload: `batchXml` has a single operation element; mappings from that batch's diffResult; clones
`build.Dataset`; applies mappings; computes `original` (`OriginalOsm` or from `OriginalFeatures`) and `current`
(`Osm` or clone of original); for every primitive in the operation: delete → remove from `current` and
`original`, record in `deletedObjects`; create/modify → copy mapped primitive from `target` into `current` and
`original`; updates only references/way plans in this batch; updates metadata only for touched features;
`document.ApplyPartialOsmUploadHistory(...)`. Tests for this flow live in `OsmChangeUploadCoordinatorTests`.

### 6.4 CLI and upload integration
- CLI `changeset --input X --output preview.osc` (`--changeset-id` non-negative, default **0**):
  import → optional `--feature-id`/`--tag` selection (clone matching features into a new document) → optional
  `--treat-input-as-new` (clear every `feature.Osm`, `document.Osm`, OSM history; `IsDirty = true`) → `Build` →
  error `"No OSM changes were found in the selected input."` if `TotalCount == 0` → write UTF-8 no BOM text
  (refuses overwrite unless `--force`: `"Output file already exists: {path}. Use --force to overwrite it."`).
  Prints `Changes: create={c}, modify={m}, delete={d}, total={t}`. `upload --dry-run --output` writes the same
  preview; real upload creates a changeset first and calls `Build(document, changesetId)`.
- GUI upload preview calls `Build(document, 0)`; after creating the changeset it calls `Build(document, changesetId)`.
- Upload batching (`OsmChangeUploadCoordinator`, `DefaultChunkSize = 1000`): splits the change XML into batches
  by phase `(create node, create way, create relation, modify node, modify way, modify relation, delete relation,
  delete way, delete node)`; each batch is an `<osmChange>` containing one operation element with the same
  attributes (so `delete` keeps `if-unused="true"`); each batch's primitives get the current `changeset`
  attribute; later batches remap `id`/`nd@ref`/`member@ref` through earlier diffResult mappings; HTTP 413 triggers
  chunking/gzip retry and changeset rotation.

---

## 7. Projection handling

C# uses ProjNet 2.1 (`CoordinateSystemFactory.CreateFromWkt`, `CoordinateTransformationFactory`). Internal
storage is always WGS 84 lon/lat (`GeoPoint`).

### 7.1 Built-ins (`ProjectionService.GetDefinitions()`)

| Id (canonical) | Name | WKT summary / math |
| --- | --- | --- |
| `epsg:4326` | WGS 84 longitude/latitude | geographic, WGS 84 (a=6378137, 1/f=298.257223563); identity + range check |
| `epsg:3857` | Web Mercator meters | spherical Web Mercator, R = 6378137 |
| `epsg:4490` | CGCS2000 longitude/latitude | GEOGCS CGCS2000, SPHEROID 6378137, 298.257222101; no TOWGS84 (identity datum) |
| `cgcs2000:mercator` | CGCS2000 Mercator meters | PROJCS, GEOGCS CGCS2000, PROJECTION Mercator_1SP, central_meridian 0, scale_factor 1, FE 0, FN 0, metre |
| `epsg:6668` | JGD2011 longitude/latitude | GEOGCS JGD2011, GRS 1980 (6378137, 298.257222101); no TOWGS84 |
| `epsg:4612` | JGD2000 longitude/latitude | GEOGCS JGD2000, GRS 1980; no TOWGS84 |
| `epsg:4258` | ETRS89 longitude/latitude | GEOGCS ETRS89, GRS 1980; no TOWGS84 |
| `epsg:25832` | ETRS89 / UTM zone 32N | Transverse_Mercator, lat0 0, lon0 9, k0 0.9996, FE 500000, FN 0, TOWGS84 0,0,0,0,0,0,0, metre, axis Easting/Northing |
| `epsg:25833` | ETRS89 / UTM zone 33N | same with lon0 15 |
| `custom:wkt` | Custom WKT | user text from options; must be non-empty |

Aliases (lookup is `OrdinalIgnoreCase` after trimming; unknown/blank → **WGS 84**, silently):
`wgs84`, `wgs 84`, `epsg4326`, `epsg:4326` → 4326; `webmercator`, `web mercator`, `epsg3857`, `epsg:3857`,
`epsg900913`, `epsg:900913`, `epsg102100`, `epsg:102100` → 3857; `cgcs2000`, `epsg4490`, `epsg:4490`;
`cgcs2000:mercator`; `jgd2011`, `epsg6668`, `epsg:6668`; `jgd2000`, `epsg4612`, `epsg:4612`; `etrs89`,
`epsg4258`, `epsg:4258`; `etrs89utm32n`, `etrs89 / utm zone 32n`, `utm32n`, `epsg25832`, `epsg:25832`;
`etrs89utm33n`, `etrs89 / utm zone 33n`, `utm33n`, `epsg25833`, `epsg:25833`; `custom`, `custom:wkt`.
`NormalizeProjectionId(id)` returns the canonical id; a typo in settings therefore falls back to WGS 84 (the
Settings loader also normalizes on load/validation). No "no transform" mode exists.

### 7.2 When the source projection applies

| Format | Source projection used? |
| --- | --- |
| GeoJSON | yes — `CreateImportTransform(options)` on every coordinate |
| GML | yes — `CreateImportTransform(options)` on every coordinate (including srsName 4326 geometries) |
| Shapefile | `.prj` present → `.prj` WKT transform (options ignored); otherwise `CreateImportTransform(options)` |
| KML, KMZ | no — always lon/lat |
| GPX | no — always lon/lat |
| OSM XML / PBF | no — always lon/lat |

`SpatialImportOptions { MaxFeatures = 1_000_000, MaxCoordinates = 8_000_000, SourceProjectionId = "epsg:4326",
CustomProjectionWkt = "" }`; GUI fills `SourceProjectionId` from settings `DefaultImportProjectionId` (default
`epsg:4326`) and `CustomImportProjectionWkt` (default `""`). CLI `import/convert/changeset/upload` do **not**
apply settings projections (default WGS 84; no CLI option for projection).

`CreateCoordinateTransform(sourceId, targetId, sourceWkt?, targetWkt?)`: identical normalized ids → identity
function; otherwise build both CRS and compose a transform; used in both directions by `MapDisplayTransform`
(WGS 84 → projected → add metre offsets → back to WGS 84, and the reverse; identity when WGS 84 and zero offsets;
non-finite results become NaN, output clamped to lon [-180, 180] and lat [-85.05112878, 85.05112878]).
`CreateImportTransform(id, wkt)`: WGS 84 → `ValidatePoint(x, y)` only; else transform `(x, y) → (lon, lat)` and
validate the result.
`ValidatePoint(lon, lat)` throws `InvalidDataException("Spatial data contains coordinates outside the valid
longitude/latitude range. Select the correct import projection and try again.")`.
`CreateCoordinateSystem` errors: empty custom WKT → `InvalidDataException("Enter a coordinate system WKT before
using the custom projection.")`; WKT parse failure → `InvalidDataException("The configured projection WKT could
not be parsed.", inner)`.

### 7.3 WKT requirements (`.prj`, custom WKT)
ProjNet parses OGC WKT1 as emitted by ArcGIS/QGIS `.prj`: `GEOGCS`, `DATUM`, `SPHEROID[name,a,invFlattening]`,
`TOWGS84[dx,dy,dz,rx,ry,rz,ds]`, `PRIMEM`, `UNIT`, `AXIS`, `AUTHORITY`; `PROJCS[...PROJECTION[...],
PARAMETER[name,value]...,UNIT,AXIS,AUTHORITY]`. Requirements for the Swift engine:
- Lexer/parser for nested `[ ... ]`, comma-separated args, quoted strings with `""` escapes, numbers in any float
  syntax, case-insensitive keywords; ignore optional `AUTHORITY`/`AXIS`; handle ESRI spellings (`PROJCS`,
  `GEOGCS["GCS_WGS_1984",DATUM["D_WGS_1984",...]]`, `UNIT["Degree",0.0174532925199433]`, `UNIT["Meter",1.0]`,
  `PROJECTION["Transverse_Mercator"]`, `PARAMETER["Central_Meridian",...]`, `["Scale_Factor",...]`,
  `["False_Easting",...]`, `["False_Northing",...]`, `["Latitude_Of_Origin",...]`) and OGC spellings
  (`central_meridian`, `scale_factor`, `false_easting`, `false_northing`, `latitude_of_origin`,
  `standard_parallel_1`), matched case-insensitively.
- Geographic CRS: ellipsoid `(a, 1/f)`; optional 7-parameter `TOWGS84` (missing → treat datum as WGS 84
  equivalent, matching the built-ins and ProjNet).
- Projected CRS: base geographic CRS + projection method + parameters + linear unit (`UNIT` factor to metres).
  Methods to support: `Transverse_Mercator` (UTM, Gauss-Kruger, most .prj), `Mercator_1SP` / `Mercator`,
  `Mercator_Auxiliary_Sphere` (Web Mercator in ESRI WKT), `Plate_Carree`/`Equirectangular` (optional). Unknown
  method/CRS → throw (Shapefile wraps it in "无法解析 Shapefile 的 PRJ 坐标系。"; custom WKT reports
  "The configured projection WKT could not be parsed.").
- CRS enum/projection kind: geographic → projected (forward) and the inverse; datum transform to/from WGS 84.

### 7.4 Required math
Constants: WGS84/GRS80 a = 6378137; 1/f: WGS84 298.257223563, GRS80/CGCS2000 298.257222101; e² = f(2−f);
e'² = e²/(1−e²). Bessel 1841 (DHDN/GK in `.prj`) a = 6377397.155, 1/f = 299.1528128.

**Web Mercator (EPSG:3857, spherical, R = 6378137, lon0 = 0, FE = FN = 0):**
```
forward: x = R·(λ−λ0)·π/180 ;  y = R·ln(tan(π/4 + φ/2))
inverse: λ = λ0 + x/R·180/π   ;  φ = (2·atan(exp(y/R)) − π/2)·180/π
```
(Forward clamps latitude to ±85.05112878 in tile/display code, not in the projection function itself.)

**Mercator 1SP (ellipsoidal: CGCS2000 Mercator, `.prj` Mercator):**
```
ψ(φ) = ln(tan(π/4+φ/2)) − (e/2)·ln((1+e·sinφ)/(1−e·sinφ))      // isometric latitude
forward: x = FE + a·k0·(λ−λ0) rad ;  y = FN + a·k0·ψ(φ)
inverse: λ = λ0 + (x−FE)/(a·k0) rad ; ψ = (y−FN)/(a·k0); iterate
         φ ← 2·atan(exp(ψ)·((1−e·sinφ)/(1+e·sinφ))^(e/2)) − π/2
```
For `cgcs2000:mercator` (k0 = 1, λ0 = 0, FE = FN = 0) this yields longitude in metres and latitude in metres;
(0,0) → (0,0) exactly (test).

**Transverse Mercator (ETRS89/UTM 32N/33N, Gauss-Kruger, general `.prj`):** use the standard Snyder series
(sub-millimetre within a UTM zone; Krüger/Karney series is an acceptable equivalent):
```
M(φ) = a·[(1−e²/4−3e⁴/64−5e⁶/256)φ − (3e²/8+3e⁴/32+45e⁶/1024)sin2φ
        + (15e⁴/256+45e⁶/1024)sin4φ − (35e⁶/3072)sin6φ]
forward (φ0,λ0,k0,FE,FN): N = a/√(1−e²sin²φ); T = tan²φ; C = e'²cos²φ; A = (λ−λ0)cosφ
  x = FE + k0·N·[A + (1−T+C)A³/6 + (5−18T+T²+72C−58e'²)A⁵/120]
  y = FN + k0·[M(φ)−M(φ0) + N·tanφ·(A²/2 + (5−T+9C+4C²)A⁴/24
                                + (61−58T+T²+600C−330e'²)A⁶/720)]
inverse: μ = (M1)/(a·(1−e²/4−3e⁴/64−5e⁶/256)), M1 = M(φ0) + (y−FN)/k0
  φ1 = μ + (3e1/2−27e1³/32)sin2μ + (21e1²/16−55e1⁴/32)sin4μ + (151e1³/96)sin6μ + (1097e1⁴/512)sin8μ
       where e1 = (1−√(1−e²))/(1+√(1−e²))
  C1 = e'²cos²φ1; T1 = tan²φ1; N1 = a/√(1−e²sin²φ1); R1 = a(1−e²)/(1−e²sin²φ1)^(3/2)
  D = (x−FE)/(N1·k0)
  φ = φ1 − (N1·tanφ1/R1)·[D²/2 − (5+3T1+10C1−4C1²−9e'²)D⁴/24
                           + (61+90T1+298C1+45T1²−252e'²−3C1²)D⁶/720]
  λ = λ0 + [D − (1+2T1+C1)D³/6 + (5−2C1+28T1−3C1²+8e'²+24T1²)D⁵/120]/cosφ1
```
UTM presets: k0 = 0.9996, FE = 500000, FN = 0, φ0 = 0, λ0 = 9° (32N) / 15° (33N), GRS 80. Test:
`CreateImportTransform("epsg:25833")(391779.26, 5820072.16)` → lon 13.405 (±1e-3), lat 52.52 (±1e-2)
(actual ≈ 13.4050, 52.5200). Gauss-Kruger from `.prj` uses the same method with k0 = 1, λ0 = zone meridian,
FE = zone·1,000,000 + 500,000, FN = 0 and the `.prj` ellipsoid/datum.

**Datum transformation (TOWGS84):** geodetic ↔ ECEF on source ellipsoid → 7-parameter Helmert (dx, dy, dz in
metres; rx, ry, rz in arc-seconds; ds in ppm, s = 1 + ds·1e-6; position-vector convention as used by PROJ/WKT1:
`X' = d + s·[X − rz·Y + ry·Z, rz·X + Y − rx·Z, −ry·X + rx·Y + Z]`) → ECEF → geodetic on WGS 84 (iterative or
Bowring). Inverse for display/forward transforms: invert the matrix (transpose of the linear part / s, negate
translation) and iterate geodetic ↔ ECEF. Zero TOWGS84 (`0,0,0,0,0,0,0`) or absent → identity datum.
Datum notes: CGCS2000, JGD2000, JGD2011, ETRS89 are treated as coincident with WGS 84 (differences are at the
sub-metre/plate-motion level, irrelevant for imagery alignment; ETRS89 drifts ~2.5 cm/year from WGS 84).
Legacy German DHDN/Gauss-Krüger must rely on its `.prj` TOWGS84 or a site-approved custom WKT (local
transformation parameters matter; no built-in DHDN preset). Validate the Helmert sign convention against a
known GK/DHDN sample from the original app before release.
**Known gap in the existing Swift port:** `Geo/ProjectionService.swift` currently treats every datum as
identical (no `TOWGS84`/Helmert step). Built-in presets are unaffected (their TOWGS84 is zero or absent), but a
`.prj` or custom WKT carrying non-zero `TOWGS84` (DHDN/Gauss-Krüger, old national grids) will import offset by
tens to hundreds of metres until the Helmert step from 7.4 is added in front of `CoordinateSystem.toWGS84` /
`fromWGS84`.

**GeoConverter** (already in `Sources/WOSMCore/Geo/GeoConverter.swift`; tests in `GeoConverterTests`):
TileSize 256, MaxLatitude 85.05112878, MinZoom 0, MaxZoom 22; `ClampLatitude`; `GetTileCount = 1 << zoom`;
`LatLonToTileXY`: `tx = floor((lon+180)/360·n)`, `ty = floor((1 − ln(tan(φ)+sec(φ))/π)/2·n)`; world-pixel
versions scale by 256·n; `GetMetersPerPixel = 2π·6378137·cos(φ)/(256·2^zoom)`; `PixelXYToLatLon`:
`lon = px/world·360 − 180`, `lat = atan(sinh(π − 2π·py/world))·180/π`. Asserted: (0,0) at zoom 1 → tile (1,1);
metersPerPixel(0,0) = 156543.03; half at lat 60; /2^18 at zoom 18; pixel round-trip at zoom 12 precision 1e-10.

---

## 8. Paths, save, backups, atomic writes, reference images

### 8.1 Save / export flows (GUI)
- **Save** (`Ctrl+S`): target = `SourcePath`, unless source format is PBF, Shapefile or KMZ, or `SourcePath` is
  empty, or Save As (`Ctrl+Shift+S`) → show Save dialog (filter geojson/osm/gpx/kml/gml, default file name
  `CreateDefaultFileName(document, ".geojson")`, default extension `.geojson`, overwrite prompt). If
  `KeepBackupFileOnSave` setting: `SaveKeepBackupAsync(path)` before writing. Then `SaveAsync(document, path)`;
  clear undo stack; refresh UI. Errors shown via `Main.SaveErrorTitle`.
- **Export GPX** (`Ctrl+E`): `CreateSiblingPath(document, ".gpx")`; if nil → GPX save dialog; confirm overwrite
  (`"Overwrite {name}?"`, default No); `WriteSnapshotAsync` (document stays dirty/unmodified; source path not
  changed).
- **Export to parent folder** (`Ctrl+Alt+D`): `CreateParentPath(document)`; if nil → Save dialog; confirm
  overwrite; `WriteSnapshotAsync`.
- Import-only source prompt: "Use Save for formats that can be updated in place; Save As is forced for PBF,
  Shapefile, KMZ."

### 8.2 `DocumentExportPathService`
- `CreateDefaultFileName(document, ext)`: basename = `FileNameWithoutExtension(SourcePath ?? Name)`; blank → `"map"`;
  returns `basename + ext` (ext supplied with dot; no validation).
- `CreateSiblingPath(document, ext)`: nil when `SourcePath` is blank; directory = directory of absolute
  `SourcePath` (nil if empty); basename from `SourcePath`, fallback `Name` without extension, fallback `"map"`;
  returns `directory + "/" + basename + ext`.
- `CreateParentPath(document)`: nil when `SourcePath` blank or directory has no parent; returns
  `parent(directory) + "/" + fileName(SourcePath)` (same file name, one level up).
Tests: `city.osm` + `.geojson` → `city.geojson` even when `Name` is "ignored.osm"; empty Name → `map.gpx`;
sibling of `<tmp>/documents/city.osm` → `<tmp>/documents/city.gpx`; no SourcePath → nil (sibling);
`<tmp>/exports/nested/city.geojson` → `<tmp>/exports/city.geojson`.

### 8.3 `DocumentBackupService`
- Saveable formats set: `OsmXml, GeoJson, Gml, Kml, Gpx`.
- `SaveKeepBackupAsync(destinationPath)`: if destination missing → nil; backup path = `destinationDirectory +
  "/" + fileName + "~"` (fallback directory: `AppPaths.DocumentBackupsDirectory`); writes via
  `AtomicFile.Write(backupPath, temp => copy(destinationPath → temp))`; returns backup path. Contents = the
  previous file, byte-for-byte.
- Autosave directory: `AppPaths.DocumentBackupsDirectory` (`DataDirectory/Backups`).
  `CreateAutosavePath(document, filesPerLayer, now?)`: `count = clamp(filesPerLayer, 1, 100)`;
  `slot = count == 1 ? 0 : (unixSeconds(now) / 60) % count` (minute-granularity rotation);
  filename from `CreateAutosaveFileName(document, slot)`.
- `CreateAutosaveFileName`: basename = `FileNameWithoutExtension(SourcePath)`, else `FileNameWithoutExtension(Name)`,
  else `"map"`. Extension: if `SourceFormat` is saveable and `SourcePath` has a non-empty extension → that
  extension; else if saveable → `.osm` for OsmXml or `.` + lowercased enum name (`geojson`, `gml`, `kml`, `gpx`);
  else `document.Osm != nil ? ".osm" : ".geojson"`. `layerSuffix` = `"-" + first 8 chars of Sanitize(ActiveDataLayer.Id)`
  when `document.DataLayers.Count > 1`, else `""`. `slotSuffix` = `""` when slot <= 0 else `"-{slot+1}"`.
  Result: `{Sanitize(baseName)}{layerSuffix}{slotSuffix}.autosave{extension}`.
- `SanitizeFileName`: trim; replace chars in `Path.GetInvalidFileNameChars()` with `_`; blank → `"map"`.
- `SaveAutosaveAsync(document, filesPerLayer)`: writes snapshot to the computed path, returns path.
- `SaveDirtyAutosavesAsync(document, filesPerLayer)`: for each **dirty** layer, `CreateSnapshot(layer)`, compute
  path from that snapshot archive, write sequentially; returns written paths. GUI timer: default interval 300 s
  (10..86400), enabled by default, skips when not dirty or a draft line is active, status keys
  `Main.Status.Autosaved` / `Main.Status.AutosaveFailed`.
Tests: keep-backup path ends with `survey.osm~`; two layers with the same name/format produce distinct autosave
paths (single slot, different layer-id suffix).

> Port note: `Path.GetInvalidFileNameChars()` differs per OS. Fix a portable set (`/ \ : * ? " < > |` + control
> chars 0x00-0x1F) so autosave names stay identical across platforms; accept that names from Windows will
> contain `_` where macOS allowed other characters.

### 8.4 `AtomicFile`
`Write(path, writeTemp)`: absolute path; directory = parent (empty → `InvalidOperationException("The destination path has no parent directory.")`);
create directory; temp = `directory + "/." + fileName + "." + Guid("N") + ".tmp"`; run writer on the temp path;
`File.Move(temp, path, overwrite: true)` (rename in the same directory/volume → atomic on POSIX);
in `finally`, delete temp if it still exists. On any writer failure the original file is preserved and no temp
file remains (test `AtomicFileTests.Write_FailurePreservesExistingFileAndRemovesTemporaryFile`).
`WriteAllText(path, text, encoding?)` uses UTF-8 no BOM by default.
Swift: `Data.write(to: options: .atomic)` is **not** equivalent for streaming writers (it writes a hidden temp
next to the destination and renames); implement explicitly: create temp `.<name>.<uuid>.tmp` in the destination
directory, write, `FileManager.replaceItemAt` or `rename(2)` (atomic overwrite), remove temp on failure;
optionally `fsync` before rename.

### 8.5 Directories (`AppPaths`)
Windows: `LocalApplicationData/WPF-OpenStreetmap-Editor/{Cache/tiles, ReferenceImages, Themes, Plugins, Backups,
layers.json, settings.json, window_state.json, osm.accounts.json, ...}`. macOS mapping (proposal):
`~/Library/Application Support/WOSM/` with the same subfolders/files (a shared port decision; keep
`DocumentBackupsDirectory = DataDirectory/Backups` and `ReferenceImagesDirectory = DataDirectory/ReferenceImages`).

### 8.6 `ReferenceImageLayerService`
- `Import(path, corners)`:
  1. absolute path; missing → `FileNotFoundException("参考图文件不存在。")`; file size > 250 MiB →
     `InvalidDataException("参考图文件不能超过 250 MB。")`.
  2. `corners` must be a valid quadrilateral (`ReferenceImageGeometry.IsValidQuadrilateral`: exactly 4 valid
     points; projected to Web Mercator pixels at zoom 20; every consecutive edge turn non-collinear
     (`|cross| > 1e-6`) with the same orientation sign; non-zero area; the two pairs of opposite sides must not
     properly intersect) else `ArgumentException("参考图位置无效。")`. `CreateDefaultCorners` produces
     NW, NE, SE, SW (clockwise on screen); validation accepts either consistent orientation.
  3. Extension handling (case-insensitive): `.pdf` → render page 0 to PNG preview at
     `ReferenceImagesDirectory/{guid:N}.png`: page size in points → px at 96 DPI (×96/72); scale = min(1,
     4096 / max(w, h)); render at DPI 96 with rounded width/height; empty/invalid page →
     `InvalidDataException("PDF 文件没有可显示的页面。")`. Other extensions must be
     `png, jpg, jpeg, bmp, gif, tif, tiff`, else `NotSupportedException("仅支持 PNG、JPEG、BMP、GIF、TIFF 图片和 PDF 文件。")`.
  4. Decode/validate preview bitmap (`LoadBitmap`, below); on any failure delete the generated PDF preview.
  5. Return `MapImageLayer.FromReferenceImage(fullPath, previewPath, corners)` (fields `ReferenceImagePath`,
     `ReferencePreviewPath`, `ReferenceCorners`; referenced by later UI/code not in this spec).
- `LoadBitmap(path)`: missing → `FileNotFoundException("Reference image preview file was not found.")`; size >
  250 MiB → `InvalidDataException("Reference image/PDF files must be 250 MB or smaller.")`; no frames →
  `InvalidDataException("图片文件没有可显示的图像页。")`; non-positive dimensions → `InvalidDataException("图片尺寸无效。")`;
  decode clamped to max edge 4096 preserving aspect ratio (`DecodePixelWidth/Height`).
- `DeleteGeneratedPreview(layer)`: only when original path ends with `.pdf` and preview path non-empty; delete
  only if the absolute preview path is inside the absolute `ReferenceImagesDirectory` (with trailing separator)
  and exists. Tests for the geometry helper are in `ReferenceImageGeometryTests` (crossed/concave/degenerate
  quadrilaterals rejected; aspect-ratio-preserving default corners; triangle transform).

### 8.7 `MapEditDataset` (edit-state façade)
Thin wrapper around `MapDocument` used by edit commands: `ReplaceDocument`, `EnsureDocument`, `Contains`,
`IndexOf`, `GetLayer`; `AddFeature(feature, index?, markDirty)` (rejects duplicates by reference, clamps index,
invalidates spatial index, bumps revision, marks dirty), `RemoveFeature`, `RemoveFeatures` (distinct, sorted by
layer id then index, removes descending, returns placements), `RestoreFeatures` (re-inserts ascending index at
original layer/index), `SetFeatureHidden`, `AppendPoint(feature, partIndex, point)` (returns new point index),
`RemovePointAt`, `ReplaceParts` (each invalidates geometry cache, layer/document spatial index, marks dirty),
`CaptureDirtyState`/`RestoreDirty` (per-layer `IsDirty`), `MarkContentChanged(...)` overloads. Port as a small
`MapEditDataset` class holding `document: MapDocument?` with the same semantics.

---

## 9. Concrete test behaviors (cross-check list)

### 9.1 Error-message and key catalog (verbatim C# → proposed `en.json` key/value)

| C# message (string or template) | Type | Proposed key | English |
| --- | --- | --- | --- |
| `不支持的数据格式：{ext}` | NotSupported | `Import.Error.UnsupportedFormat` | Unsupported data format: {0} |
| `地图数据文件不存在。` | FileNotFound | `Import.Error.FileNotFound` | The map data file does not exist. |
| `导入 DBF 或 SHX 时需要同名的 SHP 文件。` | FileNotFound | `Import.Error.MissingShp` | Importing a DBF or SHX file requires a SHP file with the same name. |
| `PBF、Shapefile 和 KMZ 当前只支持导入；请另存为 GeoJSON、OSM、GPX、KML 或 GML。` | NotSupported | `Save.Error.ImportOnlyFormat` | PBF, Shapefile and KMZ are import-only; save as GeoJSON, OSM, GPX, KML or GML instead. |
| `文件超过安全导入上限 {N:N0} 个要素。请先裁剪数据范围后重试。` | Limit | `Import.Error.LimitFeatures` | The file exceeds the safe import limit of {0} features. Crop the data and try again. |
| `文件超过安全导入上限 {N:N0} 个坐标。请先裁剪数据范围后重试。` | Limit | `Import.Error.LimitCoordinates` | The file exceeds the safe import limit of {0} coordinates. Crop the data and try again. |
| `OSM 文件超过安全导入上限 {N:N0} 个节点。请下载或裁剪更小的区域。` | Limit | `Import.Error.OsmLimitNodes` | The OSM file exceeds the safe import limit of {0} nodes. Download or crop a smaller area. |
| `OSM 文件超过安全导入上限 {N:N0} 个要素。请下载或裁剪更小的区域。` | Limit | `Import.Error.OsmLimitFeatures` | The OSM file exceeds the safe import limit of {0} features. Download or crop a smaller area. |
| `文件超过安全导入上限 {N:N0} 个坐标。` | Limit | `Import.Error.LimitCoordinates` | (same as above; shared base) |
| `文件超过安全导入上限 {N:N0} 个要素。` | Limit | `Import.Error.LimitFeatures` | (same base) |
| `Shapefile 超过安全导入上限 {N:N0} 个坐标。` | Limit | `Import.Error.ShapefileLimitCoordinates` | The Shapefile exceeds the safe import limit of {0} coordinates. |
| `Shapefile 超过安全导入上限 {N:N0} 个要素。` | Limit | `Import.Error.ShapefileLimitFeatures` | The Shapefile exceeds the safe import limit of {0} features. |
| `GeoJSON 坐标必须至少包含经度和纬度。` | InvalidData | `Import.Error.GeoJsonCoordinates` | GeoJSON coordinates must contain at least longitude and latitude. |
| `SHP 文件头无效。` | InvalidData | `Import.Error.ShapefileHeader` | The SHP file header is invalid. |
| `SHP 记录 {n} 的长度无效。` | InvalidData | `Import.Error.ShapefileRecordLength` | SHP record {0} has an invalid length. |
| `SHP 分段索引无效。` | InvalidData | `Import.Error.ShapefileParts` | The SHP part index is invalid. |
| `SHP {点\|分段}数量无效。` | InvalidData | `Import.Error.ShapefileCount` | The SHP {0} count is invalid. |
| `暂不支持 Shapefile 几何类型 {t}。` | NotSupported | `Import.Error.ShapefileShapeType` | Shapefile geometry type {0} is not supported yet. |
| `DBF 文件头无效。` | InvalidData | `Import.Error.DbfHeader` | The DBF file header is invalid. |
| `DBF 文件头包含无效长度。` | InvalidData | `Import.Error.DbfLengths` | The DBF header contains invalid lengths. |
| `DBF 的 CPG 文件指定了不支持的编码“{name}”。` | InvalidData | `Import.Error.DbfEncoding` | The DBF CPG file specifies unsupported encoding "{0}". |
| `无法解析 Shapefile 的 PRJ 坐标系。` | InvalidData | `Import.Error.ShapefilePrj` | The Shapefile PRJ coordinate system could not be parsed. |
| `KMZ 包中没有 KML 文件。` | InvalidData | `Import.Error.KmzNoKml` | The KMZ archive contains no KML file. |
| `KMZ 中的 KML 文件超过 64 MB 安全上限。` | Limit | `Import.Error.KmzTooLarge` | The KML file inside the KMZ exceeds the 64 MB safety limit. |
| `KML 包含无效坐标。` | InvalidData | `Import.Error.KmlCoordinates` | KML contains invalid coordinates. |
| `GPX 包含无效经纬度。` | InvalidData | `Import.Error.GpxCoordinates` | GPX contains invalid latitude/longitude. |
| `空间数据包含超出经纬度范围的坐标。` | InvalidData | `Import.Error.CoordinatesOutOfRange` | The spatial data contains coordinates outside the longitude/latitude range. |
| `Spatial data contains coordinates outside the valid longitude/latitude range. Select the correct import projection and try again.` | InvalidData | `Import.Error.ProjectedOutOfRange` | (verbatim English) |
| `Enter a coordinate system WKT before using the custom projection.` | InvalidData | `Import.Error.CustomWktMissing` | (verbatim) |
| `The configured projection WKT could not be parsed.` | InvalidData | `Import.Error.WktInvalid` | (verbatim) |
| `Feature {id} has multipart geometry. Split it before uploading to OSM.` | InvalidData | `OsmChange.Error.MultipartFeature` | (verbatim) |
| `Feature {id} has invalid geometry.` | InvalidData | `OsmChange.Error.InvalidGeometry` | (verbatim) |
| `OSM API diffResult did not include {type} {id}; changes were not marked as uploaded.` | InvalidData | `OsmChange.Error.DiffResultMissing` | (verbatim) |
| `OSM API did not return a mapping for new {type} {id}.` | InvalidData | `OsmChange.Error.UnmappedTempId` | (verbatim; C# per-type messages node/way/relation) |
| `Relation {id} geometry has {n} editable parts but {m} outer way members.` | InvalidData | `OsmSync.Error.RelationPartCount` | (verbatim) |
| `Relation {id} part {i} must be a closed ring.` | InvalidData | `OsmSync.Error.RelationRing` | (verbatim) |
| `No OSM changes were found in the selected input.` | InvalidData | `Cli.Changeset.NoChanges` | (verbatim) |
| `Output file already exists: {path}. Use --force to overwrite it.` | IOException | `Cli.Error.OutputExists` | (verbatim) |
| `参考图文件不存在。` / `参考图文件不能超过 250 MB。` / `参考图位置无效。` | FileNotFound/InvalidData/Arg | `ReferenceImage.Error.*` | The reference image file does not exist. / The reference image file must not exceed 250 MB. / The reference image position is invalid. |
| `仅支持 PNG、JPEG、BMP、GIF、TIFF 图片和 PDF 文件。` | NotSupported | `ReferenceImage.Error.UnsupportedType` | Only PNG, JPEG, BMP, GIF, TIFF images and PDF files are supported. |
| `PDF 文件没有可显示的页面。` / `图片文件没有可显示的图像页。` / `图片尺寸无效。` | InvalidData | `ReferenceImage.Error.NoPage` / `NoFrame` / `InvalidSize` | The PDF has no displayable page. / The image file has no displayable frame. / The image size is invalid. |
| `Reference image preview file was not found.` / `Reference image/PDF files must be 250 MB or smaller.` | FileNotFound/InvalidData | `ReferenceImage.Error.PreviewMissing` / `TooLarge` | (verbatim) |

Additional untranslated C# messages: `Unsupported OSM relation member type: {type}.`,
`Unsupported OSM primitive type: {type}.`, `OSM change document has no root element.`,
`OSM change object is missing an ID.`, `OSM upload batch has no root element.`,
`OSM upload batch contains an object without an ID.`, `The active data layer must belong to this document.`,
`The snapshot layer must belong to this document.`, `The destination path has no parent directory.`,
`PBF、Shapefile 和 KMZ ...` (above). `OsmDownloadErrorFormatter` shows these messages directly for
`SpatialDataLimitException`/`InvalidDataException`.

### 9.2 Cross-cutting unit-test expectations (per-format tests are listed inline in sections 3–8)

| Test | Input → expected |
| --- | --- |
| `SpatialDataServiceTests.ImportAsync_GeoJsonTransformsConfiguredProjectedCoordinates` | Web Mercator (1113194.9079327357, 2273030.926987689) → (10, 20) ±1e-6 |
| `ProjectionService_Cgcs2000MercatorPresetCanTransformCoordinates` | (0, 0) → (0, 0) ±1e-10 |
| `ProjectionService_Etrs89Utm33NTransformsBerlinCoordinate` | (391779.26, 5820072.16) → lon 13.405 ±1e-3, lat 52.52 ±1e-2 |
| `MapDisplayTransform_AppliesMetricOffsetReversibly` | UTM33N offsets (25, −15): round-trip recovers (13.405, 52.52) ±1e-6 |
| `SaveAsync_GeoJsonRoundTripsDocument` | LineString + `highway=service` survives save/load |
| `WriteSnapshotAsync_GeoJsonDoesNotMarkDocumentClean` | dirty doc, no SourcePath; after write still dirty, SourcePath nil, file exists |
| `WriteSnapshotAsync_GeoJsonUsesDetachedDocumentSnapshot` | mutating feature/adding a feature after the write starts → file has the original single feature |
| `DocumentBackupService_CreatesKeepBackupPathWithTrailingTilde` | `<any>/survey.osm` → ends with `survey.osm~` |
| `DocumentBackupService_UsesDistinctAutosaveNamesForDataLayers` | two same-named GeoJson layers, 1 slot → different paths |
| `ImportAsync_StopsAtConfiguredCoordinateLimit` | 3-point LineString, MaxCoordinates 2 → `SpatialDataLimitException` |
| `GeoConverterTests` | clamp ±85.05112878; tile counts 1/2/16; (0,0,z1) → (1,1); 156543.03 m/px; round-trip 1e-10 |
| `DocumentExportPathServiceTests` | see 8.2 |
| `AtomicFileTests` | failed write keeps the original, removes the temp file, single file remains |
| `CliApplicationTests.RunAsync_ConvertWritesRequestedOutput` | GeoJSON point → `.gpx` output contains `<gpx`; stdout "Converted 1 features" |
| `CliApplicationTests.RunAsync_ChangesetAppliesFeatureSelection` | two points, `--feature-id keep` → one `<node>`, tag "Keep me", not "Skip me" |

---

## 10. Port notes (Swift vs ObjC/C, macOS 10.13 constraints)

### 10.1 Language split
| Component | Language | Reason / approach |
| --- | --- | --- |
| Orchestration, models, writers, sync, `.osc`, projections | **Swift** (`WOSMCore`) | value types, `Codable`-free plain structures, Foundation only |
| PBF decoder (varint/zigzag, message slicing, dense delta decoding, zlib inflate, string table) | **C/ObjC** (`WOSMNative`) or Swift with `UnsafeRawBufferPointer` | hot loop over 1M+ points; a C function filling a caller-provided callback / C struct arrays is simplest and avoids Swift bridging overhead per node |
| ZIP reader for KMZ (central directory, local headers, inflate) | **C** (zlib) in `WOSMNative`, thin Swift wrapper | no system ZIP API; `zlib` and `libiconv` already linked in `Package.swift` |
| XML parsing | **Swift** over Foundation `XMLParser` | available since 10.0; implement SAX callbacks; for DOM-style KML/GML/GPX build a minimal element tree in Swift |
| JSON parsing/writing | **Swift** over Foundation `JSONSerialization` + small custom writer | `JSONSerialization` readable/writable options available on 10.13; writer gives sorted keys/2-space indent |
| Shapefile SHP/DBF binary parsing | **Swift** (`Data`/`UnsafeRawBufferPointer`, manual little/big-endian reads) | straightforward; DBF encodings via CoreFoundation/`iconv` |
| Projection math (Web Mercator, Mercator 1SP, Transverse Mercator, Helmert, WKT1 parser) | **Swift** (pure math); optionally C for speed | throughput is low (imports + display align); keep double precision |
| Reference images / PDF preview | **Swift** over ImageIO + PDFKit/CoreGraphics | see 10.6 |
| Atomic writes | **Swift** (`FileManager` + `rename`) | `FileManager.replaceItemAt` / POSIX `rename(2)` |

### 10.2 macOS 10.13 (High Sierra) constraints
- No `async/await`, structured concurrency, `Task`, actors, `Combine`, `SwiftUI`, `AppKit`-modern APIs
  (`UTType`, `NSOpenPanel.allowedContentTypes`, `NSImage` async loaders). The package already targets Swift 5.9
  with `.macOS(.v10_13)`: use `DispatchQueue`/`OperationQueue` + completion closures or `DispatchSemaphore` in
  CLI code, `Result` for callbacks, and target triples that bundle the Swift runtime (10.13/10.14 need embedded
  Swift stdlib; Xcode 26's SDK minimum deployment is 10.13).
- `Compression` framework is 10.11+ (raw DEFLATE/LZFSE/LZ4/zlib streams, **no ZIP container**), `zlib` is always
  available and already linked: use `inflateInit2(&s, -MAX_WBITS)` for raw deflate payloads inside ZIP entries;
  `gzopen`/`gzread` are available but no map input format is gzip-compressed (`.osm.gz` is **not** supported;
  gzip appears only for OSM API upload retry on HTTP 413 and tile HTTP decompression).
- `NSOpenPanel.allowedFileTypes` is deprecated since macOS 12 but is the correct API on 10.13; use it (or a
  delegate filter). Map the Windows filter strings to extension arrays: open `["osm","pbf","shp","dbf","shx",
  "geojson","json","gml","kml","kmz","gpx"]`, save `["geojson","osm","gpx","kml","gml"]` with default name
  `*.geojson`.
- `FileManager` / `URL` APIs: prefer `NSString`/`URL(fileURLWithPath:)`; `URL.pathExtension.lowercased()` replaces
  `Path.GetExtension().ToLowerInvariant()`. `String` comparison for keys must be ordinal-equivalent: Swift `==`
  on `String` is Unicode canonical equivalence, not ordinal — for tag keys/feature ids use exact equality where
  the original uses `StringComparer.Ordinal` (canonical equivalence is almost always harmless, but dictionary
  keys with decomposed/precomposed Unicode can merge; store/compare raw UTF-8 if strict parity matters).
- Case sensitivity: companion lookup (`.dbf`, `.cpg`, `.prj`), extension checks and `DetectFormat` must be
  case-insensitive; the default APFS volume is case-insensitive but may be case-sensitive. Enumerate directories
  and compare lower-cased names, as the C# does.

### 10.3 XML
- `XMLParser` (`XMLParserDelegate`): set `shouldProcessNamespaces = true` so `didStartElement` receives the local
  name in `elementName` and namespace in `namespaceURI` (KML/GML/GPX ignore namespaces anyway);
  `shouldResolveExternalEntities = false`; reject `<!DOCTYPE` (the C# uses `DtdProcessing.Prohibit`); return an
  `NSError` to abort on any malformed XML. Entity expansion limit: `XMLParser` does not expose
  `MaxCharactersInDocument`; enforce your own input byte cap (e.g. 256 MiB) before parsing and rely on feature /
  coordinate limits. For OSM XML use SAX streaming (do not build a DOM): nodes/ways/relations may be read in any
  order, memory = dataset + features. For KML/GML/GPX the original builds a DOM (descendant queries); a tiny
  element tree `final class XmlElement { localName, namespaceURI, attributes, children, text }` preserves the
  required document-order semantics, or stream with ancestor stacks and the exact "no geometry ancestor"
  predicate.
- Attribute escaping on write: implement `escapeXML` (`& < > " '` — at minimum `& < > "` in attributes and
  `& < >` in text); `XMLDocument`/`XMLNode` is also available on 10.13, but a small string-building writer gives
  deterministic attribute order and 2-space indentation similar to C# `XmlWriter`. Ensure no XML declaration BOM,
  lowercase `utf-8` encoding name (`<?xml version="1.0" encoding="utf-8"?>`).
- OSM XML parser notes: root can contain `<bounds>`, `<node>`, `<way>`, `<relation>` in any order (but the C#
  bounds pre-scan stops at the first node/way/relation, so bounds after a node are ignored); `version` missing →
  1; `role` missing → `""`; unknown member `type` ignored; `nd` refs parsed as `Int64`; negative ids allowed
  (e.g. re-imported changes or `.osm` with temp ids); duplicate ids overwrite the dictionary entry (last wins).
  Coordinates: OSM XML uses `lat`, `lon` attributes (strings, invariant float). `id`, `lat`, `lon` are required
  for a node to be accepted; ways need `id` and at least 2 `<nd>`; relations need `id`.

### 10.4 PBF decoder
- Decode protobuf wire types 0 (varint), 1 (64-bit), 2 (length-delimited), 5 (32-bit); skip unknown fields
  (including packed vs unpacked repeated encodings — accept both). Strings are UTF-8 (`String(decoding:as:UTF8.self)`).
  Signed fields: `sint64` = zigzag; `int64`/`int32` = plain varint two's-complement (cast); `bool` = varint != 0;
  `enum` = varint.
- Blob framing: read 4-byte big-endian header size (reject > 64 KiB); parse `BlobHeader`; enforce `datasize` <=
  32 MiB and within file; parse `Blob`; choose `raw` (length must equal `raw_size` when present) or `zlib_data`
  (inflate with zlib, `raw_size` check; reject if output exceeds `raw_size` / 32 MiB); other compression → error.
- `HeaderBlock`: verify required features; ignore `OSMHeader` other fields. `OSMData`: parse `PrimitiveBlock`;
  for each `PrimitiveGroup` decode nodes/ways/relations (in any mix). Apply granularity/offsets in `double`
  (`1e-9 * (offset + granularity * raw)`), delta-decode ids/refs/memids; `DenseNodes` keys_vals terminates tags per
  node with a 0 marker; `Info` in `DenseNodes` is a message list (keys `version`, `visible`; parse skip-safely).
  Do not trust counts (validate against remaining buffer; cap allocations).
- Feed the assembler (3.1.1) with `(id, version, lon, lat, tags)` nodes, `(id, version, nodeIds, tags)` ways,
  `(id, version, members, tags)` relations; drop `visible == false` and nodes without lat/lon. Apply the same
  `MaxCoordinates`/`MaxFeatures` counters as XML (node cap counts stored nodes). PBF has no `<bounds>` and PBF
  files may include metadata (`timestamp`, `uid`, `user`) that is ignored.
- Keep the PBF layer independent from XML: one `OsmStreamAssembler` consuming `enum OsmStreamItem { node, way,
  relation }` used by both `OsmXmlReader` and `PbfReader`.

### 10.5 JSON, DBF encodings, numbers
- GeoJSON read: `JSONSerialization.jsonObject` (one value) → `[String: Any]`; `NSNumber` bool detection via
  `CFGetTypeID(value) == CFBooleanGetTypeID()` for "true"/"false" raw text; numbers → shortest description or
  raw-preserving parser. Note `JSONSerialization` rejects comments and trailing commas, which the C# allows
  (`AllowTrailingCommas`, `CommentHandling.Skip`); strip `//` / `/* */` comments and trailing commas outside
  strings with a small pre-pass, or use a tiny streaming JSON tokenizer that handles both (recommended if exact
  parity for such files matters; otherwise most GeoJSON is strict JSON). Preserve `GetRawText` semantics for
  non-string properties by compact re-serialization (or keep the raw slice from a custom tokenizer).
- GeoJSON write: hand-written writer for deterministic key order (feature keys `type,id,properties,geometry`;
  geometry `type,coordinates`; sorted property keys), 2-space indent, shortest double representation. Escaping:
  escape `"` `\` and control chars `< 0x20` (plus optionally non-ASCII as `\uXXXX` to match
  `JavaScriptEncoder.Default`; raw UTF-8 is fine for consumers).
- DBF: decode with `CFStringConvertIANACharSetNameToEncoding` (handles `UTF-8`, `windows-1252`, `GBK`, `Big5`,
  `Shift_JIS`, `EUC-JP`, `ISO-8859-1`...), normalize common aliases (`1252` → `windows-1252`, `936` → `GBK`,
  `CP1252` → `windows-1252`, `LDID/...` → use language-driver ignore/fallback), fallback `iconv` (linked) for
  remaining names, default Latin-1 = `String.Encoding.isoLatin1`. Trim `\0`/space on both ends of values (ASCII
  bytes handled before decoding is equivalent for these two bytes). Field names are ASCII. Unsupported encoding
  → `Import.Error.DbfEncoding`.
- Number formatting: implement one helper `formatR(_:)` matching .NET `"R"` (shortest round-trip; exponent
  `E+20`/`E-05` with uppercase E; `-0` for negative zero; integers without `.0`). Swift `String(Double)` gives
  shortest round-trip too but prints `e+20` (lowercase) and `-0.0`; normalize exponent case, `-0.0`→`-0`, and
  pad/normalize only if golden-file comparison requires exact bytes. Parsers: accept invariant point-decimal
  numbers, optional sign/exponent, optional surrounding whitespace where .NET `NumberStyles.Float` allows it;
  reject thousands separators except where the C# `double.Parse` default allows them (GML); simpler to parse
  strictly and map failures to invalid-data errors.
- Ordinal sorting: `attributes.sorted { $0.key < $1.key }` in Swift compares Unicode scalars/canonical order,
  which differs from .NET `StringComparer.Ordinal` for non-ASCII keys. If exact tag order matters for golden
  output, sort by UTF-16 code units (`.utf16` lexicographic) to match .NET.

### 10.6 Images / PDF (`ReferenceImageLayerService`)
- Bitmap formats: `CGImageSourceCreateWithURL`; inspect `CGImageSourceGetCount > 0` and first image properties
  (`kCGImagePropertyPixelWidth/Height`); create downscaled image with
  `CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
  kCGImageSourceThumbnailMaxPixelSize: 4096, kCGImageSourceCreateThumbnailWithTransform: true])` (or compute the
  same scale explicitly). Enforce the extension allowlist before decoding. GIF first frame, TIFF first frame, BMP
  supported by ImageIO. Wrap `CGImage` in `NSImage` for the view layer. The `LoadBitmap` contract (errors and
  4096 clamp) maps directly.
- PDF: use PDFKit (`PDFDocument(url:)`, 10.4+) or CoreGraphics. Check page count > 0; page 0 media box in points;
  target px = pt × 96/72; scale = min(1, 4096 / max(w, h)); render at 96 DPI into an sRGB `CGContext` (RGBA8 or
  RGB8, white background), honouring page rotation; write PNG with `CGImageDestinationCreateWithURL` using
  `kUTTypePNG` (ImageIO + CoreServices; `UTType.png` is macOS 11+ — guard with `#available` or stay on
  `kUTTypePNG` for 10.13 compatibility, suppressing deprecation warnings).
- Preview lifecycle: cache file `ReferenceImages/<UUID hex>.png`; delete on failed import; `DeleteGeneratedPreview`
  resolves symlinks/`..` (`URL.standardizedFileURL.resolvingSymlinksInPath`) before the prefix check against the
  cache directory to avoid deleting outside it. Reference corners validation mirrors `ReferenceImageGeometry`
  (project corners to Web Mercator pixel coordinates at zoom 20; reject count ≠ 4, invalid points, collinear
  consecutive edges, inconsistent turn signs, zero area, crossing opposite sides).

### 10.7 Security / robustness checklist
- All readers are fed untrusted files: enforce the section 2.3 limits **before** allocating (SHP counts, PBF
  lengths, blob sizes, zip entry uncompressed size and streamed inflation cap, XML byte cap, DBF header lengths).
  C# caps SHP counts at 10,000,000 each — do the same to avoid giant allocations.
- Reject XML DTD/external entities (XXE); never resolve external DTDs. KMZ: only the first `.kml` entry, never
  extract other entries to disk. PDF: no external stream fetching.
- Path handling: resolve to absolute/standardized paths; never let file names from archives influence output
  paths; autosave/backup sanitize names.
- Keep cancellation checks at the same granularity (per feature/record/placemark/primitive) so large imports and
  saves can be cancelled; map `CancellationError`/`OperationCanceledException` to the existing cancel exit code
  130 in the CLI.
- `SpatialDataLimitException` is an `IOException` in C#; GUI download error handling surfaces its message
  directly. In Swift, make `SpatialDataError` conform to `LocalizedError` with `errorDescription` = localized
  message so callers can show `error.localizedDescription` unchanged.
- Performance: 1M features / 8M coordinates — avoid `NSDictionary` bridging for tags, parse XML attributes into
  Swift dictionaries directly, `reserveCapacity` PBF arrays, stream OSM XML (never DOM); GeoJSON
  `JSONSerialization` loads the whole file (as C# does) — acceptable under the limits, with a tokenizer as the
  escape hatch. Keep `invalidateGeometry()` calls exactly where the C# calls `InvalidateGeometry()`. Implement
  `stableSorted(by:)` (decorate with index) wherever LINQ `OrderBy` ties matter; id ordering is numeric `Int64`.

---

## 11. Suggested Swift types and file layout

Existing (do not recreate): `GeoPoint`, `GeoBounds`, `MapFeature`, `OsmFeatureMetadata`, `OsmNodeReference`,
`OsmDataset`, `OsmNode`, `OsmWay`, `OsmRelation`, `OsmRelationMember`, `OsmPrimitiveType`, `MapGeometryType`,
`MapDocument`, `MapDataLayer`, `SpatialFileFormat`, `OsmObjectKey`, `GeoConverter`, `MapFeatureSpatialIndex`,
`FeatureFilterDefinition`, `ValidationIssue`, and in `Sources/WOSMCore/Geo/`: `ProjectionDefinition`,
`SpatialImportOptions`, `ProjectionError`, `ProjectionService` (ids, aliases, `getDefinitions`,
`normalizeProjectionId`, `createImportTransform`, `createCoordinateTransform`, `validatePoint`, WKT1 parser,
Web Mercator / Mercator 1SP / Transverse Mercator / auxiliary sphere), `MapDisplayTransform`.

Missing, proposed under `Sources/WOSMCore/Services/` (or `IO/`, `Osm/`, `Import/`, `Export/`):

| Swift type | Mirrors | Notes |
| --- | --- | --- |
| `SpatialDataError` | exception types | `LocalizedError`; cases listed in 2.5/9.1 |
| `SpatialImportProgress` | same | `(featuresRead: Int, stage: String)` |
| `HelmertTransform` + `TOWGS84` parsing inside `ProjectionService` | ProjNet datum step | add before `toWGS84`/`fromWGS84`; see 7.4 gap note |
| `SpatialDataService` | `SpatialDataService` | `detectFormat(path:)`, `resolveInputPath(_:)`, `importDocument(at:options:progress:isCancelled:)`, `save(document:to:isCancelled:)`, `writeSnapshot(document:to:isCancelled:)`; `openFileExtensions`, `saveFileExtensions` |
| `AtomicFile` | `AtomicFile` | `write(to:body:)`, `writeAllText(to:text:encoding:)` |
| `DocumentExportPathService` | same | `defaultFileName(document:extension:)`, `siblingPath(document:extension:)`, `parentPath(document:)` |
| `DocumentBackupService` | same | `autosavePath(document:filesPerLayer:now:)`, `keepBackupPath(destinationPath:)`, `saveAutosave`, `saveDirtyAutosaves`, `saveKeepBackup` |
| `OsmStreamItem`, `OsmStreamAssembler` | `OsmSpatialFormat.Read` inner loop | shared by XML and PBF |
| `OsmXmlFormat` (`read(path:)`, `read(data:)`, `write(document:to:isCancelled:)`, `readDownloadBounds(path:)`) | `OsmSpatialFormat` | XMLParser streaming |
| `PbfReader`, `WOSMPbfDecoder` (C) | OsmSharp `PBFOsmStreamSource` | C decoder callbacks → Swift assembler |
| `ShapefileFormat`, `ShapefileReader`, `DbfReader`, `DbfField` | `ShapefileSpatialFormat` | `.shp/.dbf/.cpg/.prj` companion lookup |
| `GeoJsonFormat` | `GeoJsonSpatialFormat` | read + write; `GeoJsonValueToText` helper |
| `KmlFormat`, `GmlFormat`, `GpxFormat`, `XmlDocumentTree`, `XmlElement` | `XmlSpatialFormats` | shared XML load + common attribute helper |
| `ZipArchiveReader`, `WOSMZip` (C) | `ZipFile.OpenRead` | KMZ |
| `OsmDocumentSync`, `OsmNodeReferenceMatcher`, `NodeCoordinateIndex` | same | section 5 (the matcher may already be scheduled as its own file) |
| `OsmChangeSerializer`, `OsmChangeBuildResult`, `OsmObjectReference`, `OsmWayNodePlan`, `DiffResultMapping` | same | section 6; plus `OsmChangeUploadCoordinator` in another spec |
| `ReferenceImageLayerService`, `ReferenceImageGeometry`, `RasterImage` | same + `BitmapSource` | ImageIO/PDFKit; `MapImageLayer` already exists in the settings model |
| `MapEditDataset`, `FeaturePlacement`, `FeatureHiddenState`, `MapDirtyState` | same | section 8.7 |

CLI / localization additions: `--max-features`, `--max-coordinates`, `--force`, `--changeset-id`,
`--treat-input-as-new` behavior mirrors; add `en.json` keys from 9.1 (plus `zh-Hans.json` translations of the
original Chinese messages, which are the authoritative wording). The CLI converts file arguments with
`URL(fileURLWithPath:).standardizedFileURL` and resolves `--output` before importing (refusing existing files
unless `--force`).
