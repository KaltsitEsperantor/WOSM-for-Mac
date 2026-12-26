# 05 — OSM Network, Accounts, Diagnostics, Logging & System Integration

Porting specification for the macOS (Swift + ObjC, minimum macOS 10.13 High Sierra) rewrite of
`WPF-OpenStreetmap-Editor` (C#/WPF). Source root: `/Users/wsm/work/WPF-OpenStreetmap-Editor`,
files under `src/WPF-OpenStreetmap-Editor/` and `tests/WPF-OpenStreetmap-Editor.Tests/`.

Audience: Swift/ObjC implementers who will not read the C# source. Everything marked **verified**
was read directly in the C# source or its unit tests. Everything marked **proposal** is a macOS
design decision. "Key" means a localization key from `Localization/Strings.en.xaml`; the English
text shown is the shipped English string. Some C# code embeds hard-coded Chinese/English strings
instead of keys — those are listed explicitly because they are user-visible today and must become
keys in the port (§16.7).

Shared macOS decisions already taken by sibling specs and assumed here: modules `WOSMCore`
(pure Swift/Foundation), `WOSMNative` (ObjC/C helpers), `WOSMApp` (AppKit); deployment target
macOS 10.13; no App Sandbox container (GUI and CLI share data and credentials); data root
`~/Library/Application Support/WOSM/`; temp files under `NSTemporaryDirectory()/WOSM`;
localization catalog at `Sources/WOSMCore/Resources/Localization/en.json` with the same flat
keys; `AtomicFile` = temp + `rename(2)`; CLI parity for download/upload/accounts lives in
`09-plugins-cli.md` and must reuse the exact types specified here.

---

## 0. Source map

| C# file (`Services/`, `Views/`, `Models/`) | Types | Tests (`tests/.../Services/`) |
|---|---|---|
| `OsmApiClient.cs` | `OsmApiClient`, `OsmPrimitiveDownloadResult`, `OsmDownloadStage`, `OsmDownloadFallbackException`, `OsmApiException` | `OsmApiClientTests`, `OsmDownloadFallbackTests` |
| `OsmAuthentication.cs` | `OsmAuthenticationMethod`, `OsmAccountCredential`, `OsmAuthenticationMethodDisplay`, `OsmAuthorizationRequest`, `OsmAuthorizationResult`, `IOsmAuthorizationLoginService` | `OsmApiClientTests`, `OsmAccountStoreTests` |
| `OAuth20Service.cs` | `OAuth20Service`, `OAuthCallbackServer`, `OAuthCallbackSession` | `OAuth20ServiceTests` |
| `OsmAccountStore.cs` | `OsmAccount`, `ICredentialStore`, `OsmAccountStore`, `WindowsCredentialStore` | `OsmAccountStoreTests` |
| `OsmDownloadErrorFormatter.cs` | `OsmDownloadErrorFormatter` | `OsmDownloadErrorFormatterTests` |
| `OsmChangeUploadCoordinator.cs` | `OsmUploadStrategy`, `OsmUploadProgress`, `OsmChangeUploadCoordinator` | `OsmChangeUploadCoordinatorTests` |
| `OsmChangeSerializer.cs` (referenced, read for contract) | `OsmChangeBuildResult`, `OsmObjectReference`, `OsmWayNodePlan`, `OsmChangeSerializer` | `OsmChangeSerializerTests`, `OsmChangeUploadCoordinatorTests` |
| `OsmRelationCompleteness.cs` | `IncompleteRelationUpload`, `IncompleteRelationUploadReport`, `OsmRelationCompleteness` | `OsmRelationCompletenessTests` |
| `OsmRelationMemberDownloadService.cs` | `OsmRelationMemberDownloadResult`, `OsmRelationMemberDownloadService` | `OsmRelationMemberDownloadServiceTests` |
| `OsmRevertService.cs` | `OsmRevertItem`, `OsmRevertPlan`, `OsmRevertCloseException`, `OsmRevertService` | `OsmRevertServiceTests` |
| `OsmPlaceSearchService.cs` | `OsmPlaceSearchResult`, `OsmPlaceSearchService` | `OsmPlaceSearchServiceTests` |
| `BetterIdAiClient.cs` | `BetterIdAiClient`, `BetterIdAiException`, `BetterIdAiStatus`, `BetterIdAiProviders`, `BetterIdAiLocation`, request/response records | `BetterIdAiClientTests` |
| `BetterIdAiTagSuggestionNormalizer.cs` | `BetterIdAiTagSuggestionNormalizer` | `BetterIdAiClientTests` |
| `OsmAiChangesetSummary.cs` | `OsmAiChangesetSummary`, `OsmAiChangesetSummaryBuilder`, child records | `BetterIdAiClientTests` |
| `AppUpdateService.cs` | `AppUpdateCheckState`, `AppReleaseInfo`, `AppUpdateCheckResult`, `AppUpdateService`, internal `SemanticVersion` | `AppUpdateServiceTests` |
| `StartupDiagnosticsService.cs` | `StartupCheckState`, `StartupProgressUpdate`, `StartupCheckResult`, `StartupDiagnosticsService` | `StartupDiagnosticsServiceTests` |
| `NotificationDispatcher.cs`, `ISystemNotificationService.cs`, `WindowsSystemNotificationService.cs` | notification contract + Windows tray-balloon impl | `NotificationDispatcherTests`, `WindowsSystemNotificationServiceTests` |
| `Logger.cs` | `Logger` | `LoggerTests` |
| `AppPaths.cs`, `AtomicFile.cs` | `AppPaths`, `AtomicFile` | `AppPathsTests`, `AtomicFileTests` |
| `Views/OsmDownloadWindow.xaml(.cs)` | download map picker | – |
| `Views/OsmUploadWindow.xaml(.cs)` | upload review dialog | – |
| `Views/OsmUploadErrorWindow.xaml(.cs)` | modal error dialog | – |
| `Views/OsmAccountsWindow.xaml(.cs)` | account manager | – |
| `Views/OsmRevertWindow.xaml(.cs)` | revert review/upload dialog | – |
| `Views/OsmFeatureMetadataWindow.xaml(.cs)` | raw OSM metadata editor | – |
| `Models/OsmDataset.cs`, `Models/MapFeature.cs`, `Models/GeoPoint.cs`, `Services/RestReminderService.cs`, `Services/SeasonalEventService.cs` | referenced domain types | – |
| `App.xaml.cs`, `MainWindow.xaml.cs`, `Services/CliApplication.cs` | orchestration (read for wiring) | – |

Also relevant and intentionally out of scope here (owned by other specs): tile fetching/caching
(`TileService`, `TileDiskCache`, `TileSourceSafetyService`), the map document model and edit
commands, settings persistence (`AppSettingsService.Load/EnsureDefaults`), and localization engine.

---

## 1. Shared domain vocabulary (verified)

- `GeoPoint(double Longitude, double Latitude)`; `GeoBounds(double MinLongitude, double MinLatitude, double MaxLongitude, double MaxLatitude)`. `GeoBounds.IsValid` = all finite and `Min <= Max`; `Center` = midpoint. Note constructor order is **(lon, lat)** everywhere.
- `OsmRelationMemberType` = `Node(0), Way(1), Relation(2)`; `OsmRelationMember(Type, Id, Role)`.
- `OsmPrimitiveType` = `Node(0), Way(1), Relation(2)`; `MapGeometryType` = `Point, LineString, Polygon`.
- `OsmFeatureMetadata { PrimitiveType, Id: Int64, Version: Int32, NodeReferences: [OsmNodeReference] }`; `OsmNodeReference(Id: Int64, Version: Int32, Point: GeoPoint)`.
- `OsmDataset`: dictionaries `Nodes/Ways/Relations : [Int64: Primitive]`; `NextNodeId/NextWayId/NextRelationId` each start at `-1` and decrement per `Create*` (placeholder IDs are per-type, independent counters: node `-1,-2,…`, way `-1,-2,…`, relation `-1,-2,…`). `NormalizeTemporaryIds()` resets each counter to `min(-1, smallestExistingNegativeId - 1)`.
- `MapDocument` essentials used here: `Features`, `OriginalFeatures`, `Osm: OsmDataset?`, `OriginalOsm: OsmDataset?`, `IsDirty`, `ActiveDataLayer`, `SourcePath`, `SourceFormat`, `MarkClean(compactOsmHistory:)`, `InvalidateSpatialIndex()`, `GetDeletedOriginalFeatures()`, `ApplyPartialOsmUploadHistory(...)`.
- `OsmChangeBuildResult(Xml, CreateCount, ModifyCount, DeleteCount, References, WayNodePlans, Dataset)`; `TotalCount = Create + Modify + Delete`; `References: [OsmObjectReference(Type: "node"|"way"|"relation", OldId, Feature)]`.
- `LocalizationService.Instance.GetString(key)` returns the key itself when missing; `Format(key, args)` uses current culture (`{0:N0}`, `{0:0.####}` etc.). English is the base dictionary, selected language overlays it.
- `HelpContentService.GetVersionText(assembly)`: assembly informational version with everything from the first `+` removed, else `"{Major}.{Minor}.{Build}"`, else `"0.1.0"`. Used for `created_by`, update check, startup splash.

---

## 2. OSM API client (`OsmApiClient`)

### 2.1 Constants (verified)

| Constant | Value |
|---|---|
| `DefaultApiBaseUrl` | `https://api.openstreetmap.org/` |
| `DefaultOverpassMapUrl` | `https://overpass-api.de/api/map` |
| `MaximumDownloadArea` | `0.25` square degrees (standard `/api/0.6/map` limit) |
| `MaximumOverpassDownloadArea` | `25` square degrees (hard safety cap) |
| `MaximumDownloadBytes` | `128 * 1024 * 1024` (128 MiB) for map, primitive, changeset, history responses |
| `MaximumIdsPerRequest` | `170` (multi-fetch batch size) |
| Per-request `User-Agent` | `WPF-OpenStreetmap-Editor/0.1` on every authorized/primitive request |
| `OsmDownloadStage` | `StandardApi`, `OverpassFallback`, `Importing` (Importing is reported by the caller after bytes arrive) |

Area = `(MaxLongitude - MinLongitude) * (MaxLatitude - MinLatitude)` (plain degree product, no cos(lat)).

### 2.2 URI construction, authentication, headers

- `CreateUri(apiBaseUrl, relativePath)` validates `apiBaseUrl` via `OsmAccountStore.Validate` (must be absolute `https`, or `http` only if loopback), appends `/` if missing, then resolves the relative path (`api/0.6/...`).
- `OsmAccountCredential(Method, UserName, Secret).ApplyTo(request)`:
  - `Secret` blank → `InvalidDataException` with key `Osm.Auth.MissingPassword` ("The OSM account is missing a password.") for Basic or `Osm.Auth.MissingToken` ("The OSM account is missing an access token.") for OAuth2.
  - `OAuth2` → `Authorization: Bearer <Secret.Trim()>`.
  - `BasicPassword` → `UserName` blank → `Osm.Auth.MissingUserName` ("The OSM account is missing a user name."); else `Authorization: Basic <base64(UTF8 "user:password")>` (password **not** trimmed).
  - Unknown enum → `Osm.Auth.UnsupportedMethod`.
- Authorized request body: `Content-Type: text/xml; charset=utf-8`, UTF-8 **without BOM**.
- `OsmApiClient` takes an injected `HttpClient`; it never creates or disposes one. MainWindow uses a single static `HttpClient { Timeout = 3 min }` shared by API, BetterID AI, and relation-member downloads. That client has **no default User-Agent**; map downloads (`/api/0.6/map`, Overpass) therefore send none today — the port should always send a descriptive UA (§16.9).
- All XML parsing of untrusted API responses uses DTD prohibited + null resolver, **except** `GetUserDisplayNameAsync`, which uses plain `XDocument.Parse` — the port should prohibit DTD everywhere.

### 2.3 Endpoint table (verified)

| Operation | Method | Path (relative to base, or full URL) | Auth | Success body |
|---|---|---|---|---|
| Map download (standard) | GET | `api/0.6/map?bbox={minLon,minLat,maxLon,maxLat}` | public | OSM XML (`<osm>`) |
| Map download (Overpass) | GET | `https://overpass-api.de/api/map?bbox={…}` | public | OSM XML |
| Primitive multi-fetch | GET | `api/0.6/nodes?nodes=1,2,…`, `ways?ways=…`, `relations?relations=…` | public | `<osm>` |
| Changeset download | GET | `api/0.6/changeset/{id}/download` | public | `<osmChange>` |
| Primitive history | GET | `api/0.6/{node\|way\|relation}/{id}/history` | public | `<osm>` |
| User details | GET | `api/0.6/user/details` | Basic or Bearer | `<osm><user display_name="…"/></osm>` |
| Changeset create | PUT | `api/0.6/changeset/create` | Bearer/Basic | plain integer changeset id |
| Upload diff | POST | `api/0.6/changeset/{id}/upload` | Bearer/Basic | `<diffResult>` XML |
| Changeset close | PUT | `api/0.6/changeset/{id}/close` | Bearer/Basic | empty body |

### 2.4 Map download / bbox flow (verified)

`DownloadMapAsync(apiBaseUrl, bounds, progress?, ct) -> Data`:

1. `ValidateDownloadBounds(bounds)`:
   - Invalid coordinates (`!IsValid`, lon outside `[-180,180]`, lat outside `[-90,90]`, or degenerate `minLon == maxLon` or `minLat == maxLat`) → `InvalidDataException("OSM 下载范围无效。")` (hard-coded Chinese).
   - Area > 25 → `InvalidDataException($"框选区域面积为 {area:0.####} 平方度，超过可安全下载的 {25:0.##} 平方度上限。请缩小范围后重试。")`.
   - Separate `ValidateBounds` (area > 0.25 → `InvalidDataException` "…超过 OSM API 的 0.25 平方度限制。") exists and is unit-tested but not used by the UI; `RequiresOverpassFallback(bounds)` = validates coordinates then `area > 0.25`.
2. Build `bbox = "$minLon,$minLat,$maxLon,$maxLat"` with each double formatted round-trip (`"R"`, invariant culture).
3. If `area > 0.25`: report `OverpassFallback`, GET Overpass directly; failures surface as `HttpRequestException` (status preserved) — **not** wrapped.
4. Else: report `StandardApi`; GET `{base}api/0.6/map?bbox=…`.
   - If it throws `HttpRequestException` whose status is `400`, `413 (RequestEntityTooLarge)` or `414 (RequestUriTooLong)`: log `"OSM map API rejected the selected bounds; retrying with Overpass"`, report `OverpassFallback`, GET Overpass. If the Overpass attempt then fails with anything except cancellation, throw `OsmDownloadFallbackException(standardError, fallbackError)` (message "OSM 标准接口和 Overpass 回退接口均未能下载该区域。").
   - Any other status (429, 5xx, …) does not fall back.
5. Both GETs: `EnsureSuccessStatusCode()` first (so non-2xx keeps status on `HttpRequestException` without reading the body), then reject if `Content-Length > 128 MiB` or streamed bytes exceed 128 MiB (`SpatialDataLimitException`: standard/Overpass message "OSM 下载响应超过 128 MB 安全上限，请缩小框选区域。"). Read with `ResponseHeadersRead`, 80 KiB buffer.

Caller (`MainWindow.DownloadOsmBoundsAsync`): confirm discarding unsaved edits (`Main.Discard.OsmDownload`); base URL = active account's `ApiBaseUrl` or default; on success report `Importing`, write bytes to temp file `%TEMP%/WPF-OpenStreetmap-Editor/osm-download-<guid>.osm`, import with `SpatialDataService.ImportAsync`, set document name (`Main.OsmDownloadDocumentName` with local time), `ActiveDataLayer.DownloadBounds = bounds`, `SourcePath = null`, `SourceFormat = OsmXml`, `MarkClean(compactOsmHistory: true)`, delete the temp file in `finally`.

### 2.5 Primitive download (relation-member follow-up; verified)

`DownloadPrimitivesAsync(apiBaseUrl, requestedMembers, ct) -> OsmPrimitiveDownloadResult(Xml, MissingMembers)`:

1. Keep members with `Id > 0`, distinct by `(Type, Id)`. Empty input → `<osm version="0.6" />`, no missing.
2. For each type in enum order (Node, Way, Relation): fetch its ids in batches of 170 via `api/0.6/{nodes|ways|relations}?{plural}={comma ids}`.
   - Each response requires `< 128 MiB`; non-success → read body (capped) and throw `OsmApiException(status, body)`.
   - On `404 NotFound` or `410 Gone`: if the batch has > 1 id, split in half recursively; if a single id fails, add `(type, id)` to `missing`.
   - Any other HTTP error propagates immediately (no split).
   - Parse `<osm>` children named `node|way|relation` with a positive-parseable `id`; store raw clones keyed by `(type, id)`.
3. Collect every `<nd ref>` from downloaded ways (positive ids, distinct) and run one more Node fetch with the same batching/splitting logic (no dedupe against already-downloaded nodes — re-fetching is allowed).
4. Serialize `<osm version="0.6" generator="WPF-OpenStreetmap-Editor">` containing every downloaded primitive (insertion order: requested types in order, then way nodes), as a string. Missing list becomes `OsmRelationMember(type, id, "")`.

Notes: relations are **not** expanded recursively — only the requested members and the nodes of downloaded ways. Multi-fetch 404 from the live API can mean "one or more ids missing"; the splitting loop isolates them. `MaximumIdsPerRequest = 170` stays below OSM's multi-fetch limits.

### 2.6 Read-only helpers (verified)

- `DownloadChangesetAsync(base, changesetId)`: `id <= 0` → `ArgumentOutOfRangeException`; GET `api/0.6/changeset/{id}/download`, UTF-8 decode.
- `DownloadPrimitiveHistoryAsync(base, type, id)`: `id <= 0` → `ArgumentOutOfRangeException`; GET `api/0.6/{node|way|relation}/{id}/history`, UTF-8 decode; 404/410 throws `OsmApiException` (callers do not catch it).
- `GetUserDisplayNameAsync(base, credential or accessToken)`: GET `api/0.6/user/details` with auth + UA; `EnsureSuccessStatusCode` (throws `HttpRequestException`, not `OsmApiException`); returns `//user/@display_name`, fallback `"已验证账号"` (hard-coded Chinese; port: key e.g. `Osm.Auth.VerifiedAccount`).

### 2.7 Changeset create / close (verified)

`CreateChangesetAsync(base, credential, comment, source = null, reviewRequested = false)` → PUT `api/0.6/changeset/create`, XML body:

```xml
<osm><changeset>
  <tag k="created_by" v="WPF-OpenStreetmap-Editor-{version}"/>
  <tag k="comment" v="{comment}"/>
  <tag k="source" v="{source.Trim()}"/>        <!-- only if non-blank -->
  <tag k="review_requested" v="yes"/>          <!-- only if requested -->
  <!-- extraTags: e.g. reverts="123" -->
</changeset></osm>
```

Tag order is exactly: `created_by`, `comment`, optional `source`, optional `review_requested`, then extras. `CreateRevertChangesetAsync(base, credential, revertedChangesetId, comment)` adds `reverts = "<id>"` only (no source/review). Response body is trimmed and parsed as `Int64`; failure → `InvalidDataException("OSM API 返回了无效的变更集 ID。")`. Non-2xx → `OsmApiException(status, body)`. Service emits no retry; comment/source are not validated here.

`CloseChangesetAsync(base, credential, changesetId)`: PUT `api/0.6/changeset/{id}/close`, no body, `EnsureSuccessStatusCode` → **plain `HttpRequestException`** on failure (not `OsmApiException`). Callers (upload `finally`, revert `finally`, CLI `finally`) catch `Exception`.

### 2.8 Upload request & gzip retry (verified)

`UploadChangesAsync(base, credential, changesetId, changeXml) -> String`:

1. POST `api/0.6/changeset/{id}/upload`, `Content-Type: text/xml; charset=utf-8`, UA + auth.
2. Not 413 → `EnsureSuccessStatusCode` (`HttpRequestException` mapped to `OsmApiException` with body) → return body.
3. On `413 RequestEntityTooLarge`: log `"OSM upload request returned HTTP 413 before gzip retry; responseBody=…"`; gzip `UTF8(changeXml)` at optimal compression; POST again with identical URL/auth/UA, `Content-Type: text/xml; charset=utf-8`, `Content-Encoding: gzip`. Log `"OSM gzip upload retry returned HTTP {status}; responseBody=…"`.
   - Retry returns `415 UnsupportedMediaType` or `501 NotImplemented` → throw `OsmApiException` carrying the **original 413 status and original body** (the upload is then treated as a size failure by the coordinator, which may split the batch).
   - Retry returns any other non-2xx → `OsmApiException(retry status, retry body)`.
   - Retry 2xx → return retry body.
4. The coordinator sees the retried 413 as a normal 413 and decides: rotate changeset (bbox limit), split batch, or fail.

### 2.9 Error types (verified)

`OsmApiException : HttpRequestException`: `ResponseStatusCode`, `ResponseBody`, plus batch context fields set once by the coordinator: `UploadBatchLabel`, `UploadBatchOperation`, `UploadBatchObjects`, `UploadBatchObjectCount`, `UploadBatchXmlBytes`, `UploadSuccessfulBatches`. Computed properties:

- `IsChangesetBoundingBoxLimitExceeded` = status `413` **and** body contains `"Changeset bounding box size limit exceeded"` (ordinal, case-insensitive).
- `IsInsufficientWritePermission` = status `403` **or** body contains (case-insensitive):
  - `"write_api"`, **or**
  - `"write"` together with any of `"permission"`, `"scope"`, `"access"`, **or**
  - `"insufficient"` together with `"permission"` or `"scope"`.

Other errors: `OsmDownloadFallbackException(StandardApiError, FallbackError)`; `SpatialDataLimitException(message)` (plain `IOException`); `OsmRevertCloseException(ChangesetId, InnerException)`; `BetterIdAiException(message, statusCode?)`; invalid-data/validation errors are `InvalidDataException` whose `Message` is shown raw.

### 2.10 Download error mapping (`OsmDownloadErrorFormatter.GetMessage(ex)`; verified + tests)

| Exception (first match wins) | Result | English text |
|---|---|---|
| `SpatialDataLimitException` or `InvalidDataException` | `ex.Message` verbatim | (already localized or hard-coded) |
| `OsmDownloadFallbackException` | key `Osm.Download.Error.FallbackFailed` | "The OSM standard API and Overpass API could not process this area. Shrink the selected area and try again." |
| `HttpRequestException { StatusCode: 400 }` | key `Osm.Download.Error.BadRequest` | "The OSM server rejected this area. Shrink the selected area and try again." |
| `HttpRequestException { StatusCode: 429 }` | key `Osm.Download.Error.TooManyRequests` | "The OSM server received too many requests. Try again later." |
| `HttpRequestException { StatusCode: s }` | key `Osm.Download.Error.HttpStatus`, `(int)s` | "The OSM server returned HTTP {0}. Try again later." |
| `TaskCanceledException` or `TimeoutException` | key `Osm.Download.Error.Timeout` | "The connection to the OSM server timed out. Check the network and try again." |
| `HttpRequestException` (no status) | key `Osm.Download.Error.Connection` | "Could not connect to the OSM server. Check the network and try again." |
| anything else | key `Osm.Download.Error.Generic` | "OSM download failed. Try again later." |

Raw exception messages are never shown for HTTP/connection failures (tests assert `"Bad Request"` / `"Connection refused"` do not leak). **Verified quirk:** in `OsmDownloadWindow.Download_Click` the `catch (OperationCanceledException)` clause precedes `catch (Exception)`, and .NET `HttpClient` timeouts throw `TaskCanceledException : OperationCanceledException`, so timeouts currently show "Download canceled. Adjust the selected area and try again." instead of the timeout string. On macOS, `URLError.timedOut` and `URLError.cancelled` are distinct — implement the intended mapping (timeout → `Osm.Download.Error.Timeout`; user cancel → `Osm.Download.CanceledRetry`) and record as an approved deviation.

`Osm.Download.Error.*` keys are also used elsewhere? No — only this formatter.

### 2.11 Limits, timeouts, retries (verified summary)

| Client | Timeout | Retries |
|---|---|---|
| OSM API in MainWindow / CLI | 3 min per request (shared `HttpClient`) | none except: Overpass fallback (400/413/414), gzip retry (413), batch split (413), changeset rotation (bbox 413), history fetch concurrency ≤ 4 |
| OAuth20Service default client | 100 s (`HttpClient` default) | callback wait 2 min; no port retry when `RedirectUri` set |
| Account "Validate" button | 20 s | none |
| Nominatim search | 20 s | none (Nominatim policy is ~1 req/s; UI does not throttle — proposal: debounce + min interval) |
| App update check | 4 s (linked CTS) | none |
| Startup tile probe | 4 s per tile, ≤ 4 concurrent | none |
| Startup update probe | 4 s | none |

There is **no** `Retry-After` handling, no 429/5xx retry, and no exponential backoff anywhere. Upload 413 is the only automatic retry family.

---

## 3. Upload pipeline

### 3.1 Change document build & placeholder IDs (verified, `OsmChangeSerializer`)

`OsmChangeSerializer.Build(document, changesetId) -> OsmChangeBuildResult` synchronises a projected copy of the document into an `OsmDataset`, compares it to the original dataset (or a dataset reconstructed from `OriginalFeatures`), and emits:

```xml
<?xml version="1.0" encoding="utf-8"?>
<osmChange version="0.6" generator="WPF-OpenStreetmap-Editor">
  <create>  nodes(id<0 asc), then ways(id<0 asc), then relations(id<0 asc) </create>
  <modify>  nodes/ways/relations with id>=0 that differ from original (id asc) </modify>
  <delete if-unused="true"> relations(id desc), ways(id desc), nodes(id desc) absent from current </delete>
</osmChange>
```

- Empty sections are omitted. The preview dialog is built with `changesetId = 0`; after creating the changeset the document is rebuilt with the real id.
- Creates use negative placeholder ids (`-1, -2, …` per type); `version` defaults to `1`. Ways list `<nd ref="…">` (may be negative); relations list `<member type ref role>` (may be negative). Tags sorted ordinal, keys starting with `_` and empty keys skipped.
- Modifies carry current `version` and `changeset`; deletes carry only `id`, `version`, `changeset` and sit under `<delete if-unused="true">`.
- Equality for "changed": version, coordinates/node list/member list, and tags all equal (ordinal tag order).
- `References` maps each feature's `Osm` primitive `(Type, OldId)` to the source `MapFeature`; `WayNodePlans` records each way feature's planned node ids.

### 3.2 Strategies & batch plan (verified)

`OsmUploadStrategy` = `SingleRequest`, `Chunked`, `IndividualObjects`. `DefaultChunkSize = 1000`.

- SingleRequest: one POST with the whole document; on failure may fall back (below).
- Chunked: `batchLimit = chunkSize` (must be > 0; else `ArgumentOutOfRangeException`).
- IndividualObjects: `batchLimit = 1`.
- Fallback from SingleRequest after 413 uses `DefaultChunkSize = 1000`.
- `CreateBatches` splits in nine phases in this exact order, preserving document order inside each phase and chunking each phase by `batchLimit`: `create node`, `create way`, `create relation`, `modify node`, `modify way`, `modify relation`, `delete relation`, `delete way`, `delete node`. Each batch XML is `<osmChange …><one operation>…</one operation></osmChange>`.
- Before each batch upload: remap references using all mappings learned so far, then set every primitive's `changeset` attribute to the current changeset id. Reference remap rules: primitive `@id`; `<nd @ref>` via node mapping; `<member @ref>` via mapping keyed by the member's `type`. Appendices `<tag>` untouched.

### 3.3 Single-request path (verified)

1. Log start: `OSM upload started: strategy=…; objects=N; chunkSize=K.`
2. POST; on success `ParseDiffMappings` + `ValidateResponseCoversBatch` against the submitted root; report progress `("1/1", "single request", totalObjects)`; log success with body (newlines flattened).
3. On `OsmApiException`:
   - Stamp batch context `("1/1", "single request", objectIds, totalObjects, xmlBytes)`.
   - If `IsChangesetBoundingBoxLimitExceeded` **and** a create-changeset callback was supplied: call it, re-stamp the XML with the new changeset id, retry the single request once.
     - Retry succeeds → validate, report, return.
     - Retry `OsmApiException` → stamp context; if retry status is 413 continue to chunk fallback; otherwise rethrow (also if bbox error repeated).
   - Else if status != 413 → rethrow.
   - Status 413 (and rotation not applicable/exhausted) → fall through to chunked path with `DefaultChunkSize`.
4. Any non-`OsmApiException` → log and rethrow.

### 3.4 Batch path & 413 splitting (verified)

For each initial batch (`batchLabel = "{index+1}/{count}"`), `UploadBatchAsync`:

1. Log `OSM upload batch sending: batch=…; operation=…; objectCount=…; objects=…; xmlBytes=….` (`DescribeObjects` = first 8 primitives as `type id`, then `... +N`).
2. POST `UploadChangesAsync`. On success: `ParseDiffMappings`, `ValidateResponseCoversBatch`, merge mappings, append raw `<diffResult>` children to the combined result, `ApplyPartialDiffResult(document, build, batchXml, accumulatedMappings)`, append label to `successfulBatches`, report progress, log success, return.
3. On `OsmApiException`:
   - Stamp context with label, operation (first child section name), objects, objectCount, xmlBytes, comma-joined `successfulBatches`; log failure.
   - If bbox-limit and rotation allowed and callback exists: create a new changeset, re-stamp the batch and retry **once** (`allowChangesetRotation = false`); if that retry fails, no further rotation.
   - If status == 413 and `objectCount > 1`: log split, split the operation's children at `count / 2` into left/right batches labelled `"{label}.1"` and `"{label}.2"`; upload left; remap right references against updated mappings and re-stamp changeset id; upload right; return its response.
   - Otherwise rethrow (including 413 for a single object, 409 Conflict, 401/403, 429, 5xx, …).
4. Any other exception → log with body/error and rethrow.
5. Final return of the coordinator = `<diffResult>` containing all elements collected from every successful batch (formatted XML).

Progress (`OsmUploadProgress(BatchLabel, Operation, BatchObjectCount, CompletedObjectCount, TotalObjectCount)`): reported once per succeeded batch/split piece; `CompletedObjectCount` accumulates; callback exceptions are logged, never fail the upload. `TotalObjectCount` = all `node|way|relation` descendants of the original change XML.

### 3.5 diffResult parsing, coverage, partial application (verified)

- `ParseDiffMappings(xml)` reads root children (`node|way|relation`), keeps entries where **all three** of `old_id`, `new_id`, `new_version` parse, and returns `[(type, old_id): (new_id, new_version)]`. Entries missing any attribute are silently dropped. Root is not checked for `<diffResult>` here.
- `ValidateResponseCoversBatch(batchRoot, mappings)` requires every primitive in the batch, keyed by its `id` attribute (negative placeholders allowed), to be present in mappings; each primitive must have an `id` (else `InvalidDataException("OSM change object is missing an ID.")`); missing → `InvalidDataException("OSM API diffResult did not include {type} {id}.")`.
- `ApplyPartialDiffResult`: clones `build.Dataset`, applies mappings to the whole dataset (`Nodes/Ways/Relations` keys, way `NodeIds`, relation member ids, then normalizes temp ids), then for this batch only: delete operation → remove mapped primitive from current & original datasets; create/modify → copy mapped primitive from target dataset into current & original; update features referenced by this batch (new id/version, node coordinates, way node refs/geometry/tags, relation tags) and `document.ApplyPartialOsmUploadHistory(current, original, updatedFeatures, deletedObjects)`. Earlier successful batches stay applied; remaining edits remain dirty. `document.IsDirty` stays `true` until a full, covering `ApplyDiffResult` runs.
- `ApplyDiffResult(document, build, responseXml)` (called by MainWindow/CLI after the coordinator returns, even after chunked partial application): parse mappings from the **combined** response, require coverage of every primitive in the original `build.Xml` (else `InvalidDataException` and document stays dirty), clone `build.Dataset`, apply mappings, `EnsureNoUnmappedTemporaryIds` (any remaining negative node/way/relation id → `InvalidDataException "OSM API did not return a mapping for new node {id}."` etc.), swap into `document.Osm`, update all feature metadata (`Id`, `Version`, geometry node points, way node references, geometry type Polygon if ≥4 points and first == last, tags from dataset), invalidate spatial index, `MarkClean()`.
- Combined response from chunking contains each original primitive's `old_id` = the id it was submitted with (placeholder or existing id). Split/remap only affects references inside later batches, not each primitive's own original id.

### 3.6 Conflict detection (verified as "server-authoritative")

- There is **no client-side version pre-check** for normal uploads. The document is built from current versions; OSM rejects stale versions with `409 Conflict` (or `412` for referential problems). Any non-413 `OsmApiException` is rethrown unchanged; the UI shows status + server body and keeps the document dirty. Already-applied batches stay applied.
- Deletes use `if-unused="true"`, so OSM may skip an in-use delete instead of failing. Unverified server detail: whether a skipped delete still yields a complete `old_id/new_id/new_version` diffResult entry. This implementation treats any missing entry as a coverage failure (`InvalidDataException`) — verify against the live API and decide in the port (options: accept `old_id`-only entries for deletes and leave that primitive un-deleted + dirty, or match current strict behavior).
- Revert performs its own version/state checks and intentionally omits `if-unused` (see §5), so any server conflict fails the entire revert changeset.

### 3.7 Incomplete relation check (`OsmRelationCompleteness`; verified + tests)

- `FindMissingMembers(dataset, relation)` = members whose `(Type, Id)` is absent from `dataset.Nodes/Ways/Relations`.
- `FindIncompleteUploadedRelations(document, build)`:
  - Parse `build.Xml`; collect distinct sorted `relation` ids inside `<create>` and `<modify>` only (deleted relations ignored).
  - For each id, union missing members of `document.OriginalOsm[relationId]` (if loaded) and `build.Dataset.Relations[relationId]` (if present). "Missing" is evaluated against each respective dataset.
  - Emit `IncompleteRelationUpload(RelationId, MissingMemberCount)` when the union is non-empty. `IncompleteRelationUploadReport.Relations`, `HasIncompleteRelations`, `MissingMemberCount` (sum).
- Consequence: editing any tag of a relation that references un-downloaded members warns; removing a locally missing member still warns (it was missing in the original); an untouched incomplete relation does not warn.
- Used in `OsmUploadWindow` to show `Osm.Upload.IncompleteRelationsWarning` ("{0:N0} relations in this upload reference {1:N0} member objects that are not downloaded locally. Verify their membership before uploading.") and to gate the upload with a Yes/No confirmation (`Osm.Upload.IncompleteRelationsConfirm`, default No).

### 3.8 MainWindow orchestration (verified)

1. Commit pending interactive edits; require document; require active account (otherwise open account manager) and stored credential (`Main.OsmUpload.NoCredential`); build preview with changeset 0 (`Main.OsmUpload.NoChanges` if empty).
2. Open `OsmUploadWindow(account, preview, previewFactory, metadataUpdater, document, aiClient)`; if dialog not confirmed and `MetadataChanged` was set → mark dirty and refresh.
3. Create changeset with `(comment, source, reviewRequested)`; remember every id created (for closing).
4. Rebuild change XML with the real changeset id; `UploadAsync` with strategy, chunkSize, rotation callback (creates another changeset with same comment/source/review and appends id), optional progress callback (debug toasts only).
5. On success: `ApplyDiffResult`, clear undo stack, refresh UI, status `Main.OsmUpload.Completed` ("Uploaded to OSM changeset {0}.") or `Main.OsmUpload.CompletedMultiple` ("Uploaded to OSM changesets {0}." with comma-joined ids), toast.
6. On `OsmApiException`: refresh UI (show partial progress), status `Main.OsmUpload.Failed`; notification text = `Main.OsmUpload.FailedWithStatus` ("OSM upload failed (HTTP {0}).") + optional `Main.OsmUpload.BatchFailureDetails` ("Failed batch: {0}; operation: {1}; objects: {2}; count: {3}; request XML: {4} bytes; previously successful: {5}", empty → `Main.OsmUpload.NoSuccessfulBatches` "none") + optional `Main.OsmUpload.ServerResponse` ("Server response: {0}"). If `IsInsufficientWritePermission` → modal `OsmUploadErrorWindow` with `Main.OsmUpload.WritePermissionRequired` ("This account does not have permission to write to OSM. Reconnect it and grant the write_api permission before retrying."); else if 401 → modal with `Main.OsmUpload.AuthenticationFailed` ("OSM rejected the account credentials. Check the saved credentials or reconnect the account, then try again.").
7. Other exceptions: log, status `Main.OsmUpload.Failed`, toast.
8. `finally`: close every created changeset with `CancellationToken.None`; close failures only logged. Window `IsEnabled` toggled around the operation.

---

## 4. Relation member follow-up download (`OsmRelationMemberDownloadService`; verified + tests)

`DownloadMissingMembersAsync(document, relationId, apiBaseUrl, ct) -> OsmRelationMemberDownloadResult(DownloadedPrimitiveCount, StillMissingMembers)`:

Preconditions: `document.Osm != null` (else `InvalidOperationException`), relation exists in `document.Osm.Relations` (else `InvalidOperationException`), non-blank `apiBaseUrl`. Also called from the relation editor with active account base URL or default.

1. Compute missing members (`OsmRelationCompleteness.FindMissingMembers`); none → `(0, [])`.
2. Record whether the relation's existing feature geometry is unchanged from a freshly computed geometry from current data (`OsmDocumentSync.CreateRelationFeature`; same geometry type, part count, point sequences). Only then may geometry be refreshed afterwards.
3. `api.DownloadPrimitivesAsync(base, missingMembers)` (includes nodes of downloaded ways).
4. Import returned XML through `OsmSpatialFormat.ReadXml` (`SpatialImportOptions`, no progress) to obtain dataset + features.
5. Merge incoming nodes/ways/relations into `document.Osm` **and** `document.OriginalOsm` (baseline) only when absent in current (`TryAdd`); count inserted. Features are appended when no existing feature has the same `(PrimitiveType, Id)` and no existing feature shares the same feature `Id`.
6. If geometry was unchanged and feature exists: replace geometry type and all parts from recomputed relation feature, invalidate geometry.
7. `document.InvalidateSpatialIndex()`; recompute still-missing against the relation; return inserted count (nodes + ways + relations actually added) and remaining missing members. Members are never removed from the relation, and the document is not marked dirty.

Relation editor expects: **NotFound for all requested** → result `(0, [requested members])` (API splitting isolates single-id 404s). Tests confirm a way plus its 3 nodes returns `DownloadedPrimitiveCount = 4` and refreshes a multipolygon from 1 to 2 parts; and a route relation with way 100 + nodes 1,2 returns `3`.

---

## 5. Revert (`OsmRevertService`; verified + tests)

Constants: `MaximumCommentLength = 255`, `MaximumConcurrentHistoryRequests = 4`, primitive names `node|way|relation`. `OsmRevertItem(Type, Id, ActionKey, StatusKey, IsReady)`; `OsmRevertPlan(ChangesetId, Items, ChangeXml)` with `ReadyCount`, `SkippedCount`. The local open map is never modified.

### 5.1 `PrepareAsync(apiBaseUrl, changesetId)` (no auth needed)

1. GET `changeset/{id}/download`; parse `<osmChange>` (DTD prohibited). Allowed operations:
   - `create`: each child primitive becomes a change `(Old = null, Type, Id, New = element, IsDelete = false)`.
   - `modify`: requires `<old>` and `<new>` sets paired by `(type,id)`; every new must match an old and no old may remain (`InvalidDataException` otherwise). `IsDelete = false`.
   - `delete`: `<old>`+`<new>` → paired (`IsDelete = true`); `<old>` only → each child of old is both old and new (`IsDelete = true`); bare children → same; `<new>` only → `InvalidDataException`; empty → `InvalidDataException`.
   - Other operations → `InvalidDataException`; duplicate `(Type, Id)` → `InvalidDataException`. Empty changeset → `InvalidDataException("The changeset contains no supported OSM primitives.")`.
2. Fetch current versions for **all** changed primitives via `DownloadPrimitivesAsync`. (A primitive that returns 404/410 is simply absent from current; if it is a delete entry, history is used.)
3. For every change with `IsDeleteOperation` (only the delete section), fetch history `api/0.6/{type}/{id}/history` with max 4 concurrent tasks and keep the highest-version primitive for that type/id (`ParseLatestHistoryPrimitive`). A history 404/410 throws `OsmApiException` and fails the whole `PrepareAsync` (not caught).
4. For each change (in changeset XML order):
   - `key = (Type, Id)`; `isDeletedInTarget = IsDeleteOperation || New.@visible == "false"`.
   - `expectedVersion = New.@version`.
   - If `IsDeleteOperation`: override `current` with the history primitive (if non-null) and override `expectedVersion` with its version.
   - **Skip** (`IsReady = false`) if any of:
     - `current == null` → status `Osm.Revert.Status.Missing` ("Skipped: current version unavailable");
     - `current.@version != expectedVersion` → status `Osm.Revert.Status.Changed`;
     - `IsDeleteOperation && New.@visible == "false" && New.@version != expectedVersion` → `Changed`;
     - `(current.@visible == "false") != isDeletedInTarget` → `Changed` (e.g. object was restored after the target delete, or deleted after the target create/modify);
     - `IsDeleteOperation && current.@changeset != targetChangesetId` → `Changed` (latest deletion happened in another changeset, or object version moved on).
   - Ready candidate otherwise:
     - `Old == null` (target created it) → action **delete**; `IsDelete = true`; expected version = target version.
     - `Old.@visible == "false"` → `InvalidDataException("The changeset contains an unsupported invisible previous version.")`.
     - else `Old != null` → action **restore/modify** (`IsDelete = false`; undelete flag when the target operation was `delete`).
   - Action keys: `Osm.Revert.Action.Delete` (old null), `Osm.Revert.Action.Restore` (delete op), `Osm.Revert.Action.Modify`; status `Osm.Revert.Status.Ready`.
5. `BuildChangeXml(ready, expectedVersion)` — root `<osmChange version="0.6">` (no generator, compact):
   - `<modify>` (only if non-empty): ready non-delete candidates ordered node, way, relation. Each primitive is a copy of `Old` with attributes filtered: nodes keep only `id, version, lat, lon, visible`; ways/relations keep only `id, version, visible` (member/nd/tag children are kept). Set `id`, `version = expectedVersion`, `changeset = "0"`; if the target operation was `delete` (undelete) set `visible="true"`, else remove `visible`. A node lacking `lat`/`lon` → `InvalidDataException`.
   - `<delete>` (only if non-empty): candidates ordered relation, way, node; each `<type id version changeset="0"/>`; **no `if-unused` attribute**.

### 5.2 `UploadAsync(apiBaseUrl, credential, plan, reason) -> newChangesetId`

1. Validate: trimmed reason non-empty (`Osm.Revert.ReasonRequired` "Enter a reason for the revert."); `comment = "Revert changeset {plan.ChangesetId}: {reason}"`; `comment.Length > 255` → `Osm.Revert.ReasonTooLong` ("The reason is too long to fit in the OSM changeset comment."); `ReadyCount == 0` → `InvalidOperationException`.
2. Create revert changeset: `CreateRevertChangesetAsync(base, credential, plan.ChangesetId, comment)` (tags `created_by`, `comment`, `reverts`). Displayed comment in tests: `"Revert changeset 12: test reason"`.
3. Set `changeset` attribute on every primitive in `plan.ChangeXml` to the new changeset id, POST upload once (gzip retry inside `UploadChangesAsync`; no chunking, no rotation).
4. `ValidateDiffResult(response, plan)`: root must be `<diffResult>`; collect `(type, old_id)` from all primitive children; every ready plan item must appear, else `InvalidDataException("OSM accepted the revert upload but its diff result did not report every planned object. Check the new changeset before retrying.")`.
5. `finally`: always `CloseChangesetAsync(..., CancellationToken.None)`.
   - Upload succeeded, close failed → log `"Failed to close OSM revert changeset {id}"` and throw `OsmRevertCloseException(changesetId, closeError)` (message "The revert was uploaded, but the changeset could not be closed.").
   - Upload failed and close failed → close error only logged; upload error propagates.
6. Request order verified: `/api/0.6/changeset/create` → `/api/0.6/changeset/{new}/upload` → `/api/0.6/changeset/{new}/close`.

### 5.3 `OsmRevertWindow` behavior (verified)

- Inputs: changeset id text (parsed with `NumberStyles.None`, must be positive; not trimmed), reason (max length 200 UI), Review button, item list (Object `"{primitive} {id}"`, Action, Status localized), summary, confirm checkbox, Upload button, Cancel.
- Review: clears plan/confirm; invalid id → `Osm.Revert.InvalidChangesetId`; busy cursor/locked inputs while `PrepareAsync`; rows rendered from plan; summary `Osm.Revert.Summary` ("Ready to revert: {0:N0}; skipped as changed or missing: {1:N0}"); confirm enabled iff `ReadyCount > 0`; status `Osm.Revert.ReviewComplete` or `Osm.Revert.NothingSafeToUpload`. Errors: `OsmApiException` → `Osm.Revert.RequestFailed` ("Could not review the changeset (HTTP {0}). {1}", status + `ResponseBody.Trim()`); other → `Osm.Revert.Error` ("Revert failed: {0}"). Both logged.
- Upload (enabled iff not busy, `ReadyCount > 0`, confirm checked): success → `UploadedChangesetId`, status `Osm.Revert.Uploaded` ("Revert uploaded in changeset {0}."), closes with `true`. `OsmRevertCloseException` → `UploadedChangesetId`, `UploadWarning` = `Osm.Revert.UploadedCloseFailed` ("The revert was uploaded as changeset {0}, but it could not be confirmed as closed: {1}. Check its status in OSM."), closes with `true`. `OsmApiException` → status `Osm.Revert.UploadFailed` ("Revert upload failed (HTTP {0}).{1}", newline + trimmed body), toast callback; if 401/403 additionally modal `OsmUploadErrorWindow` with `Osm.Revert.AuthorizationFailed` ("OSM rejected the upload (HTTP {0}). Reauthorize the account or check that it has write access."). Other exceptions → `Osm.Revert.Error` + toast.
- Closing is blocked while busy (unless the upload path set `_allowClose`); Cancel is disabled while busy. MainWindow (on dialog `true`): status/toast = `UploadWarning` or `Osm.Revert.UploadNotification` ("Reverted changeset {0} in new changeset {1}.").
- Static texts: description `Osm.Revert.Description` ("Review a proposed inverse of an OSM changeset. This creates a new changeset; it does not remove or rewrite the original history."), safety warning `Osm.Revert.SafetyWarning` ("Objects changed since the target changeset are skipped. The OSM server checks object versions and references during upload; if any planned edit is no longer safe, it rejects the complete changeset. The open local map is not modified."), confirm `Osm.Revert.Confirm` ("I reviewed the proposed changes and want to upload this revert.").

---

## 6. OAuth 2.0 and account management

### 6.1 Flow parameters (verified)

| Item | Value |
|---|---|
| Authorize endpoint | `https://www.openstreetmap.org/oauth2/authorize` |
| Token endpoint | `https://www.openstreetmap.org/oauth2/token` |
| Grant | Authorization Code + PKCE (S256) |
| Default client id | `8aNtmJVOyAGmqmcNugbM3m35K33-nlfv2_fm0Q-bYJM` |
| Default redirect | `http://127.0.0.1:8111/oauth_authorization` (`CallbackPath = /oauth_authorization`) |
| Default port / attempts | `8111`, up to 10 ports (`8111..8120`) **only when redirect URI is blank** |
| Callback timeout | 2 minutes |
| Default scopes | `read_prefs write_prefs write_api read_gpx write_gpx write_notes` |
| Request record | `OsmAuthorizationRequest(ClientId, ClientSecret, RedirectUri, Port, Scopes)`; UI always passes the account's OAuth fields and default scopes |
| Result record | `OsmAuthorizationResult(DisplayName, AccessToken, ExpiresAt)` — `ExpiresAt` is always `nil` |
| UA on token exchange | `WPF-OpenStreetmap-Editor/1.0` (OAuth client default) |

- PKCE: `state` and `code_verifier` are each 32 random bytes → base64url without padding (43 chars). `code_challenge = base64url(SHA256(ASCII(verifier)))`.
- Authorize URL query (this order): `response_type=code`, `client_id` (trimmed), `redirect_uri`, `scope` (space-joined), `state`, `code_challenge_method=S256`, `code_challenge`; values percent-escaped.
- Browser: opens authorize URL in the default browser (`Process.Start` shell execute); failure → `Osm.Auth.OpenBrowserFailed` ("Could not open the browser: {0}").
- After token: `GetUserDisplayNameAsync(account.ApiBaseUrl, accessToken)` → `DisplayName`; returned token is saved as the credential, never in metadata.

### 6.2 Loopback callback server contract (verified + tests)

- Raw `TcpListener` on `127.0.0.1` (IPv4 loopback only), no HTTP library.
- Listener selection: if `request.RedirectUri` non-blank → must parse and be loopback (`Uri.IsLoopback`: `localhost`, `127.0.0.1`, `::1`), else `Osm.Auth.InvalidRedirectUri`; bind that URI's port (single attempt; `SocketException` → `Osm.Auth.PortInUse` "Local port {0} is in use or unavailable."). Effective redirect URI = `uri.GetLeftPart(UriPartial.Path)` (scheme://host[:port]/path; query/fragment dropped). If blank → try `Port`, `Port+1`, … up to 10 ports; redirect URI `http://127.0.0.1:{port}/oauth_authorization`; all busy → `Osm.Auth.PortInUse(startPort)`.
- **Verified quirk:** the account form always pre-fills `OAuthRedirectUri`, so in practice only port 8111 is tried; a busy 8111 fails immediately instead of trying 8112.
- Accept loop: one TCP connection at a time; read request head byte-by-byte up to 8192 bytes until `\r\n\r\n`; take the request target from the first request line; parse query string (percent-decoded, `&` separated, `=` optional). If `state` is present and equals expected `state` (ordinal) → this is the callback. Path is **not** validated. Any other connection (e.g. `/favicon.ico`) receives `404`, HTML body `"This is not an OpenStreetMap authorization callback."`, then the loop continues. Tests: unrelated `/favicon.ico` followed by matching callback on a second connection.
- Waiting: linked CTS with 2-minute timeout. User cancellation → `OperationCanceledException` propagates. Timeout → `InvalidDataException` key `Osm.Auth.NoCallbackReceived` ("No authorization response was received. Did you complete the authorization in the browser?"). A callback whose state is wrong is treated as unrelated → 404 and the server waits until timeout (`Osm.Auth.StateMismatch` exists in strings but is never thrown).
- Callback handling (after state match):
  - Query `error` non-empty → respond `400`, title "Authorization denied", body = localized `Osm.Auth.AuthorizationDenied`; throw `InvalidDataException` with that key ("The authorization was denied in the browser."). The actual `error` value is ignored.
  - `code` missing/blank → respond `400`, title "Bad Request", body = `Osm.Auth.MissingAuthorizationCode`; throw same.
  - Else respond `200`, title "Success", body `"Authorization complete. You can close this tab and return to the application."`; continue with `code`.
- Response wire format: `HTTP/1.1 200 OK` / `400 Bad Request` (other codes as bare `HTTP/1.1 {code}`), `Content-Type: text/html; charset=utf-8`, `Content-Length`, `Connection: close`, UTF-8 HTML (`<h1>` title, `<p>` message; `& < >` escaped). Write errors (`IOException`) ignored.

### 6.3 Token exchange (verified)

POST `application/x-www-form-urlencoded` to token endpoint with `grant_type=authorization_code`, `client_id` (trimmed), `redirect_uri` (effective URI), `code`, `code_verifier`, plus `client_secret` (trimmed) only if non-blank. No refresh token requested/stored. Response handling:

- Parse JSON leniently (`null` on parse failure).
- Non-2xx: detail = `error_description` ?? `error` ?? (trimmed body truncated to 200 chars + `…`, or `"HTTP {code}"` if body blank); throw `InvalidDataException` `Osm.Auth.TokenExchangeFailed` ("Could not exchange the authorization code for a token: {0}").
- 2xx without a non-blank `access_token` → same key with detail `"missing access_token"`.

### 6.4 OAuth error keys (verified)

`Osm.Auth.MissingClientId` ("The OSM account is missing a Client ID for OAuth 2.0."), `Osm.Auth.PortInUse`, `Osm.Auth.TokenExchangeFailed`, `Osm.Auth.NoCallbackReceived`, `Osm.Auth.AuthorizationDenied`, `Osm.Auth.OpenBrowserFailed`, `Osm.Auth.InvalidRedirectUri` ("The OAuth redirect URI must be a loopback address (for example http://127.0.0.1:8111/oauth_authorization)."), `Osm.Auth.MissingAuthorizationCode` ("The authorization response did not contain an authorization code."), `Osm.Auth.MissingPassword`, `Osm.Auth.MissingToken`, `Osm.Auth.MissingUserName`, `Osm.Auth.UnsupportedMethod`, `Osm.Auth.StateMismatch` (unused).

### 6.5 macOS OAuth implementation guidance (proposal)

- **Primary: loopback server on `127.0.0.1`**, port 8111 (matching existing registrations and OAuth hint text `Osm.Accounts.OAuthHint`). On 10.13 neither `Network.framework` (`NWListener`, 10.14+) nor SwiftNIO (extra dependency) is needed:
  - ObjC (or C) helper using BSD sockets `socket(AF_INET, SOCK_STREAM, 0)`, `setsockopt(SO_REUSEADDR)`, `bind(127.0.0.1)`, `listen`, `accept` driven by a GCD `dispatch_source_t` on a serial queue (GCD available since 10.6). Set `SO_NOSIGPIPE` or use `send(..., MSG_NOSIGNAL)` and ignore `SIGPIPE` to avoid crashing when the browser closes early. Read until `\r\n\r\n` (cap 8192 bytes), parse the query, write the HTML response, close, and keep accepting until state matches or timeout. Handle `EINTR`.
  - Make redirect-port handling match the intended behavior: if the default redirect URI equals the default template and port 8111 is busy, try 8112..8120 and use `http://127.0.0.1:{port}/oauth_authorization` (OSM OAuth2 apps can register multiple redirect URIs; if only one is registered, fall back to the PortInUse error). Confirm the registered redirect URI for whichever client id is used.
  - Open the browser with `NSWorkspace.shared.open(url)`; failure → `Osm.Auth.OpenBrowserFailed`.
  - Sandbox: the shared port decision is **no App Sandbox container** (GUI and CLI must share accounts/Keychain), so no network entitlement is required. If sandboxing is ever enabled, add `com.apple.security.network.server` (listen) and `com.apple.security.network.client`; ATS does not govern raw sockets.
- **Alternative: custom URL scheme** (`CFBundleURLTypes`, e.g. `wosm://oauth/callback`): no listener, no inbound-network entitlement, works sandboxed. Requires registering the scheme with the OSM OAuth2 application, handling `application(_:open:)`/`NSAppleEventManager`, and handling cold-start URL delivery (Apple Event arrives before/after launch). Cannot reuse the baked-in Windows client id unless its registration includes the scheme. Keep it as an optional fallback, or as the default if the port registers its own OAuth2 application.
- **Client id decision:** the baked-in id belongs to the Windows app (redirect `http://127.0.0.1:8111/oauth_authorization`). Reusing it may work (same redirect) but is an app-identity/policy risk; proposal: register a dedicated OSM OAuth2 app for the macOS build (public client, PKCE, no secret) and make the default id configurable in `OsmAccount`. Keep the Advanced settings fields (`OAuthClientId`, optional secret, redirect URI, port) for parity.
- **Account-name-before-authorize quirk (verified):** `Authorize_Click` calls `BuildAccount()` → `Validate()`, which requires a non-empty display name, so the "fill display name from OAuth result" branch is unreachable in the UI; the user must type an account name before clicking "Authorize now". Proposal: allow a blank display name while authorizing and fill it from `user/details`, or leave the field editable and document the requirement; flag as an intentional UX fix.
- OAuth client secret, if used, is stored in plaintext in `osm.accounts.json` (`OAuthClientSecret`). Keep schema compatibility; optionally move it to Keychain behind a migration (see §6.6).

### 6.6 Account store & credential store (verified + tests)

`OsmAccount` JSON schema — file `osm.accounts.json`, a JSON array, `WriteIndented = true`, UTF-8 no BOM, PascalCase property names, enum as integer (`OAuth2 = 0`, `BasicPassword = 1` — System.Text.Json's default; sibling spec 09 lists method names informally, but the verified on-disk encoding is the integer), all properties always written:

```json
[
  {
    "Id": "5f0c…32 hex chars (Guid N)…",
    "DisplayName": "Alice",
    "ApiBaseUrl": "https://api.openstreetmap.org/",
    "AuthenticationMethod": 0,
    "UserName": "",
    "IsActive": true,
    "OAuthClientId": "8aNtmJVOyAGmqmcNugbM3m35K33-nlfv2_fm0Q-bYJM",
    "OAuthClientSecret": "",
    "OAuthRedirectUri": "http://127.0.0.1:8111/oauth_authorization",
    "OAuthPort": 8111
  }
]
```

- Secrets (OAuth access token or Basic password) are **never** in this file; they live in `ICredentialStore` under target `"WPF-OpenStreetmap-Editor/OSM/{accountId}"`. Credential "user name" argument = trimmed `UserName` for Basic, `DisplayName` for OAuth. OAuth secrets are trimmed before storing; Basic passwords are stored verbatim (test: `" password with space "` preserved). Empty/whitespace-read secret → treated as no credential.
- `Validate(account)` (hard-coded Chinese messages):
  - `DisplayName` blank or trimmed length > 100 → "账号名称长度必须为 1-100 个字符。"; method must be defined ("OSM 认证方式无效。");
  - Basic: `UserName` blank or trimmed length > 100 → "OSM 用户名长度必须为 1-100 个字符。";
  - `ApiBaseUrl` absolute `https`, or `http` only when `IsLoopback` → "OSM API 地址必须使用 HTTPS；本机测试地址可以使用 HTTP。";
  - OAuth2: `OAuthPort` in `1...65535` → "OAuth 本地端口必须在 1-65535 之间。"; `OAuthRedirectUri` if non-blank must be absolute loopback → "OAuth 重定向地址必须是本机回环地址。".
- `Load()`: missing file → `[]`; IO/JSON/access errors → `InvalidDataException("无法读取 OSM 账号配置。")`; then `EnsureSingleActive`.
- `EnsureSingleActive(accounts)`: the first account flagged active (else the first account) stays/becomes active; all others cleared. (In-memory on `Load`; persisted on save.)
- `SaveAccount(account, secret?)`: validate; load; replace by `Id` or append; if `account.IsActive` or resulting count == 1 → make only this account active; `EnsureSingleActive`; write metadata atomically; credential handling: non-blank secret → write (normalized as above); blank secret **and** existing account had a different `AuthenticationMethod` or `UserName` → delete credential; otherwise leave existing credential untouched. (`DisplayName`-only edits keep the token.)
- `SetActive(id)`: unknown id → `InvalidOperationException("OSM 账号不存在。")`; set one active; save.
- `Delete(id)`: remove entry, `EnsureSingleActive`, save, delete credential (test asserts target `WPF-OpenStreetmap-Editor/OSM/first` removed).
- `GetActive()` = first `IsActive`; `GetCredential(account)` → nil when missing/blank else `(method, UserName, secret)`; `GetAccessToken(account)` → secret only for OAuth2; `HasCredential`.
- Multi-account: unlimited accounts; exactly one active; UI's upload/download/revert use `GetActive()`'s `ApiBaseUrl` (download falls back to default if none).
- Windows impl (`WindowsCredentialStore`): `CredWriteW/CredReadW/CredDeleteW` (`advapi32`), type `CRED_TYPE_GENERIC = 1`, persist `CRED_PERSIST_LOCAL_MACHINE = 2`, blob = UTF-16LE, max 5120 bytes (`ArgumentOutOfRangeException("凭据长度超过 Windows 凭据库限制。")`), target = credential target above, user name as above; error 1168 = not found; non-Windows throws `PlatformNotSupportedException("OSM 凭据需要 Windows 凭据库。")`.

**macOS credential store (proposal):** implement `KeychainCredentialStore: ICredentialStore` with `Security.framework` (`SecItemAdd`, `SecItemCopyMatching`, `SecItemUpdate`, `SecItemDelete`) — callable directly from Swift, or wrapped in a small ObjC class for shared C-style error handling:

- `kSecClass = kSecClassGenericPassword`, `kSecAttrService = "WOSM.OSM"` (or bundle id; fixed constant), `kSecAttrAccount = target` (keep `WPF-OpenStreetmap-Editor/OSM/{id}` for parity/migration), `kSecAttrLabel = account display name` (optional), `kSecValueData = Data(secret.utf8)`, `kSecAttrAccessible = kSecAttrAccessibleAfterFirstUnlock` (available on 10.13 legacy keychain; avoid `kSecUseDataProtectionKeychain` which is 10.15+ and needs entitlements/signing).
- Write = delete-then-add or update-if-exists (`errSecDuplicateItem` → update); Read: `SecItemCopyMatching` with `[kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]`, `errSecItemNotFound` → `nil`; Delete: `errSecSuccess` or `errSecItemNotFound`. Return UTF-8 string. Spec 09's CLI section allows either `kSecAttrAccount = target` or `kSecAttrAccount = account name` with the target as service; **use `kSecAttrService = "WOSM.OSM"` + `kSecAttrAccount = "WPF-OpenStreetmap-Editor/OSM/{accountId}"` in all code paths** (GUI and CLI share this store) so lookup is a single unambiguous key; set `kSecAttrLabel` to the current display name/username (update it on `SaveAccount` when the label inputs change; Keychain `userName` is informational only). CLI `--token`/env-token paths never touch Keychain.
- No 5120-byte limit in practice. Note first access from an ad-hoc/unsigned app triggers the system Keychain access prompt; Developer ID signed apps avoid it. Legacy (login) keychain is sufficient on 10.13. If ever sandboxed, add Keychain sharing entitlement; without it, items are scoped to the app's own keychain access.
- Keep metadata in `osm.accounts.json` with the identical schema so accounts can be imported/exported between Windows and macOS (secrets must be re-entered/re-authorized on macOS).

### 6.7 Account manager window workflow (`OsmAccountsWindow`; verified)

- List columns: Current (`*` for active), Account name, Platform (constant `"OpenStreetMap"`), Authentication (`OAuth 2.0` / localized "User name and password"), OSM API URL, Credential (`Saved` / `Not saved`).
- Form: Account name, Authentication combo (order: "User name and password", "OAuth 2.0"; default for New = BasicPassword), User name (enabled only for Basic), OSM API URL (default `https://api.openstreetmap.org/`), Password box (Basic) **or** OAuth panel (Authorize now, Cancel authorization, status text, Advanced settings expander: Client ID, "This client uses a client secret" checkbox + secret box, Redirect URI, Local port). OAuth panel hint: `Osm.Accounts.OAuthHint` ("Register an OAuth 2 application at openstreetmap.org and use its Client ID. The redirect URI shown here must match the one you registered (default: http://127.0.0.1:8111/oauth_authorization).").
- Buttons: Add (reset form to defaults), Validate, Save, Activate, Delete (Yes/No confirm `Osm.Accounts.DeleteConfirm` "Delete account "{0}" and its local credentials?", default No), Close.
- Save: `BuildAccount()` (trims fields; `UserName` kept only for Basic; OAuth fields always captured; port parse fallback 8111; preserves `Id` and `IsActive` when editing; runs `Validate`) → `SaveAccount(account, enteredPasswordOrNil)`; clears password box; refreshes list; status `Osm.Accounts.SavedStatus` ("Account saved."). Errors → status text + modal error dialog (title `Osm.Accounts.DialogTitle` "OSM account") showing `ex.Message`.
- Validate (Test): builds account; credential = typed password if non-blank, else stored credential only if editing an unchanged `(AuthenticationMethod, UserName)`; missing → `Osm.Accounts.PasswordRequired` ("Enter a password first.") or `Osm.Accounts.AuthorizeFirst` ("Authorize this account first."); GET user details with 20 s timeout; success `Osm.Accounts.TestSucceeded` ("Validation succeeded: {0}").
- Activate: `SetActive`; refresh. Delete: `Delete`, refresh, reset form.
- Authorize: requires non-empty Client ID (`Osm.Auth.MissingClientId`); disables form; status `Osm.Accounts.Authorizing` ("Opening your browser, please complete the authorization…"); `SignInAsync`; on success save account + token, refresh, `Osm.Accounts.AuthorizeSucceeded` ("Signed in as {0}"); user cancel → `Osm.Accounts.AuthorizeCancelled` ("Authorization cancelled."); failure → `Osm.Accounts.AuthorizeFailed` ("Authorization failed: {0}") + modal. Authorizing state locks the list and all fields except Cancel authorization.
- Editing auth method toggles visibility/enabled state of User name/Password vs OAuth panel; credential label becomes "Password" or "Authorization". Changing method or username without entering a new secret prevents Validate from reusing the stored credential (and Save deletes the old credential per §6.6).

---

## 7. Place search — Nominatim (`OsmPlaceSearchService`; verified + tests)

- Endpoint: `GET https://nominatim.openstreetmap.org/search?format=jsonv2&addressdetails=1&limit=1&q={percent-encoded query}&accept-language={percent-encoded CultureInfo.CurrentUICulture.Name}`. Owned `HttpClient` timeout 20 s; caller-cancel propagates.
- Header: `User-Agent: WPF-OpenStreetmap-Editor/1.0` (per request). No auth. Empty/whitespace query → `nil` without a request. Only the first array element is used.
- Response JSON (array of objects): `display_name` (string, fallback = query), `lat`, `lon` (strings, parsed invariant; unparsable → `nil`), `boundingbox` (array of 4 strings `[south, north, west, east]`; only used when count is 4 and all parse → `GeoBounds(west, south, east, north)`).
- Result: `OsmPlaceSearchResult(DisplayName, Center: GeoPoint(lon, lat), Bounds?)`.
- Errors: non-2xx → `HttpRequestException` (`EnsureSuccessStatusCode`); JSON errors propagate; UI catches everything except cancellation → `Osm.Download.SearchError` ("Could not search for places. Check the network and try again."); `nil` result → `Osm.Download.SearchNoResults` ("No place was found for "{0}".").
- UI (`OsmDownloadWindow`): search box + button + clear; Enter triggers; status `Osm.Download.Searching` ("Searching for {0}...") then `Osm.Download.SearchResult` ("Showing {0}"). On success: center map on result, reset pan transform, zoom = fit-to-bounds (clamped 1…19) when bounds valid else 14, clear selection, re-render. Search and download are mutually exclusive; searching disables inputs. Clear cancels in-flight search.
- macOS note: Nominatim usage policy requires an identifiable UA with contact info, absolute max 1 request/second, no autocomplete-style traffic. The original sends no contact info and does not throttle; proposal: add contact/repo URL to UA and enforce ≥1 s between searches (or debounce).

---

## 8. BetterID AI (`BetterIdAiClient`, `BetterIdAiTagSuggestionNormalizer`, `OsmAiChangesetSummaryBuilder`)

### 8.1 Client protocol (verified + tests)

Base URL default `https://map.osm.asia/api/osm-ai/` (trailing `/` ensured). JSON options: `JsonSerializerDefaults.Web` (camelCase output, case-insensitive input), null properties omitted on write; explicit snake_case names where noted. Uses the injected shared `HttpClient` (3 min timeout); no auth header.

| Call | Method / path | Request JSON | Response JSON |
|---|---|---|---|
| Status | `GET status` | – | `{"ai":bool,"translate":bool,"search":bool,"visual":bool,"providers":{"text":[..],"search":[..],"visual":[..]}}` |
| Summarize | `POST summarize` | `{"summary": <OsmAiChangesetSummary>, "provider_order": ["deepseek","openai","mimo"]}` | `{"summary":"..."}` |
| Tag suggestions | `POST tag-suggestions` | see below | `{"summary":"", "suggestions":[…], "sources":[…], "warnings":[…]}` |

Tag-suggestions request built by `CreateTagSuggestionRequest(description, tags, geometry, location, locale = "zh-CN")`:

```json
{
  "description": "trimmed, first 1200 UTF-16 units (\"\" if blank)",
  "tags": { "key": "value" },
  "geometry": "point|line|area|relation|feature",
  "location": { "lat": 23.0, "lon": 113.0 },
  "locale": "zh-CN",
  "web_search": true,
  "provider_order": ["openai", "kimi"],
  "text_provider_order": ["deepseek", "openai", "mimo"]
}
```

- `tags`: drop blank keys/values and keys/values with length > 255; take first 100 entries (ordinal dictionary). `geometry` is passed through as a JSON string (property type `object?`; main window passes `"point"|"line"|"area"|"relation"|"feature"` — relation if `Osm.PrimitiveType == Relation`, else mapped from geometry). `location` omitted when nil (main window: feature bounds center, else first valid point; `Lat`, `Lon`).
- Raw suggestion element: `{key, value, reason, confidence, action?, sources?, selected?}`; `confidence` is a JSON number or string (or label string), parsed by the normalizer. Top-level `sources`: `{title, url, snippet?}`; `warnings`: string array.
- `SummarizeChangesAsync(summary)` trims the returned `summary`; blank → `BetterIdAiException("AI 生成的变更说明为空。")`. Overload accepts a custom `provider_order`.
- Error handling: non-2xx → try decode `{"error":"..."}` (ignore JSON/NotSupported failures); message = that error or `"BetterID AI 请求失败，HTTP {code}。"`; throw `BetterIdAiException(message, statusCode)`. 2xx with null/empty JSON body → `BetterIdAiException("BetterID AI 返回为空。", statusCode)`. Malformed JSON propagates as the platform parse error (not wrapped); cancellation/timeout propagate. No retries.
- Main-window AI tag flow (context): requires exactly one selected feature and non-empty trimmed description; status keys `Main.AiTags.*`; on success normalize against `feature.Attributes`, show suggestions with checkboxes (pre-selected per normalizer), Apply patches tags (`nil` removes) via `SetFeatureAttributesCommand`; failure shows `Main.AiTags.Failed` with `ex.Message`; stale responses discarded if selection changed or cancelled.

### 8.2 `OsmAiChangesetSummary` payload (verified; consumed by `summarize`)

`OsmAiChangesetSummaryBuilder.Build(document, preview)` produces (serialized with Web camelCase + explicit `[JsonPropertyName]`):

```
actual_changes[≤20], closed_features[≤12], counts{created|modified|deleted: {node,way,relation}},
feature_actions[≤12], features[≤12], meaningful_counts{action: {point,line,area,relation}},
named_features[≤12], places[≤12], supporting_geometry_nodes{created,modified,deleted},
surrounding_named_areas[] (always empty), tag_keys[≤30], total
```

Rules:
- Feature-level diff: features absent from `OriginalFeatures` → `"created"`; present but geometry type/parts/tags differ → `"modified"` (original resolved from `OriginalOsm` when `OriginalFeatures` holds a compact entry with no parts/tags); `GetDeletedOriginalFeatures()` → `"deleted"` (before only).
- Per change: tags = after ?? before; `feature` = first matching tag from `aerialway, aeroway, amenity, barrier, boundary, building, craft, highway, historic, landuse, leisure, man_made, natural, office, place, power, public_transport, railway, route, shop, tourism, waterway` formatted `key=value`; fallback = geometry string (`relation` if OSM primitive is Relation; else `point`, `line`, `area` for Polygon, `feature` otherwise). `tag_keys` = keys of after/before excluding `_*`, `name`, `name:*`. `places` from `addr:city, addr:district, addr:place, addr:street, is_in, place`. Preferred name = first of `name, official_name, short_name, brand, operator, ref`. `named_features` deduped by `(action, name)`; `closed_features` = Polygon geometry or any part with >2 points and first == last, deduped by `(name ?? "", feature)`.
- `actual_changes[]`: `action`, `feature_after`, `feature_before`, `geometry`, `geometry_changed` (modified && parts differ), `name_after`, `name_before`, `tag_changes{added[≤20],changed[≤20],removed[≤20]}` (key-sorted; unchanged keys omitted; `added`/`removed` items are `{key,value}`, `changed` items `{key,before,after}`).
- `counts`: raw primitive counts parsed from `preview.Xml` sections `create→created`, `modify→modified`, `delete→deleted` by element name. `meaningful_counts`: per action × geometry of feature-level changes; meaningful node count = changes whose (after ?? before) feature geometry is `Point`. `supporting_geometry_nodes[action] = max(0, counts[action].node - meaningful_node_count[action])`. `features`: `{feature,count}` desc then name asc, ≤12. `feature_actions`: `{feature,created,modified,deleted}` total desc then name asc, ≤12. `total = preview.TotalCount`.

### 8.3 Tag suggestion normalizer (verified + tests)

`Normalize(rawResponse, existingTags) -> NormalizedResult(Summary, Suggestions, Sources, Warnings)`; limits: 8 suggestions, 4 sources, 4 warnings, summary 300 chars, reason 240, warning 160, source title 160, URL 2048, snippet 240; scan at most the first 64 raw suggestions, 32 raw sources.

- Text limit = trim, then take first N UTF-16 code units (C# `Length` is UTF-16; port using `utf16.count`/prefix to stay compatible).
- Blocked keys (case-insensitive exact): `image, source, created_by, attribution, odbl, import, timestamp, version, changeset, uid, user, visible`; blocked prefixes: `source:, tiger:, odbl:, metadata:`. Key cleanup: trim, remove every `=`. Reject blank, >255, blocked. (No further OSM key-syntax validation.)
- Action: `"remove"` if trimmed action equals `remove` ignoring case, else `"set"`. Value: trim for set; set with blank or >255 → drop. Drop no-ops: set where `existingTags[key] == value`, or remove where key absent. `CurrentValue` = existing or nil.
- Confidence: number → clamp `0...1`; string parsable as double → clamp; else nil. Label: numeric `>= 0.8` high, `>= 0.5` medium, else low; when no numeric, string `high|medium|low` (trim, lowercase) else `low`. `shouldSelect` = score present ? `score >= 0.6` : `label != "low"`. `Selected = raw.selected != false && shouldSelect && action != "remove"` (removals are never pre-selected). `ProposedText` = `"{Key} - 删除"` (hard-coded Chinese) for remove, else `"{Key}={Value}"` (UI display only).
- Per-suggestion `Sources`: keep absolute `http`/`https` URLs with non-empty host, normalized via `Uri.AbsoluteUri`, deduped, ≤4. Top-level `Sources`: same rules, Title/Snippet limited, deduped on normalized URL, ≤4. Top-level `Warnings`: limited 160, blanks dropped, ≤4. Summary limited 300.
- Test vector: existing `{amenity: cafe}`; raw suggestions `source=survey` (blocked), `amenity=cafe` (unchanged), `amenity=restaurant` with confidence `"0.7"` and a wiki source → kept with `Selected = true`, label `medium`; `created_by=BetterID` (blocked); `file:///tmp/source` source dropped.

---

## 9. Update check (`AppUpdateService`; verified + tests)

- Defaults: `DefaultReleasesApiUrl = https://api.github.com/repos/CAFEMDDSTEM/WPF-OpenStreetmap-Editor/releases`, `DefaultReleasesPageUrl = https://github.com/CAFEMDDSTEM/WPF-OpenStreetmap-Editor/releases`, UA `WPF-OpenStreetmap-Editor/0.1` (only added if the injected client has none), header `Accept: application/vnd.github+json`, timeout 4 s via linked CTS around send+read (the injected `HttpClient` uses infinite timeout).
- **Port action:** point both URLs at the macOS repository's releases feed (and decide whether macOS builds compare against shared tags). `CurrentVersion` = `HelpContentService.GetVersionText()` equivalent → `CFBundleShortVersionString`.
- Algorithm: GET releases; if non-2xx → `Unavailable` with `Update.HttpFailed` ("Could not check for updates: GitHub HTTP {0} {1}", status, reason phrase). Parse JSON array of `{tag_name, name, html_url, draft, prerelease, published_at}`; drop `draft == true` and unparseable `tag_name`; pick the highest semantic version (prereleases included). None → `Unavailable` `Update.NoRelease` ("No available release was found."). Newer → `UpdateAvailable` with `Update.Available` ("New version {0} is available."); else `UpToDate` with `Update.UpToDate` ("You are already on the latest version {0}."). `LatestRelease = AppReleaseInfo(TagName, Name or TagName, HtmlUrl or releases page, Prerelease, PublishedAt)`.
- Semantic version parsing: trim; strip one leading `v`/`V` (if length > 1); strip from first `+`; split prerelease at first `-` (blank invalid); core has 2–4 dot parts of non-negative ints (`NumberStyles.None`, so no signs/spaces); 4th part ignored; missing patch = 0. Compare major/minor/patch; release > prerelease; prerelease identifiers dot-split: numeric vs numeric integer compare, numeric < non-numeric, else ordinal string compare, shorter list sorts first when prefix-equal.
- Other results: invalid current version → `Unavailable` `Update.CurrentVersionInvalid` ("The current version could not be recognized: {0}"); timeout → `Update.Timeout` ("The update check timed out."); JSON error → `Update.JsonFailed` ("The update response could not be parsed: {0}"); other errors → `Update.GenericFailed` ("Could not check for updates: {0}", redacted message). Caller cancellation propagates.
- UI: startup diagnostics stores `LastUpdateCheckResult`; MainWindow on idle shows Yes/No message box when `IsUpdateAvailable` — `Main.UpdateAvailableTitle` "Update available", `Main.UpdateAvailableMessage` "Version {0} is available.\nCurrent version: {1}\n\nOpen the download page?"; Yes opens `ReleaseUrl` in the browser.
- Test vectors: `0.1.0-beta.2 > 0.1.0-beta.1`; `0.1.0-beta.10 > 0.1.0-beta.2`; `0.1.0 > 0.1.0-beta.10`; `0.1.0-beta.1 < 0.1.0`; `v0.2.0 > 0.1.9`; draft `v9.0.0` and `nightly` ignored.

---

## 10. Startup diagnostics (`StartupDiagnosticsService`; verified + tests)

`RunAsync(progress?, ct)` returns `[StartupCheckResult(StepId, Title, Detail, State)]`; `StartupCheckState` = `Pending, Running, Passed, Warning, Failed, Skipped`; `StartupProgressUpdate(StepId, Title, Detail, State, Progress)` with progress clamped `0...1`. Every `Report` also writes `Logger.Startup("{title}: {state} - {detail}")`. The service uses `AppSettingsService.Load()` + `EnsureDefaults` when settings are not injected; its HTTP client has infinite timeout and UA `WPF-OpenStreetmap-Editor/0.1` if none. `LastUpdateCheckResult` is exposed after the run.

| StepId | Title key | Progress | Behavior |
|---|---|---|---|
| `paths` | `Startup.Step.Paths.Title` "Initialize app folders" | running 0.04 → done 0.14 | Create `TileCacheDirectory`, parent of `SettingsFile`, parent of `StartupLogFile`; write/delete `.startup_write_probe_<guid>.tmp` in `DataDirectory`; Passed, detail `Startup.Step.Paths.Detail` "Log: {0}" (startup log path). Exception → Failed |
| `hardware` | `Startup.Step.Hardware.Title` "Check hardware" | 0.16 → 0.28 | Passed; detail `Startup.Step.Hardware.Detail` "{0} logical processors, {1}, {2}" (processor count, process architecture, OS description) |
| `memory` | `Startup.Step.Memory.Title` "Check memory" | 0.30 → 0.43 | Total == 0 → Warning `Startup.Step.Memory.Unavailable`; else Passed, or Warning if `IsMemoryLow`. Detail `Startup.Step.Memory.Detail` "{0} available / {1} total" or `…DetailWithLoad` "{0} available / {1} total, load {2}%" |
| `disk` | `Startup.Step.Disk.Title` "Check disk" | 0.45 → 0.56 | Root of `DataDirectory` nil → Warning `Startup.Step.Disk.UnknownDrive`; not ready → Failed `Startup.Step.Disk.NotReady` "{0} is not ready"; else Passed, or Warning if `IsDiskLow`. Detail `Startup.Step.Disk.Detail` "{0} {1} available / {2} total" |
| `tiles` (+ `tile:{Name}` per source) | `Startup.Step.Tiles.Title` "Check tile layer network" | running 0.58; each source running 0.60; each done `0.60 + done/count*0.32`; aggregate 0.94 (also the no-sources case) | No configured tile sources → single result `tiles` Skipped `Startup.Step.Tiles.NoSources`; else probe ≤4 concurrently. Aggregate state Passed (0 warnings/failures) else Warning; detail `Startup.Step.Tiles.Completed` "Completed {0} tile layer tests" or `Startup.Step.Tiles.CompletedWithIssues` "Completed {0} tile layer tests, {1} warnings, {2} skipped". Return order: `[aggregate, …per-source in settings order]` |
| `updates` | `Startup.Step.Updates.Title` "Check for updates" | running 0.95 → done 0.98 | `AppUpdateService` using the same HTTP client; `UpToDate → Passed`, `UpdateAvailable → Warning`, `Unavailable → Warning`; detail = `result.Detail`; stores `LastUpdateCheckResult` |
| `ready` | `Startup.Step.Ready.Title` "Prepare main window" | 1.0 | Passed, detail `Startup.Step.Ready.Detail` "Startup checks complete" |
| `diagnostics-error` | `Startup.Diagnostics.Title` "Startup diagnostics" | 0.96 | Emitted by App if `RunAsync` throws: Warning, detail `Startup.Diagnostics.Error`; log "启动诊断异常：{Type}: {Message}" |

Tile probe (`ProbeTileSourceAsync(source, ct)`; standalone-testable):
1. Blank `source.Source` → Skipped `Startup.Step.Tiles.EmptyUrl` "URL is empty, skipped".
2. Requires token when template contains `{access_token}` or `{token}` (case-insensitive) or the source parses as Bing (`TileSourceDefinition.Parse(source).IsBing`; parse failures count as not requiring). Token required and `source.AccessToken` blank → Skipped `Startup.Step.Tiles.TokenSkipped` "Access token required, connectivity test skipped" (0 requests). Tests cover `xyz:https://tiles.example.com/{z}/{x}/{y}.png?access_token={access_token}` and `bing[1,22]:https://www.bing.com/maps/`.
3. Timeout 4 s. Build a `TileService` with the shared client; parse template, apply `MapMaxZoom/ImageMaxZoom/NoTileEtags/NoTileMd5s`, `InitializeSourceAsync(AccessToken)` (Bing metadata initialization when applicable). Probe at zoom `clamp(1, 0, max(0, ImageMaxZoom))`; `tileCount = 1 << zoom`; `x = y = tileCount / 2` (so zoom 1 → tile `1/1/1`; XYZ template in tests yields `https://tiles.example.com/1/1/1.png`). Template TMS flips Y as defined by tile service. Blank URL → Warning `Startup.Step.Tiles.ProbeUrlFailed`.
4. GET the tile (no explicit `Cache-Control` header; tests assert none sent). Status 200–399: if `Content-Type` media type is present and does not start with `image/` → Warning `Startup.Step.Tiles.NonImageResponse` ("{0} returned {1}, which may not be a tile image"); else Passed, detail `"{host} HTTP {code}"`. Non-2xx → Warning `"{host} HTTP {code} {reasonPhrase}"`. Timeout → Warning `Startup.Step.Tiles.Timeout` "Connection timed out". Other exception → Warning `Startup.Step.Tiles.ConnectFailed` ("Could not connect: {0}", redacted message).
5. Host shown only (query redacted: `([?&](?:access_token|token|key|api_key)=)[^&]+` → `$1***`); unparsable URL → `Startup.Step.Tiles.UnknownHost`.

Thresholds (pure functions, tested):
- `IsMemoryLow(total, available)`: `total == 0 → false`; else `available < 512 MiB || available / total < 0.08`.
- `IsDiskLow(total, available)`: `total <= 0 → false`; else `available < 512 MiB || available / total < 0.05`.
- `FormatBytes`: binary units `B, KB, MB, GB, TB`, `"0.#"` (one decimal max) + space + unit.

Platform data (verified Windows; **proposal** macOS):
- Memory: Windows `GlobalMemoryStatusEx` → `TotalPhys`, `AvailPhys`, `MemoryLoad`. Non-Windows .NET fallback (`GC.GetGCMemoryInfo().TotalAvailableMemoryBytes`, available = total − GC heap) is meaningless for macOS; implement real stats: total = `sysctl("hw.memsize")` (or `ProcessInfo.processInfo.physicalMemory`); available = `(free + inactive + speculative) * pageSize` from `host_statistics64(mach_host_self(), HOST_VM_INFO64, …)`; load% = `UInt32(clamping: (1 - available/total) * 100)` (omit load if unavailable).
- Disk: use `FileManager.default.attributesOfFileSystem(forPath: dataDirectory)` → `.systemSize`, `.systemFreeSize` (or `URLResourceValues.volumeTotalCapacityKey` / `volumeAvailableCapacityForImportantUsageKey`, note the latter is 10.13+ for URL values; `attributesOfFileSystem` works everywhere). "Root" is the mount point of the app-support path (e.g. `/`), `root` displayed as `/`. Volume missing → Failed.
- Hardware: `ProcessInfo.processInfo.processorCount`, architecture (`#if arch(arm64) "arm64" #elseif arch(x86_64) "x86_64"`), OS `ProcessInfo.processInfo.operatingSystemVersionString` (e.g. "Version 10.13.6 (Build 17G65)") or `uname` release.
- App wiring: `App.OnStartup` shows splash ("Starting", version `Startup.Version` "Version {0}"), runs diagnostics with progress → splash progress bar/title/detail, enforces ≥1200 ms splash, then opens main window; exception path emits `diagnostics-error` (0.96) and continues.

---

## 11. Logging (`Logger`; verified + tests)

Static, thread-safe (process-local lock), never throws (file errors swallowed), also mirrors lines to debugger output. Local time format `[yyyy-MM-dd HH:mm:ss]`; lines joined with OS newline.

| Method | File | Line format |
|---|---|---|
| `Log(url, status)` | `tile_requests.log` | `[ts] {status} {origin}` — `origin` = `scheme://host[:port]` of `url` (`GetLeftPart(Authority)`); non-absolute → redacted raw url |
| `Info(message)` | `tile_requests.log` | `[ts] INFO: {message}` |
| `Error(message, ex?)` | `tile_requests.log` | `[ts] ERROR: {message}` + (`ex != null`) `" \| {ExceptionTypeName}: {ex.Message}"` |
| `Startup(message)` | `startup.log` | `[ts] {message}` (no level prefix) |

Note the surprise: API/upload/revert/update/notification errors all land in `tile_requests.log`; only startup diagnostics use `startup.log`. Both files live under `DataDirectory` on Windows (→ `~/Library/Logs/WOSM/` on macOS, proposal §13). The directory is created on demand.

`RedactSensitiveData(value)` — three regex passes, case-insensitive inline flag, replacement literal `***` preserving the captured prefix; tested so `$` characters in secrets never expand as replacement references:

1. Query: `([?&](?:access_token|token|key|api_key|subscription-key)=)[^&#\s]+` → `$1***`
2. JSON: `("(?:accessToken|access_token|token|apiKey|api_key|subscription-key)"\s*:\s*")[^"]*(")` → `$1***$2`
3. Header: `(\b(?:authorization|x-api-key)\s*[:=]\s*(?:Bearer\s+)?)[^\s,;]+` → `$1***`

Test: `https://example.test/tile?access_token=super-secret&x=1 {"AccessToken":"super-secret"} Authorization: Bearer super-secret` → contains `access_token=***`, `"AccessToken":"***"`, `Authorization: Bearer ***`, secret absent; `https://example.test/?api_key=abc$1xyz` → `https://example.test/?api_key=***`. `StartupDiagnosticsService` has its own narrower query-only redaction (no `subscription-key`, no JSON/header rules).

Upload log lines worth preserving for support parity (all `Info`/`Error` → tile_requests.log): coordinator start/split summary (`OSM upload started: …`, `OSM upload split into N initial batches; batchLimit=K.`), per-batch sending/succeeded/failed with `batch`, `status`, `operation`, `objectCount`, `objects` (first 8 + `... +N`), `xmlBytes`, `successfulBatches`, flattened `responseBody`; rotation and split messages; `OsmApiClient` 413/gzip messages; revert close failure; `OSM download failed`, `OSM place search failed`, `Failed to generate AI changeset summary`, `Failed to show system notification`, `Failed to request BetterID AI tag suggestions`.

---

## 12. System notifications (`ISystemNotificationService`, `NotificationDispatcher`; verified + tests)

- Contract: `TryShow(title, message) -> Bool` (synchronous; `true` = system notification presented). `NotificationDispatcher(systemNotifications, onError?)`:
  - `Notify(title, message, fallback?) -> Bool`: call `TryShow`; if it returns `true`, skip fallback and return `true`. If it returns `false` → call `fallback?()`, return `false`. If it throws → call `onError?(ex)`, then fallback, return `false`.
  - `Dispose()` disposes the service if it is `IDisposable`.
- Windows implementation (for behavior parity): `NotifyIcon` tray balloon with `SystemIcons.Information`, text `"WPF OpenStreetmap Editor"`, `ShowBalloonTip(durationMs, title, message, ToolTipIcon.Info)`, default 10 s; **recreates the icon for every notification** (Windows otherwise keeps showing the previous balloon) and auto-disposes after `duration + 1 s` via a timer. Tests assert consecutive calls create two icons with distinct content, the first is disposed, and `Dispose` disposes the active one.
- App wiring: `App.ShowSystemNotification(title, message, fallbackWindow)` → `_notifications.Notify(..., fallback: { fallbackWindow.ShowAppNotification(title, message, duration: 12 s) })`; `onError` logs `"Failed to show system notification"`.
  - New Year's Day (`SeasonalEventService.IsNewYearDay`, local date Jan 1): `Notification.NewYear.Title` "Happy New Year!", `Notification.NewYear.Message` "Wishing you a joyful and productive year of mapping in WPF OpenStreetmap Editor."
  - Rest reminder: `RestReminderService(startedAt, delay = 1 hour)`, checked every 30 s by a dispatcher timer; fires once after ≥ 1 h of app runtime: `Notification.Rest.Title` "Time for a break", `Notification.Rest.Message` "You have been mapping for over an hour. Rest your eyes, stretch, and take a short break."
- In-app fallback toast (`MainWindow.ShowAppNotification`): stacked overlay, max 4 (oldest removed first), optional bold title, accent border (normal) or error border, surface background, max width 620, max height 160 with scroll area; automation live region polite; default auto-dismiss 6 s (info) / 30 s (error); system-fallback duration 12 s; upload error toast 30 s; revert notification 8 s; debug upload progress 8 s.
- **macOS availability split (proposal):**
  ```swift
  // ObjC wrapper recommended to silence deprecation warnings on 10.14+
  // 10.13: NSUserNotificationCenter.default (deprecated in 10.14 but still functional)
  // 10.14+: UNUserNotificationCenter (requires a bundled, signed app with a bundle identifier)
  ```
  - Put the platform split behind `ISystemNotificationService` (`WOSMSystemNotificationService`). `TryShow` must remain synchronous.
  - **10.13 path:** set `NSUserNotificationCenter.default.delegate` (conform to `NSUserNotificationCenterDelegate`; return `true` from `userNotificationCenter(_:shouldPresent:)` so notifications show while the app is frontmost); create `NSUserNotification` (`title`, `informativeText`, unique `identifier = UUID().uuidString`, no sound); `center.deliver(notification)`; return `true`. No permission prompt on 10.13. Wrap the deprecated API in an ObjC file (`.m` with `#pragma clang diagnostic ignored "-Wdeprecated-declarations"`) to keep Swift call sites clean, or isolate in a Swift file with `-suppress-warnings` not possible per file — ObjC is simpler.
  - **10.14+ path:** weak-link `UserNotifications` (`OTHER_LDFLAGS = -weak_framework UserNotifications`) or `@available(macOS 10.14, *)` guarded calls; guard `Bundle.main.bundleIdentifier != nil` (calling `UNUserNotificationCenter.current()` in an unbundled tool crashes). Request authorization once (`[.alert]`; no badge/sound needed) — it's async, so: if status `.notDetermined`, kick off the request and return `false` (dispatcher shows the in-app fallback for this event); `.authorized`/`.provisional` → `UNNotificationRequest(identifier: UUID().uuidString, content: UNMutableNotificationContent(title:informativeText:), trigger: nil)` → add; return `true`. Denied/error → `false` (fallback). Set the center delegate early (application launch) and in `willPresent` call `completionHandler([.alert])`; for macOS 11+ use `[.banner]` (`if #available(macOS 11.0, *)`). Unique identifiers ensure consecutive notifications are not coalesced/replaced (analogous to the Windows icon-recreation behavior).
  - The existing in-app toast is the fallback and must be available even when notifications are denied.

---

## 13. Paths, files & atomic writes (`AppPaths`, `AtomicFile`; verified + tests)

Windows rules: `BaseDirectory = AppDomain.CurrentDomain.BaseDirectory` (executable folder); `DataDirectory = %LOCALAPPDATA%\WPF-OpenStreetmap-Editor` (`Environment.SpecialFolder.LocalApplicationData`); all runtime files under `DataDirectory`; legacy portable files sit directly in `BaseDirectory`; `ResolveReadPath(current, legacy)` returns `current` if it exists or `legacy` does not exist, otherwise `legacy` (tests: legacy used until current file exists). `Normalize` = full path; `Combine` = normalize(join).

| Purpose | Windows (verified) | macOS proposal |
|---|---|---|
| Data root | `%LOCALAPPDATA%\WPF-OpenStreetmap-Editor\` | `~/Library/Application Support/WOSM/` |
| Tile cache | `<Data>\Cache\tiles` | `~/Library/Caches/WOSM/Tiles` (purgable by the system; tile cache tolerates missing files) |
| Reference images | `<Data>\ReferenceImages` | `~/Library/Application Support/WOSM/ReferenceImages` |
| Themes | `<Data>\Themes` | `~/Library/Application Support/WOSM/Themes` |
| `layers.json` | `<Data>\layers.json` | `~/Library/Application Support/WOSM/layers.json` |
| `settings.json` | `<Data>\settings.json` | `~/Library/Application Support/WOSM/settings.json` |
| `window_state.json` | `<Data>\window_state.json` | `~/Library/Application Support/WOSM/window_state.json` |
| `tile_requests.log` | `<Data>\tile_requests.log` | `~/Library/Logs/WOSM/tile_requests.log` |
| `startup.log` | `<Data>\startup.log` | `~/Library/Logs/WOSM/startup.log` |
| Plugins dir / state | `<Data>\Plugins`, `<Data>\plugins.state.json` | `~/Library/Application Support/WOSM/Plugins`, `…/plugins.state.json` |
| Accounts metadata | `<Data>\osm.accounts.json` | `~/Library/Application Support/WOSM/osm.accounts.json` |
| Document backups | `<Data>\Backups` | `~/Library/Application Support/WOSM/Backups` |
| Legacy files | `<BaseDirectory>\{layers,settings,window_state}.json` | `~/Library/Application Support/WPF-OpenStreetmap-Editor/{layers,settings,window_state}.json` (pre-rename installs); read via `ResolveReadPath`, never written unless migrated |
| Download temp file | `%TEMP%\WPF-OpenStreetmap-Editor\osm-download-<guid>.osm` | `NSTemporaryDirectory()/WOSM/osm-download-<guid>.osm` (deleted in `finally`) |

- Obtain directories with `FileManager.default.urls(for: .applicationSupportDirectory / .cachesDirectory, in: .userDomainMask)`; logs = `FileManager.default.homeDirectoryForCurrentUser` + `Library/Logs/WOSM` (or `.libraryDirectory` + `Logs/WOSM`). If App Sandbox is enabled, these APIs transparently resolve inside the container (`~/Library/Containers/<bundle-id>/Data/Library/...`).
- `StartupDiagnosticsService` creates `TileCacheDirectory`, the directory of `settings.json`, and the directory of `startup.log`, then write-probes `DataDirectory` with `.startup_write_probe_<guid>.tmp`.
- `AtomicFile.Write(path, writer)` (internal): normalize path; create parent directory; temp file `.{filename}.{guid}.tmp` in the same directory; run writer(temp); replace target with `File.Move(temp, full, overwrite: true)`; in `finally` delete temp if it still exists. `WriteAllText` uses UTF-8 without BOM. Test: a writer that throws after writing partial content leaves the original file intact and removes the temp file (only the original remains in the directory). `osm.accounts.json` is written through this helper.
- macOS implementation: write temp in the same directory (POSIX `rename(2)` atomically replaces on the same volume; `Data.write(to:options:.atomic)` is equivalent; `FileManager.replaceItemAt` is also atomic but changes metadata). Keep the exact `.name.guid.tmp` naming for parity; cleanup in `defer`. Shared decision (spec 09): `fsync` the temp file (and ideally the directory) before/after rename for durable state. Create directories with `withIntermediateDirectories: true`. For `osm.accounts.json` consider `chmod 0600` (original relies on default umask); the file contains no secrets. Setting-file migration: when a legacy file is read and the app later saves, the save goes to the new path only (same as Windows).

---

## 14. View workflows (user-facing; verified)

### 14.1 `OsmDownloadWindow` (title `Osm.Download.Title` "Download OpenStreetMap data"; 1000×720, min 720×520)

- Inputs: map viewport (OSM standard tiles `https://tile.openstreetmap.org/{z}/{x}/{y}.png`, zoom 1…19, 2 workers, 1-tile buffer; left-drag selects a rectangle — selections under 4×4 px clear the selection; right-drag pans; wheel zooms with 180 ms render delay; pan render threshold 160 px, 120 ms delay; zoom buttons; `+`/`-`; OSM attribution hyperlink opens `https://www.openstreetmap.org/copyright`), search box (`Osm.Download.SearchTooltip`, search button, clear button), status line, Download (default button) and Cancel.
- Selection status: none → `Osm.Download.NoSelection` "No download area selected"; valid ≤ 0.25 sq° → `Osm.Download.AreaSelected` "Area: {0:0.#####}, {1:0.#####} - {2:0.#####}, {3:0.#####} - {4:0.####} square degrees" (min lon, min lat, max lon, max lat, area); 0.25 < area ≤ 25 → `Osm.Download.AreaOverpass` "Area is {0:0.####} square degrees and exceeds the OSM standard API limit. It will be downloaded through Overpass API." (shown with error color though informative); invalid/too large → `InvalidDataException.Message` in error color. Zoom label `Osm.Download.ZoomLevel` "Zoom level {0}".
- Search: Enter or button; `Searching` → `Showing {display}` / `SearchNoResults` / `SearchError`; empty query/while busy/downloading ignored; clear cancels search.
- Download: validates bounds; locks map/search, shows indeterminate progress bar; status per stage: `Osm.Download.Progress.StandardApi` "Downloading data from OpenStreetMap...", `…Overpass` "The standard API cannot handle this area. Retrying with Overpass API...", `…Importing` "Download complete. Importing map data...". Success → `DialogResult = true` and `SelectedBounds` is returned. Cancel during download → status `Osm.Download.Canceling` "Canceling download...", then `Osm.Download.CanceledRetry` "Download canceled. Adjust the selected area and try again."; Cancel otherwise closes with `false`. Errors → `OsmDownloadErrorFormatter.GetMessage(ex)` in error color and logged `"OSM download failed"`. Closing while downloading is blocked and triggers cancel. Loading tiles unavailable (0 tiles, no selection) → `Osm.Download.TileUnavailable` "Standard map tiles are temporarily unavailable". Other labels: `Osm.Download.StandardMap`, `MapGestureHint` "Right-drag to pan · Left-drag to select area", `ZoomIn`/`ZoomOut`, `SearchButton`, `ClearSearch`, `MapAutomationName` "OSM download area map", `Osm.Download.Progress.Default` "Downloading map data...".
- Output: `SelectedBounds: GeoBounds?` + dialog result; MainWindow performs the download/import as in §2.4.

### 14.2 `OsmUploadWindow` (title `Osm.Upload.Title` "Upload to OpenStreetMap"; 860×560)

- Inputs: account, current preview (`OsmChangeBuildResult`), optional `previewFactory`, metadata updater callback, optional document + AI client.
- Displays: account line `Osm.Upload.AccountFormat` "Upload to "{0}"    Account: {1}    Authentication: {2}" (API URL, display name, auth name); summary `Osm.Upload.Summary` "Create {0:N0}, modify {1:N0}, delete {2:N0}"; three lists (Create/Modify/Delete) with headers `Osm.Upload.{Create,Modify,Delete}Count` ("Objects to create: {0:N0}" etc.); rows `"{node|way|relation} {id} {(N nodes)|(N members)}"`; selection is exclusive across lists; default selection = first Modify item, else Create, else Delete; `Osm.Upload.SettingsText` ("Objects will be uploaded to a new changeset.\nThis upload contains {0:N0} raw OSM objects.\nBefore uploading, you can select objects in the current document and edit their raw OSM ID and version.").
- Changeset comment: editable combo with suggestions `Update OpenStreetMap data`, `Fix map features`, `Add missing map features`; button "Generate with AI" (`Osm.Upload.GenerateAi`; tooltip `AiAvailable` when enabled, else `AiUnavailableTooltip`). AI: status `AiGenerating` → builds summary from fresh preview → `SummarizeChangesAsync(summary)` → fills comment; status `AiGenerated`; failures `Osm.Upload.AiFailed` ("AI generation failed: {0}") + log; unavailable `AiUnavailable`. Cancel on close.
- Review checkbox `Osm.Upload.RequestReview` "Request review from other mappers" → changeset tag `review_requested=yes`.
- Upload strategy combo (`Single` / `Chunked` / `Individual`, default **Chunked**), chunk size text box (default `1000`, visible/enabled only for Chunked).
- Source: editable combo with suggestions `survey`, `local knowledge`, `Bing aerial imagery`, `OpenStreetMap`.
- Incomplete relations: warning text block (`Osm.Upload.IncompleteRelationsWarning`) when report non-empty.
- Edit raw ID (`Osm.Upload.EditRawId`): enabled only when the selected change item has a `MapFeature` (deleted items/shared nodes without feature → disabled; clicking without selection shows `Osm.Upload.SelectEditableFeature`). Opens `OsmFeatureMetadataWindow`; on save calls the updater (MainWindow executes `SetFeatureOsmMetadataCommand`); if it returns true → `MetadataChanged = true`, refresh preview (rebuild via `previewFactory`), status `Osm.Upload.MetadataUpdated`; errors → status + modal `Osm.Upload.RefreshPreviewTitle`.
- Upload click validation (in order): comment non-blank (`Osm.Upload.CommentRequired` "Enter a changeset comment."); `TotalCount > 0` (`Osm.Upload.NoChanges` "There are no changes to upload."); Chunked requires chunk size > 0 (`Osm.Upload.InvalidChunkSize` "Chunk size must be a positive whole number."); incomplete relations require Yes on `Osm.Upload.IncompleteRelationsConfirm` (title `Common.Warning`, Yes/No, default warning icon; No aborts). Then `DialogResult = true`.
- Outputs: `Comment` (trimmed), `Source` (trimmed), `ReviewRequested`, `UploadStrategy` (fallback SingleRequest), `ChunkSize` (unparsable → 0), `MetadataChanged`.

### 14.3 `OsmUploadErrorWindow` (title `Main.OsmUpload.Title` "Upload to OSM"; 440 wide, height to content, non-resizable)

Single modal message (error-colored, wrapped) + Close button (default/cancel). Shown for insufficient write permission, 401 authentication failure, and revert 401/403.

### 14.4 `OsmFeatureMetadataWindow` (title `Osm.Metadata.Title` "Edit raw OSM metadata"; 560×420, min 500×360)

- Header `Osm.Metadata.FeatureFormat` "Feature: {0}    Geometry: {1}" (feature id, geometry type). Fields: OSM type combo (`Osm.Metadata.PrimitiveType`; Node/Way/Relation; default = existing primitive type, else Node for Point, else Way); OSM ID (prefilled if > 0); Version (`Osm.Metadata.Version`; prefilled if > 0 else `"1"`); "Way node references" multiline text (`Osm.Metadata.NodeReferencesHelp` "Way node references (one per line: nodeId or nodeId:version; leave empty to create new nodes from the current geometry)"). Buttons: Clear binding, Save (default), Cancel (cancel).
- Save validation: ID positive integer else `Osm.Metadata.IdRequired` "OSM ID must be a positive integer."; version positive integer else `Osm.Metadata.VersionRequired` "Version must be a positive integer."; for Way only, parse node refs: split lines on `\r\n` or `\n`, trim, drop empties; zero lines → empty list; else line count must equal the feature's point count (`Osm.Metadata.NodeReferenceCount` "The number of node references must match the number of geometry points ({0:N0})."; points = the single part's points, or empty for multi-part features, so any non-empty refs on a multi-part feature fail with count 0); each line `id` or `id:version` (split on `:`, trim), `id` positive long (`Osm.Metadata.NodeIdInvalid` "Line {0:N0} has an invalid node ID."), optional version positive int (`Osm.Metadata.NodeVersionInvalid` "Line {0:N0} has an invalid node version."; default 1; extra parts ignored); each ref takes point `i`. Non-Way primitives save `NodeReferences = []`.
- Display of existing refs: `id:version` per line (OS newline). Clear binding → `Metadata = nil`, closes `true` (unbinds feature from OSM). Save → `Metadata = OsmFeatureMetadata(...)`, closes `true`. Validation failures → warning message box titled `Osm.Metadata.Title`. Cancel → nil metadata, closes false.

### 14.5 `OsmAccountsWindow`, `OsmRevertWindow` — see §6.7 and §5.3.

---

## 15. Unit-test contract catalogue (verified)

Tests use plain mocked `HttpMessageHandler`s (assert method, URI, headers, body) and headless localization (English). Port should replicate these as XCTest and add mocked URLProtocol for URLSession.

| Test class | Behaviors pinned by tests |
|---|---|
| `OsmApiClientTests` | `ValidateBounds` accepts 0.1×0.1°, rejects 1×1°; Basic auth header `Basic base64("alice:secret")` against `http://127.0.0.1/` user details; create changeset sends Bearer + `created_by = WPF-OpenStreetmap-Editor-{version}` and parses `"123"`; upload 413 → second request has single `Content-Encoding: gzip`, decompresses to original body, returns retry body (2 requests); 413 then 415 → `OsmApiException` with original 413 + original body (2 requests); 401 "Invalid access token" → `IsInsufficientWritePermission == false`; 401 "Missing write_api permission" → true; 403 → true; create changeset writes `source=survey`, `review_requested=yes`, parses `"124"` |
| `OsmDownloadFallbackTests` | standard 400 → Overpass retry (hosts `api.openstreetmap.org` then `overpass-api.de`, returns Overpass body); 1×1° area → direct Overpass single request; both fail (400 + 504) → `OsmDownloadFallbackException`; `ValidateDownloadBounds(0,0,10,10)` → `InvalidDataException` containing `"安全下载"` |
| `OsmDownloadErrorFormatterTests` | exact English strings for 400, 429, `TaskCanceledException`, status-less `HttpRequestException`, `SpatialDataLimitException` (message preserved), `OsmDownloadFallbackException`; no raw status/message leakage |
| `OAuth20ServiceTests` | callback server returns session when `state` matches and exposes `code`/`state`; unrelated `/favicon.ico` gets ignored and the next matching callback succeeds |
| `OsmAccountStoreTests` | token not in metadata file; active switching via `SetActive`; Basic password stored verbatim (spaces) and not in file; changing auth method with no new secret clears credential; `Delete` removes credential target `WPF-OpenStreetmap-Editor/OSM/<id>` and activates remaining account |
| `OsmChangeUploadCoordinatorTests` | Individual strategy uploads `node, node, way` in order, remaps created node refs in the way, reports progress totals 3/3, final feature id 102, clean; failed middle batch (413 then 415) leaves `OsmApiException` with original 413, label `2/3`, operation `create`, body `Size limit exceeded`, count 1, xmlBytes > 0, successful `1/3`, first node already in dataset, re-build for changeset 11 yields 2 objects without node 100; SingleRequest 413 fallback yields 3 one-object uploads (7 requests total) and clean document; bbox-limit 413 rotates to changeset 11 once (upload paths `/10`, `/10`, `/11`) and succeeds; repeated bbox 413 on fresh changeset does not rotate again (1 create, 4 upload requests, label `1/1`, document still dirty); `ApplyDiffResult("<diffResult />")` throws and leaves dirty |
| `OsmRelationCompletenessTests` | changed relation with un-downloaded member → relation 20, missing 1 (and member 99 still present in XML); untouched incomplete relation ignored; removing the missing member still reports relation 20 missing 1 |
| `OsmRelationMemberDownloadServiceTests` | way 100 + nodes 1,2 merged into current and original datasets and features, document stays clean, result 3 downloaded / none missing; multipolygon whose feature geometry was unchanged refreshes from 1 to 2 parts (4 downloaded); all 404 → result 0 downloaded, still-missing member `(Way,100,"outer")`, relation members untouched |
| `OsmRevertServiceTests` | prepare inverts create (→delete v1), modify (→modify v4 with `old` tags), delete (→undelete v9 `visible="true"`): 3 ready, deletes have no `if-unused`; object changed since target (v2 vs v1) skipped as `Osm.Revert.Status.Changed`, empty change XML; upload tags `reverts=12`, comment `Revert changeset 12: test reason`, uploads delete with `changeset=50` and no `if-unused`, calls create→upload→close in order; close 500 after successful upload → `OsmRevertCloseException(ChangesetId 51, inner HttpRequestException)` |
| `OsmPlaceSearchServiceTests` | host `nominatim.openstreetmap.org`, query has `format=jsonv2`, `limit=1`, `addressdetails=1`, `q=Singapore`; UA `WPF-OpenStreetmap-Editor/1.0`; first result parsed: display name, center (lon 103.8198, lat 1.3521), bounds (minLon 103.685, minLat 1.2046, maxLon 104.012, maxLat 1.4784); exactly one request |
| `BetterIdAiClientTests` | summarize POSTs `https://map.osm.asia/api/osm-ai/summarize` with body containing `"provider_order":["deepseek","openai","mimo"]` and returns `"更新道路表面"`; tag-suggestions POSTs `…/tag-suggestions`, trims description, `web_search=true`, provider orders `[openai,kimi]` and `[deepseek,openai,mimo]`, keeps `shop=old`, drops blank-valued and 256-char-key tags; normalizer drops source/created_by/unchanged entries, keeps `amenity=restaurant` selected with `medium` from confidence `"0.7"`, keeps only the `https` source, keeps warning; summary builder reports actual tag change and created `building=yes`, `TagKeys` contains `amenity`; compact-baseline original resolves tag change from `OriginalOsm` |
| `AppUpdateServiceTests` | `v0.1.0-beta.2` > `0.1.0-beta.1` → UpdateAvailable, UA `WPF-OpenStreetmap-Editor/0.1`, requested custom URL; equal versions → UpToDate with LatestRelease; drafts and non-semver tags ignored; HTTP 403 → Unavailable, detail contains `HTTP 403`; semantic version ordering vectors (beta.10 > beta.2, release > prerelease, `v` prefix) |
| `StartupDiagnosticsServiceTests` | tile probe passes for `image/png`, requests `https://tiles.example.com/1/1/1.png`, sends no no-cache; 403 → Warning containing `HTTP 403`; empty URL → Skipped with localized text (not the key); `{access_token}` without token → Skipped, 0 requests; Bing preset without key → Skipped, 0 requests; `IsMemoryLow` vectors (8 GiB/2 GiB false, 8 GiB/256 MiB true, 64 GiB/3 GiB true); `IsDiskLow` vectors (100 GiB/20 GiB false, 100 GiB/256 MiB true, 100 GiB/2 GiB true) |
| `NotificationDispatcherTests` | shown → true, fallback not called; rejected (false) → fallback called, returns false; throws → error callback receives same exception, fallback called, returns false; Dispose disposes service |
| `WindowsSystemNotificationServiceTests` | consecutive `TryShow` recreate the icon with distinct title/message, first disposed, second live; Dispose disposes active icon |
| `LoggerTests` | redaction removes the secret from query, JSON and header and leaves `access_token=***`, `"AccessToken":"***"`, `Authorization: Bearer ***`; `abc$1xyz` replaced literally without group expansion |
| `AppPathsTests` | runtime paths under `%LOCALAPPDATA%\WPF-OpenStreetmap-Editor`; `Normalize` resolves `..`; `ResolveReadPath` prefers legacy until the current file exists |
| `AtomicFileTests` | failed write keeps original content and removes the temporary file (only the original remains) |

---

## 16. Port notes for Swift + ObjC on macOS 10.13

### 16.1 Toolchain & runtime constraints (10.13 High Sierra)

- Deployment target 10.13; embed Swift runtime (`ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES = YES`, `LD_RUNPATH_SEARCH_PATHS` includes `@executable_path/../Frameworks`); build as a real `.app` bundle (NSApplication + Storyboard/XIB or programmatic AppKit).
- Use Swift 5 language mode. **Avoid** `async/await`, actors, `Task`, `AsyncSequence`, `URLSession.data(for:)`, `URLSession.webSocketTask`, `Combine`, SwiftUI, `CryptoKit`, `Network.framework`, `UserNotifications` without weak linking, `kSecUseDataProtectionKeychain`, `UNNotificationContent` etc. on the 10.13 path. Completion handlers + `DispatchQueue`/`OperationQueue` throughout. `NSApplication`, AppKit, Foundation, GCD, `Security`, `CommonCrypto`, `zlib` are all available on 10.13.
- `ProcessInfo.operatingSystemVersionString`, `FileManager.attributesOfFileSystem`, `ProcessInfo.processorCount`, `URLSession`, `URLComponents`, `JSONSerialization`/`Codable`, `XMLParser` (or libxml2), `NSRegularExpression` are all 10.13-safe.
- Sandbox/notarization: shared decision is **not sandboxed** (GUI and CLI share files/Keychain); a sandboxed variant would need `com.apple.security.network.client` (all HTTPS calls + browser) and `com.apple.security.network.server` (OAuth loopback listener). If shipping to 10.13, check whether Hardened Runtime/notarization requirements conflict with your distribution plan; Keychain works in both sandboxed and non-sandboxed builds.

### 16.2 Networking with `URLSession`

- Wrap requests in a `URLSession` with `URLSessionConfiguration.default` (or `.ephemeral` for OAuth token exchange). Set `timeoutIntervalForRequest` and `timeoutIntervalForResource`: .NET `HttpClient.Timeout` is a **total** operation timeout, whereas `timeoutIntervalForRequest` is an idle timeout — for the 3-minute OSM client set `timeoutIntervalForResource = 180` (or enforce a deadline timer) to preserve behavior; for the 4 s update/tile probes set both to 4; for Nominatim/account test 20 s.
- Headers: `request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")` or Basic `Data("user:pass".utf8).base64EncodedString()`; `Content-Type: text/xml; charset=utf-8`; put `User-Agent` on every request.
- Redirects: URLSession follows by default; OSM/GitHub/Nominatim endpoints normally do not redirect API calls. OAuth token POST: use a session whose delegate disallows redirects or accept default (no redirects expected).
- Gzip upload: URLSession does not gzip request bodies. Use `zlib` (`import zlib`; link `libz.tbd`): `deflateInit2(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY)` to emit a gzip container, loop `deflate` with `Z_FINISH`, then set `Content-Encoding: gzip` and the compressed `httpBody`. (Apple's `Compression` framework `COMPRESSION_ZLIB` emits zlib-wrapped deflate, **not** gzip — do not use it for this.) Responses: URLSession transparently adds `Accept-Encoding: gzip, deflate` and decompresses unless you override the header.
- Response classification: map `HTTPURLResponse.statusCode` and body to `OSMError.api(status:body:context:)` (class with mutable batch-context fields or a value type copied when context is attached). Preserve the exact `IsInsufficientWritePermission` / `IsChangesetBoundingBoxLimitExceeded` string heuristics (§2.9) — they are tested. Handle `413` retry exactly as §2.8 (two requests max); inspect `415`/`501` on the retry and rethrow the original 413.
- Concurrency: run upload batches sequentially (each depends on previous mappings). Never parallelise history downloads beyond 4; implement with `DispatchQueue` + `DispatchSemaphore`/`OperationQueue(maxConcurrentOperationCount: 4)` and completion-handler aggregation (or `DispatchGroup`). Tile probes: `DispatchQueue` + `DispatchGroup` capped at 4.
- Cancellation: URLSession task cancellation yields `URLError.cancelled`; user cancellation must not be reported as an error (mirror `OperationCanceledException` handling). Timeouts (`URLError.timedOut`) map to `Osm.Download.Error.Timeout`.
- App Transport Security: all production endpoints are HTTPS (`api.openstreetmap.org`, `overpass-api.de`, `www.openstreetmap.org`, `nominatim.openstreetmap.org`, `map.osm.asia`, `api.github.com`). Keep default ATS (no `NSAllowsArbitraryLoads`). The only HTTP URL is the OAuth loopback callback, which is a raw socket server (not subject to ATS) and the browser's request to it, not the app. The account validator allows `http://127.0.0.1` API base URLs for testing; URLSession loopback connections are exempt from ATS on modern macOS, and `NSAllowsLocalNetworking = YES` (10.12+) permits local networking without disabling ATS if needed.

### 16.3 XML/JSON fidelity

- XML generation: escape `& < > "` in attribute values; emit `version`, `changeset`, `lat`/`lon` using round-trip formatting (`String(format:)` is locale-sensitive — use `String(Double)`/`String(describing:)` or `NSNumber` with POSIX locale; C# uses `"R"`). Ensure no BOM.
- XML parsing: use `XMLParser` (set `shouldResolveExternalEntities = false`, default; `shouldProcessNamespaces = false`) or libxml2 with `XML_PARSE_NONET | XML_PARSE_NOENT` off (i.e., don't substitute entities). Reject DTDs as the C# code does. A tiny DOM builder is useful because code reads attributes/children ad hoc and rewrites elements (revert copies `<old>` elements preserving child tags, strips attributes).
- JSON: use `Codable` with explicit `CodingKeys` where C# has snake_case (`web_search`, `provider_order`, `text_provider_order`, `actual_changes`, …) and PascalCase for `osm.accounts.json` (default `JSONEncoder`/`JSONDecoder` uses exact property names — EITHER add `CodingKeys` matching PascalCase or use `.convertToSnakeCase`-free custom keys; do **not** use `.convertFromSnakeCase`). Encode `AuthenticationMethod` as integer (`0/1`), pretty-print with sorted keys not required (C# preserves property order, indentation 2 spaces, `\n` newlines). `osm.accounts.json` must round-trip the Windows schema.
- UTF-16 length semantics: C# `string.Length`/`Substring` count UTF-16 code units. For every length cap (100, 255, 300, 1200, 2048, 240, 160, 200) use `utf16.count` and `String(utf16.prefix(n))` (never split a surrogate pair if you can avoid it; tests don't cover astral characters, but parity favors UTF-16 prefixes). `"R"` double formatting and invariant parsing (`Double(string)` is locale-independent; `NumberFormatter` is not).

### 16.4 ObjC where it pays off

1. **Keychain helper** (`WOSMKeychain.h/.m` or direct Swift `Security`): C API is usable from Swift, but an ObjC wrapper keeps `SecItem*` dictionary handling, status→`NSError` mapping and `kSecAttrAccessible` constants tidy and avoids CF bridging boilerplate on 10.13. Service constant `"WOSM.OSM"`, account = credential target string.
2. **OAuth loopback server** (ObjC/C + GCD `dispatch_source_t`): isolates BSD sockets, `SO_REUSEADDR`/`SO_NOSIGPIPE`, `EINTR` loops, `accept` and the tiny HTTP parser. Expose `start(port:) throws -> WOSMOAuthCallbackServer` with `waitForCallback(expectedState:timeout:completion:)`, `respond(status:title:message:)`, `cancel()`. Match §6.2 behavior (ignore path, 404 unrelated, state match, 2-minute timeout, 8192-byte head cap, HTML escaping, `Connection: close`).
3. **Legacy notifications** (ObjC `NSUserNotification` wrapper) to avoid deprecation noise and keep the `@available` split explicit; an ObjC file can expose `WOSMLegacyNotifier.show(title:message:) -> Bool` compiled only against AppKit.
4. **Gzip helper** (small C/ObjC function using libz, or Swift `import zlib`) to avoid touching raw z_stream pointers in Swift if preferred.

### 16.5 Notifications availability split (summary)

See §12. Service selection at startup: `if #available(macOS 10.14, *) { Modern } else { Legacy }`, behind `ISystemNotificationService`; fallback to in-app toast whenever `TryShow` returns false. Do not call `UNUserNotificationCenter.current()` on 10.13 (weak link `UserNotifications`, guard by availability and by `Bundle.main.bundleIdentifier != nil`). NSUserNotificationCenter is deprecated in 10.14+ headers but still delivers on later macOS versions; on 10.14+ prefer UNUserNotificationCenter. Keep `NotificationDispatcher` semantics identical (tested): fallback only on `false`/throw; error callback on throw; dispose forwarding.

### 16.6 Platform metrics & diagnostics (summary)

Memory → `sysctl hw.memsize` + `host_statistics64(HOST_VM_INFO64)` (free + inactive + speculative; load percentage optional). Disk → `FileManager.attributesOfFileSystem(forPath:)` on the data root; volumes unavailable → Failed. Hardware → processor count, arch, `operatingSystemVersionString`. Keep thresholds and byte formatting identical (tests). Tile probe URL construction depends on the shared tile service (`TileService` in another spec): `xyz:` and `tms:` schemes, `bing[...]` presets, `{access_token}` placeholders; probe zoom 1, center tile. Log lines go to `startup.log` via the same `Logger` format.

### 16.7 Localization strategy

- Reuse the exact keys and English text from `Localization/Strings.en.xaml` (`Osm.*`, `Update.*`, `Startup.*`, `Main.OsmUpload.*`, `Main.Update*`, `Notification.*`, `Common.*`, `Main.AiTags.*`). Sibling specs already place the converted catalog at `Sources/WOSMCore/Resources/Localization/en.json` (flat keys; other languages alongside); add the keys used here there, with English fallback and "return key when missing" behavior so parity is testable. Format placeholders: C# uses `{0}`, `{0:N0}`, `{0:0.####}`; port to `String(format:)` with explicit locale/NumberFormatter where the UI expects grouping/decimal separators.
- **Hard-coded strings that should become keys** (verified):
  - `OsmApiClient`: "OSM 下载范围无效。"; "框选区域面积为 {area} 平方度，超过可下载上限…" (two variants); "OSM 下载响应超过 128 MB 安全上限，请缩小框选区域。"; "OSM 成员下载响应超过 128 MB 安全上限。"; "OSM 标准接口和 Overpass 回退接口均未能下载该区域。"; "OSM API 返回了无效的变更集 ID。"; "已验证账号" (user display-name fallback). Plus English messages in `OsmRevertService`, `OsmRelationMemberDownloadService`, `OsmChangeUploadCoordinator`, `OsmChangeSerializer`, `OsmApiException` coverage errors (shown to users through error dialogs/toasts!).
  - `OsmAccountStore.Validate` and `WindowsCredentialStore` Chinese messages listed in §6.6; `"OSM 账号不存在。"`; `"无法读取 OSM 账号配置。"`.
  - `BetterIdAiClient`: "AI 生成的变更说明为空。"; "BetterID AI 请求失败，HTTP {code}。"; "BetterID AI 返回为空。"; `ProposedText` `" - 删除"`.
  - `OsmDownloadFallbackException` message; `Serializer` tag `_` prefix is internal (not user-facing).
  - `Logger` prefix tokens `INFO:` / `ERROR:` keep ASCII for log parity; startup log messages "启动诊断开始/完成", "启动诊断异常：…".
- Account manager labels and all strings listed in §6.7/§14 come from keys and can be copied verbatim.

### 16.8 Proposed Swift type map (module layout: `Sources/WOSMCore`, `Sources/WOSMNative`, `Sources/WOSMApp`)

Put the pure logic in `WOSMCore` (e.g. `Sources/WOSMCore/Networking/` for `OsmApiClient`, `OAuth20Service`, `OsmAccountStore`, `KeychainCredentialStore`, `OsmPlaceSearchService`, `BetterIdAiClient`, `AppUpdateService`, `StartupDiagnosticsService`, `NotificationDispatcher`, `Logger`, `AppPaths`, `AtomicFile`; views in `Sources/WOSMApp/Views/`; socket/Keychain/legacy-notification helpers in `Sources/WOSMNative/`).

| C# | Swift/ObjC |
|---|---|
| `OsmApiClient` | `final class OsmApiClient { init(session: URLSession) ; func downloadMap(baseURL:bounds:progress:completion:) ; func downloadPrimitives(...) ; func downloadChangeset(...) ; func downloadPrimitiveHistory(...) ; func getUserDisplayName(...) ; func createChangeset(...) ; func createRevertChangeset(...) ; func uploadChanges(...) ; func closeChangeset(...) }` — completion `(Result<Value, OSMError>) -> Void`, all callbacks delivered on a caller-provided queue (default `.main`) |
| `OsmApiException` | `OSMAPIError : Error { let statusCode: Int; let responseBody: String; var batchContext: OSMBatchContext?; var isChangesetBoundingBoxLimitExceeded: Bool; var isInsufficientWritePermission: Bool }` |
| `OsmAccountCredential` | `enum OsmAuthMethod: Int { case oauth2 = 0, basicPassword = 1 }`; `struct OsmAccountCredential { method; userName; secret }` |
| `OsmAccount`, `OsmAccountStore`, `ICredentialStore` | `Codable` struct with PascalCase `CodingKeys`; `protocol CredentialStore { write(target:userName:secret:) throws; read(target:) throws -> String?; delete(target:) throws }`; `KeychainCredentialStore`; metadata writes via `AtomicFile` |
| `OAuth20Service` | `final class OAuth20Service { func signIn(account:request:completion:) -> OAuthSession }`; `OAuthSession.cancel()`; loopback server in ObjC; PKCE with `SecRandomCopyBytes`/`arc4random_buf` + `CC_SHA256` + base64url |
| `OsmChangeUploadCoordinator` | `enum OsmUploadStrategy`; `struct OsmUploadProgress`; `final class OsmChangeUploadCoordinator` (or static funcs with closures) taking `api`, `credential`, `changesetId`, `document`, `build`, `strategy`, `chunkSize`, `createChangeset`, `progress`, completion |
| `OsmRelationCompleteness`, `OsmRevertService`, `OsmRelationMemberDownloadService` | value-type helpers + service classes; keep exact key names (`Osm.Revert.Action.*`, `Status.*`) as constants |
| `OsmPlaceSearchService`, `BetterIdAiClient`, `AppUpdateService`, `StartupDiagnosticsService` | `final class` with injected `URLSession`, completion handlers, `cancel()` where applicable; pure static helpers (`SemanticVersion`, `IsMemoryLow`, `IsDiskLow`, `Normalize`, `Build`) for unit tests |
| `NotificationDispatcher` / `ISystemNotificationService` | `protocol SystemNotificationService { func tryShow(title:message:) -> Bool }`; `NotificationDispatcher.notify(title:message:fallback:) -> Bool`; `WOSMNotificationService` (availability split) |
| `Logger`, `AppPaths`, `AtomicFile` | `enum Logger` static funcs + lock; `enum AppPaths` computed properties; `enum AtomicFile` (or `FileManager` extension) |
| `OsmDownloadErrorFormatter` | `func downloadErrorMessage(for error: Error) -> String` matching table §2.10 |
| `StartupCheckResult`/`StartupProgressUpdate` | structs; progress callback `(StartupProgressUpdate) -> Void` on main queue |
| Dispatch/threading | network work on a background queue; UI updates dispatched to main; `Logger` lock via `NSLock` or dedicated serial queue; `OsmAccountStore` operations serialized by a lock (UI + CLI) |

### 16.9 Deliberate deviations / open questions (verified facts vs proposals)

1. **Timeout vs cancel in download window** (§2.10): fix by distinguishing `URLError.timedOut` from `URLError.cancelled` (approved deviation).
2. **Hard-coded strings → keys** (§16.7): required for localization parity; Chinese strings on non-Chinese locales are currently visible (e.g. account validation errors, revert/upload errors).
3. **User-Agent / `created_by`**: original map/Overpass requests send no explicit UA; Nominatim policy and OSM policy require one. Proposal: one UA everywhere, e.g. `WOSM-macOS/<version> (macOS; https://github.com/KaltsitEsperantor/WPF-OpenStreetmap-Editor)`. For the changeset `created_by` tag, keep `WPF-OpenStreetmap-Editor-<version>` by default (sibling spec 09 recommendation: preserves existing tooling/history continuity); switch to `WOSM-<version>` only if the product approves changing the tag.
4. **OAuth client id**: register a dedicated app or confirm policy for reusing the Windows client id; allow overriding in Advanced settings; fix the "port busy" fallback and the display-name-before-authorize requirement (proposals).
5. **Update feed**: default URLs point at `CAFEMDDSTEM/WPF-OpenStreetmap-Editor`; change to the macOS repo and verify release tags are semantic versions.
6. **`if-unused` diffResult handling** for skipped deletes: verify live server response and decide strict coverage vs tolerant mapping (§3.6).
7. **`CloseChangesetAsync` error type**: plain `HttpRequestException`; keep a distinct `close` error case so revert can wrap it in `OsmRevertCloseException` and upload `finally` can log-only.
8. **Revert delete-history 404**: fails the whole prepare; decide whether to map 404/410 history to "Missing" instead (proposal, behavior change).
9. **Nominatim**: add contact info to UA and rate limiting; strip leading/trailing whitespace when parsing the revert changeset ID (currently `NumberStyles.None` rejects spaces); tolerate an empty `OAuthRedirectUri` to enable port fallback.
10. **Unverified server assumptions**: OSM multi-fetch 404 semantics for partially missing ids, OSM `diffResult` shape for skipped `if-unused` deletes, and live Nominatim/BetterID response variations are inferred from client code/tests, not from live calls in this repo. Validate with integration tests against the test/sandbox OSM API before shipping.
