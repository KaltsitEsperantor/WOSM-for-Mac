# WOSM for macOS — Porting Guide

This repository is the native macOS port of
[WPF-OpenStreetmap-Editor](https://github.com/KaltsitEsperantor/WPF-OpenStreetmap-Editor) (WOSM),
originally a C# / WPF application for Windows (~47k lines). The port is written in
**Swift + Objective-C** using **AppKit + CoreGraphics + Foundation**, with no third-party
dependencies and no Swift Package dependencies.

Original source for reference (read-only): `/Users/wsm/work/WPF-OpenStreetmap-Editor`

The goal is feature parity with the original application: raster tile layers, vector import /
edit / export, JOSM-style topology editing and validation, OSM download / upload / accounts,
presets, themes, plugins, CLI, localization.

## Hard constraints — macOS 10.13 High Sierra minimum

The app must build for and run on **macOS 10.13+ (x86_64)**. `swift build` sets the
deployment target from `Package.swift` (`platforms: [.macOS(.v10_13)]`), verified by
`LC_VERSION_MIN_MACOSX 10.13`. The app bundle embeds the Swift 5 runtime dylibs so it runs
on systems without a system Swift runtime (< 10.14.4).

**Do not use any of these** (they require newer runtimes or OS versions):

- `async` / `await`, `Task`, actors, `@MainActor`, `DispatchQueue.async`-style `async` APIs
- Combine, SwiftUI, WidgetKit, Swift concurrency
- SF Symbols (`NSImage(systemSymbolName:)`, macOS 11+), `NSColor.controlAccentColor` (10.14+),
  `NSFont.monospacedSystemFont` (10.15+), `NSTableView.style` (11+), `NSWindow.subtitle` (11+),
  `NSImage(named:)` with system symbol names, `URLSession` async methods
- `WKWebView`/WebKit is not needed; do not introduce new frameworks casually
- Anything marked `@available(macOS 10.15, *)` or newer unless guarded with `#available` and a
  10.13 fallback path.

**Allowed building blocks**: Foundation (NSJSONSerialization/JSONSerialization, JSONEncoder/Decoder,
URLSession with completion handlers, FileManager, XMLParser, NotificationCenter, OperationQueue),
Dispatch (GCD), CoreGraphics, ImageIO, CoreText, AppKit (NSView, NSWindow, NSPanel, NSMenu,
NSToolbar, NSSplitView, NSTableView, NSOutlineView, NSTabView, NSStackView, NSButton, NSTextField,
NSScrollView, NSTextView, NSAlert, NSOpenPanel, NSSavePanel, NSProgressIndicator, NSColorWell,
NSCollectionView for 10.11+), Security.framework (Keychain), libz / libiconv (linked through
`WOSMNative`), CoreServices, Carbon-free Text.

Never disable ATS (`NSAllowsArbitraryLoads`): all network endpoints are HTTPS.

## Repository layout

```text
Package.swift                       SwiftPM manifest (products: WOSM executable, WOSMCore, WOSMNative)
Sources/
  WOSMNative/                       Objective-C / C low-level layer (prefix: WOSM)
    include/                        public headers (umbrella WOSMNative.h, wosm_plugin.h)
  WOSMCore/                         Swift domain + service layer (no AppKit UI)
    Models/                         GeoPoint, GeoBounds, MapFeature, OsmDataset, MapDocument, ...
    Geo/                            GeoConverter, GeoMeasurement, LocalMetricFrame, ProjectionService
    Services/                       all services (settings, tiles, editing, OSM API, presets, ...)
    Resources/
      Assets/                       defaultpresets.xml, PresetNames.*.xml, StartupMap.jpg
      Localization/                 <lang>.json converted from the original XAML (807 keys for en)
      Themes/BuiltIn/               system/light/dark theme.json + icon.png + README.md
  WOSMApp/                          AppKit UI + entry point (GUI and CLI in one binary)
Tests/
  WOSMCoreTests/                    XCTest unit tests
docs/
  PORTING.md                        this file
  port-specs/NN-*.md                detailed specs per subsystem (from the C# sources)
scripts/
  build-app.sh                      builds build/WOSM.app (embeds Swift runtime)
  convert_localization.py           XAML -> JSON localization converter (already run)
  Info.plist                        app bundle Info.plist (template)
```

## Build / test commands

```bash
swift build                       # debug build of everything (binary at .build/debug/WOSM)
swift test                        # run WOSMCoreTests
scripts/build-app.sh release      # produces build/WOSM.app (x86_64, min macOS 10.13)
open build/WOSM.app               # smoke-test the bundled app
```

If the package grows slow to rebuild, build specific targets: `swift build --target WOSMCore`.

The build script embeds the Swift runtime (`libswift*.dylib` from the Xcode toolchain
`swift-5.0/macosx` directory) into `Contents/Frameworks` and adds
`@executable_path/../Frameworks` to the rpath. Only the x86_64 slice exists today; adding an
arm64 slice later requires per-arch minimums (arm64 needs macOS 11.0).

## Module boundaries

| Layer | Target | Language | Contents |
| --- | --- | --- | --- |
| Low-level | `WOSMNative` | ObjC/C | tile memory cache + disk cache helpers, image decode/validation via ImageIO, fast geometry math, PBF decoding, zip/gzip helpers, Keychain wrapper, loopback HTTP server for OAuth, native plugin loader (`dlopen`), process spawning helpers, POSIX/CF helpers |
| Core | `WOSMCore` | Swift | models, projections, editing/topology, validation, import/export, tile service, OSM API + auth, settings, presets, themes, localization, plugin host, CLI logic |
| UI | `WOSMApp` | Swift (+ small ObjC) | AppKit application: app delegate, menus, main window, map canvas, panels, dialogs, CLI entry dispatch |

Rules:

- `WOSMCore` never imports AppKit/UIKit. It may import `WOSMNative` and Foundation/CoreGraphics.
- `WOSMNative` never depends on Swift. Every public ObjC class/function is prefixed `WOSM`.
- `WOSMApp` holds *all* AppKit code. Theme colors/tokens live in `WOSMCore` (`ThemeDefinition`
  / `ThemePalette`) and are transformed to `NSColor` in `WOSMApp`.
- **SwiftUI is forbidden**; build UI programmatically with AppKit (no XIB/storyboard).
- One primary type per file; file name = type name (Swift) or `WOSM<Name>.m/.h` (ObjC).
  Do not create catch-all "Manager"/"Helper" god files; split by responsibility.
- No third-party packages.

## Coding conventions

- Swift: 4-space indentation, `public` only where cross-target use requires it, `// MARK:` to
  group sections. Prefer `final class` for reference types. Use `struct` for small value types.
- Reference semantics of the domain model mirror the C# classes (mutated in place):
  `MapFeature`, `MapDataLayer`, `MapDocument`, `OsmDataset`, `OsmNode/Way/Relation` are classes.
  Value types: `GeoPoint`, `GeoBounds`, `LocalPoint`, small records.
- Geometry mutation contract: after changing `MapFeature.parts` call `invalidateGeometry()`;
  after structural changes to a layer call `invalidateSpatialIndex()`.
- Threading: the document and UI state are owned by the main thread (or a single serial queue
  in the CLI). Network and file IO use background queues and call back on the main queue with
  completion closures. Never touch AppKit off the main thread.
- Callbacks: use closures (`completion: @escaping (Result<..., Error>) -> Void`) rather than
  delegates across module boundaries; AppKit views may use target/action or delegates.
- Errors: define `WOSMError`/specific error types with `errorDescription` already being the
  user-facing localized message where the original did so.
- User-facing text: always through `L10n.shared.string("Key")` (see `LocalizationService`).
  Keys come from the original `Strings.*.xaml` (converted to JSON). Do not hard-code Chinese or
  English UI text in UI code; add new keys to `en.json` and `zh-Hans.json` when a macOS-only
  string is needed (keep other languages in sync when practical).
- Settings / JSON file schemas keep the **original property names** (PascalCase or camelCase as
  in the C# source) so files from the Windows app are readable. Use explicit `CodingKeys`.
- Logging: `Logger.info/warn/error/startup("message")`; never `print` in app code (CLI output is
  fine).
- Comments: only for intent, constraints, edge cases, security assumptions or performance
  trade-offs. Document any macOS-specific divergence from the original in a comment or here.
- Do not add ad-hoc colors in UI code: use the theme palette tokens (`ThemePalette`).

## macOS equivalents of Windows specifics

| Windows | macOS |
| --- | --- |
| `%LOCALAPPDATA%\WPF-OpenStreetmap-Editor\` | `~/Library/Application Support/WOSM/` (data), `~/Library/Caches/WOSM/` (tile cache), `~/Library/Logs/WOSM/` (logs) — see `AppPaths` |
| Windows Credential Manager | Keychain via `Security.framework` (`WOSMKeychain` in WOSMNative; generic password items, service `org.wosm.WOSM`) |
| Ctrl+... shortcuts | Cmd+... on macOS; plain-letter tool keys (R, M, Q, O, L, B, W, ...) work unchanged |
| Windows job object sandbox for plugins | `posix_spawn` + cleared env + dedicated temp/work dir + resource limits; no `sandbox-exec` dependency |
| `MessageBox` / WPF dialogs | `NSAlert` sheets / modal panels / `NSPanel` windows |
| MahApps Lucide icon font | Draw icons with `NSBezierPath`/CoreGraphics or bundled PDF/PNG templates (no SF Symbols) |
| Windows toast notifications | `NSUserNotificationCenter` (10.8+, deprecated later but functional) with in-app banner fallback |
| `SystemEvents` theme detection | `NSApp.effectiveAppearance` / `NSApplication.shared.appearance` name check (10.14+); default light on 10.13 |

## Subsystem specs (`docs/port-specs/`)

| # | File | Scope |
| --- | --- | --- |
| 01 | `01-models-core.md` | Models, coordinates, projection, document sync, shared vertices, selection |
| 02 | `02-editing-topology.md` | Edit commands/undo, topology services, vertex editing, geometry tools, validation, interaction state machine |
| 03 | `03-rendering-tiles.md` | Tile pipeline/cache/URL templates, layers, vector rendering styles, themes |
| 04 | `04-formats-io.md` | Spatial import/export formats, projections, .osc serialization, backups |
| 05 | `05-osm-network.md` | OSM API client, OAuth 2.0, accounts, download/upload/revert, place search, AI client, update check, notifications, paths |
| 06 | `06-presets-settings-i18n.md` | Settings schema, presets, tag editor model, localization, help, rest reminders, seasonal events |
| 07 | `07-main-window-ui.md` | Main window layout, menus, shortcuts, state model, command handlers, styling |
| 08 | `08-dialogs-features.md` | All dialogs/windows, startup flow, welcome, settings pages, etc. |
| 09 | `09-plugins-cli.md` | Plugin system, native/process transports, CLI commands, release layout |

Implementers must read the spec for their subsystem. When the spec and the original source
disagree, the original source wins; note the fix in the spec.

## Implementation status

Legend: `[x]` implemented and covered by build/tests or a smoke run; `[~]` partial / simplified
compared with the original; `[ ]` not yet ported (design in the matching spec).

### Foundation
- [x] Build chain: SwiftPM, ObjC target, 10.13 target, embedded Swift runtime, `build-app.sh`
- [x] Resources: localization JSON (10 languages), presets assets, built-in themes, app icon
- [x] Core models: GeoPoint/GeoBounds/MapFeature/OsmDataset/MapDocument/SpatialIndex/Filters/Issues
- [x] Geo: GeoConverter, GeoMeasurement, LocalMetricFrame, CoordinateDisplayFormatter, TileRenderLayout
- [x] ProjectionService (WGS84, Web Mercator, CGCS2000 Mercator, ETRS89 UTM 32N/33N, WKT parser for
      Transverse Mercator / Mercator 1SP+2SP / auxiliary sphere / Lambert Conformal Conic) and
      MapDisplayTransform
- [x] LocalizationService (L10n), PresetNameLocalizer
- [x] AppPaths (`~/Library/Application Support/WOSM`, `~/Library/Caches/WOSM`, `~/Library/Logs/WOSM`),
      AtomicFile, Logger (with redaction), AppSettings (schema-compatible load/save/ensureDefaults,
      token sanitization, layer ordering), SettingsFieldParser
- [x] ThemeService + ThemeDefinition/ThemePalette (system/light/dark + installed themes from
      `Themes/`), palette used by all custom-drawn UI
- [x] WOSMNative helpers: SHA-256/MD5, ZIP reader, gzip/zlib inflate, ImageIO decoder

### Map & tiles
- [x] TileSource parsing (`xyz:`, `tms:`, `bing:` validation, `wms:` rejection, `{-y}`, `{zoom}`,
      WMTS placeholders), TileUrlTemplateExpander (`{s}`, `{switch}`, `{access_token}`, `{quadkey}`)
- [x] TileDiskCache (identity hash, `.notile` markers, age/size trim), TileMemoryCache (LRU),
      TileImageValidator (byte-level PNG/JPEG/GIF/BMP header validation), TileService
      (HTTP fetch, no-tile ETag/MD5 signatures, parent-tile fallback, in-flight de-duplication)
- [x] Tile orchestration: dual-buffer staging with promotion at 98% coverage (previous layer kept
      as scaled fallback), 8 global / per-source workers (2 OSM, 4 MemorySaver, 8 Responsive),
      no-tile signatures with correctly positioned parent-tile fallback, predictive prefetch after
      promotion, nearest-neighbour pixel-snapped drawing
- [ ] Bing metadata/auto max-zoom detection, wheel/resize render debounce timers
- [x] Layers panel: visibility, opacity, add from presets, remove, rotate raster order, primary
- [x] Vector styling: feature classification, light/dark paint tables, casing, dashes, labels
- [ ] Reference images, seasonal animation layer

### Vector data & editing
- [x] Import: GeoJSON, OSM XML, OSM PBF, Shapefile (.shp/.dbf/.prj/.cpg), KML, KMZ, GML, GPX
- [x] Save: GeoJSON, OSM XML, GPX, KML, GML (atomic writes, optional `.bak` copy)
- [x] Editing session: add/delete, selection (single/additive/box), copy/cut/paste/paste tags/
      duplicate, hide/show all, undo/redo stack, draft line/area lifecycle, vertex insert/delete/
      drag with shared-vertex propagation, move/rotate with live preview, typed commands `r<deg>`,
      `mx<n>y<n>` (decimetres)
- [x] Geometry tools: orthogonalize, align in circle, align in line, distribute, mirror east-west,
      create circle from two vertices, simplify (Douglas-Peucker), reverse
- [x] Data validation: untagged, invalid coordinates, duplicate consecutive points, unclosed
      polygon, degenerate polygon, empty geometry (+ validator window with select & zoom)
- [~] Snapping: vertex/segment snapping while drawing; shared-node insertion on segments is
      approximated by coordinate assignment; magic wand / quick-select / pen / building tool /
      extrude / join / split / combine not ported yet
- [x] Feature search field, labels, status bar (coordinates, length, area, selection count)

### OSM workflows
- [x] OSM download window replicated from the original: OSM Standard tile preview map (2 workers,
      1-tile buffer), left-drag selection rectangle with area/validation status (0.25 deg² standard
      API, 25 deg² Overpass limit), right-drag pan, pointer-anchored wheel zoom, zoom buttons,
      gesture hint + attribution link, Nominatim place search with fit-to-bounds, standard API
      download with 400/413/414 Overpass fallback, indeterminate progress, cancel/canceling state,
      discard-changes confirmation, error mapping and document replacement
- [x] Upload: `OsmDocumentSync` (node move/reuse/pruning), `OsmChangeSerializer` (`.osc` build, diffResult
      parse/validate, full + partial application), `OsmChangeUploadCoordinator` (single / chunked /
      individual strategies, phase-ordered batching, 413 split, gzip retry via ObjC, changeset bbox
      rotation, partial history apply, progress + logs), `OsmRelationCompleteness` + incomplete-relation
      confirmation, BetterID AI changeset summary (`BetterIdAiClient.summarizeChanges`)
- [x] Accounts & OAuth 2.0: `OsmAccountStore` (`osm.accounts.json` compatible) + Keychain credential store
      (ObjC `WOSMKeychain`), `OAuth20Service` PKCE S256 with ObjC loopback HTTP server, authorize browser
      open via ObjC, account manager window (list, form, basic / OAuth, validate, save, activate, delete)
- [x] Revert: `OsmRevertService` (prepare current/history state checks, inverse change XML, upload with
      revert changeset + close semantics) and revert window (review list, confirm, statuses)
- [x] Upload window (`OsmUploadWindowController`): create/modify/delete lists, comment + AI, source,
      review request, strategy + chunk size, incomplete-relation warning, Edit raw ID metadata dialog,
      upload error panel (401/403)
- [ ] BetterID AI tag suggestions UI, update check, startup diagnostics, CLI `download`/`changeset`/`upload`

### UI
- [x] AppKit main window replicating the original layout: icon toolbar (Lucide SVGs, same icon
      names as MahApps IconPacks), 60px left tool rail with active highlight, zoom row + bordered
      map viewport with attribution card, right panel with three bordered cards (Layers with
      grip/primary radio/Hide-Show button/kind + selected-layer options card; editable tag editor
      grid; features grid with search, Tag presets & Command history expanders), status bar
      (document/measurement/pointer/count/panel toggle) and bottom-right toast overlay
- [~] Light/dark theme switches the window appearance for AppKit controls; some secondary
      windows (settings/help) still use the system appearance
- [x] Settings sheet: language, theme, imagery sources (name/URL/zooms/attribution/access token),
      default import projection + custom WKT
- [x] Help window, About, data validator window, OSM download sheet (full replica, see above)
- [x] Localization: 10 original languages (system + 9 explicit), live switch for dialogs/menus
      (some panel captions remain English)
- [x] Settings window (860×660, four custom themed tabs): Appearance (theme picker with icons and
      author, metadata/description, New/Edit/Copy theme editor with 12 color tokens + contrast
      validation, Import .wosm-theme/.zip package, Remove user theme, language with validated
      preview card), Data (import projection + custom WKT, map alignment display transform,
      tile performance/cache days, autosave/backup/notify/debug with validation), GPS points
      (line distance, point size, six color modes, speed profile, heatmap blend/adjustment/target
      color), Tile sources (list with active marker, add/remove, all source fields + validation).
      The Layers card "Settings" button opens the Tile sources tab; ⌘, opens Appearance.
- [x] Choosing the map (imagery) like the original: menu bar Imagery menu with "Imagery options…"
      plus one item per configured tile source (disabled legacy sources show the original tooltip),
      the Layers card "Add image" source picker (shared add semantics: reuse existing layer, insert
      at top, apply source default visibility, preserve primary layer, save settings), and
      Tools ▸ Layers… layer manager (480×420: URL + XYZ/TMS, saved `layers.json` list, Add / Remove
      selected / Load selected, WMS rejection, `xyz:`/`tms:` prefix normalization, unique custom
      source names and non-WGS84/proprietary source warnings)
- [x] Map rendering parity: bridge/tunnel structure underlays, ford dashes, embankment/cutting
      terrain ticks, tunnel→surface→bridge depth order, hovered/selection/vertex-handle overlays,
      name/ref labels (shield only for refs), and the orange downloaded-area overlay (#F08A24 hatch
      outside DownloadBounds + 2 px outline) with View ▸ Draw boundaries of downloaded data
- [x] Presets parity: 20 built-in presets + JOSM XML parser matching the original catalog (913
      presets / 73 groups), PresetService sources + lazy user `presets.xml`, PresetApplyWindow
      (fields, choice/checkbox/text editors, BuildTagPatch, one-step PatchFeaturesAttributesCommand),
      geometry filtering + mismatch dialogs, PresetToolbar (pin/menus/icons/remove, persisted
      `PresetToolbarButtons`), PresetToolbarSetupWindow (lazy tree, pin group/item, pinned list),
      Presets menu (Open presets panel / Preset toolbar…), tag key/value autocomplete popup
- [ ] Welcome / startup splash, relation editor, layers window, plugins window, Python terminal

### Ecosystem
- [x] CLI subset: `help`, `--version`, `import`, `convert` (`--input/--output/--projection/--wkt`)
- [ ] Plugins (manifest/JSON5, installer, trust store, process/native transports) — design in spec 09
- [ ] CLI `download` / `changeset` / `upload` subcommands (core services exist)
- [x] JOSM preset catalog: `defaultpresets.xml` parser (groups, chunks/references, item/key/text/
      combo/check fields), search with geometry filters, localized names, PresetService, toolbar
      service/icon catalog/autocomplete
- [x] Tests: upload core (change XML build/diff, moved-vertex/node-reuse sync, diffResult
      mappings/coverage, full apply, batch phases + reference remap), account store/validation,
      credential headers, PKCE vector, presets (catalog, XML counts, patch command, toolbar,
      icons, autocomplete), vector style classification/modifiers and theme editing
      (124 total)

### Known deviations / fixes vs the original source
- Null arrays in `settings.json` are treated as empty instead of discarding the whole file.
- `TileDiskCache` lives under `~/Library/Caches/WOSM/Tiles` (spec 05 proposal; spec 03 alternatives
  noted) and the cache identity salt keeps the original `WPF-OpenStreetmap-Editor/1.0` UA token so
  the OSM volunteer cache bucket is shared with the Windows app.
- GeoPoint JSON keeps PascalCase `Longitude`/`Latitude` keys; settings use the original PascalCase
  schema. The settings encoder writes indented JSON without escaped slashes.
- Save/import run on a background queue using a document snapshot; the live document is updated on
  the main thread after the save succeeds.
- macOS 10.13 has no system dark mode: the "system" theme resolves to light there, dark on 10.14+
  when the OS appearance is dark (re-evaluated on screen parameter changes).
- Tile failover: if a raster imagery layer keeps failing to load tiles (for example HTTP 403 from a
  blocked host) without a single success, it is temporarily switched in memory to the next usable
  tile source (OpenStreetMap standard first, then Esri Clarity / OpenTopoMap / OpenAerialMap /
  Mapbox) and a toast explains the switch. Saved settings are left untouched; the switch becomes
  persistent only if the user later saves settings/layers.
- The settings tab strip is custom-drawn (ThemedView) instead of NSTabView: the system tab control
  does not follow the WOSM palette reliably on macOS 26.

## Notes on testing

- Port the original unit tests for each subsystem into `Tests/WOSMCoreTests/` (XCTest). Test
  names mirror the C# names where possible.
- UI is verified by building `WOSM.app` and launching it; prefer logic in `WOSMCore` so it is
  testable without AppKit.
- Always run `swift build` and `swift test` before reporting work as done. Report exactly what
  was not verified.
