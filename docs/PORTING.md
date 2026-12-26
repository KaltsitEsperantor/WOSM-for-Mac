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

## Implementation phases & status

Keep this checklist updated as work lands (`[x]`).

### Phase 1 — Foundation
- [x] Build chain: SwiftPM, ObjC target, 10.13 target, embedded Swift runtime, `build-app.sh`
- [x] Resources: localization JSON conversion, presets assets, built-in themes
- [x] Core models: GeoPoint/GeoBounds/MapFeature/OsmDataset/MapDocument/SpatialIndex/Filters/Issues
- [x] Geo: GeoConverter, GeoMeasurement, LocalMetricFrame, CoordinateDisplayFormatter
- [ ] ProjectionService + MapDisplayTransform
- [ ] LocalizationService (L10n) + ThemeService/ThemeDefinition/ThemeCatalog/ThemePackageInstaller
- [ ] AppPaths, Logger, AppSettingsService (+ save controller, settings field parser), AtomicFile
- [ ] AppKit app shell: AppDelegate, menu bar, main window, theme-driven colors, status bar

### Phase 2 — Map & tiles
- [ ] TileService + tile URL templates + source safety + source naming + Bing metadata
- [ ] Tile disk/memory cache, image loader/validator (ObjC native cache + ImageIO)
- [ ] LayerService, LayerRenderPlanner, MapDataLayerSelectionService
- [ ] MapCanvasView: pan/zoom, retina, tile drawing, parent-tile fallback, overlays
- [ ] Vector rendering: styler, render planner, labels, point symbols, selection/hover, theming

### Phase 3 — Vector data & editing
- [ ] Spatial formats: GeoJSON, OSM XML, OSM PBF, Shapefile, GML, KML/KMZ, GPX + export
- [ ] OsmChangeSerializer (.osc), DocumentExportPathService, DocumentBackupService, AtomicFile
- [ ] MapEditService, EditCommands, EditCommandStack (undo/redo)
- [ ] TopologyEditService, VertexEditService, NodeJoinService, GeometryAlignService,
      BuildingRectangleService, BezierPenPath, DrawSnapService, SimilarFeatureSelector
- [ ] VectorMapInteraction state machine + hit testing; keyboard command parser
- [ ] ValidationService + rules; FeatureFilterService; FeatureSearchService; measurement

### Phase 4 — UI: main window & panels
- [ ] Main window: menus, toolbar, panels (layers, features, tags, presets), status bar, notifications
- [ ] Tag editor panel with autocomplete; presets panel + preset toolbar
- [ ] Feature tags dialog, relation editor, data validator dialog, layers dialog
- [ ] Settings window (general, appearance/theme editor, data/projection, imagery, language, plugins)
- [ ] Welcome window, help window, presets apply dialog, preset toolbar setup, theme editor

### Phase 5 — OSM workflows
- [ ] OsmApiClient, OAuth20Service, OsmAuthentication, OsmAccountStore (Keychain)
- [ ] Download / upload / revert dialogs and coordinators; incomplete relations follow-up
- [ ] Place search, BetterID AI client + tag suggestion UI, update check, startup diagnostics
- [ ] Rest reminders, seasonal events, notifications

### Phase 6 — Ecosystem
- [ ] Plugin system: manifest, installer, fingerprint, trust store, process + native transports,
      RPC runtime, sandboxing, Python/Java locators
- [ ] CLI commands: help, import, convert, download, changeset, upload, gui
- [ ] App icon (.icns), bundle metadata, README, CI workflow for macOS

## Notes on testing

- Port the original unit tests for each subsystem into `Tests/WOSMCoreTests/` (XCTest). Test
  names mirror the C# names where possible.
- UI is verified by building `WOSM.app` and launching it; prefer logic in `WOSMCore` so it is
  testable without AppKit.
- Always run `swift build` and `swift test` before reporting work as done. Report exactly what
  was not verified.
