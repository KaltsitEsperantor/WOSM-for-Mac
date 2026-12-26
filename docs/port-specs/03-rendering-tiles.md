# 03 — Tile Pipeline, Layer Model, Vector Rendering & Theme System

Porting specification for the macOS native port (WOSM) of the WPF OpenStreetMap Editor. Source of truth:
`/Users/wsm/work/WPF-OpenStreetmap-Editor/src/WPF-OpenStreetmap-Editor/` and `tests/WPF-OpenStreetmap-Editor.Tests/`
(C#/WPF). Read this document instead of the C# source: it describes **behaviour to reproduce**, exact numbers, token
names, and the recommended ObjC/Swift split.

| Item | Value |
|---|---|
| Target OS | macOS 10.13 High Sierra (10.14 Mojave is where system Dark Mode begins) |
| Languages | Swift 5.x for logic/UI; ObjC (`WOSMNative`) for tile cache, image codec, archive reader, bitmap compositing |
| Forbidden | `async/await` (Swift concurrency), Combine, SwiftUI, `UTType` (11+), `NSAppearanceNameDarkAqua` (10.14+), `CADisplayLink` (macOS 14+), SF Symbols |
| Modules | `WOSMNative` (ObjC, C headers in `include/`), `WOSMCore` (Swift, logic + resources), `WOSMApp` (Swift, AppKit UI) |
| Coordinates | WGS84 lat/lon degrees; `GeoPoint(longitude, latitude)`; `GeoBounds(minLon, minLat, maxLon, maxLat)`; screen space top-left origin, y down |
| Map math | Web Mercator (EPSG:3857), tile size 256 px, zoom 0–22, max latitude ±85.05112878 |

C# references in scope: `Services/{TileService, TileUrlTemplateExpander, TileDiskCache, TileMemoryCache, TileImageLoader,
TileImageValidator, TileSourceSafetyService, TileSourceNameService, BingMetadataParser, TileRenderLayout, LayerRenderPlanner,
LayerService, MapLayerKind, MapDataLayerSelectionService, VectorFeatureStyler, VectorRenderPlanner, ThemeMapStyle,
ThemeDefinition, ThemeCatalog, ThemeService, ThemePackageInstaller, SystemThemeService, SeasonalAnimationField,
SeasonalEventService, MapFeatureLabeler}.cs`; `Controls/*`; `Themes/BuiltIn/{system,light,dark}/`; `docs/themes.md`; and
`MainWindow.xaml.cs` (lines ~118–143, 355–920, 1055–1076, 1350–1375, 1785–1850, 2490–2520, 5040–5075 — tile/layer
orchestration living outside `Services/`).

---

## 1. Tile pipeline

### 1.1 Source string grammar (`TileSourceDefinition.Parse`)

A tile source is `<type>[<zoomRange>]:<url>` or a bare URL.

```
prefix regex (case-insensitive, applied to trimmed input):
  ^(?<type>[a-zA-Z][a-zA-Z0-9_-]*)(?:\[(?<zoomRange>auto|\d{1,2}(?:,\d{1,2})?)\])?:(?<template>https?://.+)$
```

- No prefix match → `type` = optional `layerType` argument (`"WMS"`, `"TMS"`, `"BING"`, …), template = whole string, zoom 0..22.
- `zoomRange = auto` → `IsMaxZoomAuto = true` (image zoom stays 0..22 until `ResolveAutoMaxZoomAsync`).
- `zoomRange = N` → `ImageMaxZoom = clamp(N, 0, 22)`, `ImageMinZoom = 0`; `zoomRange = N,M` → `ImageMinZoom = clamp(N, 0, 22)`, `ImageMaxZoom = clamp(M, ImageMinZoom, 22)`.
- `type = TMS` (CI) with no valid range → `ForceTmsYFlip = true`, `IsMaxZoomAuto = true` (plain `tms:https://...` means auto max zoom).
- `type = WMS` → `NotSupportedException` (port: localized key, e.g. `TileSource.WmsNotSupported`).
- `type = BING` → template **must** be the official marker: `https://bing.com/maps/` or `https://www.bing.com/maps/` — absolute HTTPS, default port, no userinfo, no query, no fragment, path exactly `/maps/` (CI). Anything else throws.
- Any **non-Bing** template containing `virtualearth.net/tiles/` (CI) → throw (Bing direct tiles retired).
- `IsSupported(value, layerType)` = `Parse` does not throw `NotSupportedException`.

### 1.2 Normalization (`TileService.ParseUrlTemplate`)

`ParseUrlTemplate(url, accessToken, layerType = null)`:

1. Empty/blank `url` → return, changing nothing.
2. `TileSourceDefinition.Parse` → template, min/max, `IsMaxZoomAuto`, `IsBing`, `ForceTmsYFlip`.
3. Reset state: `MapMaxZoom = 22`; `ImageMinZoom`/`ImageMaxZoom`/`IsMaxZoomAuto` from the definition; `IsTms = false`; `IsBing = source.IsBing`; Bing metadata cache cleared.
4. If Bing: `TileTemplate = null` and return (the marker URL is never fetched as a tile).
5. `{-y}` handling (CI search): if the template contains `{-y}`, set `IsTms = (index of "{x}" >= 0) && (index of "{-y}" > index of "{x}")`, then replace **all** `{-y}` with `{y}`. TMS `.../{z}/{x}/{-y}` (`{-y}` after `{x}`) → **flip Y**; ArcGIS `.../{z}/{-y}/{x}` (before `{x}`) → **no flip**.
6. Else if prefix type was TMS (`ForceTmsYFlip`) and `{x}` appears before `{y}` → `IsTms = true`. So `tms:.../tile/{z}/{y}/{x}` (ArcGIS row/col order) stays non-TMS.
7. `{zoom}` → `{z}` (ordinal, case-**sensitive**; `{ZOOM}` is not normalized).
8. If the template contains `tilematrix`, `tilecol` or `tilerow` (CI), case-insensitive regex replace with optional braces: `\{?TileMatrix\}?` → `{z}`, `\{?TileCol\}?` → `{x}`, `\{?TileRow\}?` → `{y}`.
9. Store `TileTemplate`.

### 1.3 URL expansion (`TileUrlTemplateExpander.Expand`)

Order: subdomain → access token → quadkey → `{z}`/`{x}`/`{y}`.

| Placeholder | Rule |
|---|---|
| `{switch:a, b, c}` | CI regex, **first** occurrence only. Split on `,`, trim, drop empties. Pick `options[abs(x + y) % count]`; empty list → unchanged. |
| `{s}` | Only when no `{switch:...}` matched. Default `["a","b","c"]`, `abs(x + y) % 3`, CI. |
| `{access_token}`, `{token}` | Null/empty token → placeholders stay literal. Else replace **all** occurrences (CI) with RFC 3986 percent-encoding (`Uri.EscapeDataString`): unreserved `A-Z a-z 0-9 - . _ ~` kept, space → `%20` (never `+`), `abc$& xyz` → `abc%24%26%20xyz`. Token is data, never raw. |
| `{quadkey}` | All occurrences (CI) → Bing quadkey of length `z`: for `i = z..1`, `digit = ((x >> (i-1)) & 1) + 2 * ((y >> (i-1)) & 1)`, char `'0' + digit`. z=3,x=3,y=5 → `213`. |
| `{z}`, `{x}`, `{y}` | Ordinal replace with decimal integers. |

`TileService.BuildTileUrl(z, x, y, accessToken)`: `TileTemplate` empty → throw `InvalidOperationException("Tile template is not set")`; `z < ImageMinZoom || z > ImageMaxZoom` → `""`; `n = 1 << z`; `xWrapped = ((x % n) + n) % n`; `yUrl = IsTms ? (n - 1) - y : y`; `yUrl` outside `[0, n)` → `""`; otherwise expand with `(z, xWrapped, yUrl, token)`. Examples: `.../{z}/{x}/{y}?token={access_token}` at `(2, -1, 1, "secret")` → `.../2/3/1?token=secret`; `IsTms=true`, `(2, 1, 0)` → `.../2/1/3`; `(2, 1, 4)` → `""`.

### 1.4 Source conventions

| Convention | Example | Result |
|---|---|---|
| XYZ / Slippy | `xyz:https://tile.openstreetmap.org/{z}/{x}/{y}.png` | `IsTms=false`, y as-is |
| TMS with `{-y}` | `https://.../{z}/{x}/{-y}.png` | `IsTms=true` → URL y flipped |
| TMS prefix, `{x}` before `{y}` | `tms[19]:https://.../{zoom}/{x}/{y}` | `IsTms=true`, max zoom 19 |
| TMS prefix, ArcGIS row/col | `tms[19]:https://.../tile/{zoom}/{y}/{x}` | `IsTms=false`; `(2,1,0)` → `.../tile/2/0/1` |
| ArcGIS with `{-y}` | `https://server/.../tile/{z}/{-y}/{x}` | `IsTms=false`; `{-y}` rewritten to `{y}`, emitted as row |
| WMTS | `https://.../default/{TileMatrix}/{TileRow}/{TileCol}.png` | rewritten to `{z}/{y}/{x}` |
| Bing marker | `bing[1,22]:https://www.bing.com/maps/` | `IsBing=true`, `TileTemplate=null` until `InitializeSourceAsync` |
| WMS | `wms:https://...` or `layerType="WMS"` | rejected |

Internal tile `y` is **always XYZ (top-left origin)**; TMS flipping only happens inside `BuildTileUrl`, so cache
paths, quadkeys, parent-tile shifts and memory-cache keys all use XYZ `y`.

### 1.5 Zoom model

- Constants: `MinZoom = 0`, `MaxZoom = 22`, `TileSize = 256`, `MaxLatitude = 85.05112878`.
- `ImageMinZoom` (default 0), `ImageMaxZoom` (default 22, exposed as `MaxZoom`), `MapMaxZoom` (default 22), `IsMaxZoomAuto`.
- `ApplySourceOptions(mapMaxZoom, imageMaxZoom, noTileEtags, noTileMd5s)`: both zooms clamped 0..22 independently; no-tile sets replaced; each signature normalized by `trim → trim('"') → lowercase`, empties dropped.
- `ResolveAutoMaxZoomAsync(sampleLat, sampleLon, accessToken, ct)` — no-op unless `IsMaxZoomAuto` and template non-empty:
  1. ArcGIS metadata probe: apply `{switch}`/`{s}` subdomain with `(0,0)`, find `/tile/` (CI); if found GET `<prefix>?f=pjson`; take max `tileInfo.lods[].level`, clamp 0..22; any failure → `null`.
  2. `upper = metadataMaxZoom ?? 22`; probe `zoom = upper..0`: sample tile = `floor(LatLonToPixelXY(sampleLat, sampleLon, zoom) / 256)` clamped to `[0, 2^zoom - 1]`; available if HTTP 2xx, body ≤ 8 MiB, not a no-tile response (a no-tile response writes the `.notile` marker), and passes `TryValidate` with the response media type. Stop at the first available zoom.
  3. `ImageMaxZoom = detected ?? upper`; `IsMaxZoomAuto = false`. The app calls this only for `IsKnownSource == false` and non-Bing, with the current map centre.

### 1.6 Bing path

- `InitializeSourceAsync(accessToken, ct)`: no-op unless Bing and not yet initialized. Missing/blank token → `InvalidOperationException` mentioning "key" with **no** HTTP request. Otherwise single-flight under a semaphore: GET `https://dev.virtualearth.net/REST/v1/Imagery/Metadata/Aerial?include=ImageryProviders&output=json&uriScheme=https&key=<escaped token>`. Non-2xx → `InvalidOperationException`; empty/oversized body → `InvalidDataException`; cancellation propagates; other errors → `InvalidOperationException("Bing imagery metadata could not be loaded.")`. On success: `TileTemplate = metadata.TileTemplate`; `ImageMinZoom = max(ImageMinZoom, metadata.MinZoom)`; `ImageMaxZoom = min(ImageMaxZoom, metadata.MaxZoom)` (min > max → `InvalidDataException`); cache copyright + providers; `_sourceInitialized = true`.
- `BingMetadataParser.Parse(bytes)`:
  - `authenticationResultCode` present and not `ValidCredentials` (CI) → `InvalidOperationException("Bing Maps rejected the supplied key.")`.
  - `resourceSets[0].resources[0]` required → else `InvalidDataException("Bing metadata did not contain an imagery resource.")`.
  - Required `imageUrl` (non-empty), `zoomMin`/`zoomMax` (ints, clamped 0..22, min > max invalid), root `copyright` (trimmed).
  - Template normalization: `{culture}` (CI) → escaped `CurrentUICulture.Name` (e.g. `zh-CN`); `{subdomain}` → `{switch:<subdomains>}` where `imageUrlSubdomains` are filtered by `^[a-zA-Z0-9.-]+$`, trimmed, distinct CI, order preserved; none → `InvalidDataException("Bing metadata did not contain tile subdomains.")`. Must contain `{quadkey}` (CI). Validate: apply subdomain `(0,0)` and quadkey `(z=1,x=0,y=0)` → must be an absolute `https` URI.
  - `imageryProviders` (optional): each needs non-empty trimmed `attribution`; `coverageAreas` entries need `bbox = [south, west, north, east]` (4 finite numbers, `south <= north`); `zoomMin`/`zoomMax` default to the resource min/max; areas with `min > max` dropped; provider with no valid areas applies globally.
  - Intersection: zoom within `[min,max]`, latitude bands overlap (`viewport.north >= area.south && viewport.south <= area.north`), longitude ranges overlap with antimeridian splitting; width ≥ 360° becomes `(-180, 180)`.
- `GetAttributions(zoom, south, west, north, east)`: empty unless Bing + initialized. Copyright first with URL `https://www.microsoft.com/maps/product/terms.html` (if non-blank), then each matching provider (attribution, URL `""`), deduped by (Text, Url). App joins layer attributions with `" | "`, linking when a URL exists; non-Bing uses the preset's `AttributionText`/`AttributionUrl`.
- `CacheIdentity` is `"bing:aerial"` for Bing before and after metadata loads (stable).

### 1.7 Cache identity and on-disk layout

```
if IsBing             -> "bing:aerial"
if template empty     -> "default"
key = (IsTms ? "tms" : "xyz") + "|" + template
if template contains "tile.openstreetmap.org" (CI): key += "|ua=WPF-OpenStreetmap-Editor/1.0"
identity = lowercase hex SHA-256(key), first 16 chars
```

The `ua=` suffix pins the OSM volunteer cache bucket to the User-Agent: if the macOS port changes the UA (e.g.
`WOSM-macOS/1.0`), change it in both places or accept a fresh cache bucket.

```
<cacheRoot>/<identity>/<z>/<xWrapped>/<y><ext>     # tile bytes
<cacheRoot>/<identity>/<z>/<xWrapped>/<y>.notile   # negative marker
```

- `cacheRoot` default `<LocalAppData>/WPF-OpenStreetmap-Editor/Cache/tiles`; macOS `~/Library/Application Support/WOSM/Cache/tiles` (decide once in `AppPaths`).
- `xWrapped = ((x % 2^z) + 2^z) % 2^z`; `y` is XYZ and not validated in path helpers.
- Extension probing order: `.png`, `.jpg`, `.jpeg`, `.gif`, `.bmp`. `FindCachedFile` returns the first existing; `FindNoTileMarker` returns the `.notile` path if present.
- `.notile` body: UTF-8 `No tile at this zoom level`. Any tile read returns null while the marker exists (checked before disk/network).
- `GetCacheBasePath(z,x,y)` creates its directory; `FindCachedFile`/`FindNoTileMarker` do not.
- `TryReadCachedTile(Async)`: `0 < len <= 8 MiB` and bytes must pass `TryValidateCachedFile` (no media-type check); errors logged, null returned.

### 1.8 Disk cache maintenance (`TileDiskCache`)

- Constants: `DefaultMaxBytes = 1 GiB` (1,073,741,824), `DefaultMaxAge = 30 days`, `MaintenanceInterval = 10 min`.
- `ScheduleMaintenance(cacheRoot, maxBytes, maxAge, force = false)`: rate-limited to once per 10 minutes via compare-and-swap on a static next-run timestamp (`force` always runs and resets the window); runs `Trim` on a background worker; failures logged and swallowed. Scheduled from: `TileService` constructor when `cacheRoot` equals the default cache dir; after **every successful tile write** (default root only); app startup/settings change with the user's `TileCacheMaxAgeDays` (clamped 1..3650, default 30, `force` when applying settings). `maxBytes` is always the 1 GiB constant.
- `Trim(cacheRoot, maxBytes, maxAge, nowUtc)`: negative inputs → `ArgumentOutOfRangeException`; missing dir → return. Enumerate all files recursively (ignore inaccessible entries and symlinks/reparse points), snapshot `(path, length, lastWriteUtc)`, tolerate files vanishing. Delete files with `lastWriteUtc < now - maxAge`; sum survivor lengths; delete survivors oldest-first (`OrderBy lastWriteUtc`) until `total <= maxBytes`; remove empty directories deepest-first (longest path first); failures ignored.
- Test: `expired.tile` (4 B, 31 d old), `oldest.tile` (6 B, 2 d old), `newest.tile` (6 B, 1 d old), `maxBytes = 6, maxAge = 30d` → expired and oldest deleted, newest kept.
- **Port note:** write tiles atomically (temp file in same dir + `rename`); a corrupt/short cache file is already a miss (validator). Keep the exact layout and naming.

### 1.9 Memory cache (`TileMemoryCache`) and loader (`TileImageLoader`)

`TileMemoryCache(maxEntries, maxBytes)` — one lock, LRU: constructor rejects `<= 0`; `Count`, `CurrentBytes`;
`TryGetValue` moves hits to MRU; `Add` replaces an existing key (subtracting bytes), inserts at MRU, evicts from LRU
until `count <= maxEntries && bytes <= maxBytes`; `Clear` empties. Byte estimate `w * h * max(bpp, 32) / 8` (≥ 4 B/px);
use `CGImage.width * height * 4` on macOS.

`TileImageLoader` — one `Shared` instance rebuilt when the performance mode changes (`ConfigureShared(mode)` returns
`true` if changed; callers re-read `Shared`):

- `MemorySaver`: 384 entries, 96 MiB (100,663,296 B). `Responsive` (default): 2048 entries, 512 MiB (536,870,912 B).
- `LoadAsync(tileService, zoom, tileX, tileY, accessToken, ct)`:
  1. Throws immediately if `ct` already cancelled.
  2. Key `"<cacheIdentity>|<z>/<xWrapped>/<y>"` (x wrapped for zoom 0..22); memory hit returns the same image instance.
  3. In-flight dedupe per key (one fetch/decode; joiners share it); entry removed when shared work completes, including `null` results (failures not memoized).
  4. Caller cancellation cancels **only that caller** (`OperationCanceledException`); the shared fetch runs with `CancellationToken.None` and still fills the cache.
  5. Fetch = `GetTileBytesAsync(z, x, y, token, CancellationToken.None)`; non-null → decode off the main thread, add to memory cache, return; otherwise `null`.
- Decode: WPF `BitmapImage(CacheOption=OnLoad)` + `Freeze()`. macOS: `CGImageSourceCreateWithData` → `CGImageSourceCreateImageAtIndex(0)`; store immutable `CGImage`; errors → logged, `null` (no crash). No re-validation of dimensions here.

### 1.10 Tile validation (`TileImageValidator`)

Limits: `MaxResponseBytes = 8 MiB` (8,388,608), `MaxDimension = 2048`, `MaxPixelCount = 2048 * 2048` (4,194,304).

- `TryValidate(bytes, mediaType, out ext)`: non-empty, `len <= 8 MiB`, header parses, media type matches ext, `0 < width,height <= 2048`, `width*height <= 4,194,304`. `ext` is lowercase with dot.
- `TryValidateCachedFile(bytes)`: same without the media-type check.
- Header parsing: **PNG** `len >= 24`, signature `89 50 4E 47 0D 0A 1A 0A`, `bytes[12..16) == "IHDR"`, width `BE int32 @16`, height `BE int32 @20`. **GIF** `len >= 10`, `GIF87a`/`GIF89a`, width `LE uint16 @6`, height `LE uint16 @8`. **BMP** `len >= 26`, `"BM"`, width `LE int32 @18`, height `abs(LE int32 @22)` (`int.MinValue` → 0). **JPEG** `len >= 4`, `FF D8`; from offset 2: skip `FF` fill, read marker, skip standalone `D8`/`D9`/`01`/`D0..D7`, read `BE uint16` length (≥2, must fit); if SOF (`C0,C1,C2,C3,C5,C6,C7,C9,CA,CB,CD,CE,CF`) and length ≥ 7 → height `BE uint16 @offset+3`, width `BE uint16 @offset+5`; else advance by length. JPEG ext is `.jpg` only.
- Allowed media types (CI): `.png` → `image/png`, `image/x-png`; `.jpg` → `image/jpeg`, `image/jpg`; `.gif` → `image/gif`; `.bmp` → `image/bmp`, `image/x-ms-bmp`. Missing/blank → reject.
- **Port note:** implement this byte scanner in ObjC (`WOSMTileImageValidator`); do not replace it with `CGImageSource` probing. It rejects oversized headers (e.g. PNG claiming 4096×4096) before any decode and is shared with the cache read path.

### 1.11 Tile fetch flow (`TileService.GetTileBytesAsync`)

1. Template empty → null; zoom outside `[ImageMinZoom, ImageMaxZoom]` → null; `.notile` marker → null.
2. Read + validate cached file → return bytes if valid.
3. `cacheKey = "<identity>/<z>/<xWrapped>/<y>"`; acquire a striped write lock (256 semaphores, stripe = stable hash of key % 256; use FNV-1a, not C# `string.GetHashCode`).
4. Inside the lock: re-check `.notile`; re-read cache; build URL (empty → null).
5. Log `START <origin>`; GET with headers-read (`ResponseHeadersRead`); log status; non-2xx → null.
6. Read body with a hard cap: reject early if `Content-Length > 8 MiB`; stream 16 KiB chunks; abort once over 8 MiB; empty body → null.
7. No-tile check: normalized `ETag` (trim, strip surrounding quotes, lowercase) in `noTileEtags` → write marker, null. Else if `noTileMd5s` non-empty and lowercase hex MD5 of the body is in the set → write marker, null. (Only after the size cap; MD5 only when configured.)
8. `TryValidate(bytes, response media type)`; failure → log + null (not cached, not marked).
9. Write `<base><ext>`; schedule disk maintenance for the default root; return bytes.
10. `OperationCanceledException` → null; other exceptions → log + null.
- **No automatic retry or backoff.** Failures return null, are not cached, and are retried only when the next render/pan/zoom pass requests them again.
- No conditional GET or `Cache-Control`/`Expires` handling; freshness is disk trim age + `.notile` markers only.
- The write lock is held across the network request, so a duplicate request for the same tile in-process waits instead of issuing a second HTTP request (stripes may serialize unrelated tiles; accepted).

### 1.12 HTTP client settings

| Setting | Value |
|---|---|
| Handler | decompress gzip/deflate/brotli; `MaxConnectionsPerServer = 16`; pooled lifetime 10 min; idle 2 min |
| Version / timeout | HTTP/2 preferred falling back to 1.1; 20 s per request |
| User-Agent | `WPF-OpenStreetmap-Editor/1.0` if no UA already set |
| Proxy/auth | system defaults; no cookies |

macOS: `NSURLSessionConfiguration.default` with `httpMaximumConnectionsPerHost = 16`,
`timeoutIntervalForRequest = 20`, `timeoutIntervalForResource = 60`, `urlCache = nil`,
`requestCachePolicy = .reloadIgnoringLocalCacheData`, `httpAdditionalHeaders = ["User-Agent": ua]`; HTTP/2 is
automatic. Enforce the 8 MiB cap in `URLSessionDataDelegate` (`didReceive response` checks `expectedContentLength`;
`didReceive data` cancels/discards once over). App Transport Security blocks plain HTTP: either require HTTPS or add
`NSAllowsArbitraryLoads` (documented trade-off), since the original accepts `http://` templates.

### 1.13 Request orchestration (MainWindow tiles)

Constants: `RenderTileBuffer = 0`, `PrefetchTileBuffer = 1`, `MaxPrefetchTiles = 24`, `MaxPrefetchWorkers = 2`,
`MaxConcurrentTileLoads = 8` (process-wide semaphore), `WheelRenderDelay = 180 ms`, `ResizeRenderDelay = 120 ms`,
`LayerStackRefreshDelay = 160 ms`, `PanPrefetchInterval = 140 ms`, `PanPrefetchDistance = 0.75 * 256 = 192 px`,
`MinimumPromotableTileCoverage = 0.98`.

Render pass for target zoom `z` (clamped to `MapMaxZoom` of the top rendered tile layer, else active source):

1. Centre pixel at `z` from centre lat/lon via `LatLonToPixelXY`, minus pan offset, wrapped into the world (`256 * 2^z`).
2. For each rendered tile context (see §2.4; bottom-to-top): produce a `TileRenderGroup(tiles, opacity = layer.Opacity)`:
   - `imageZoom = min(z, ImageMaxZoom)`; if `imageZoom < ImageMinZoom` → empty group. `scale = 2^(z - imageZoom)`; source centre = centre / scale; source viewport = viewport / scale.
   - Visible range at `imageZoom` with `RenderTileBuffer = 0`; queue sorted centre-out.
   - Workers = `min(perLayerWorkers, queueCount)`: **2** if the source URL contains `tile.openstreetmap.org` (CI), else **4** in `MemorySaver`, **8** in `Responsive`. Every load acquires the global 8-slot semaphore, so in-flight requests across all layers are capped at 8.
   - Each tile placed with `GetTilePlacement(tile.X, tile.Y, tile.Zoom, z, centrePixelAtZ, viewportAtZ)`; dedupe by `zoom/x/y`; count loaded vs requested.
3. Reference images are loaded/refreshed for the same render.

**Fallback to parent tiles** (`GetOrLoadTileSourceAsync`): allowed only when the source defines at least one
`NoTileEtags` or `NoTileMd5s` signature (built-in Esri presets define ETag `"vvvvvvvvvvvvf"` and MD5
`f27d9de7f80c13501f470595e327aa6d`). When allowed, for `zoom = requestedZoom` down to `ImageMinZoom`:
`shift = requestedZoom - zoom`, `candidate = (tileX >> shift, tileY >> shift)`; first hit returns with
`isFallback = zoom < requestedZoom`. When not allowed, only the requested zoom is tried and a miss is absent. (`y` is
XYZ, so `>>` yields the quad-tree parent.)

**Staging and promotion:** a new tile layer is shown only if `HasUsableTileCoverage` (groups with opacity > 0) is
true: false when nothing loaded or requested; true when exact viewport coverage (§1.14) ≥ **0.98**; else true only
when the whole world at `z` fits inside the viewport in either axis (`256 * 2^z <= viewportWidth` or `<= viewportHeight`)
and every requested tile loaded. If unusable, the previous layer set stays on screen. On promotion the previous
active layer becomes the `fallback` layer (kept visible; removed at the next promotion or when a new staging layer is
added). On zoom/pan, every visible layer is placed with `scale = 2^(currentZoom - layer.Zoom)`,
`offset = viewport/2 - scale * layerViewport/2 + scale * (layer.CenterPixel - targetCenterAtLayerZoom) + pan`,
offsets snapped to device pixels; old zoom levels scale live while new tiles load. Each render cancels the previous
one (token check before applying).

**Predictive prefetch:** after a promotion, `Responsive` mode only and never for the OSM volunteer source: range at
`imageZoom` with `PrefetchTileBuffer = 1`, excluding the render range, centre-out, max **24** tiles, **2** background
workers, same loader/fallback path (fills disk + memory caches). **Pan prefetch:** while dragging, when pan moved ≥ 192 px
since the last prefetch and ≥ 140 ms elapsed → immediate re-render (debounce 0).

### 1.14 Tile layout math (`TileRenderLayout`)

`TilePlacement(Left, Top, Width, Height)`; `TileRange(StartX, EndX, StartY, EndY)` inclusive.

- `GetTilePlacement(tx, ty, cx, cy, vw, vh)`: `left = tx*256 - cx + vw/2`, `top = ty*256 - cy + vh/2`, 256×256.
- Zoomed overload `(tx, ty, tileZoom, renderZoom, cx, cy, vw, vh)`: `delta = max(0, renderZoom - tileZoom)`, `scale = 1 << delta`, `size = 256 * scale`, `left = tx*size - cx + vw/2`, `top = ty*size - cy + vh/2`, `width = height = size` (`cx, cy` in render-zoom pixels).
- `GetVisibleTileRange(cx, cy, vw, vh, zoom, tileBuffer)`: `margin = max(0, buffer) * 256`; `startX = floor((cx - vw/2 - margin)/256)`, `endX = floor((cx + vw/2 + margin)/256)`, same for Y; clamp each to `[0, 2^zoom - 1]`.
- `EnumerateRequestsByDistance(range, cx, cy)`: squared distance from each tile centre `((tx+0.5)*256, (ty+0.5)*256)` to `(cx, cy)`, sorted ascending. Test: range x 0..2, centre (1.5·256, 0.5·256) → x order `[1, 0, 2]`.
- `SnapToDevicePixel(v, dpiScale)`: non-finite or `<= 0` scale → 1.0; round `v * scale` half away from zero, then `/ scale`. Test `10.33 @ 1.25 → 10.4`.
- `GetViewportCoverage(placements, vw, vh)`: union area of placements clipped to `(0,0,vw,vh)` divided by viewport area, clamped 0..1; 0 for non-positive/non-finite viewport or non-finite placements; exact sweep over distinct x edges with merged y intervals. Tests: (0,0,100,100)+(50,0,100,100) in 200×100 → 0.75; single (100,100,256,256) in 1024×768 → ≈0.0833.

### 1.15 Tile layer drawing (`TileLayerElement`)

Draws groups in list order (bottom → top); per group push opacity `clamp(opacity, 0, 1)`, skip `<= 0`; each tile drawn
at `Rect(left, top, width + 0.5, height + 0.5)` (0.5 px overdraw hides seams). Tile layer view: nearest-neighbour
scaling, aliased edges, cached (`BitmapCache`), hit-test disabled. macOS: `CGContextSetInterpolationQuality(ctx, .none)`;
cache the composited layer as a `CGImage` while not transforming during a pan; `.high` interpolation only for reference images.

### 1.16 Source safety (`TileSourceSafetyService`) and naming (`TileSourceNameService`)

`GetWarningKind(name, source)`: `combined = "<name> <source>"` trimmed; `uri` = first `http://` or `https://` occurrence
parsed as absolute URI (whichever starts earlier). First match wins:

| Kind | Text needles (CI substring of name+source) | Host rules |
|---|---|---|
| `Google` | `google`, `谷歌` | host contains `google`, `googleapis`, `gstatic` |
| `Amap` | `amap`, `高德`, `autonavi`, `gaode` | host contains `amap`, `autonavi` |
| `Baidu` | `baidu`, `百度`, `bdimg` | host contains `baidu`, `bdimg` |
| `Gcj02` | `tencent maps`, `qq maps`, `soso maps`, `sogou`, `go2map`, `qihu`, `qihoo`, `360地图`, `腾讯`, `搜狗`, `搜搜地图` | host equals/ends with `.`+ : `qq.com`, `gtimg.com`, `soso.com`, `sogou.com`, `go2map.com`, `map.so.com`, `qihucdn.com`, `qhimg.com` |
| `Proprietary` | `apple maps`, `apple mapkit`, `苹果地图`, `here maps`, `heremaps`, `tomtom`, `yandex maps`, `yandex map` | host equals/ends with: `maps.apple.com`, `apple-mapkit.com`, `here.com`, `hereapi.com`, `tomtom.com`, `tomtom.com.cn`, `yandex.ru`, `yandex.net`, `yandex.com` |
| `None` | otherwise | |

Warnings only (shown when adding/selecting a source); nothing is blocked. Messages come from localization keys
`Settings.SourceSafetyGoogle|Amap|Baidu|Gcj02|Proprietary` (already in the macOS repo's `Localization/*.json`).

`TileSourceNameService.CreateUniqueName(sources, baseName, now?)`: exact, case-sensitive name match. Unused →
`baseName`; else `"<base> 2"` … `"<base> 999"`; else `"<base> HHmmss"` (24 h local time). Tests: existing
"Custom source", "Custom source 2", "Custom source 4" → "Custom source 3"; "custom source" does not collide;
999 taken → "Custom source 123456".

### 1.17 Logging and secrets

- Tile lines go to `<DataDirectory>/tile_requests.log` as `[yyyy-MM-dd HH:mm:ss] <status> <origin>` (scheme+host+port only — never path/query). Errors: `ERROR: message | ExceptionType: message`.
- All lines are redacted: query params `access_token|token|key|api_key|subscription-key` → `***`; JSON string values of `accessToken|access_token|token|apiKey|api_key|subscription-key` → `***`; `authorization|x-api-key` headers (optional `Bearer`) → `***`.
- Never put tokens in `NSLog`, crash logs or URLSession task descriptions. `settings.json` never persists `TileSourcePreset.AccessToken` (`[JsonIgnore]`); the loader strips legacy token fields it finds.

---

## 2. Layer model

### 2.1 `MapLayerKind`

`Raster = 0`, `Data = 1`. Data layers are vector document datasets mapped onto `MapDataLayer`s; reference images are
`Raster` layers with `HasTransparency = true`.

### 2.2 `MapImageLayer` (persisted in `settings.json` → `ImageLayers`, PascalCase keys)

| Property | Type | Default | Notes |
|---|---|---|---|
| `Id` | string | `Guid.NewGuid().ToString("N")` | 32 lowercase hex chars |
| `Name` | string | `""` | display name |
| `SourceName` | string | `""` | binds to `TileSourcePreset.Name` |
| `Source` | string | `""` | snapshot of the source template string |
| `IsVisible` | bool | `true` | hidden layers are skipped by the raster planner and data query |
| `IsPrimary` | bool | `false` | at most one; drives active data layer / active source |
| `Kind` | enum | `Raster` | `Raster`/`Data` |
| `Opacity` | double | `1.0` | clamped 0..1 when rendered |
| `HasTransparency` | bool | `false` | transparent/translucent raster allows lower raster layers |
| `DataPath` | string | `""` | `Data` layer dataset path |
| `ReferenceImagePath` | string | `""` | reference-image source image |
| `ReferencePreviewPath` | string | `""` | generated preview bitmap |
| `ReferenceCorners` | GeoPoint[] | `[]` | 4 geographic corners (order as produced by import) |

Computed `IsReferenceImage = ReferenceImagePath != "" && ReferencePreviewPath != ""`. Factories: `FromSource(preset)`
→ Raster, visible, opacity 1, Name/SourceName = preset.Name, Source = preset.Source; `FromDataFile(path)` → Data,
visible, primary, Name = file name, DataPath = path; `FromReferenceImage(src, preview, corners)` → Raster, visible,
opacity 0.65, HasTransparency, Name = source file name.

Ordering: `ImageLayers[0]` is the **topmost** layer; rendering reverses it to draw bottom-up. New layers are inserted
at index 0. `MoveImageLayer`/drag-drop reorder the list; `RotateRasterLayerOrder` rotates only raster entries.

There are **no per-layer pan/zoom lock flags** in the original (no "pan with layer"/"zoom with layer"). All visible
layers pan and zoom together via the shared transform (§1.13); the only per-layer controls are `IsVisible`, `Opacity`,
ordering and the primary radio button. Do not invent lock flags.

`EnsureSinglePrimaryLayer(settings)`: first `IsPrimary` layer, else first `Data` layer, else layer with
`Id == ActiveLayerId`, else first layer; mark exactly that one primary. Primary-layer click sets `IsPrimary` on the
clicked layer and `ActiveLayerId = layer.Id`.
`AppSettings.GetActiveLayer()`: first `IsPrimary`, else `Id == ActiveLayerId`, else last visible, else last.
`GetSourceForLayer(layer)`: preset with `Name == layer.SourceName`, else first preset with identical `Source`, else null.
`GetActiveSource()`: preset named `ActiveSourceName`, else first preset, else default[0].

### 2.3 `LayerRenderPlanner`

Pure functions over `IEnumerable<MapImageLayer>` in list order (top → bottom):

- `GetRasterCandidates(layers)` = layers where `IsVisible && Opacity > 0 && Kind == Raster`.
- `AllowsLowerLayers(layer)` = `Kind == Data || HasTransparency || Opacity < 1.0`.
- `GetLayersToRender(layers)` = walk candidates top→bottom, add each, stop right after the first layer for which `AllowsLowerLayers` is false. (`Data` layers are never candidates, so a `Data` layer returns only rasters below it.) Order: top → bottom.
- `GetTopRasterLayerToRender(layers)` = first of `GetLayersToRender`.
- Tests: two opaque rasters → candidates [top, bottom], render [top]; hidden top → [bottom]; data top + raster bottom → [bottom]; transparent or 0.5-opacity overlay + bottom → [overlay, bottom]; 0-opacity top + bottom → [bottom].
- Reference-image layers go through the same planner filtered by `IsReferenceImage`, then reversed (bottom→top) before drawing.

### 2.4 Tile stack refresh and settings

`LoadMapSourcesAsync` / `RefreshRenderedLayerFromStack`: for each layer from `GetLayersToRender(ImageLayers)`: skip
reference images; resolve preset via `GetSourceForLayer` (clone snapshot); create `TileService`; `ParseUrlTemplate(source.Source)`;
`ApplySourceOptions(source.MapMaxZoom, source.ImageMaxZoom, source.NoTileEtags, source.NoTileMd5s)`;
`InitializeSourceAsync(token)`; for unknown non-Bing sources `ResolveAutoMaxZoomAsync(center)` and write the result
back to preset `ImageMaxZoom`. Failed layers are skipped (logged). Stop after the first layer that does not
`AllowsLowerLayers`. Old `TileService`s are disposed, attributions and settings saved, a render is scheduled.

`settings.json` fields involved: `ImageLayers`, `TileSources`, `ActiveLayerId`, `ActiveSourceName`, `MapMaxZoom`,
`TilePerformanceMode` (`MemorySaver`/`Responsive`, default `Responsive`), `TileCacheMaxAgeDays` (1..3650, default 30),
`ShowDownloadedArea` (default true), `ThemeId`, `LanguageId`. JSON is default PascalCase (no naming policy).

### 2.5 `MapDataLayerSelectionService`

- `SelectPrimaryDataLayer(document, mapLayers)`: pick the first map layer with `Kind == Data && IsPrimary`, else first with `Kind == Data`. Match it to a document `MapDataLayer` by full path of `DataPath` vs `SourcePath` (ordinal case-sensitive on macOS, case-insensitive on Windows; blank paths never match), else trimmed name (CI), else `document.DataLayers[0]`. No `Data` map layer → first document data layer. Sets `document.ActiveDataLayer = dataLayer` (copies Name/SourcePath/SourceFormat to document metadata) and returns it; `null` only if the document has no data layers.
- `FindMapLayer(dataLayer, mapLayers)`: among `Data` layers, first by matching path, else matching name, else first.
- Tests: primary `Data` layer with the same file name in a different folder routes new features, paste and draft lines to the path-matched dataset; name match is CI; primary raster or unmatched data layer falls back to the first document data layer deterministically; selecting a layer updates save metadata (`document.Name/SourcePath/SourceFormat`).

### 2.6 `LayerService` (legacy `layers.json`)

Old "Layers" dialog storage: plain JSON string array (`["url-or-spec", ...]`) at `<DataDirectory>/layers.json`, read
with fallback to `<app base dir>/layers.json`; written atomically with 2-space indent; failures logged, empty
list/`false` returned. Unrelated to `ImageLayers`; keep for file compatibility or drop with the legacy dialog, but do
not merge with the image-layer stack.

### 2.7 Port notes (layers)

- `MapImageLayer`, `MapDataLayer`, `MapDocument`, `LayerRenderPlanner`, `MapDataLayerSelectionService` are pure logic → Swift (`WOSMCore`), `Codable` mirroring PascalCase `settings.json` keys (`ImageLayers`, `IsPrimary`, …). Only `theme.json` is camelCase.
- Path comparison on macOS: ordinal (case-sensitive) as in the non-Windows branch.
- `GeoPoint(longitude, latitude)` order — do not swap when porting.

---

## 3. Vector rendering

### 3.1 Pipeline and view element

`VectorLayerElement` → `VectorRenderPlanner.Create` → `VectorRenderPalette.Create(theme resources)` →
`VectorLayerRenderer.Render` (areas → lines by depth → points → hovered → labels → selection → vertex handles).

- `VectorLayerElement` constants: `RenderOverscanPixels = 768`, `PanRebaseThreshold = 384` (0.5×overscan), `CoordinateTolerance = 1e-12`, `PixelTolerance = 0.5`.
- Full redraw required when: document reference, `documentRevision` or `visualStateRevision` changes; display transform reference changes; hovered feature or hovered vertex (feature + part + point index) changes; centre lat/lon changes by `>= 1e-12`; zoom changes; viewport size changes by `>= 0.5`; pan offset since last draw exceeds 384 px on either axis. Otherwise a small pan only updates a translate transform (`pan - drawPan`, identity if both components within 0.5 px) and keeps the cached drawing. Tests: 120 px pan does not redraw; latitude change of 0.0001° does; document revision change does.
- Projection: `displayPoint = displayTransform.DocumentToDisplay(point)` (identity by default); `(px, py) = LatLonToPixelXY(lat, lon, zoom)`; `screen = (vw/2 + px - centerPx + panX, vh/2 + py - centerPy + panY)`. `LatLonToPixelXY`: `world = 256 * 2^zoom`, `lat = clamp(lat, ±85.05112878)` rad, `px = (lon + 180)/360 * world`, `py = (1 - ln(tan(lat) + 1/cos(lat))/π)/2 * world`.
- Redraw queries features in the viewport expanded by 768 px on every side (top-left and bottom-right screen corners inverted through the projection).
- Downloaded-area overlay (`ShowDownloadedArea` setting): if the active data layer has valid `DownloadBounds`, hatch everything **outside** the bounds polygon with diagonal lines in `Theme.DownloadedAreaBrush` at 0.45 opacity (1 px lines, spacing 14 px, +45°) and stroke the bounds outline with the same brush at 2 px, round joins. Polygon: 24 segments per edge, east along the north edge, south along the east edge, west along the south edge, north along the west edge.

### 3.2 Render planner (`VectorRenderPlanner`)

- Budgets: `DefaultFeatureBudget = 12_000`, `DefaultCoordinateBudget = 220_000`, `DefaultPlanningScanBudget = 80_000`.
- `Create(document, viewport, …)`: features = `document.QueryFeatures(viewport)` (data layers in order; layers with `IsVisible == false` or `Opacity <= 0` contribute nothing; uses per-layer spatial index — see the data-layer spec). `Create(features, viewport, …)` has no scan budget.
- Per feature in order: if `scanned >= planningScanBudget` → `BudgetOmittedCount++` and stop scanning; `IsHidden` → `HiddenCount++`; valid viewport and bounds not intersecting → `OutsideViewportCount++`; `n = CoordinateCount`; if `visible.Count >= featureBudget || coordinates + n > coordinateBudget` → `BudgetOmittedCount++` (continue; coordinates not added); else add and `coordinates += n`.
- Returns `VectorRenderPlan(Features, HiddenCount, OutsideViewportCount, BudgetOmittedCount, CoordinateCount)`. A single feature larger than the coordinate budget is omitted; a long road whose bounds intersect the viewport is kept. Features from separate visible data layers are returned in layer order; hidden data layers skipped.
- The planner is **zoom-independent** (no per-zoom filtering or geometry generalization): it sees only a `GeoBounds` derived from the 768 px overscan. Zoom enters rendering only through the labels' minimum-zoom gates (§3.7), the point/line/area pixel sizes, and the tile grid/scale (§1.13). Do not add zoom-dependent thinning for parity.
- Spatial index tests: grid cell size shrinks for dense local data (`< 0.05°` for 4096 points in 0.064°); no duplicates for multi-cell features; query on 100×100 grid in a 0.0091° box → 100; `GetFitZoom` on `GeoBounds(103.8, 1.3, 103.9, 1.4)` in 800×600 gives zoom 10..14.

### 3.3 Feature classification (`VectorFeatureStyler.GetStyle`)

Decision order: (1) `Point` → point classifier; (2) `Polygon` and area classifier matches → area style; (3) `highway`
→ polygon with `area=yes` → `BuiltArea` area, else line via `GetHighwayKind`; (4) `waterway` → `Waterway` line; (5)
active `railway` (not `abandoned|razed|dismantled|proposed|construction`) → `Rail` line; (6) `boundary` → `Boundary`
line; (7) polygon → `GenericArea`, else `GenericLine`. Attribute lookup: exact key first, then CI scan; values
normalized `trim().lower()`.

Line modifiers: `bridge`, `tunnel`, `ford` enabled when present, non-blank and not `no|false|0`; `embankment` or
`man_made=embankment`; `cutting` or `man_made=cutting`.

Area classifier order: **Water** (`natural=water|bay|strait`; `waterway=riverbank|dock`; `landuse=reservoir|basin`;
`reservoir=yes`) → **Building** (any `building`) → **Park** (`leisure=park|garden|playground|pitch|recreation_ground|nature_reserve`;
`landuse=village_green|grass|recreation_ground`; `boundary=national_park`) → **Forest** (`natural=wood|forest|scrub|heath`;
`landuse=forest`; `leaf_type=broadleaved|needleleaved|mixed`) → **Farmland** (`landuse=farmland|farmyard|meadow|orchard|vineyard|plant_nursery`;
`natural=grassland`) → **BuiltArea** (`landuse=residential|commercial|industrial|retail|construction|brownfield|garages`;
`amenity=parking|school|university|hospital`).

Highway kinds: `motorway|motorway_link`→Motorway; `trunk|trunk_link`→TrunkRoad; `primary|primary_link`→PrimaryRoad;
`secondary|secondary_link`→SecondaryRoad; `tertiary|tertiary_link`→TertiaryRoad; `unclassified`→UnclassifiedRoad;
`residential`→ResidentialRoad; `living_street`→LivingStreetRoad; `service`→ServiceRoad; `track`→TrackRoad;
`footway|path|cycleway|bridleway|steps|pedestrian`→Path; anything else (`road`, `construction`, …)→LocalRoad.

Point classifier (first match):

| # | Condition | Style kind / symbol |
|---|---|---|
| 1 | `place` | Place / Place |
| 2 | `amenity` | see amenity table |
| 3 | `healthcare` | MedicalPoint / Medical |
| 4 | `emergency` in `ambulance_station|defibrillator|first_aid_kit` → MedicalPoint/Medical, else SafetyPoint/Emergency | |
| 5 | `shop` | ShopPoint / Shop |
| 6 | `tourism` | `hotel|motel|hostel|guest_house|apartment`→HotelPoint/Hotel; `information`→TourismPoint/Information; `museum|gallery|artwork`→TourismPoint/Culture; `camp_site|camp_pitch`→TourismPoint/Camp; `viewpoint`→TourismPoint/Viewpoint; `picnic_site|wilderness_hut|alpine_hut`→TourismPoint/Shelter; else TourismPoint/Tourism |
| 7 | `highway` | `bus_stop`→TransitPoint/Transit; `traffic_signals`→Poi/TrafficSignal; `crossing|traffic_signals|stop|give_way|turning_circle|mini_roundabout|milestone`→Poi/Barrier |
| 8 | `public_transport` in `station|platform|stop_position` | TransitPoint / Transit |
| 9 | `railway` in `station|halt|tram_stop` | TransitPoint / Train |
| 10 | `aeroway` | TransitPoint / Air |
| 11 | `aerialway` | TransitPoint / Transit |
| 12 | `leisure` | `pitch|sports_centre|stadium|track`→TourismPoint/Sports; else TourismPoint/Recreation |
| 13 | `sport`, `golf`, `climbing` | TourismPoint / Sports |
| 14 | `playground`, `attraction` | TourismPoint / Recreation |
| 15 | `historic` | TourismPoint / Culture |
| 16 | `office` | `government|administrative|diplomatic|embassy|consulate`→BankPoint/Bank; else Poi/Office |
| 17 | `craft` | Poi / Craft |
| 18 | `natural` | `water|bay|spring|hot_spring|geyser`→TourismPoint/Water; else Poi/Nature |
| 19 | `waterway` | TourismPoint / Water |
| 20 | `power` | Poi / Power |
| 21 | `barrier` | Poi / Barrier |
| 22 | `man_made` | `lighthouse`→Lighthouse; `water_tower`→WaterTower; `windmill|wind_turbine`→WindTurbine; `works|factory|industrial|chimney|crane|kiln|silo|storage_tank|wastewater_plant|water_works`→Industrial; else Utility |
| 23 | `building` | `house|detached|apartments|residential|bungalow|dormitory|hotel|cabin`→Poi/Home; else Poi/Industrial |
| 24 | `military` | SafetyPoint / Safety |
| 25 | `seamark` or `seamark:type` | TourismPoint / Water |
| 26 | any of `public_transport`, `entrance`, `advertising`, `club` | Poi / Circle |
| 27 | fallback | GenericPoint / Circle |

Amenity table: `restaurant|cafe|fast_food|food_court|bar|pub|biergarten|ice_cream`→FoodPoint/Food;
`bicycle_parking`→ParkingPoint/BikeParking; `parking|parking_space|motorcycle_parking`→ParkingPoint/Parking;
`bench`→Poi/Bench; `shelter`→Poi/Shelter; `drinking_water|fountain`→Poi/DrinkingWater;
`recycling|waste_basket|waste_disposal|waste_transfer_station|sanitary_dump_station`→Poi/Recycling;
`hospital|clinic|doctors|dentist|pharmacy|veterinary`→MedicalPoint/Medical; `library`→EducationPoint/Library;
`school|university|college|kindergarten`→EducationPoint/Education; `bus_station|ferry_terminal|taxi`→TransitPoint/Transit;
`charging_station`→FuelPoint/ChargingStation; `fuel`→FuelPoint/Fuel; `fire_station`→SafetyPoint/FireStation;
`bank|atm|bureau_de_change`→BankPoint/Bank; `toilets|shower`→ToiletPoint/Toilet; `police|ranger_station`→SafetyPoint/Safety;
`post_office|post_box`→PostPoint/Post; `place_of_worship|grave_yard|crematorium`→TourismPoint/Religion;
`arts_centre|cinema|theatre|casino|social_centre|community_centre|events_venue`→TourismPoint/Recreation;
`townhall|courthouse|embassy|public_bookcase|marketplace`→TourismPoint/Culture; else Poi/Circle.

Area order (`LayerOrder`): GenericArea 10, Farmland 20, Forest 25, Park 30, BuiltArea 35, Water 40, Building 50.
Line order: GenericLine 100, Boundary 110, Waterway 115, Rail 120, Path 125, TrackRoad 128, ServiceRoad 130,
ResidentialRoad 132, LivingStreetRoad 134, UnclassifiedRoad 136, LocalRoad 138, TertiaryRoad 140, SecondaryRoad 145,
PrimaryRoad 150, TrunkRoad 155, Motorway 160. Point order: GenericPoint 200, Poi 210, all specific POIs and
TourismPoint 211, Place 220. Sorting by `LayerOrder` is stable.

### 3.4 Palette, resource tokens and drawing rules (`VectorRenderPalette`)

Resources read: `Theme.TextBrush`, `Theme.BorderBrush`, `Theme.SurfaceBrush`, `Theme.AccentBrush`, `Theme.SelectionBrush`,
`Theme.MapBackgroundBrush`, `Theme.Map.BuildingStrokeBrush`, `Theme.Map.WaterwayStrokeBrush`, and per style
`Theme.Map.<Name>{FillBrush,StrokeBrush,StrokeThickness,CasingBrush,CasingThickness,DashArray,Radius}` (fallbacks below).

| Item | Definition |
|---|---|
| Area fill | fill brush at opacity **0.28** for `Building`, `BuiltArea`, `GenericArea` ("outline areas"); **0.38** otherwise |
| Area stroke | stroke brush @ 0.72; thickness `max(theme strokeWidth, 2.4 outline area else 1.3)`; omitted if thickness ≤ 0 |
| Line stroke pen | stroke brush @ 0.72; theme thickness; theme `dashArray` |
| Line casing pen | casing brush @ 0.34; theme `casingWidth`; created **only when `casingWidth > strokeWidth`**; never dashed |
| Point style | fill brush, stroke brush, optional pen (thickness > 0), radius `max(1.0, theme radius)` |
| Label text / background / border | `Theme.TextBrush`; `Theme.SurfaceBrush` @ 0.92; `Theme.BorderBrush` 1.0 px |
| Selection stroke / fill / pen | `Theme.AccentBrush`; `Theme.SelectionBrush` @ 0.35; accent 2.0 px |
| Hover fill / pen / wide pen | `Theme.SelectionBrush` @ 0.18; accent @ 0.95 2.0 px; accent @ 0.55 8.0 px |
| Vertex handle selected pen | accent 1.6 px |
| Bridge / tunnel / ford / terrain-mark brushes | accent @ 0.9 / `BuildingStrokeBrush` @ 0.9 (fallback text) / `WaterwayStrokeBrush` @ 0.9 (fallback text) / `BorderBrush` @ 0.85 |

Default theme map styles (`ThemeMapStyle.CreateLightDefault` / `CreateDarkDefault`), all `#RRGGBB`:

| Style | Light (fill / stroke / width) | Dark (fill / stroke / width) |
|---|---|---|
| GenericArea | `#E6E8EB` / `#AAB3BC` / 0.8 | `#343A42` / `#69717A` / 0.8 |
| Water | `#AAD3DF` / `#72B4C7` / 0.9 | `#264F67` / `#5DA7C8` / 0.9 |
| Farmland | `#EEF0D5` / `#C7C9AE` / 0.8 | `#4C4930` / `#8B8754` / 0.8 |
| Forest | `#ADD19E` / `#7FA36E` / 0.8 | `#1F3F2C` / `#4D8B58` / 0.8 |
| Park | `#C8FACC` / `#83B36A` / 0.8 | `#284B32` / `#62A36A` / 0.8 |
| BuiltArea | `#E0DFDF` / `#B9B9B9` / 0.8 | `#3A3A38` / `#62625D` / 0.8 |
| Building | `#D9D0C9` / `#B5A99F` / 0.9 | `#6B5540` / `#B08A62` / 0.9 |

| Line (stroke / casing / strokeWidth / casingWidth / dash) | Light | Dark |
|---|---|---|
| GenericLine | `#6F7A86` / `#6F7A86` / 1.2 / 1.2 / – | `#CBD5E1` / `#CBD5E1` / 1.2 / 1.2 / – |
| Boundary | `#8C78A8` / `#8C78A8` / 1.2 / 1.2 / [6,4] | `#C3A7FF` / `#C3A7FF` / 1.2 / 1.2 / [6,4] |
| Waterway | `#5BA7C8` / `#5BA7C8` / 1.6 / 1.6 / – | `#66C2FF` / `#66C2FF` / 1.6 / 1.6 / – |
| Rail | `#777777` / `#FFFFFF` / 1.4 / 3.2 / [8,3] | `#C9CDD2` / `#1B1E22` / 1.4 / 3.2 / [8,3] |
| Path | `#D27C5D` / `#D27C5D` / 1.3 / 1.3 / [4,3] | `#F0A070` / `#F0A070` / 1.3 / 1.3 / [4,3] |
| TrackRoad | `#A98B6C` / `#D2C0AD` / 0.9 / 1.6 / [6,4] | `#B09A7F` / `#5A4A3A` / 0.9 / 1.6 / [6,4] |
| ServiceRoad | `#FFFFFF` / `#D0D6DD` / 1.0 / 2.2 / – | `#E8EBEE` / `#5C646C` / 1.0 / 2.2 / – |
| ResidentialRoad | `#F7F7F7` / `#C8CDD2` / 1.8 / 3.4 / – | `#EDEDED` / `#60666D` / 1.8 / 3.4 / – |
| LivingStreetRoad | `#F8F5F0` / `#C7C0B8` / 1.8 / 3.2 / – | `#E9E3DC` / `#6B615A` / 1.8 / 3.2 / – |
| UnclassifiedRoad | `#F1E9DF` / `#BDB4A8` / 2.0 / 3.4 / – | `#E2DDD4` / `#6D655C` / 2.0 / 3.4 / – |
| LocalRoad | `#FFFFFF` / `#B8B8B8` / 2.2 / 4.0 / – | `#EDEDED` / `#60666D` / 2.2 / 4.0 / – |
| TertiaryRoad | `#F8F7D8` / `#8F9B2A` / 2.6 / 4.4 / – | `#F0E1A6` / `#84743D` / 2.6 / 4.4 / – |
| SecondaryRoad | `#F7FABF` / `#707D05` / 3.0 / 5.0 / – | `#F2D46B` / `#7A6943` / 3.0 / 5.0 / – |
| PrimaryRoad | `#FCD6A4` / `#A06B00` / 3.4 / 5.6 / – | `#F3A65E` / `#815837` / 3.4 / 5.6 / – |
| TrunkRoad | `#F0B8C0` / `#B44D72` / 3.8 / 6.2 / – | `#FF99A8` / `#8F515E` / 3.8 / 6.2 / – |
| Motorway | `#E892A2` / `#DC2A67` / 4.2 / 6.8 / – | `#FF7F92` / `#894654` / 4.2 / 6.8 / – |

| Point (fill / stroke / radius / strokeWidth) | Light | Dark |
|---|---|---|
| GenericPoint | `#FFFFFF` / `#4A5562` / 3.5 / 1.0 | `#1B1E22` / `#E5E7EB` / 3.5 / 1.0 |
| Poi | `#FFFFFF` / `#4A5562` / 4.0 / 1.0 | `#1B1E22` / `#E5E7EB` / 4.0 / 1.0 |
| FoodPoint | `#FFF3BF` / `#8C5A00` / 5.0 / 1.0 | `#4B3B12` / `#FFD43B` / 5.0 / 1.0 |
| ParkingPoint | `#DEEFFF` / `#246BA7` / 5.0 / 1.0 | `#16324A` / `#74C0FC` / 5.0 / 1.0 |
| MedicalPoint | `#FFE3E3` / `#C92A2A` / 5.0 / 1.0 | `#4A1D1D` / `#FF8787` / 5.0 / 1.0 |
| EducationPoint | `#FFFFE5` / `#736C1D` / 5.0 / 1.0 | `#47451A` / `#FFF3BF` / 5.0 / 1.0 |
| TransitPoint | `#E7F5FF` / `#1864AB` / 5.0 / 1.0 | `#12324A` / `#66D9E8` / 5.0 / 1.0 |
| FuelPoint | `#FFF4CC` / `#B26A00` / 5.0 / 1.0 | `#4B3B12` / `#FFD43B` / 5.0 / 1.0 |
| BankPoint | `#E8F0FF` / `#4263EB` / 5.0 / 1.0 | `#1B2D4A` / `#74C0FC` / 5.0 / 1.0 |
| ToiletPoint | `#F1F3F5` / `#495057` / 5.0 / 1.0 | `#2A2D31` / `#ADB5BD` / 5.0 / 1.0 |
| SafetyPoint | `#FFE3E3` / `#D9480F` / 5.0 / 1.0 | `#4A1D1D` / `#FF8787` / 5.0 / 1.0 |
| PostPoint | `#FFF0F6` / `#C2255C` / 5.0 / 1.0 | `#3F1730` / `#F783AC` / 5.0 / 1.0 |
| HotelPoint | `#F3E8FF` / `#7048E8` / 5.0 / 1.0 | `#2D1632` / `#E599F7` / 5.0 / 1.0 |
| ShopPoint | `#FFE8F0` / `#A61E4D` / 5.0 / 1.0 | `#4A1F32` / `#F783AC` / 5.0 / 1.0 |
| TourismPoint | `#F3E8FF` / `#660033` / 5.0 / 1.0 | `#2D1632` / `#E599F7` / 5.0 / 1.0 |
| Place | `#3B4148` / `#FFFFFF` / 4.5 / 1.4 | `#F4F6F8` / `#1B1E22` / 4.5 / 1.4 |

Fallbacks without resources (tests): GenericArea fill `Theme.MapBackgroundBrush`, stroke `BorderBrush`; GenericLine
stroke/casing `TextBrush`, 1.2/1.2; GenericPoint fill `SurfaceBrush`, stroke `TextBrush`, 3.5/1.0; road widths strictly
service < residential < secondary < primary < motorway with casings; area fill opacities 0.28 / 0.38. Unknown kinds
fall back to the Generic style of the category. WPF `DashStyle` dash values and offset are **multiples of pen
thickness** — multiply by thickness when porting to CoreGraphics.

### 3.5 Drawing order and effects (`VectorLayerRenderer`)

Styled features sorted by `LayerOrder` (stable). Geometry is polylines: intermediate vertices within 0.8 px
(`0.8² = 0.64` squared) of the last emitted point are dropped (final vertex always kept); parts with `< 3` points
(areas) or `< 2` points (lines) are skipped. No smoothing. Fill rule is WPF `StreamGeometry` default, **even-odd**.
WPF default pen caps/joins are flat/miter (CGContext defaults match).

1. **Areas** (by order 10..50): fill + stroke per part (closed).
2. **Line groups** in depth order `Tunnel` → `Surface` → `Bridge` (`Bridge`/`Tunnel` modifiers). Per group:
   a. *Structure underlay* (bridges/tunnels): solid pen — bridge `BridgeBrush`, width `stroke + 4.0`; tunnel `TunnelBrush`, width `stroke + 5.0`.
   b. *Casing pass*: every feature's casing pen (skip null).
   c. *Stroke pass*: every feature's stroke pen (skip null).
   d. *Ford overlay*: `Ford` features — `FordBrush`, 2.0 px, dashes `[9, 9]`, offset `9` (thickness units).
   e. *Terrain marks*: `Embankment`/`Cutting` features — 1.0 px `TerrainMarkBrush`; perpendicular ticks length 4.5 px every 12 px along the line (first at 6 px, phase carried across segment joins), starting at `edgeOffset = max(stroke thickness, casing thickness) / 2` from the centreline; embankment to the right (`+(-ty, tx)`), cutting to the left.
3. **Points** (order 200..220): draw each point's symbol (§3.6).
4. **Hovered feature** (not hidden, not the selection): point → circle radius 7.0 (`HoverFill`, `HoverPen`); line ≥2 pts → `HoverWidePen` open; polygon ≥3 pts → closed.
5. **Labels** (§3.7).
6. **Selection overlay** for `IsSelected` features: area → `SelectionFill` + `SelectionPen` (2 px) closed; line → accent pen width `max(strokeThickness + 3.0, 4.0)`, not dashed, open; point → circle radius 6.0 with `SelectionFill` + `SelectionPen`.
7. **Vertex handles** for selected non-point features only: radius 4.5 px, fill `SelectionFill`, pen `VertexHandleSelectedPen`; closed ring (`count > 2 && first == last`) draws `count - 1` handles. The hovered vertex draws at radius 6.5 with `HoverFill` + `HoverPen`.

### 3.6 Point symbols (`VectorPointSymbolRenderer`)

Base: filled circle radius `r` with the point style's stroke pen; `Circle` draws only this. Other symbols draw an icon
in the style's stroke brush (fallback black), pen width `max(0.8, r * 0.18)`. Coordinates are **normalized to the
radius** (multiply by `r`, add centre; in CoreGraphics: `translate(cx, cy); scale(r, r)` and
`lineWidth = max(0.8, r*0.18)/r`). "filled" fills with the stroke brush; "stroked" uses the icon pen; unmarked
primitives are stroked lines. Rect tuples are `(x, y, width, height)`; y is down (negative = up).

| Symbol | Primitives (normalized) |
|---|---|
| Place | stroked circle r 0.42 |
| Food | lines (-0.22,-0.45)→(-0.22,0.45), (0.18,-0.45)→(0.18,0.45), (-0.38,-0.25)→(-0.06,-0.25) |
| Parking | polyline (-0.28,0.45)→(-0.28,-0.45)→(0.2,-0.45)→(0.2,0)→(-0.28,0) |
| BikeParking | stroked circles (±0.3,0.2) r 0.18; lines (-0.3,0.2)→(-0.04,-0.2)→(0.3,0.2); (-0.3,0.2)→(0.08,0.2)→(-0.18,-0.28) |
| Medical | cross (-0.45,0)→(0.45,0), (0,-0.45)→(0,0.45) |
| Education | filled quad (-0.5,-0.08),(0,-0.42),(0.5,-0.08),(0,0.18); line (-0.3,0.34)→(0.3,0.34) |
| Library | line (0,-0.38)→(0,0.38); stroked quads [(-0.42,-0.3),(-0.08,-0.22),(-0.08,0.34),(-0.42,0.24)] and [(0.08,-0.22),(0.42,-0.3),(0.42,0.24),(0.08,0.34)] |
| Transit | stroked rect (-0.46,-0.3, 0.92, 0.58); filled dots (±0.25,0.34) r 0.1 |
| Train | stroked rounded rect (-0.34,-0.42, 0.68, 0.68, r 0.12); filled rects (-0.22,-0.28, 0.16, 0.18), (0.06,-0.28, 0.16, 0.18); line (-0.22,0.08)→(0.22,0.08); lines (-0.2,0.3)→(-0.36,0.48), (0.2,0.3)→(0.36,0.48) |
| Fuel | stroked rect (-0.32,-0.38, 0.46, 0.72); polyline (0.14,-0.2)→(0.32,-0.34)→(0.32,0.12); filled rect (-0.22,-0.2, 0.14, 0.2) |
| ChargingStation | stroked rounded rect (-0.34,-0.38, 0.68, 0.76, r 0.08); filled bolt (0.08,-0.24),(-0.16,0.06),(-0.02,0.06),(-0.1,0.28),(0.17,-0.04),(0.02,-0.04) |
| Bank | filled+stroked roof (-0.5,-0.16),(0,-0.48),(0.5,-0.16); stroked rect (-0.44,-0.08, 0.88, 0.42); columns x=-0.22,0,0.22 y -0.08..0.34 |
| Toilet | stroked ellipses (±0.16,-0.12) rx 0.12 ry 0.18; lines (-0.28,0.2)→(-0.06,-0.02), (0.28,0.2)→(0.06,-0.02), (-0.12,0.12)→(0.12,0.12) |
| Safety | filled+stroked shield (0,-0.48),(0.34,-0.26),(0.28,0.26),(0,0.48),(-0.28,0.26),(-0.34,-0.26) |
| FireStation | filled flame (0.08,-0.5),(0.02,-0.2),(0.28,-0.3),(0.18,-0.04),(0.42,0.12),(0.3,0.42),(0,0.5),(-0.32,0.34),(-0.38,0.06),(-0.16,-0.18),(-0.12,0.08) |
| Post | stroked rect (-0.46,-0.26, 0.92, 0.52); lines (-0.46,-0.26)→(0,0.04), (0.46,-0.26)→(0,0.04), (-0.46,0.26)→(-0.04,-0.02), (0.46,0.26)→(0.04,-0.02) |
| Hotel | stroked rect (-0.46,-0.2, 0.92, 0.46); filled rects (-0.36,-0.06, 0.22, 0.12), (-0.08,-0.12, 0.28, 0.18); line (-0.46,0.26)→(0.46,0.26) |
| Shop | stroked rect (-0.34,-0.12, 0.68, 0.56); lines (-0.2,-0.12)→(-0.08,-0.38), (0.08,-0.38)→(0.2,-0.12); filled dot (0,0) r 0.08 |
| Tourism | filled diamond (0,-0.5),(0.42,0),(0,0.5),(-0.42,0); line (-0.18,0)→(0.18,0) |
| Information | stroked circle r 0.42; filled dot (0,-0.2) r 0.045; line (0,-0.04)→(0,0.24) |
| Viewpoint | stroked ellipses (±0.2,0) rx 0.22 ry 0.28; lines (-0.42,-0.2)→(-0.5,-0.34), (0.42,-0.2)→(0.5,-0.34), (-0.08,0)→(0.08,0) |
| Camp | stroked triangle (-0.46,0.34),(0,-0.42),(0.46,0.34); polyline (0,0.34)→(0.08,0.02)→(0.28,0.34); line (-0.48,0.4)→(0.48,0.4) |
| Recreation | filled 10-pt star (0,-0.48),(0.14,-0.14),(0.5,-0.12),(0.22,0.1),(0.32,0.45),(0,0.25),(-0.32,0.45),(-0.22,0.1),(-0.5,-0.12),(-0.14,-0.14) |
| Nature | filled tree (0,-0.5),(0.4,0.1),(0.14,0.1),(0.34,0.42),(-0.34,0.42),(-0.14,0.1),(-0.4,0.1); line (0,0.08)→(0,0.5) |
| Culture | filled+stroked pediment (-0.46,-0.14),(0,-0.48),(0.46,-0.14); line (-0.38,0.36)→(0.38,0.36); columns x=-0.24,0,0.24 y -0.08..0.32 |
| Office | stroked rect (-0.42,-0.12, 0.84, 0.52); polyline (-0.18,-0.12)→(-0.18,-0.3)→(0.18,-0.3)→(0.18,-0.12) |
| Craft | lines (-0.36,0.36)→(0.34,-0.34), (-0.42,0.2)→(-0.2,0.42); stroked circle (0.28,-0.28) r 0.15 |
| Emergency | filled triangle (0,-0.48),(0.42,0.26),(-0.42,0.26); line (0,-0.24)→(0,0.08); filled dot (0,0.25) r 0.06 |
| Utility | stroked circle r 0.32; filled dot r 0.1; 8 radial ticks r 0.36→0.5 |
| Power | filled bolt (0.02,-0.5),(-0.3,0.04),(-0.04,0.04),(-0.16,0.5),(0.34,-0.14),(0.08,-0.14) |
| Recycling | edges (0,-0.4)→(0.36,0.22)→(-0.36,0.22)→(0,-0.4); at each vertex `v` two arrowhead lines `v → v - d*0.16 ± n*0.08`, `d = normalize(v - nextVertex)`, `n = (-d.y, d.x)` |
| Water | waves at y = -0.18, 0.1, 0.38: `(-0.46,y) qc(-0.23,y-0.18) → (0,y) qc(0.23,y+0.18) → (0.46,y)` |
| DrinkingWater | polyline (-0.38,-0.26)→(0.18,-0.26)→(0.18,-0.04)→(0.34,-0.04); filled droplet (0.18,0.02),(0.36,0.24),(0.34,0.38),(0.18,0.44),(0.02,0.38),(0,0.24) |
| Bench | lines (-0.38,-0.12)→(0.38,-0.12), (-0.38,0.04)→(0.38,0.04), (-0.3,-0.28)→(-0.3,0.04), (0.3,-0.28)→(0.3,0.04), (-0.26,0.04)→(-0.36,0.38), (0.26,0.04)→(0.36,0.38) |
| Shelter | stroked triangle (-0.46,0.34),(0,-0.4),(0.46,0.34); line (0,0.34)→(0,0.04) |
| TrafficSignal | stroked rounded rect (-0.22,-0.42, 0.44, 0.84, r 0.12); filled dots (0,-0.24),(0,0),(0,0.24) r 0.07 |
| Barrier | stroked rect (-0.48,-0.2, 0.96, 0.4); filled rects (-0.32,-0.16, 0.18, 0.32), (0.14,-0.16, 0.18, 0.32) |
| Air | lines (0,-0.5)→(0,0.48), (-0.5,0.02)→(0.5,0.02), (-0.24,0.36)→(0.24,0.36) |
| Religion | lines (0,-0.48)→(0,0.42), (-0.32,-0.16)→(0.32,-0.16), (-0.2,0.42)→(0.2,0.42) |
| Industrial | filled+stroked (-0.48,0.36),(-0.48,-0.04),(-0.2,-0.2),(-0.2,-0.04),(0.08,-0.2),(0.08,-0.04),(0.42,-0.04),(0.42,0.36); chimney line (0.26,-0.04)→(0.26,-0.42) |
| Home | filled+stroked (-0.46,-0.02),(0,-0.44),(0.46,-0.02),(0.34,-0.02),(0.34,0.42),(-0.34,0.42),(-0.34,-0.02) |
| Sports | stroked circles r 0.42 and r 0.14; 5 spokes from centre at -90° + i·72° to r 0.3 |
| WindTurbine | hub (0,-0.12); tower hub→(0,0.46); filled dot at hub r 0.07; 3 blades at -90° + i·120°, length 0.4 |
| Lighthouse | stroked trapezoid (-0.2,0.42),(-0.12,-0.18),(0.12,-0.18),(0.2,0.42); stroked rect (-0.2,-0.34, 0.4, 0.16); lines (0,-0.5)→(0,-0.38), (-0.48,-0.32)→(-0.24,-0.24), (0.48,-0.32)→(0.24,-0.24) |
| WaterTower | stroked rect (-0.34,-0.36, 0.68, 0.3); lines (-0.25,-0.06)→(-0.38,0.42), (0.25,-0.06)→(0.38,0.42), (-0.34,0.2)→(0.34,0.2), (-0.4,0.42)→(0.4,0.42) |

### 3.7 Labels (`MapFeatureLabeler` + `VectorLabelRenderer`)

`MapFeatureLabeler.GetLabels(feature)` — at most 2, in order:

1. **Name**: first non-blank trimmed value among `name`, `name:zh`, `name:zh-Hans`, `name:en`, `official_name`, `short_name`, `brand`, `operator`, `alt_name`, `loc_name`, then any key starting `name:` (CI) with a 2–12 char suffix of ASCII letters/digits/`-`/`_`; exact key first, then CI scan.
2. **Ref** (roads only: feature has a `highway` key): first non-blank among `ref`, `int_ref`, `nat_ref`, `national_ref`, `reg_ref`, `regional_ref`, `prov_ref`, `province_ref`, `county_ref`, `local_ref`, `route_ref`, `unsigned_ref`, `destination:ref`, `ref:CN:national`, `ref:CN:provincial`, `ref:CN:county`, `ref:cn:national`, `ref:cn:provincial`, `ref:cn:county`; skipped when equal (CI) to the name.

Rules: hidden features skipped. Zoom gates: Point ≥ **10**, LineString ≥ **11**, Polygon ≥ **11**. Anchor: point →
first point; polygon → `Bounds.Center`; line → midpoint (half the cumulative screen-polyline length) of the longest
part by projected length (ties → first part). Two labels: `labels[0]` (name) at vertical offset **-12** with extra
horizontal padding 1; `labels[1]` (ref) at **+12**. One label: Point **-14**, LineString **-10**, Polygon **-4**.
Font = theme `Theme.FontFamily` (fallback system message font); ref = SemiBold 11 pt, name = Normal 12 pt. Width =
ceil(width incl. trailing whitespace), height = ceil(height); `x = anchor.x - width/2`, `y = anchor.y - height/2 +
verticalOffset`. Name: plain text. Ref: rounded-rect shield radius 3, paddingX = 6 (+1 when two labels), paddingY = 2,
fill surface @ 0.92, border 1 px, text centred. Text normalization: trim; ref splits on `;`/`,`, drops empties, joins
with `/`; anything longer than 48 chars is truncated to 45 chars + `"..."`; blank text not drawn. There is **no text
halo/outline** on name labels (plain text fill only); the ref shield is the only label background. Labels are not
collision-avoided or deduplicated (every labelled feature in the plan draws).

### 3.8 Interaction overlays

All overlay elements are non-hit-testable, store state in geographic coordinates so previews stay attached while
panning/zooming, and repaint only themselves on pointer moves. `OverlayPens` derives from `Theme.AccentBrush`
(fallback system highlight) and `Theme.SurfaceBrush` (fallback window), rebuilt only when the accent brush instance changes:

| Pen/brush | Value |
|---|---|
| Solid / Dashed / Thin | accent 2.0 px / accent @ 0.9, 1.5 px, dashes [5, 3] / accent @ 0.8, 1.0 px |
| Fill / SurfaceFill | accent @ 0.25 / surface brush |
| Snap indicator Vertex / Segment | hollow circle r 8.0 (Solid) / filled circle r 5.0 (Fill + Solid) |
| Vertex ring (closing anchor hint) | hollow circle r 8.0 (Solid) |

- **DrawPreview** `(AnchorPoint?, PointerPoint, Snap?)`: if an anchor exists and both anchor and `Snap?.Point ?? PointerPoint` are valid → dashed line anchor→target; then snap indicator if `Snap != null`.
- **PenPreview** `(CommittedPath, PendingPath, Anchors, Snap?, ClosingAnchor?)`: committed path Solid; pending path Dashed; per anchor: handle lines centre→handle (`HandleIn`/`HandleOut` when present) Thin, handle dots r 2.5 (`SurfaceFill`, Thin), anchor square 7×7 (`SurfaceFill`, Solid); `ClosingAnchor` → vertex ring; snap indicator last.
- **BuildingPreview** `(FirstCorner, SecondCorner?, PointerPoint?, Rectangle, Snap?)`: `SecondCorner` present → Solid line first→second, and if `Rectangle.Count >= 4` draw the rectangle filled `Fill` + Dashed outline (closed, skipping any duplicated closing point); else `PointerPoint` present → Dashed line first→pointer; then snap indicator.
- **ReferenceImageOverlayElement** `QuadImageRenderItem(Source, Corners[4], Opacity)`: skip opacity ≤ 0 or corners ≠ 4; clamp opacity; draw the image as two texture-mapped triangles: A source `(0,0),(W,0),(0,H)` → `c0,c1,c3`; B source `(W,0),(W,H),(0,H)` → `c1,c2,c3`; high-quality interpolation. Affine source `(o,x,y)` → target `(O,X,Y)`: `sx = x-o`, `sy = y-o`, `det = sx.x*sy.y - sy.x*sx.y`, `tx = X-O`, `ty = Y-O`; `m11 = (tx.x*sy.y - ty.x*sx.y)/det`, `m21 = (sx.x*ty.x - sy.x*tx.x)/det`, `m12 = (tx.y*sy.y - ty.y*sx.y)/det`, `m22 = (sx.x*ty.y - sy.x*tx.y)/det`, `off.x = O.x - o.x*m11 - o.y*m21`, `off.y = O.y - o.x*m12 - o.y*m22`.
- **ReferenceImageAdorner**: selected reference-image layer, visible, 4 valid corners: outline `c0→c1→c2→c3→c0` accent 1.5 px; each corner filled surface circle r 6.0 with accent pen 2.0. Dragging moves `ReferenceCorners` (persisted in settings).

### 3.9 Seasonal animation

`SeasonalAnimationField` (pure logic, injectable RNG). Particle: `X`, `Y`, `Size`, `FallSpeed`, `Drift`, `Phase`
(radians), `Kind`, `Variant` (int, Blessing only). Ranges: size 8..15, speed 35..70 px/s, drift ±8 px/s, phase 0..2π.

- `Configure(width, height, eventKind)`: clamp negatives to 0; event kind changed → clear particles and reset the blessing variant counter; store size; `None` or width/height ≤ 0 → clear and return. `targetCount = clamp((int)(width / 40), 8, 32)`; drop excess tail particles; respawn particles with `X > width || Y > height` starting above the top; spawn new ones starting at a random position inside.
- `Respawn`: randomize size/speed/drift/phase/kind; `X = rand * width`; `Y = startAboveTop ? -size : rand * height`. Kind: 1/5 chance special → Christmas `Snowflake`, ChineseNewYear `Lantern`; otherwise 4/5 → ChineseNewYear `Blessing` (`Variant = counter++`, cycled 0..3 so all four variants appear once ≥4 blessings exist), Christmas `Star`. Christmas particles are only Star/Snowflake; CNY only Blessing/Lantern.
- `Advance(dt)`: no-op for `None`, `dt <= 0` or non-finite. `Y += FallSpeed*dt`, `X += Drift*dt`, `Phase += dt`; respawn above the top when `Y > height + 30` or `X < -30` or `X > width + 30`.

`SeasonalAnimationLayer`: 50 ms timer while loaded and event ≠ None (each tick `Advance(0.05)` + repaint; macOS:
`NSTimer` on the main run loop in common modes or `CVDisplayLink` → main). Brushes: CNY → primary = secondary =
`Theme.SeasonalChineseNewYearAccentBrush`; Christmas → primary `Theme.AccentBrush`, secondary `Theme.SelectionBrush`;
fallback system control text. Pens 1.4 px round caps. Per-particle opacity = `clamp(min(y, height - y) / 40, 0, 1) * 0.55`;
skip ≤ 0.01.

- Star (primary fill): `pulse = 0.82 + 0.18·sin(2·Phase)`; `rx = Size·pulse`; `ry = Size·(1.64 - 0.64·pulse)`; `mid = min(rx, ry)/3`; 4-point star `(-rx,0),(-mid,-mid),(0,-ry),(mid,-mid),(rx,0),(mid,mid),(0,ry),(-mid,mid)`.
- Snowflake: radius `0.8·Size`; 3 lines through centre at `Phase + i·π/3` (i=0..2) primary pen; filled dot r 1.6 primary.
- Lantern (secondary): filled ellipse rx `0.55·Size`, ry `0.7·Size`; lines from top `(0,-ry)` up 4 px and bottom `(0,ry)` down 5 px, secondary pen.
- Blessing: glyph `福`, font size `1.45·Size`, centred, primary colour, style `|Variant| % 4` of: 1. Bold `"Microsoft YaHei, SimHei, Segoe UI"`; 2. Normal `"KaiTi, STKaiti, SimSun"`; 3. Normal `"PMingLiU, MingLiU, Microsoft JhengHei, SimSun"`; 4. Normal `"DFKai-SB, KaiTi, SimSun"`. macOS equivalents (keep 4 distinct styles): `PingFang SC` Semibold; `Kaiti SC`/`STKaiti`; `PingFang TC`/`Songti TC`; `BiauKai`/`Songti SC`.
- Events (`SeasonalEventService`): Christmas = Dec 24–26 local date; Chinese New Year = lunar new year day −1 .. +6 days; New Year's Day = Jan 1. Keys `Seasonal.Christmas.Title|Message`, `Seasonal.ChineseNewYear.Title|Message`. Port note: .NET's `ChineseLunisolarCalendar` year numbering matches the Gregorian year; Foundation's `.chinese` calendar uses a different era, so bundle a tested lunar-new-year table (e.g. 2000–2050).

### 3.10 Tag editor and autocomplete controls

- **TagEditorPanel**: JOSM-style persistent tag editor; **never mutates features** — raises `CommandRequested(undoableCommand)` (host executes then calls `Refresh()`, which rebuilds rows) and `NavigateRequested(feature)` on double-clicking a relation membership whose relation exists as a feature. `SetSelection(features, document)`. Rows from `TagEditorModel.BuildRows`: one per key, common value or differing value flagged `IsDifferent` (shown as `<different>`, italic muted, key `TagEditor.Different`); selection preserved by key across refreshes when the feature set is unchanged; empty selection disables the add-tag row. Summary keys: none → `TagEditor.NoSelection`; one → `TagEditor.Summary.OsmObject` (`TagEditor.Primitive.Node|Way|Relation` + id) + `TagEditor.Summary.Version` when OSM metadata exists, else geometry `TagEditor.Geometry.Point|LineString|Polygon`; non-points append `TagEditor.Summary.Vertices`; multiple → `TagEditor.Summary.Features`. Memberships expander (only when exactly one selected feature is an OSM primitive present in `document.Osm.Relations`): rows sorted by relation id, title = relation summary + ` · type=…` + ` · name=…`, role column, header `TagEditor.MembershipsFormat`. Add row: key + value + Add (`Common.Add`); Enter in key moves to value; Enter in value or Add needs both non-empty (otherwise focus the empty field); set-tag command, clear fields, focus key. Cell edits: blank key or unchanged value → no command; value edit on a `<different>` row with empty text is ignored; key rename selects the new key afterwards. Delete key on a selected row (no text editor focused) removes the tag. Single click on a cell starts editing. Commands are dispatched on the next dispatcher turn after the edit finishes.
- **AutoCompleteTextBox**: text box with a suggestion popup that never takes focus (works as a grid cell editor). Typing (`PreviewTextInput`, Backspace/Delete) opens `SuggestionProvider(text)`; Down/Up move the highlight (wrapping); Enter/Tab accept the highlighted suggestion (event swallowed) or, with nothing highlighted, close and let the host commit; Escape closes; Down on a closed list opens it; mouse-down on an item accepts and swallows the click; focus loss/unload closes; programmatic text changes stay quiet; hidden when suggestions are empty or a single suggestion equal to the text; popup min width = control width, max height 220. In the tag editor: key suggests `TagAutocompleteService.SuggestKeys(prefix, features)`, value suggests `SuggestValues(trimmedKey, prefix, features)`.

---

## 4. Theme system

### 4.1 Package layout and `theme.json` schema

A theme directory `<Themes>/<id>/` contains `theme.json`, `icon.png`, `README.md` and optionally a declared
background image (installed packages rewrite it to `background.png` at the package root). `theme.json` is strict
UTF-8 JSON (BOM tolerated), ≤ 64 KiB, camelCase names, **case-insensitive property matching**, **unknown properties
rejected** (this blocks `"assembly"` etc.), max depth 8, schema version 1:

| Field | Type | Default | Rules |
|---|---|---|---|
| `schemaVersion` | int | 1 | must equal 1 |
| `id` | string | `""` | `^[a-z0-9](?:[a-z0-9.-]{0,63})$`; cannot be `system`/`light`/`dark` (CI) for third-party themes |
| `name` | string | `""` | trimmed length 1–64 |
| `author` | string | `""` | trimmed length 1–64 |
| `version` | string | `"1.0"` | trimmed length 1–32 |
| `baseTheme` | `"light"`\|`"dark"` | `"light"` | selects default map palette and title bars |
| `fontFamily` | string | `"Segoe UI"` | length 1–128; original also requires a valid WPF `FontFamily` |
| `backgroundImage` | string | `""` | package-relative PNG/JPG/JPEG path |
| `backgroundImageOpacity` | number | 0.18 | finite, 0–0.35 |
| `colors` | object | required | 12 tokens (§4.2) |
| `mapStyle` | object? | absent | optional partial overrides (§4.3) |

Computed/ignored (never serialized): `isBuiltIn`, `sourcePath`, `icon`, `description` (from `README.md`). `error`
defaults to `#C42B1C`. `backgroundImage` normalization: trim, `\`→`/`, non-empty, ≤ 160 chars, no leading `/`, no
`:`, split on `/` with no `.`/`..` segments, extension `.png|.jpg|.jpeg` (CI); when read from a directory the file
must exist and be ≤ 8 MiB.

### 4.2 Colour tokens and contrast

All 12 colours match `^#[0-9A-Fa-f]{6}$` (opaque `#RRGGBB`): `window`, `surface`, `surfaceAlt`, `text`, `mutedText`,
`border`, `accent`, `accentText`, `selection`, `selectionText`, `mapBackground`, `error`. WCAG 2.x contrast ratio
(linearize `c <= 0.04045 ? c/12.92 : ((c+0.055)/1.055)^2.4`; `L = 0.2126 R + 0.7152 G + 0.0722 B`; ratio
`(max+0.05)/(min+0.05)`) must be **≥ 4.5** for: `text` vs `window`, `text` vs `surface`, `mutedText` vs `surface`,
`accentText` vs `accent`, `selectionText` vs `selection`.

| Token | system / light | dark | Token | system / light | dark |
|---|---|---|---|---|---|
| window | `#F4F6F8` | `#181A1D` | accent | `#0067C0` | `#4CC2FF` |
| surface | `#FFFFFF` | `#22252A` | accentText | `#FFFFFF` | `#0B1B24` |
| surfaceAlt | `#E9EDF2` | `#2D3137` | selection | `#CCE8FF` | `#155778` |
| text | `#171A1F` | `#F4F6F8` | selectionText | `#171A1F` | `#FFFFFF` |
| mutedText | `#5B6470` | `#B4BBC4` | mapBackground | `#D8DEE6` | `#343A42` |
| border | `#B8C0CA` | `#59616C` | error | `#C42B1C` | `#FF99A4` |

Built-in metadata: `system` (name `跟随系统`, baseTheme `light`), `light` (`浅色`), `dark` (`深色`), author `WOSM`,
version `1.0.0`, icon PNG 128×128, one-sentence Chinese README. Icons must be square PNG 32–512 px, ≤ 1 MiB.
`README.md`: strict UTF-8, ≤ 32 KiB, ≤ 8,000 chars, non-empty after trim, no NUL, CRLF→LF.

### 4.3 `mapStyle` overrides

Keys are camelCase style names; every property optional (absent = inherit via `ThemeMapStyle.Complete(mapStyle, baseTheme)`;
`baseTheme == "dark"` picks dark defaults, otherwise light). Colours `#RRGGBB`; numbers finite in range.

| Group | Keys | Fields (range) |
|---|---|---|
| Area | `genericArea`, `water`, `farmland`, `forest`, `park`, `builtArea`, `building` | `fill`, `stroke`, `strokeWidth` (0–20) |
| Line | `genericLine`, `boundary`, `waterway`, `rail`, `path`, `trackRoad`, `serviceRoad`, `residentialRoad`, `livingStreetRoad`, `unclassifiedRoad`, `localRoad`, `tertiaryRoad`, `secondaryRoad`, `primaryRoad`, `trunkRoad`, `motorway` | `stroke`, `casing`, `strokeWidth` (0.1–32), `casingWidth` (0–40), `dashArray` (≤ 8 numbers, each > 0 and ≤ 128) |
| Point | `genericPoint`, `poi`, `foodPoint`, `parkingPoint`, `medicalPoint`, `educationPoint`, `transitPoint`, `fuelPoint`, `bankPoint`, `toiletPoint`, `safetyPoint`, `postPoint`, `hotelPoint`, `shopPoint`, `tourismPoint`, `place` | `fill`, `stroke`, `radius` (1–24), `strokeWidth` (0–12) |

`docs/themes.md` lists only a subset of line/point keys; the code validates and applies all keys above. Blank colour
strings count as absent; `dashArray: []` falls back to the default.

### 4.4 Catalog loading (`ThemeCatalog.Load`)

- Always starts with built-ins `system`, `light`, `dark` (bundle resources `.../Themes/BuiltIn/<id>/{theme.json,icon.png,README.md}`; must parse, `id` equals directory name, reserved ID allowed).
- Scans top-level subdirectories of the themes dir, skipping `.`-prefixed names; each must contain `theme.json`; missing dir → built-ins only. No recursion; a loose `legacy.json` is ignored.
- Invalid themes skipped with error `"<dir>: <message>"`; duplicate ID (CI, vs built-ins and earlier user themes) → `"<dir>: 主题 ID “<id>” 重复"`. Never throws for bad packages (`ThemeCatalog.Read` throws `InvalidDataException` for a single bad package).

### 4.5 Install, edit, remove rules

**Install** (`ThemePackageInstaller.Install(sourcePath, themesDir)`, alias `ThemeCatalog.Install`):
- Extension `.wosm-theme`, `.zip` or `.7z` (CI) required; standalone `theme.json` rejected. `.wosm-theme` is a ZIP with a marker extension.
- Archive `0 < size <= 20 MiB`; non-directory entries `1..64`; encrypted entries rejected; paths normalized (trim, `\`→`/`, ≤ 200 chars, no leading `/`, no `:`, no `.`/`..` segments) and unique CI; cumulative uncompressed ≤ 32 MiB.
- Required root entries, exact name **and case** (no wrapper dir): `theme.json` (≤ 64 KiB), `icon.png` (≤ 1 MiB, PNG, square 32–512), `README.md` (≤ 32 KiB).
- Manifest parsed without filesystem source; a declared `backgroundImage` must exist at that exact path/case, ≤ 8 MiB, PNG or JPEG signature, decode, width and height ≤ 4096, pixels ≤ 8,388,608.
- Only the three required entries plus the declared background may exist in the archive (anything else, e.g. `theme.dll`, → `InvalidDataException` "undeclared file").
- Duplicate ID (CI, installed + built-in) → `IOException`; existing destination dir → `IOException`.
- Staged in `<themesDir>/.install-<guid-no-dashes>`, then moved to `<themesDir>/<id>`. Written: manifest (camelCase, indented), `icon.png` re-encoded PNG (≤ 1 MiB), `README.md` (UTF-8 no BOM + newline), `background.png` re-encoded PNG (≤ 8 MiB); manifest `backgroundImage` becomes `"background.png"`.
- **Surprising behaviour:** `CopyForInstallation` copies colours/fonts/base theme/background but **drops `mapStyle`** from installed packages. Decide: preserve `mapStyle` (recommended) or replicate the drop. Images are normalized from the first decoded frame; original converts to BGRA32 (macOS: sRGB RGBA8 PNG).
- Failure removes staging and propagates.

**Edit/save** (`ThemeCatalog.SaveUserTheme(theme, themesDir, existingTheme?)`): validated as a third-party theme
(reserved IDs forbidden). Editing requires non-built-in, same ID (CI), `SourcePath` == `<themesDir>/<id>/theme.json`,
dir + manifest exist, dir is not a symlink/reparse point; manifest replaced via temp file in same dir + rename;
assets on disk preserved. Creating requires empty `backgroundImage`, non-null `icon`, valid description, unused ID,
absent destination dir; staged in `.create-<guid>` with manifest, icon PNG, README, then moved.

**Remove** (`ThemeService.DeleteTheme(theme)`): built-in or empty `SourcePath` → `InvalidOperationException`; path must
be inside the themes directory (prefix with trailing separator); a manifest directly in the themes dir → delete the
file; otherwise must be `<themesDir>/<id>/theme.json` → delete the directory recursively; anything else → throw.

**Archive port notes:** use `libarchive` (`archive_read_new`) in `WOSMNative` (`WOSMArchiveReader`) for ZIP and 7z;
enforce compressed size, entry count, uncompressed budget, encryption flag and path rules **before** extracting;
validate entry-name case explicitly (APFS is case-insensitive by default). Decode/re-encode icon and background
with ImageIO in ObjC (`WOSMThemeImageCodec`): signature check, RGBA8 decode, dimension check, `CGImageDestination` +
`kUTTypePNG` (CoreServices; not `UTType`).

### 4.6 Applying a theme (`ThemeService`) and tokens

State `_activeThemeId` (default `system`), `_usesDarkColors`. `Initialize(themeId)` subscribes once and applies;
`Shutdown()` unsubscribes. `GetAvailableThemes()` = `ThemeCatalog.Load(AppPaths.ThemesDirectory)` (re-reads disk).
`ImportTheme(path)` = install; `DeleteTheme(theme)` as above.

`ApplyTheme(requestedId)`: no running app → return. Load catalog; find by ID (CI); else the `system` theme;
`_activeThemeId = selected.Id` (an unknown request becomes `system`). `systemMode = SystemThemeService.GetCurrentTheme()`.
If `HighContrast` → set `Theme.FontFamily` from the selected theme and apply the high-contrast palette (system
colours, `_usesDarkColors = false`). Otherwise `effective = selected.Id == "system" ? (systemMode == Dark ? "dark" :
"light") : selected`; apply colours, complete + apply map style from `effective.MapStyle` and `effective.BaseTheme`,
apply window background; `_usesDarkColors = effective.BaseTheme == "dark"`. Finally re-apply font/title bar to every
open window.

Tokens written by `ApplyColors` (brushes unless noted): `Theme.FontFamily` (font from `theme.fontFamily`),
`Theme.WindowBrush`=window, `Theme.SurfaceBrush`=surface, `Theme.SurfaceAltBrush`=surfaceAlt, `Theme.TextBrush`=text,
`Theme.MutedTextBrush`=mutedText, `Theme.BorderBrush`=border, `Theme.AccentBrush`=accent, `Theme.AccentTextBrush`=accentText,
`Theme.SelectionBrush`=selection, `Theme.SelectionTextBrush`=selectionText, `Theme.MapBackgroundBrush`=mapBackground,
`Theme.ErrorBrush`=error, `Theme.SeasonalChineseNewYearPanelBrush`/`…TextBrush`/`…AccentBrush` = CN palette (below),
`Theme.ImageOverlayBrush` = fixed `#A0000000`, `Theme.ImageOverlayTextBrush` = fixed `#FFFFFF`,
`Theme.WindowBackgroundBrush` = window colour or colour + background image.

Map style tokens (36 styles): areas `Theme.Map.<Name>FillBrush|StrokeBrush|StrokeThickness`; lines
`…StrokeBrush|CasingBrush|StrokeThickness|CasingThickness|DashArray` (double array); points
`…FillBrush|StrokeBrush|Radius|StrokeThickness`. `<Name>` is the PascalCase style key (`GenericArea`, `Water`,
`Motorway`, `FoodPoint`, `Place`, …).

Static baseline tokens (when a theme does not set them): `Theme.WindowBrush #F4F6F8`, `Theme.WindowBackgroundBrush
#F4F6F8`, `Theme.DownloadedAreaBrush #F08A24` (overridden only in high contrast), `Theme.SeasonalChineseNewYearPanelBrush
#C42B1C`, `…TextBrush #FFFFFF`, `…AccentBrush #C42B1C`, `Theme.ImageOverlayBrush #A0000000`,
`Theme.ImageOverlayTextBrush #FFFFFF`, `Theme.FontFamily` (`Segoe UI` in WPF; system font on macOS).

Chinese New Year palette (`GetChineseNewYearPalette(baseTheme)`): `dark` → panel `#8B1E1E`, text `#FFFFFF`, accent
`#FF8A80`; otherwise panel `#C42B1C`, text `#FFFFFF`, accent `#C42B1C` (contrast > 5.5:1 light red, > 9:1 dark red).

Window background image: none or no source path → solid window colour. Otherwise resolve asset relative to the
manifest, load, draw window colour then image at `backgroundImageOpacity`, stretched **uniform-to-fill** (cover,
centre crop); errors log and fall back to solid colour.

High contrast (Windows system colours): Window/Surface = Window; SurfaceAlt = Control; Text = WindowText; MutedText =
GrayText; Border = ActiveBorder; Accent/DownloadedArea/Selection/CN panel/CN accent = Highlight; AccentText/
SelectionText/CN text = HighlightText; MapBackground = Control; Error = WindowText; ImageOverlay = Window/WindowText;
WindowBackground = Window. HC map style: area strokes 1.0 (Buildings 1.2) with Control/Window fills; lines Window fill
+ WindowText casing (waterway Highlight), widths stroke 1.6→4.5 and casing 1.6→6.8 up the road hierarchy; boundary
[5,3], rail [8,3] (casing 3.4), path [4,3], track [6,4]; points Highlight/HighlightText 1.2 px (Place 4.5/1.4,
GenericPoint Window/WindowText 3.5). macOS `NSColor` analogues in §6.

### 4.7 System theme detection (`SystemThemeService`)

Windows: `HighContrast` when `SystemParameters.HighContrast`; else read `HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`
value `AppsUseLightTheme` (int or numeric string; non-zero → Light, zero → Dark; missing/error/other → Light).
`ThemeService` listens to `SystemEvents.UserPreferenceChanged` and `SystemParameters.StaticPropertyChanged`
(`HighContrast` only) and re-applies on the UI thread; title bars get `DwmSetWindowAttribute(hwnd, 20, dark ? 1 : 0)`
when the effective base theme is dark and not high contrast. Portable contract: `SystemThemeMode { Light, Dark,
HighContrast }` + `GetCurrentTheme()`.

macOS:
- 10.13 has no system-wide Dark Mode → `Light`. For 10.14+: `CFPreferencesCopyAppValue(CFSTR("AppleInterfaceStyle"), kCFPreferencesAnyApplication)` returns `"Dark"` when dark (portable, 10.13+), or `NSApp.effectiveAppearance` + `bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]` behind `@available(macOS 10.14, *)`.
- Observe `NSDistributedNotificationCenter` `AppleInterfaceThemeChangedNotification` (and re-check on `NSApplication.didBecomeActiveNotification`), apply on main thread.
- `HighContrast`: `NSWorkspace.sharedWorkspace.accessibilityDisplayShouldIncreaseContrast` (10.12+); return `HighContrast` and apply the accessibility palette built from `NSColor` system colours (or map to Light/Dark — choose one and record it in `docs/PORTING.md`). Adapt the `system` theme README text to macOS.
- Title bar: `window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]` on 10.14+ only; leave default on 10.13.
- `fontFamily`: built-ins use default `"Segoe UI"`, absent on macOS. Do **not** reject a theme for a missing font: resolve the first installed name (comma-separated list) via `NSFont(name:size:)`, falling back to the system font; keep the 1–128 length rule. macOS built-ins may omit `fontFamily`.
- System colours: Window → `NSColor.windowBackgroundColor`; WindowText → `NSColor.controlTextColor`; Control → `NSColor.controlBackgroundColor`; GrayText → `NSColor.disabledControlTextColor`; ActiveBorder → `NSColor.gridColor`; Highlight → `NSColor.selectedContentBackgroundColor`; HighlightText → `NSColor.alternateSelectedControlTextColor`. Build CGColors with `NSColor(srgbRed:green:blue:alpha:).cgColor` or `CGColor(colorSpace:components:)` (both 10.7+).

---

## 5. Concrete behaviours pinned by unit tests

Port as XCTest cases in `Tests/WOSMCoreTests`:

| Test file | Behaviours |
|---|---|
| `TileServiceTests` | `BuildTileUrl(2,-1,1,"secret")` wraps x → 3, `token=secret`; `{token}` alias; token `abc$& xyz` → `abc%24%26%20xyz`; `IsTms` flip (2,1,0)→(2,1,3); out-of-range y → `""`; z above prefix max → `""` |
| | `ParseUrlTemplate` normalizes `{zoom}/{TileCol}/{TileRow}`; TMS from `{-y}` after `{x}`; `xyz[19]:` sets max 19; rejects `bing[1,22]:https://example.com/maps/`, non-Bing `virtualearth.net/tiles/`, `wms:`, `layerType="WMS"`; accepts `bing[1,22]:https://www.bing.com/maps/` (IsBing, template null, 1..22) |
| | Bing: no key → exception + zero requests; key → one metadata request with `include=ImageryProviders`, encoded `key=`, no raw key in template, cache identity unchanged, zoom 1..20, URL `https://t0.tiles.virtualearth.net/tiles/a213.jpeg?g=123` for (3,3,5); attributions copyright → global → regional (only in bbox/zoom) |
| | `tms[auto]:`/bare `tms:` set `IsMaxZoomAuto`; probe resolves max zoom 3 and clears flag; `tms[19]:.../{zoom}/{x}/{y}` flips y; `tms[19]:.../tile/{zoom}/{y}/{x}` does not → `.../tile/2/0/1` |
| | cache path `<root>/default/2/3/1`; templates → different buckets; download cached (one HTTP); UA sent; no-tile by ETag/MD5 writes marker and skips repeat; cached file read; > 8 MiB rejected; `application/octet-stream` rejected; 4096×4096 PNG header rejected |
| `TileUrlTemplateExpanderTests` | `{switch:one, two, three}` (3,3,5) → `three`; `{S}` (1,1) → `c`; `{QUADKEY}`+`{access_token}`+`{token}` token `abc$& xyz` → `a213?primary=abc%24%26%20xyz&alias=…`; empty token leaves placeholder |
| `TileDiskCacheTests` | expired deleted; oldest deleted to fit `maxBytes`; newest kept |
| `TileMemoryCacheTests` | LRU eviction on access; byte-budget eviction; clear; 64 concurrent add/get stay within entry and byte budgets |
| `TileImageLoaderTests` | second load reuses same image with one request; concurrent loads share one request/image; cancelled caller throws while the other succeeds |
| `TileRenderLayoutTests` | order [1,0,2]; inclusive range; adjacent edges share exact edge; grid (0.3 → 255.7); tileZoom 1 → renderZoom 3 tile (1,1) = 1024 px at (256,256); range clamps; snap `10.33@1.25 → 10.4`; coverage 0.75 and ≈0.083 |
| `BingMetadataParserTests` | `{switch:t0,t1}` normalization; subdomains filtered/distinct CI; zoom clamped 0..22; trimmed copyright; invalid zoom area dropped; antimeridian bbox applies at zoom 5 in (175..-175), not at 2; `InvalidCredentials`, missing-subdomain, missing-resource messages |
| `TileSourceNameServiceTests` | free base name; first numeric gap; case-sensitive uniqueness; timestamp fallback `Custom source 123456` |
| `LayerRenderPlannerTests` | candidates include lower layers; stop at opaque; hidden/0-opacity skipped; Data/transparent/semi-transparent allow lower |
| `MapDataLayerSelectionServiceTests` | path match beats same-name; name fallback CI; deterministic first-data-layer fallback; save metadata follows selected layer; saving clears only active layer dirty |
| `VectorFeatureStylerTests` | §3.3 classification tables; disabled modifiers (`no`) ignored; residential ≠ service |
| `VectorRenderPlannerTests` | hidden/outside/over-budget counts; document query via spatial index; long intersecting feature kept; multi-layer order; hidden layers skipped; spatial index density/no-duplicates/query; fit zoom 10..14 |
| `VectorRenderPaletteTests` | fill opacity 0.28 vs 0.38; colours from resources; fallback widths service < residential < secondary < primary < motorway with casings |
| `VectorLayerElementTests` | 0.0001° centre change redraws; 120 px pan does not; document revision change redraws |
| `ThemeCatalogTests` | 3 built-ins, 128 px icons, descriptions; built-ins pass third-party validation when re-IDed; valid read; save/edit preserves assets; partial mapStyle ok; bad mapStyle names field in error; missing icon/README; non-PNG icon; non-UTF-8 README/manifest; 16×16 icon; low contrast; unknown `assembly`; `../background.png`; catalog keeps built-ins, skips bad dirs, ignores loose files; install zip/7z/background → PNG `background.png`; duplicate ID; standalone JSON; missing root files; traversal; nested wrapper; undeclared file |
| `ThemeServiceTests` | every window code-behind calls the window theming hook (port: every `NSWindow` goes through the theme hook) |
| `SeasonalAnimationFieldTests` | 8..32 particles; size/speed ranges; Christmas no lanterns; CNY only Blessing/Lantern, ≥4 blessings cover 4 variants; event change replaces; Advance moves; past-bottom respawns above top; zero/NaN no-op |
| `SeasonalAnimationLayerTests` | CNY uses CNY accent for both brushes; Christmas Accent/Selection; 4 blessing styles (fixed Windows font names); CN palette values |

---

## 6. Port notes

### 6.1 ObjC (`WOSMNative`) vs Swift (`WOSMCore` / `WOSMApp`)

| Responsibility | Module | Suggested type |
|---|---|---|
| Disk tile cache: layout, extension probing, `.notile`, bounded read, atomic write, trim/LRU, rate-limited maintenance | **ObjC** | `WOSMTileDiskCache` |
| Tile byte validation (PNG/GIF/BMP/JPEG header scanner, dims, 8 MiB cap) | **ObjC** | `WOSMTileImageValidator` |
| Image decode via ImageIO (`CGImageSource`), immutable `CGImage` | **ObjC** | `WOSMTileImageDecoder` |
| Optional tile compositing (TileRenderGroup → one `CGImage`, nearest-neighbour, 0.5 px overdraw) | **ObjC** | `WOSMTileCompositor` |
| Theme image codec: icon/background signature + dimension checks, RGBA8 decode, PNG re-encode | **ObjC** | `WOSMThemeImageCodec` |
| Archive reader for `.wosm-theme`/`.zip`/`.7z` (libarchive, pre-extraction limits) | **ObjC** | `WOSMArchiveReader` |
| URL template expansion, source grammar, Bing parser, safety/name services, redaction | Swift | `TileURLTemplateExpander`, `TileSourceDefinition`, `BingMetadataParser`, `TileSourceSafetyService`, `TileSourceNameService` |
| Network `TileService` (URLSession, size cap, no-tile classification, lock striping) | Swift | `TileService` |
| Memory LRU cache + loader dedupe/cancellation | Swift | `TileMemoryCache`, `TileImageLoader` |
| Layout math, coverage, snapping | Swift | `TileRenderLayout` |
| Layer model, planner, data-layer selection, settings persistence | Swift | `MapImageLayer`, `LayerRenderPlanner`, `MapDataLayerSelectionService` |
| Vector styler, palette, renderer, labels, point symbols | Swift + CoreGraphics | `VectorFeatureStyler`, `VectorRenderPalette`, `VectorLayerRenderer`, `VectorLabelRenderer`, `VectorPointSymbolRenderer` |
| Preview overlays, reference image overlay/adorner, seasonal field + layer | Swift + CoreGraphics/AppKit | `DrawPreviewView`, `PenPreviewView`, `BuildingPreviewView`, `ReferenceImageOverlayView`, `ReferenceImageAdornerView`, `SeasonalEventEngine`, `SeasonalAnimationView` |
| Theme catalog/validation/install/apply/system detection | Swift (archives/images via `WOSMNative`) | `ThemeCatalog`, `ThemePackageInstaller`, `ThemeService`, `SystemThemeService` |
| Tag editor, autocomplete field | Swift + AppKit | `TagEditorViewController`, `AutoCompleteTextField` |

`CGPath`/`CGContext` are C APIs callable from Swift; keep vector drawing in Swift unless profiling shows overhead on
the 12k-feature budget (then move only path building to ObjC). Pixel work (decode, encode, validation, compositing)
belongs in ObjC so it can run on background queues and be unit-tested from ObjC.

### 6.2 CoreGraphics drawing approach on macOS 10.13

- **Views:** subclass `NSView`, override `isFlipped` → `true` (top-left, y-down, matching the C# math); in `draw(_:)` use `NSGraphicsContext.current!.cgContext`. `isOpaque = false`, `wantsLayer = true` where layer transforms/caching are needed; handle `viewDidChangeBackingProperties` for Retina changes.
- **Retina:** `window?.backingScaleFactor` for `SnapToDevicePixel` and transforms; CG coordinates are points.
- **Pens:** `setLineWidth`, `setStrokeColor`, `setLineCap(.butt)`, `setLineJoin(.miter)`, `setLineDash(phase: offset * w, lengths: dash.map { $0 * w })` (WPF units are multiples of thickness); opacity via `setAlpha` (reset after). Fill+stroke: `addPath` + `drawPath(using: .eoFillStroke)` (even-odd, matching `StreamGeometry`).
- **Geometry:** `CGMutablePath` per part, dropping points within 0.8 px of the last emitted (keep the last); keep §3.5 order; group pen changes when consecutive features share a pen; clip to the dirty rect.
- **Point symbols:** `saveGState; translateBy(cx, cy); scaleBy(r, r)`, draw the §3.6 normalized table with `lineWidth = max(0.8, 0.18*r) / r`, `restoreGState`; base circle unscaled first.
- **Text:** CoreText `CTFont`/`CTLine` for metrics: `CTFontCreateWithName` or `CTFontCreateUIFontForLanguage(.system, size, nil)`; width = `CTLineGetTypographicBounds` + `CTLineGetTrailingWhitespaceWidth` (mirrors `WidthIncludingTrailingWhitespace`), height from ascent+descent+leading; `ceil` both; `CTLineDraw` after `textPosition`; in a flipped view set `textMatrix = CGAffineTransform(scaleX: 1, y: -1)`. Ref shields: `CGPath(roundedRect:cornerWidth:cornerHeight:transform:)` radius 3, fill + 1 px border, centred text. `NSAttributedString.draw` is fine for labels if metrics match.
- **Colours:** strict `#RRGGBB` parse; `NSColor(srgbRed:green:blue:alpha:).cgColor` on sRGB; cache parsed colours and derived pens/brushes per theme generation.
- **Tile layer view:** `interpolationQuality = .none`, tile rects with `+0.5`; optional `WOSMTileCompositor` output cached as `CGImage`, redrawn only on promote. One `TileLayerView` per staged layer: keep previous active, add hidden staging, show on promotion, keep old as fallback until next promotion. Apply `CALayer.setAffineTransform` for pan/zoom scaling with device-pixel-snapped offsets.
- **Reference image overlay:** clip to triangle path, `concatenate` the affine transform (§3.8), `interpolationQuality = .high`, `draw(cgImage, in: CGRect(x: 0, y: 0, width: W, height: H))` using **pixel** dimensions; `saveGState/restoreGState`, opacity.
- **Overlays:** one lightweight `NSView` per overlay (draw, pen, building, reference outline, seasonal), `hitTest` → `nil`; pointer moves update a struct and call `needsDisplay = true` on that view only; hover/selection repaint the vector view.
- **Timers:** `NSTimer` 0.05 s in `.common` run-loop modes for particles; `NSAnimationContext` only for trivial property animations; no `CADisplayLink`.
- **No `async/await`:** use `URLSession` completion handlers + `DispatchQueue`/`OperationQueue`. In-flight dedupe = `[String: [(Result<CGImage?, Error>) -> Void]]` guarded by `NSLock`/serial queue + per-caller cancellation flag checked in the completion (shared fetch never cancelled). `DispatchSemaphore` or `OperationQueue(maxConcurrentOperationCount: 8)` models `TileThrottle`/workers; render-pass cancellation via a generation token checked before touching views.
- **Resource lookup:** replace WPF `ResourceDictionary`/`DynamicResource` with a `ThemePalette` struct (parsed colours, pens, brushes, font) rebuilt on `ApplyTheme`; views redraw when the theme generation changes; keep the token key names as constants.

### 6.3 Windows API → macOS mapping

| Windows / WPF | macOS 10.13 equivalent |
|---|---|
| `HttpClient` / `SocketsHttpHandler` | `NSURLSession` (+ delegate for size cap), `URLSessionConfiguration` 16/host, 20 s |
| `Uri.EscapeDataString` | percent-encode with `CharacterSet` allowing only RFC 3986 unreserved |
| `SHA256.HashData` / MD5 | `CC_SHA256` / `CC_MD5` (`<CommonCrypto/CommonDigest.h>`) in ObjC, hex lowercase |
| `BitmapSource` / `BitmapImage` / `BitmapDecoder` | `CGImage` via ImageIO; `NSImage(cgImage:size:)` for AppKit controls |
| `PngBitmapEncoder` | `CGImageDestination` + `kUTTypePNG` (CoreServices) / `NSBitmapImageRep` |
| `DrawingContext`, `Pen`, `Brush`, `StreamGeometry`, `DashStyle` | `CGContext`, `CGPath`, `CGColor`, `setLineDash` (× thickness), even-odd fill |
| `FormattedText`, `Typeface`, `FontFamily` | CoreText `CTFont`/`CTLine`; `NSFont`; system font fallback |
| `BitmapCache`, `RenderTransform`, `MatrixTransform` | `CALayer` (`wantsLayer`, `setAffineTransform`) or CGContext transform |
| `DrawingBrush` window background | custom `NSView.draw(_:)` or layer contents, aspect-fill crop + opacity |
| `DispatcherTimer` | `NSTimer` (main run loop, common modes) or `CVDisplayLink` → main queue |
| `Popup` (non-focusable) | borderless child `NSWindow` (`canBecomeKey = false`) or `NSPopover` |
| `DataGrid` | view-based `NSTableView` with editable text-field cells |
| `SystemParameters.HighContrast` | `NSWorkspace.accessibilityDisplayShouldIncreaseContrast` (10.12+) |
| Registry `AppsUseLightTheme` | `CFPreferencesCopyAppValue("AppleInterfaceStyle")` / `NSApp.effectiveAppearance` (10.14+) |
| `SystemEvents.UserPreferenceChanged` | `NSDistributedNotificationCenter` `AppleInterfaceThemeChangedNotification` |
| `DwmSetWindowAttribute(DWMWA_USE_IMMERSIVE_DARK_MODE)` | `NSWindow.appearance` + `NSAppearanceNameDarkAqua` (10.14+ only) |
| `SystemColors.*Brush` | `NSColor.windowBackgroundColor`, `controlTextColor`, `controlBackgroundColor`, `disabledControlTextColor`, `gridColor`, `selectedContentBackgroundColor`, `alternateSelectedControlTextColor` |
| `ChineseLunisolarCalendar` | bundled lunar-new-year date table (avoid `.chinese` era mismatch) |
| SharpCompress (zip/7z) | libarchive in ObjC; `ditto -x -k` as a ZIP fallback |
| `AtomicFile.WriteAllText` | temp file in same dir + rename (`FileManager.replaceItemAt`) |
| `Guid.NewGuid().ToString("N")` | `UUID().uuidString` minus `-`, lowercased |
| `Environment.SpecialFolder.LocalApplicationData` | `FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)` (`~/Library/Application Support/WOSM/`) |
| `System.Text.Json` strict unmapped, CI keys, camelCase write | `Codable` + manual key validation (`JSONSerialization` for unknown keys in `theme.json`, lowercased lookup); `settings.json` stays PascalCase |
| `GeneratedRegex` | `NSRegularExpression` or hand-written scanners |
| `Logger` append with redaction | same rules, serial queue, `~/Library/Application Support/WOSM/tile_requests.log` |

### 6.4 Deployment and runtime notes

- 10.13/10.14 do not provide the Swift runtime expected by Swift 5 tools: embed the Swift stdlib in the `.app`
  (`ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES`), deployment target 10.13. Avoid APIs newer than 10.13 (`Result` and
  `DispatchQueue.asyncAfter` are fine; no Combine/concurrency/SwiftUI/`@MainActor`).
- Centralize paths in `AppPaths.swift`: `~/Library/Application Support/WOSM/` with `Cache/tiles`, `Themes`,
  `ReferenceImages`, `Backups`, `Plugins`, `layers.json`, `settings.json`, `window_state.json`, `tile_requests.log`,
  `startup.log`. Do not read Windows legacy paths.
- Built-in themes already exist at `Sources/WOSMCore/Resources/Themes/BuiltIn/{system,light,dark}/`; bundle via
  `Bundle.module`, load by the same IDs. Localization keys referenced here (`Settings.SourceSafety*`, `TagEditor.*`,
  `Seasonal.*`, `Common.Add`, `MapLayer.*`, `Theme.*`) are already in `Sources/WOSMCore/Resources/Localization/*.json`;
  add keys for C# hard-coded strings (WMS unsupported, theme validation errors).
- Keep validation messages informative: tests assert fragments `PNG`, `UTF-8`, `32-512`, `mapStyle.motorway.stroke`,
  `backgroundImage`, `对比度`/contrast. Localized or English text must still name the offending field and rule.

### 6.5 Known quirks and decisions to record

1. Installed `.wosm-theme` packages lose `mapStyle` (`CopyForInstallation`); decide whether to preserve it (recommended).
2. `ParseUrlTemplate` normalizes `{zoom}` case-sensitively but `{TileMatrix}` etc. case-insensitively; `{access_token}` stays literal in the URL when no token is supplied.
3. `GetTileBytesAsync` holds a striped lock across the HTTP request until after the write; failures are not negative-cached; no retry/backoff.
4. When `ImageMaxZoom < renderZoom`, tiles are fetched at `ImageMaxZoom` and the whole layer is scaled by `2^(renderZoom - ImageMaxZoom)`; the transform in §1.13 keeps old layers scaled during transitions.
5. Autocomplete `Down/Up/Enter/Escape` semantics and the tag editor's deferred command dispatch are UX contract; preserve in AppKit.
6. `ThemeService.ApplyTheme` sets `_activeThemeId` to the resolved theme; a non-existent request silently switches to `system`.
7. The OSM volunteer source is special-cased (2 workers, no prefetch) and its UA is part of the cache identity.
8. High-contrast mode ignores the selected theme's colours and map style entirely (font still comes from the selected theme).
9. Reference-image layers are raster layers for the "opaque layer stops lower layers" rule; importer sets `HasTransparency = true`.
