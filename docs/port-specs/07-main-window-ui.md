# 07 — Main Window, Menus, Shell UI and Application State (macOS Port Spec)

**Audience:** Swift / Objective-C implementers of WOSM for macOS. You are not expected to read the C# source; everything you need is below.
**Target:** macOS 10.13 High Sierra minimum, Swift + AppKit (no SwiftUI, no Combine, no `async`/`await`; see §6).
**Source of truth (Windows/WPF project, read-only):** `C:\...\WPF-OpenStreetmap-Editor\src\WPF-OpenStreetmap-Editor\`
repo at `https://github.com/KaltsitEsperantor/WPF-OpenStreetmap-Editor` (local read path: `/Users/wsm/work/WPF-OpenStreetmap-Editor/src/WPF-OpenStreetmap-Editor/`).

| Area | Source file(s) |
|---|---|
| Window XAML (layout, menu, toolbar, panels, canvas, status bar) | `MainWindow.xaml` |
| Window logic (handlers, state, key handling, tiles, layers, dialogs) | `MainWindow.xaml.cs` (5,510 lines) |
| Pen tool (Bézier) | `MainWindow.PenTool.cs` |
| Building rectangle tool | `MainWindow.BuildingTool.cs` |
| Magic wand / quick-select brush | `MainWindow.SelectionTools.cs` |
| Vertex editing, topology wiring, draw mode, measurement, align | `MainWindow.VertexEditing.cs` |
| View-model / session / notifications / startup window state | `Services/MainWindowViewModel.cs`, `Services/EditorSession.cs`, `Services/NotificationDispatcher.cs`, `Services/WindowStartupService.cs` |
| Control styles + default palette | `Themes/Controls.xaml` |
| Built-in themes | `Themes/BuiltIn/{system,light,dark}/theme.json`, `README.md`, `icon.png`; `docs/themes.md` |
| Theme editor | `Views/ThemeEditorWindow.xaml`, `Views/ThemeEditorWindow.xaml.cs` |
| Settings → Appearance | `Views/SettingsWindow.xaml`, `Views/SettingsWindow.xaml.cs` |
| Engine class for theme application | `Services/ThemeService.cs`, `Services/ThemeCatalog.cs`, `Services/ThemeDefinition.cs` |
| Keyboard edit command grammar | `Services/EditKeyboardCommandParser.cs` |
| Selection / undo model | `Services/SelectionService.cs`, `Services/EditCommandStack.cs` |
| Strings | `Localization/Strings.en.xaml` (already converted on macOS to `Sources/WOSMCore/Resources/Localization/en.json`, flat keys such as `Main.Menu.File`) |

**Conventions in this document**

- All sizes are WPF device-independent pixels (DIP). On macOS treat 1 DIP = 1 point; there is no per-monitor DPI scaling to reproduce, only @1x/@2x backing scale.
- `Loc` key names are flat strings as in `en.json`. English text is quoted where useful.
- "Ctrl" in the source means the Windows Control key. **On macOS map Ctrl → Command (⌘)** unless a row says otherwise (§2.6).
- "Click handler" names are C# handler names; use them to cross-reference the source if needed.
- Methods named `Refresh…` / `Update…` are UI-sync routines; their contracts are in §3.10.
- Specs for the map renderer, tiles, geometry services and dialogs live in their own documents; this spec covers the shell, the state that drives it, and every handler reachable from the main window.

---

## 1. Complete Window Layout

### 1.1 Window shell

| Property | Value |
|---|---|
| Title | `Loc App.Title` = "WPF OpenStreetmap Editor" |
| Initial size | 1920 × 1080 (before startup limits) |
| Background | `Theme.WindowBackgroundBrush` (may be a solid colour or an image-overlay brush from theme `backgroundImage`) |
| Foreground | `Theme.TextBrush` |
| Font family | `Theme.FontFamily` (default "Segoe UI"; overridden per installed theme) |
| Rounding | `UseLayoutRounding=True`, `SnapsToDevicePixels=True` |
| Key routing | `PreviewKeyDown="Window_KeyDown"` — a **tunnelling** handler that runs before focused controls (§2.1) |
| Min size | none in XAML; the startup service only caps the *initial* size |

**Startup window state (`WindowStartupService`)** — applies to `MainWindow` at construction:

1. If any command-line argument (case-insensitive) is in `{--fullscreen, --full-screen, -fullscreen, -full-screen, /fullscreen, /full-screen, --maximized, -maximized, /maximized}`, **or** the persisted `window_state.json` has `WasFullScreen: true` → set window to maximized (WPF `Maximized`; on macOS: zoomed, i.e. `NSWindow.zoom(_:)` — not a separate full-screen Space).
2. Otherwise: cap `Width`/`Height` independently at `0.8 × workArea.Width` / `0.8 × workArea.Height` and centre on the work area (`Left = workArea.Left + (workArea.Width − Width)/2`, same for Top).
3. Window-state persistence: on `Closing`, write `{"WasFullScreen": <WindowState == Maximized>}` (indented JSON) to `window_state.json` in the app data dir, ignoring `Minimized` (the last non-minimised state is saved). On macOS persist `isZoomed` (or the `--fullscreen` equivalently). A `--maximized` CLI launch is treated identically.
4. `Window_StateChanged`: when leaving `Minimized`, remember the last non-minimised state; if `Maximized`, clear the 0.8 caps; otherwise re-apply the 0.8 caps to the restored size (WPF only; macOS naturally keeps user size — reproducing the cap is optional, documented as a Windows-only quirk).

### 1.2 Root grid (rows top → bottom)

| Row | Height | Content | Notes |
|---|---|---|---|
| 0 | Auto | Menu bar (`MinHeight=30`, `Padding=2,1`) | Custom-styled WPF menu; on macOS becomes `NSApp.mainMenu` (§6.7) |
| 1 | Auto (`MinHeight=44`, `Margin=6,4,6,6`) | Main toolbar row + layer status + mode status | 3 columns: Auto (buttons) / * (ActiveLayerStatus) / Auto (EditorModeStatus) |
| 2 | * | Main content: left tool rail (60 px) / centre map area / 6 px splitter / right panel (380 px default) | Right panel column `RightPanelColumn`, `MinWidth=0`, width 0 when hidden |
| 3 | Auto (`MinHeight=28`, `Padding=8,3`) | Status bar (document / measurement / pointer / selection count / panel toggle) | `Background=Theme.SurfaceBrush`, top border 1 px `Theme.BorderBrush` |

Overlay: a `StackPanel` named `UploadNotificationStackPanel` sits in Row 2 aligned bottom-right (`Margin=12`, `MaxWidth=620`, `MaxHeight=640`), containing notification toasts (§1.9).

### 1.3 Menu bar tree

`InputGestureText` in WPF is **display only**; the real handling is `Window_KeyDown` (§2). Menus are rebuilt for plugin items and imagery items at runtime.

**File** (`Main.Menu.File` = "File")

| Item (key → English) | Gesture text | Click handler | Notes |
|---|---|---|---|
| `Main.Menu.New` → "New" | — | `New_Click` | No shortcut |
| `Main.Menu.Open` → "Open" | Ctrl+O | `Open_Click` | |
| *separator* | | | |
| `Common.Save` → "Save" | Ctrl+S | `Save_Click` | |
| `Main.Menu.SaveAs` → "Save as..." | Ctrl+Shift+S | `SaveAs_Click` | |
| *separator* | | | |
| `Osm.Download.Title` → "Download OpenStreetMap data" | Ctrl+Shift+Down | `OsmDownload_Click` | |
| `Osm.Upload.Title` → "Upload to OpenStreetMap" | Ctrl+Shift+Up | `OsmUpload_Click` | |

**Edit** (`Main.Menu.Edit` = "Edit")

| Item | Gesture text | Click handler |
|---|---|---|
| `Main.Menu.Undo` "Undo" | Ctrl+Z | `Undo_Click` |
| `Main.Menu.Redo` "Redo" | Ctrl+Y | `Redo_Click` |
| *separator* | | |
| `Main.Menu.CopySelected` "Copy selected features" | Ctrl+C | `CopySelected_Click` |
| `Main.Menu.PasteFeatures` "Paste features" | Ctrl+V | `PasteFeatures_Click` |
| `Main.Menu.PasteTags` "Paste tags" | Ctrl+Shift+V | `PasteTags_Click` |
| `Main.Menu.DuplicateSelected` "Duplicate selected features" | Ctrl+D | `DuplicateSelected_Click` |
| `Main.Menu.EditTags` "Edit tags" | Ctrl+T | `EditTagsSelected_Click` |
| `Main.Menu.EditRelation` "Edit relation members..." | — | `EditRelationSelected_Click` |
| `Main.Menu.CreateRelation` "Create relation..." | — | `CreateRelationFromSelection_Click` |
| `Main.Menu.FindFeatures` "Find features" | Ctrl+F | `FindFeatures_Click` |
| `Main.Menu.RotateSelected` "Rotate selected features" | R | `RotateSelected_Click` |
| `Main.Menu.MoveSelected` "Move selected features" | M | `MoveSelected_Click` |
| `Main.Menu.OrthogonalizeSelected` "Orthogonalize selected features" | Q | `OrthogonalizeSelected_Click` |
| *separator* | | |
| `Main.Menu.DeleteSelected` "Delete selected features" | Del | `DeleteSelected_Click` |
| `Main.Menu.HideSelected` "Hide selected features" | H | `HideSelected_Click` |
| `Main.Menu.ShowAll` "Show all features" | — | `ShowAllFeatures_Click` |

**View** (`Main.Menu.View` = "View")

| Item | Gesture | Handler | Notes |
|---|---|---|---|
| `Main.Menu.FitData` "Zoom to map data" | — | `FitDocument_Click` | |
| `Main.Menu.DownloadedArea` "Draw boundaries of downloaded data" | — | `DownloadedArea_Click` | `IsCheckable=True`, `x:Name=DownloadedAreaMenuItem`, initial checked from `settings.ShowDownloadedArea` (default `true`) |
| `Main.Menu.TogglePanels` "Toggle workspace panels" | — | `ToggleRightPanel_Click` | |

**Selection** (`Main.Menu.Selection` = "Selection")

| Item | Gesture | Handler |
|---|---|---|
| `Main.Menu.MagicWand` "Magic wand" | W | `MagicWandTool_Click` |
| `Main.Menu.QuickSelect` "Quick selection brush" | Shift+W | `QuickSelectTool_Click` |
| *separator* | | |
| `Main.Menu.FindFeatures` "Find features" | Ctrl+F | `FindFeatures_Click` |
| `Main.Menu.EditTags` "Edit tags" | Ctrl+T | `EditTagsSelected_Click` |
| `Main.Menu.EditRelation` "Edit relation members..." | — | `EditRelationSelected_Click` |
| *separator* | | |
| `Main.Menu.HideSelected` "Hide selected features" | H | `HideSelected_Click` |
| `Main.Menu.ShowAll` "Show all features" | — | `ShowAllFeatures_Click` |

**Presets** (`Main.Menu.Presets` = "Presets")

| Item | Handler | Notes |
|---|---|---|
| `Main.Presets.ShowPanel` "Open presets panel" | `ShowPresets_Click` | Unhide right panel, expand `PresetExpander`, focus + select-all `PresetSearchTextBox` |
| `Main.Menu.PresetToolbar` "Preset toolbar…" | `PresetToolbarSetup_Click` | Opens `PresetToolbarSetupWindow` |

**Imagery** (`ImageryMenuItem`, `Main.Menu.Imagery` = "Imagery") — rebuilt by `RefreshImageryMenu()`

| Index | Item | Handler | Notes |
|---|---|---|---|
| 0 | `Main.Menu.ImageryOptions` "Imagery options..." | `ImagerySettings_Click` | Opens Settings at `Sources` section |
| 1 | *separator* | | Fixed |
| 2…n | One item per `settings.TileSources[i]`, header = `source.Name` | `AddImageSourceMenuItem_Click` | `IsEnabled = TileSourceDefinition.IsSupported(source.Source)`; tooltip `Main.UnsupportedLegacySource` when disabled; rebuild starts by removing all items at index ≥ 2 |

**Tools** (`ToolsMenuItem`, `Main.Menu.Tools` = "Tools")

| Item | Gesture | Handler |
|---|---|---|
| `Main.Menu.PenTool` "Pen tool (Bézier curves)" | B | `PenTool_Click` |
| `Main.Menu.BuildingTool` "Building tool (perpendicular rectangle)" | — | `BuildingTool_Click` |
| `Main.Mode.Extrude` "Extrude mode (E)" | E | `ExtrudeTool_Click` |
| `Main.Menu.Topology` "Topology" ▸ submenu | | see below |
| `Main.Menu.Align` "Align" ▸ submenu | | see below |
| `Main.Menu.Layers` "Layers" | — | `Layer_Click` |
| `Main.Menu.DataValidator` "Data validator..." | — | `DataValidator_Click` |
| `Osm.Accounts.Title` "OSM account manager" | — | `OsmAccounts_Click` |
| `Common.Settings` "Settings" | — | `Settings_Click` |
| *separator* `PluginContributionsSeparator` | | Collapsed unless plugin menu contributions exist |
| `Main.Menu.Plugins` "Plugins..." | — | `Plugins_Click` |

Topology submenu: `Main.Topology.Reverse` "Reverse line" (—, `ReverseSelectedLine_Click`), `Main.Topology.Split` "Split at hovered vertex" (P, `SplitSelectedLine_Click`), `Main.Topology.Combine` "Combine selected lines" (C, `CombineSelectedLines_Click`), `Main.Topology.JoinNodeToWay` "Join selected nodes to nearest way" (J, `JoinNodeToWay_Click`), `Main.Topology.DeleteVertex` "Delete hovered vertex" (Del, `DeleteHoveredVertex_Click`), `Main.Topology.Simplify` "Simplify geometry (1 m)" (—, `SimplifySelectedGeometry_Click`).

Align submenu: `Main.Align.Circle` "Align vertices in a circle" (O, `AlignInCircle_Click`), `Main.Align.Line` "Align vertices in a line" (L, `AlignInLine_Click`), `Main.Align.Distribute` "Distribute vertices evenly" (Shift+B, `DistributeVertices_Click`), `Main.Align.Mirror` "Mirror east–west" (Shift+M, `MirrorSelected_Click`), `Main.Align.CreateCircle` "Create circle" (Shift+O, `CreateCircle_Click`), `Main.Menu.OrthogonalizeSelected` "Orthogonalize selected features" (Q, `OrthogonalizeSelected_Click`).

**Plugin menu contributions** (`RefreshPluginMenus`): when a `PluginHost` exists, each `PluginHost.MenuContributions` entry becomes a `MenuItem { Header = Menu.Label, ToolTip = PluginName }` inserted directly **above** `PluginContributionsSeparator` (which becomes visible), i.e. between Settings and Plugins. Click → `PluginCommand_Click` → `ExecutePluginCommandAsync(PluginId, PluginName, Menu.Command)`. Empty contribution list → separator collapsed. (Only `Location == "tools"` is meaningful in the current host.)

**Window** (`Main.Menu.Window` = "Window")

| Item | Handler |
|---|---|
| `Main.Menu.TogglePanels` "Toggle workspace panels" | `ToggleRightPanel_Click` |

**Help** (`Main.Menu.Help` = "Help (_H)" — access key)

| Item | Gesture | Handler |
|---|---|---|
| `Main.Menu.HelpAbout` "Help and About..." | F1 | `Help_Click` |

### 1.4 Top toolbar row (Row 1)

Left stack (horizontal, vertically centred). Every standard button is **34 × 34**, `Margin=2`, icon `PackIconLucide` **18 × 18**, `ToolTip` = `AutomationProperties.Name` = listed key. Separators are 1 × 24 with `Margin=6,0`, `Theme.BorderBrush`.

| # | Handler | Lucide icon | Tooltip key → text |
|---|---|---|---|
| 1 | `Open_Click` | `FolderOpen` | `Main.Tooltip.Import` → "Import map data" |
| 2 | `Save_Click` | `Save` | `Main.Tooltip.SaveMap` → "Save map (Ctrl+S)" |
| | *separator* | | |
| 3 | `Undo_Click` | `Undo2` | `Main.Menu.Undo` |
| 4 | `Redo_Click` | `Redo2` | `Main.Menu.Redo` |
| | *separator* | | |
| 5 | `FindFeatures_Click` | `Search` | `Main.Menu.FindFeatures` |
| 6 | `EditTagsSelected_Click` | `Tags` | `Main.Menu.EditTags` |
| 7 | `CreateRelationFromSelection_Click` | `GitFork` | `Main.Tooltip.CreateRelation` → "Create relation from selection" |
| 8 | `DeleteSelected_Click` | `Trash2` | `Main.Menu.DeleteSelected` |
| | *separator* | | |
| 9 | `OrthogonalizeSelected_Click` | `Square` | `Main.Menu.OrthogonalizeSelected` |
| 10 | `AlignInCircle_Click` | `Circle` | `Main.Align.Circle` |
| 11 | `AlignInLine_Click` | `Spline` | `Main.Align.Line` |
| 12 | `DistributeVertices_Click` | `AlignHorizontalDistributeCenter` | `Main.Align.Distribute` |
| 13 | `MirrorSelected_Click` | `FlipHorizontal` | `Main.Align.Mirror` |
| 14 | `CreateCircle_Click` | `CirclePlus` | `Main.Align.CreateCircle` |
| | *separator* | | |
| 15 | `OsmDownload_Click` | `Download` | `Osm.Download.Title` |
| 16 | `OsmUpload_Click` | `Upload` | `Osm.Upload.Title` |
| 17 | `PluginToolbarPanel` (StackPanel, horizontal) | dynamic | Plugin toolbar buttons, see below |
| | *separator* `PresetToolbarSeparator` (collapsed until presets pinned) | | |
| 18 | `PresetToolbarPanel` (StackPanel, horizontal) | dynamic | Preset toolbar buttons, see below |

**Plugin toolbar buttons** (`RefreshPluginToolbar`, rebuilt after plugin window closes and on load): filter `Toolbar.Location == "main"` (case-insensitive), sort by `Order`, then `PluginName` (current culture), then `Command`. Button: `Height=34`, `Margin=2`, `Padding=0`, `MinWidth` 34 when `Label` is blank (icon only) or 96 with label; icon from `Toolbar.Icon` parsed as a Lucide enum name (case-insensitive) **fallback `Puzzle`**, 18 × 18; label is a 16 px-high horizontal stack with `Margin=8,0` around icon + `TextBlock {Margin=6,0,0,0}`. Tooltip = `ToolTip` if non-blank else `PluginName`. Click → `PluginToolbarCommand_Click` → `ExecutePluginCommandAsync`.

**Preset toolbar buttons** (`RebuildPresetToolbar`, `CreatePresetToolbarButton`): resolved from `settings.PresetToolbarButtons` via `PresetToolbarService.Resolve` into `Single` or `Group` actions. Each button is **34 × 34**, `Margin=2`, content vertical stack: Lucide icon 18 × 18 via `PresetIconCatalog.Resolve(action.Icon, action.Label)` (if it maps to a known Lucide kind) else text = first 3 characters of display label at `FontSize=11`. Tooltip: `PresetToolbar.GroupTooltip` ("{0} ({1} presets) — right-click or click to open") for groups, `PresetToolbar.ItemTooltip` ("Choose fields for {0} and apply it to the selected objects") for singles. Click: Single → `ApplyPresetToSelection(preset)`; Group → opens the same menu as its context menu anchored under the button. Context menu: Group → disabled header `PresetDisplayLabel(action)`, separator, one item per preset in the group (click applies preset); Single → one item `PresetToolbar.RemoveFromToolbar` ("Remove from toolbar") → `RemoveToolbarButton(action.ButtonId)`.

**Row middle** (`Grid.Column=1`): `TextBlock` bound to `ActiveLayerStatus` (selected layer name; `Margin=10,0`, ellipsis, `Theme.MutedTextBrush`).
**Row right** (`Grid.Column=2`): `TextBlock` `EditorModeTextBlock` bound to `EditorModeStatus` (mode label; `Margin=10,0`, `Theme.MutedTextBrush`).

### 1.5 Left tool rail (Column 0, width 60)

Vertical `StackPanel`, `Margin=4`, top-aligned. Every button is **44 × 44**, `Margin=2`, icon **21 × 21**. The active mode's button gets `Background = Theme.SelectionBrush`; all other tool buttons revert to the default button style (§5.5).

| Order | `x:Name` | Icon | Tooltip key → text | Handler | Mode set |
|---|---|---|---|---|---|
| 1 | `PanToolButton` | `Hand` | `Main.Tooltip.Pan` "Pan map" | `PanTool_Click` | Pan |
| 2 | `SelectToolButton` | `MousePointer2` | `Main.Tooltip.Select` "Select features (S)" | `SelectTool_Click` | Select |
| 3 | `BoxSelectToolButton` | `LassoSelect` | `Main.Tooltip.BoxSelect` "Box select (V)" | `BoxSelectTool_Click` | BoxSelect |
| 4 | `DrawLineToolButton` | `PenLine` | `Main.Tooltip.DrawLine` "Draw line (A)" | `DrawLineTool_Click` | DrawLine |
| 5 | `PenToolButton` | `PenTool` | `Main.Tooltip.Pen` "Pen tool: click for corners, drag for curves (B)" | `PenTool_Click` | Pen |
| 6 | `BuildingToolButton` | `Building2` | `Main.Tooltip.Building` "Building tool: click two corners of one edge, then move perpendicular to that edge to set the depth" | `BuildingTool_Click` | BuildBuilding |
| 7 | `MagicWandToolButton` | `WandSparkles` | `Main.Tooltip.MagicWand` "Magic wand: select connected features with the same tag (W)" | `MagicWandTool_Click` | MagicWand |
| 8 | `QuickSelectToolButton` | `Paintbrush` | `Main.Tooltip.QuickSelect` "Quick selection: paint over features to select them (Shift+W)" | `QuickSelectTool_Click` | QuickSelect |
| 9 | — (no name) | `MapPinPlus` | `Main.Tooltip.AddNode` "Add node at map center (Ins)" | `AddNode_Click` | — (adds node at centre) |
| 10 | — | `EyeOff` | `Main.Tooltip.HideSelected` "Hide selected features (H)" | `HideSelected_Click` | — (hides selection) |
| 11 | `ExtrudeToolButton` | `Spline` | `Main.Mode.Extrude` "Extrude mode (E)" | `ExtrudeTool_Click` | Extrude |
| 12 | — | `Undo2` | `Osm.Revert.Title` "Revert OSM changeset" | `OsmRevert_Click` | — (opens revert dialog) |

Highlight mapping when the mode is set programmatically (`SetEditorMode`): Pan→`PanToolButton`, Select/Enter/`Rotate`/`Move`/`VertexMove`→`SelectToolButton`, BoxSelect→`BoxSelectToolButton`, DrawLine→`DrawLineToolButton`, Extrude→`ExtrudeToolButton`, Pen→`PenToolButton`, BuildBuilding→`BuildingToolButton`, MagicWand→`MagicWandToolButton`, QuickSelect→`QuickSelectToolButton`.

### 1.6 Centre map area (Column 1, `Background=Theme.SurfaceAltBrush`)

Rows: Auto (zoom row) / * (map viewport).

**Zoom row** (`StackPanel` horizontal, `Margin=6`): `TextBlock "Zoom:"` (`Main.Zoom`, `Margin=0,0,6,0`), `ZoomTextBox` (width 48, read-only, centered text, initial "2"), `ZoomInButton` ("+", 28 × 22, `Margin=4,0,0,0`, `ZoomIn_Click`), `ZoomOutButton` ("-", 28 × 22, `Margin=2,0,0,0`, `ZoomOut_Click`). The zoom text box is the single source of the current integer zoom and is re-parsed everywhere (`int.TryParse(...)`); zoom is always clamped to `[GeoConverter.MinZoom, mapMaxZoom]` where `mapMaxZoom` is the first active tile layer's `Service.MapMaxZoom` (fallback: active source `MapMaxZoom`).

**Map viewport** (`MapViewport`, a `Grid` inside a 1 px `Theme.BorderBrush` border with `Margin=6`; `Background=Theme.MapBackgroundBrush`; `ClipToBounds=True`; `Focusable=True`; `RenderOptions.BitmapScalingMode=NearestNeighbor`; `RenderOptions.EdgeMode=Aliased`). Accessible name/help from `Main.MapAutomationName` / `Main.MapAutomationHelp`. All mouse events are wired to `MapCanvas_*` handlers (note the name mismatch: element `MapViewport`, handlers `MapCanvas_*`): `MouseWheel`, `MouseLeftButtonDown/Up`, `MouseRightButtonDown/Up`, `MouseMove`, `MouseLeave`, `LostMouseCapture`, `SizeChanged`.

**Canvas z-order (back → front = XAML child order):**

| # | Element | Role | Hit-testable |
|---|---|---|---|
| 1 | `MapLayerHost` (Grid) | Hosts raster tile layers (`TileLayerElement` children, transformed per layer) | No |
| 2 | `ReferenceImageOverlayElement` (`ReferenceImageLayer`) | Reference image quads (PNG/JPEG/PDF previews) | default (pass-through) |
| 3 | `VectorLayerElement` (`VectorLayer`) | All vector geometry rendering (also hover highlight, selection tint, downloaded-area boundary when `ShowDownloadedArea`) | No |
| 4 | `DrawPreviewElement` (`DrawPreviewLayer`) | Draft-line rubber band + snap marker | (default) |
| 5 | `PenPreviewElement` (`PenPreviewLayer`) | Pen path preview, handles, pending segment | (default) |
| 6 | `BuildingPreviewElement` (`BuildingPreviewLayer`) | Building tool edge + rectangle preview | (default) |
| 7 | `ReferenceImageAdorner` (`ReferenceImageAdornerLayer`) | 4 corner handles for the selected reference-image layer | (default) |
| 8 | `InteractionOverlay` (Canvas; `IsHitTestVisible=False`) | `SelectionRectangle` (Border, `BorderBrush=Theme.AccentBrush`, 1 px, collapsed) and `BrushCursor` (Ellipse, stroke `Theme.AccentBrush` 1.5 px, fill `Theme.SelectionBrush`, `Opacity=0.4`, collapsed) | No |
| 9 | `AttributionBorder` (Border, bottom-right, `Margin=6`, `Padding=5,2`, `Background=Theme.SurfaceBrush`, 1 px border, collapsed when empty) | Contains `AttributionTextBlock` (`FontSize=12`, wraps, `MaxWidth` = viewport width; inline runs joined by `" | "`, links open in the browser for http/https only) | default |

Tile layers are drawn with dual-buffer semantics (old layer kept as fallback while the new one loads), raster content is scaled with nearest-neighbour and pixel-snapped; vector/drawing overlays are drawn by custom elements (other specs).

### 1.7 Right panel (Column 3, `RightPanel`, `Margin=6`, default width 380; clamp 280–640)

Rows: `3*` layers / Auto `GridSplitter` (6 px, horizontal, rows) / `4*` (`MinHeight=170`) tag editor / Auto `GridSplitter` (6 px) / `3*` features + extras. A vertical `GridSplitter` (`RightPanelSplitter`, width 6, `Theme.BorderBrush`, column 2) resizes the panel between the map and the panel. Each section is a 1 px `Theme.BorderBrush` border, `CornerRadius=2`, `Background=Theme.SurfaceBrush`. Rows 2 and 4 have `Margin=0,6,0,0`.

**1.7.1 Layers panel (Row 0)** — `DockPanel`:

- **Header** (`DockPanel.Dock=Top`, `Margin=8,6,8,4`), 5 columns:
  - `TextBlock` `Main.Layers.Title` "Layers", SemiBold.
  - `ZoomLimitTextBlock` (star column, muted, ellipsis): text from `Main.ZoomLimit` "Map 0-{0} / imagery 0-{1}" (active source's map max zoom / detected image max zoom).
  - Button `Main.Layers.AddImage` "Add image", `Padding=8,1`, tooltip `Main.Layers.AddReferenceImage` "Add image/PDF" → `AddReferenceImageLayer_Click`.
  - Button `Common.Settings` "Settings", `Padding=8,1` → `ImagerySettings_Click`.
  - Button `Common.Remove` "Remove", `Margin=6,0,0,0`, `Padding=8,1` → `RemoveImageLayer_Click`.
- **Selected-layer options** (`DockPanel.Dock=Bottom`, `Margin=8,4,8,8`, `Padding=8,6`, 1 px border, `CornerRadius=2`, `Background=Theme.SurfaceAltBrush`): `CheckBox` `SelectedLayerVisibilityCheckBox` content `Main.Layers.ShowLayer` "Show layer" (`Click=SelectedLayerVisibilityCheckBox_Click`); row with `Main.Layers.Opacity` label (muted) + `LayerOpacityValueTextBlock` (right-aligned, `MinWidth=42`, muted, format `"{0:0}%"`); `Slider` `LayerOpacitySlider` min 0 max 100, `TickFrequency=10`, `TickPlacement=BottomRight`, `SmallChange=5`, `LargeChange=10`, `ValueChanged=LayerOpacitySlider_ValueChanged`; below it fixed labels "0%" (left), "50%" (center), "100%" (right) at `FontSize=10`. Entire panel enabled only when a layer is selected.
- **Layer list** (`LayerListBox`, `ListBox`, borderless, stretch, `AllowDrop=True`; events `SelectionChanged`, `PreviewMouseLeftButtonDown`, `PreviewMouseMove`, `DragOver`, `Drop`). `ItemsSource = settings.ImageLayers` (list order = top-to-bottom; index 0 renders on top; the first opaque raster layer hides lower ones). Item template (`Margin=4,3`) columns:
  1. Drag grip `Border` (width 18, `Cursor=SizeAll`, tooltip `Main.Tooltip.DragSort` "Drag to reorder") with `GripVertical` icon 15 × 15 muted.
  2. `RadioButton` (`GroupName=PrimaryMapLayer`, `IsChecked={Binding IsPrimary, TwoWay}`, tooltip `Main.Tooltip.PrimaryLayer` "Primary layer", `Click=PrimaryLayer_Click`).
  3. Visibility toggle `Button` content `{Binding VisibilityLabel}` (`Padding=6,1`, `MinWidth=44`) → `LayerVisibilityButton_Click`. **Note:** the label is the *action*: "Hide" (`MapLayer.Visibility.Hide`) while visible, "Show" (`MapLayer.Visibility.Show`) while hidden.
  4. `TextBlock {Binding Name}` (ellipsis, `Margin=8,0,8,0`).
  5. `TextBlock {Binding KindLabel}` "Data"/"Imagery" (`MaxWidth=80`, muted, ellipsis).

**1.7.2 Tag editor panel (Row 2)** — `controls:TagEditorPanel` `x:Name=TagEditor` (its own spec; layout summary: bold summary line, editable `DataGrid` with Key/Value columns + per-row delete (Trash2, 13 × 13), "Add tag" row with auto-complete key/value boxes (height 26) + `Common.Add` button, "Memberships" expander). Host wiring: `CommandRequested` → `TagEditor_CommandRequested` (execute command, then refresh all); `NavigateRequested` → `TagEditor_NavigateRequested` (select feature and centre viewport). Host calls `TagEditor.SetSelection(features, document)` from `SetSelectedFeatures`, `TagEditor.Refresh()` from `RefreshFeatureList`, and suppresses non-Ctrl window shortcuts while `TagEditor.IsKeyboardFocusWithin`.

**1.7.3 Features panel (Row 4)** — `DockPanel` (top-docked children in this order, then the filling DataGrid):

1. **Header**: `Main.Features.Title` "Map features" (SemiBold) | `FeatureCountTextBlock` bound to `FeatureCount` (muted) | `ApplyPresetToFeaturesButton` content/tooltip `Main.Presets.Modify` "Modify preset...", `Padding=6,1`, initially disabled → `ApplyPreset_Click`.
2. **Feature search** (`FeatureSearchPanel`, initially **collapsed**, `Margin=8,0,8,6`): `Search` icon 16 × 16 muted; `FeatureSearchTextBox` (height 26, tooltip `Main.Features.SearchTooltip` "Search features by ID, type, OSM ID, or tags", `TextChanged=FeatureSearchTextBox_TextChanged`, `KeyDown=FeatureSearchTextBox_KeyDown` — Escape clears + collapses); `ClearFeatureSearchButton` (26 × 26, `X` icon 14 × 14, initially disabled, tooltip `Main.Features.ClearSearch`) → `ClearFeatureSearch_Click`.
3. **Tag presets expander** (`PresetExpander`, header `Main.Presets.Title` "Tag presets", initially collapsed; visibility driven by selection: visible iff `Selection.Count > 0`): `PresetSearchTextBox` (height 26, tooltip `Main.Presets.Search` "Search presets", `TextChanged=PresetSearchTextBox_TextChanged`); `PresetComboBox` (`DisplayMemberPath=DisplayName`, `SelectionChanged=PresetComboBox_SelectionChanged`); `PresetSummaryTextBlock` (Consolas, wraps, muted — shows fixed tags `key=value  key=value` or `Main.Presets.NoFixedTags`); right-aligned row: `ApplyPresetButton` "Apply preset..." (disabled until preset selected, `ApplyPreset_Click`), `PinPresetButton` "Pin to toolbar" (tooltip `Main.Presets.PinToToolbarTooltip`, disabled until preset selected, `PinPresetToToolbar_Click`).
4. **AI tag assistant expander** (`AiTagAssistantExpander`, header `Main.AiTags.Header` "AI tag assistant", initially collapsed; visible iff exactly one feature is selected): description `Main.AiTags.Description`; `AiTagDescriptionTextBox` (height 64, `MaxLength=1200`, multiline, wrap, vertical scrollbar); row `AiTagSuggestButton` "Identify tags" (`AiTagSuggest_Click`) + `AiTagApplyButton` "Apply selected" (disabled until a suggestion is checked, `AiTagApply_Click`); `AiTagStatusTextBlock` (wrap, muted); `ScrollViewer MaxHeight=180` → `ItemsControl AiTagSuggestionsItemsControl` whose rows are 1 px top-bordered `CheckBox` items (bound `Selected`, `Click=AiTagSuggestionCheckBox_Click`) showing `ProposedText` (Consolas), `DetailText` (muted, includes confidence + current value), `Reason`.
5. **Command history expander** (header `Main.History.Title` "Command history", **always visible**, `IsExpanded=False`): `HistoryListBox` (`MaxHeight=130`, `ItemsSource={Binding History}`) rows = read-only `CheckBox {Binding IsApplied}` + `TextBlock {Binding Description}` (ellipsis); below it right-aligned `Main.History.Restore` "Restore selected state" button → `RestoreHistory_Click`.
6. **Feature grid** (`FeatureDataGrid`, read-only, `SelectionMode=Extended`, row/column virtualisation, recycling, `SelectionChanged=FeatureDataGrid_SelectionChanged`). Columns: `Main.Features.GeometryType` "Type" bound `GeometryType` (width 80; enum name `Point`/`LineString`/`Polygon`), `Main.Features.Id` "ID" bound `Id` (`*`), `Main.Features.Hidden` "Hidden" checkbox bound `IsHidden` (width 54). Row height = default; grid lines horizontal `Theme.BorderBrush`.

### 1.8 Status bar (Row 3)

`Grid` columns: `*` | Auto | Auto | Auto | Auto.

| Column | Element | Binding / format | Notes |
|---|---|---|---|
| 0 | `DocumentStatusTextBlock` | `DocumentStatus` | ellipsis; `AutomationProperties.LiveSetting=Polite` (announce to VoiceOver when changed) |
| 1 | `TextBlock` (`Margin=12,0`, muted) | `MeasurementStatus` | per-mode hints / measurements |
| 2 | `TextBlock` (`Margin=12,0`, muted) | `PointerStatus` | `Lat {0:0.000000}  Lon {1:0.000000}` (+ vertex hint) |
| 3 | `TextBlock` (`Margin=12,0`, muted) | `SelectedCount`, format `#{0:N0}` | e.g. `#12` |
| 4 | Button 26 × 22, `PanelRight` icon 15 × 15, tooltip/name `Main.Menu.TogglePanels` | `ToggleRightPanel_Click` | |

### 1.9 Notification toasts (overlay in Row 2, bottom-right)

- Stack container `UploadNotificationStackPanel`: `HorizontalAlignment=Right`, `VerticalAlignment=Bottom`, `MaxWidth=620`, `MaxHeight=640`, `Margin=12`, `LiveSetting=Polite`. Toasts stack vertically, newest at the bottom.
- Each toast (`ShowNotificationToast(title, message, isError, duration)`): `Border { MaxWidth=620, MaxHeight=160, Margin=0,0,0,8, Padding=12,8,12,8, Background=Theme.SurfaceBrush, BorderThickness=1, CornerRadius=3, BorderBrush = isError ? Theme.ErrorBrush : Theme.AccentBrush }`; content is a `ScrollViewer { MaxHeight=140, vertical auto, horizontal disabled }` around either a single wrapped `TextBlock` (no title) or a vertical stack: title (SemiBold, wrap, bottom margin 3) + message (wrap). Text colour = `isError ? Theme.ErrorBrush : Theme.TextBrush`.
- Lifetime: timer default **6 s** for normal toasts, **30 s** for error toasts, or explicit `duration`; on tick the toast is removed. **Maximum 4 toasts**: adding a 5th removes the oldest immediately. Removal stops its timer.
- Sources: OSM upload/revert progress and results (`ShowUploadNotification`), `ShowAppNotification(title, message, isError, duration)` (used by the app-level system-notification fallback, 12 s), and `ShowNotificationToast` for debug progress.

### 1.10 Dialogs and secondary windows opened from the main window

All are modal (`ShowDialog`) with the main window as owner unless noted.

| Window class | Opened by | Passed data / result |
|---|---|---|
| `Views.LayersWindow` | Tools ▸ Layers, Ctrl+N | Calls back `MainWindow.LoadLayer(type, url)` / `LoadMapFromUrl(url)` |
| `Views.SettingsWindow(settings, initialSection)` | Tools ▸ Settings (`Appearance`), Imagery options / Layers "Settings" (`Sources`) | Modal; see §5.8 |
| `Views.DataValidatorWindow(editor, selection, locateCallback)` | Tools ▸ Data validator... | Locate callback selects feature + centres viewport; refreshes on close |
| `Views.PluginsWindow(pluginHost)` | Tools ▸ Plugins... | Refreshes plugin menus/toolbar on close |
| `Views.HelpWindow` | Help ▸ Help and About..., F1, Welcome "tutorial" | |
| `Views.OsmAccountsWindow(accountStore)` | Tools ▸ OSM accounts, toolbar revert, upload/revert when no account | |
| `Views.OsmDownloadWindow(downloadBoundsAsync)` | Download OSM data | Dialog calls back `DownloadOsmBoundsAsync(bounds, progress, ct)` |
| `Views.OsmUploadWindow(account, preview, buildChanges, setMetadata, document, betterIdAi)` | Upload to OSM | Returns confirm flag + comment/source/strategy/chunk size/review flag; may change metadata |
| `Views.OsmUploadErrorWindow(message)` | 403 write permission / 401 unauthorized | |
| `Views.OsmRevertWindow(apiClient, account, credential, progressCallback)` | Toolbar revert button | Result: changeset IDs, optional `UploadWarning` |
| `Views.FeatureTagsWindow(feature)` | Edit tags (Ctrl+T) | Result `window.Tags` dictionary |
| `Views.RelationEditorWindow(document, relation?, members, selectedFeatures?)` | Edit/Create relation | Result `window.Members` (edit) or `window.Members` (create) |
| `Views.PresetApplyWindow(preset, targets)` | Apply preset / Modify preset... | Result `dialog.FieldValues` |
| `Views.PresetToolbarSetupWindow(buttons, presetService)` | Presets ▸ Preset toolbar... | `window.Changed`, `window.Result` |
| `Views.PythonTerminalWindow(pluginHost, pluginId, pluginName, command, title, intro)` | Plugin action `openPythonTerminal` | **Non-modal** (`Show()`) |
| `Views.ThemeEditorWindow(theme, createNew, defaultName)` | Settings ▸ Appearance ▸ New/Edit theme | §5.9 |
| `StartupWindow`, `WelcomeWindow` | App startup (not main window) | |

---

## 2. Complete Keyboard Shortcut Table

### 2.1 Dispatch pipeline (`Window_KeyDown`, attached to `PreviewKeyDown`)

The handler fires **before** the focused control sees the key (WPF tunnelling). Exact order:

1. **Always-handled Ctrl shortcuts** (checked before any focus guard; modifiers compared for exact equality unless shown):
   `Ctrl+O` Open · `Ctrl+N` Layers window · `Ctrl+S` Save · `Ctrl+Shift+S` Save as · `Ctrl+E` Export GPX · `Ctrl+Alt+D` Export to parent path · `Ctrl+F` Focus feature search.
   (On macOS `Ctrl` here = ⌘.)
2. If the focused element is an **editable text input** (`NonTextInputImeGuard.IsEditableTextInput`, e.g. text boxes, combo edit boxes, data-grid cell editors, search boxes, AI description, tag editor editors) → **return** and let the control handle the key. (Step 1 already happened, so Cmd+S etc. still work while typing.)
3. If the **tag editor has keyboard focus** and modifiers are not exactly `Ctrl` → **return** (the tag editor owns plain keys: Delete removes a tag, letters start editing, etc.; only Ctrl shortcuts pass through).
4. Exact-modifier shortcut chain (see §2.2) — note the comparisons are exact: e.g. `Ctrl+Shift+C` matches nothing.
5. No-modifier keys: `Backspace` (draw/pen/building undo of last vertex), then `HandleKeyboardEditCommandKey` (§2.3: Enter, Backspace-in-command, command characters, `A`, `R`, `M`, `E`, `Q`), then mode/topology letter keys (`S`, `V`, `B`, `W`, `Shift+W`, `[`/`]`, `Insert`, `Delete`, `H`, `P`, `C`, `J`, `O`, `Shift+O`, `L`, `Shift+B`, `Shift+M`, `Escape`), then **unconditional** zoom keys (`+`, `-`, `PageUp`, `PageDown`).
6. `F1` and `` ` `` are handled in step 4/5 only with `Modifiers == None`.

### 2.2 Modifier shortcuts (Ctrl → ⌘ on macOS)

| WPF shortcut | mac equivalent | Action | Internal method | Notes |
|---|---|---|---|---|
| Ctrl+O | ⌘O | Open map file | `Open_Click` → `ImportDocumentAsync` | Step 1 (works while typing) |
| Ctrl+N | ⌘N | Open **Layers** window (not "New") | `Layer_Click` | Step 1. Surprising mapping; keep or remap to ⌘L, but document deviation |
| Ctrl+S | ⌘S | Save | `SaveDocumentAsync(false)` | Step 1 |
| Ctrl+Shift+S | ⇧⌘S | Save as | `SaveDocumentAsync(true)` | Step 1 |
| Ctrl+E | ⌘E | Export GPX (hidden; no menu item) | `ExportGpxAsync` | Step 1 |
| Ctrl+Alt+D | ⌥⌘D | Export to parent-relative path (hidden) | `ExportToParentPathAsync` | Step 1. Note: does **not** duplicate (Ctrl+D alone does) |
| Ctrl+F | ⌘F | Show + focus feature search | `FocusFeatureSearch` | Step 1 |
| Ctrl+C | ⌘C | Copy selected features to internal clipboard | `CopySelectedFeatures` | Step 4 only; not when a text input has focus |
| Ctrl+V | ⌘V | Paste features (offset 24 px × paste count) | `PasteFeatures` | Step 4 |
| Ctrl+Shift+V | ⇧⌘V | Paste tags from internal clipboard onto selection | `PasteTagsSelectedFeatures` | Step 4 |
| Shift+R | ⇧R | Paste tags from the **previously selected single feature** | `PasteTagsFromPreviousSingleSelection` | Step 4; exact Shift only |
| Ctrl+T | ⌘T | Edit tags of the single selected feature | `EditTagsSelectedFeatures` | Step 4 |
| Ctrl+Z | ⌘Z | Undo (or cancel draft/pen/building, §2.5) | `UndoLastEdit` | Step 4 |
| Ctrl+Y or Ctrl+Shift+Z | ⌘Y or ⇧⌘Z | Redo | `RedoLastEdit` | Step 4 |
| Ctrl+D or Ctrl+Shift+D | ⌘D | Duplicate selected features (offset 24 px) | `DuplicateSelectedFeatures` | Step 4; both forms accepted |
| Ctrl+Shift+Down | ⇧⌘↓ | Download OSM (plugin command `download` if `org.openstreetmap.transfer` loaded, else built-in) | `ExecuteOsmPluginCommandAsync("download")` | Step 4 |
| Ctrl+Shift+Up | ⇧⌘↑ | Upload OSM (plugin command `upload` if loaded, else built-in) | `ExecuteOsmPluginCommandAsync("upload")` | Step 4 |
| Shift+F | ⇧F | Enter fast line drawing (clears command, sets `DrawLine`) | `SetEditorMode(EditorMode.DrawLine)` | Step 4 |
| Ctrl+Shift+F | ⇧⌘F | Toggle "follow drawing viewport" (centre on each new draft vertex) | `_followDrawingViewport = !_followDrawingViewport; UpdateDocumentUi()` | Step 4; no visible status except behaviour |
| F1 (no modifiers) | F1 (use ⌘? for macOS Help, or Fn+F1) | Help and About | `ShowHelp` | Step 4/5 |
| `` ` `` (`Key.Oem3`, no modifiers) | `` ` `` | Rotate raster imagery order (quick compare; first raster goes to end) | `ReorderImageryLayers` | Step 4/5; saves settings |
| Ctrl+Shift+V etc. | see above | | | |

### 2.3 Keyboard edit-command entry (`HandleKeyboardEditCommandKey`)

State: `_keyboardEditCommand` (string, starts empty). While non-empty, the status bar appends `Main.Status.Command` → ", command {text}". Behaviour for keys reaching this method (i.e. no modifiers, not swallowed by guards, and Backspace did not already remove a draw/pen/building vertex):

1. `Return` → `ApplyKeyboardEditCommandOrActiveInteraction()` (§2.5).
2. `Backspace` with non-empty command → drop last character; refresh UI; handled.
3. If command non-empty and the key maps to a command character (`E`, `X`, `Y`, `S`, `D`, `M`, `0-9`, numpad `0-9`, `Space`, `.`/Decimal, `-`/Subtract, `+`/Add):
   - if command is exactly `"m"` and the key is `M`, or `"e"` and `E` → **apply** the command (double-tap applies); the source also tests `"r"`+`R` here, but `R` is not a command character so that test is unreachable — double-tap `R` is applied in step 6 instead;
   - otherwise append char; refresh UI; handled.
4. Key auto-repeat (`e.IsRepeat`) → not handled (returns false).
5. `A` → command `"a"` and switch to `DrawLine` mode (handled).
6. `R` → if a rotation interaction is active → apply command; else `BeginFeatureRotation()`; if it started, command `"r"` (handled).
7. `M` → same for feature move (`"m"`).
8. `E` → if an extrude interaction is active → apply command; else command `"e"` and switch to `Extrude` mode (handled).
9. `Q` → clear command and run `OrthogonalizeSelectedFeatures()` (handled).
10. Otherwise not handled (falls through to the letter shortcuts in §2.4).

**Command grammar (`EditKeyboardCommandParser.TryParse`)** — input is lower-cased and all whitespace stripped before parsing. Numbers: optional `+`/`-`, digits, optional `.` + digits (no exponent).

| Text | Meaning |
|---|---|
| `a` | Only `"a"`: finish the current draft line (`FinishDraftLine`). |
| `r` / `r<deg>` | `r` = commit current rotation (if no rotation is active, pressing `R` starts one interactively; double-tap `R` commits); `r30` = rotate selection by +30° via `RotateSelectedFeaturesByDegrees` (starts rotation if needed, sets screen angle = −deg, applies, force-commits; sign convention is the same as `MapEditService.RotateParts`). |
| `m` / `m(x\|y)<n>[dm]…` | `m` = commit current move; `mx10` = move 10 decimetres (1 m) east; `mx10y-5dm` = 1 m east, 0.5 m south. Multiple axis terms allowed; `dm` suffix optional. Units are **decimetres** (`/10` = metres). |
| `e` | Free extrude: switch to Extrude mode. |
| `ex<n>`, `ey<n>` | Extrude the hovered/first selected segment by `n` decimetres along the X (easting) or Y (northing) axis. |
| `es<n>` | Extrude along the segment normal by `n` decimetres. |
| `ess` / `ess<n>` | Add an inner square ring to selected polygons; `n` = side length in decimetres; default **10 dm = 1 m** when omitted. |
| `ex`, `ey`, `es` (no number) | Enter Extrude mode with the matching pending constraint (Horizontal / Vertical / SegmentNormal respectively). |

`ApplyKeyboardEditCommandOrActiveInteraction()`: if command text non-empty → clear it, parse, apply (unparseable text just clears + refreshes). If command text empty → commit any active rotation / move / vertex move / segment extrude, else finish draft line (DrawLine), pen path (Pen), building rectangle (BuildBuilding); if none of those, not handled.

### 2.4 No-modifier and Shift keys (checked after §2.3)

| Key | Condition | Action |
|---|---|---|
| `Backspace` | `Editor.HasDraftLine` and `RemoveLastDraftVertex()` succeeds | Remove last draft vertex (cancels draft + clears selection if empty) |
| `Backspace` | Pen mode and path non-empty | Remove last pen anchor, end drag |
| `Backspace` | BuildBuilding mode and a corner exists | Remove second corner, else first corner |
| `S` | none | Select mode |
| `V` | none | Box-select mode |
| `B` | none | Pen mode |
| `W` | none | Magic wand mode |
| `Shift+W` | exact Shift | Quick-select brush mode |
| `[` / `]` (`OemOpenBrackets`/`OemCloseBrackets`) | QuickSelect mode, no modifiers | Decrease / increase brush radius by 4 px (clamped 6–80) |
| `Insert` | none | Add node at map centre |
| `Delete` | none | If a vertex is hovered **and pointer is over the map** and no transform is active → delete that vertex (and the shared vertex on all connected ways); otherwise delete selected features (confirmation dialog) |
| `H` | none | Hide selected features |
| `P` | none | Topology ▸ Split at hovered vertex |
| `C` | none | Topology ▸ Combine selected lines |
| `J` | none | Topology ▸ Join selected nodes to nearest way |
| `O` | none | Align vertices in a circle |
| `Shift+O` | exact Shift | Create circle |
| `L` | none | Align vertices in a line |
| `Shift+B` | exact Shift | Distribute vertices evenly |
| `Shift+M` | exact Shift | Mirror east–west |
| `Escape` | none | `CancelActiveInteraction()` (§2.5) |
| `+` (`Add`/`OemPlus`), `PageUp` | **any modifiers** | Zoom in one step |
| `-` (`Subtract`/`OemMinus`), `PageDown` | **any modifiers** | Zoom out one step |

### 2.5 Behaviour per mode and per special key

**`Escape` → `CancelActiveInteraction()`** (in order): cancel active rotation / move / vertex move / segment extrude (restoring original geometry); otherwise clear keyboard command; drop box-selection start; end panning; reset pan offsets; hide selection rectangle; release mouse capture; re-apply layer transforms; cancel draft line (and clear selection + refresh) if present; cancel pen path; cancel building rectangle; set mode **Select**. It never closes the window and never changes the document history.

**`Return` → `ApplyKeyboardEditCommandOrActiveInteraction()`**: with command text → apply (§2.3); else commit active transform; else DrawLine → finish draft; Pen → finish path; BuildBuilding → finish rectangle; else nothing.

**Double-click on map**:

| Mode | Double-click result |
|---|---|
| Select | Insert a vertex into the hovered segment (segment tolerance 10 px) and select that feature |
| DrawLine | Finish draft (same as Return) — note the two clicks of the double-click are also processed as normal clicks |
| Pen | Finish path (close ring only if the first anchor was clicked) |
| BuildBuilding | Ignored (`clickCount >= 2` returns immediately; second click of the double-click not processed) |
| Others | Normal click handling per click |

**Per-mode click / drag summary** (full handler detail in §4.12–4.13):

| Mode | Left click / drag | Right drag | Wheel | Cursor |
|---|---|---|---|---|
| Pan | Drag pans (offset preview, commit centre on mouse-up) | Pans | Zoom at pointer | Hand |
| Select | Click selects; Shift toggles/adds; drag a vertex (hit 16 px) moves it and all shared copies; drag a selected feature moves selection (+junction followers); drag a reference-image corner (if selected layer is a visible reference image); double-click inserts vertex | Pans | Zoom | Arrow; Hand over feature; SizeAll over vertex; diagonal resize over ref-image corner |
| BoxSelect | Drag rubber band, selects features inside (Shift adds); < 2 × 2 px ignored | Pans | Zoom | Cross |
| DrawLine | Add vertex (snap to node/segment; snap on own first vertex closes ring when ≥3 vertices; snap on own last vertex finishes); drag does nothing | Pans | Zoom | Cross |
| Pen | Click adds corner anchor; press-drag ≥ 4 px turns it into smooth anchor with symmetric handle; click first anchor (≥3 anchors) closes ring; click last anchor finishes | Pans | Zoom | Pen |
| BuildBuilding | Click 1 = first corner of edge; click 2 = second corner; pointer's perpendicular distance sets depth; click 3 (or Return) commits `building=yes` polygon | Pans | Zoom | Cross |
| MagicWand | Click selects similar features (Shift adds, Ctrl ignores connectivity, tolerance 10 px); empty click clears selection unless Shift | Pans | Zoom | Cross |
| QuickSelect | Press-drag paints features into selection (Alt subtracts); `[`/`]` resize; ring cursor drawn at pointer | Pans | Zoom | Cross + brush ring |
| Extrude | Press on a segment (tolerance 14 px) and drag to extrude it; otherwise click selects feature | Pans | Zoom | SizeAll |
| Rotate / Move / VertexMove (internal modes) | Left **down** commits the transform; right down cancels; moving updates preview | Cancel | ignored | SizeAll |

**Left mouse down while a transform is active** commits it and returns (for Rotate/Move/VertexMove/Extrude). **Right mouse down while a transform is active** cancels it (restores original geometry, restores `previousMode`, or Select if the previous mode was the internal one).

### 2.6 WPF key → macOS key mapping notes

| WPF `Key` | macOS `NSEvent.keyCode` (ANSI) | Notes |
|---|---|---|
| `Oem3` (backtick/tilde) | 50 (`ANSI_Grave`) | Imagery order rotation |
| `OemOpenBrackets` / `OemCloseBrackets` | 33 / 30 | Quick-select brush size |
| `OemPlus` (=/+), `OemMinus` (-/_), `OemPeriod` | 24, 27, 47 | Plus/minus also zoom; period in commands |
| `Add`, `Subtract`, `Decimal` (keypad) | 69, 78, 65 | Command digits on keypad: 82–92 |
| `D0`–`D9`, `NumPad0`–`NumPad9` | 29–25, 18–21, 23, 22, 26, 28 and keypad | Command text |
| `Return`, `Escape`, `Backspace` (WPF `Back`) | 36, 53, 51 | Note WPF `Key.Back` = Delete/Backspace = macOS Delete (51); WPF `Key.Delete` = Forward Delete (117) or Fn+Delete |
| `Insert` | 114 (`Help`) is taken by Help; use `Fn+Return`-style alternative or ⌘I / menu item | No dedicated Insert key on Mac keyboards — provide a toolbar/menu substitute |
| `PageUp`, `PageDown` | 116, 121 | Zoom in/out |
| `Up`, `Down` | 126, 125 | Only with Ctrl+Shift (OSM) — on Mac ⇧⌘↑/↓ may conflict with text navigation; still fine as global shortcuts when not typing |
| `F1` | 122 (requires Fn unless "Use F1 as standard function key") | Also add a menu item without shortcut fallback |

Modifier mapping: `ModifierKeys.Control` → `.command`; `ModifierKeys.Shift` → `.shift`; `ModifierKeys.Alt` → `.option`. If a Mac keyboard user presses literal Control (e.g. Ctrl+C in a terminal habit), do **not** map it to app shortcuts; only Command. Keep `Cmd+Q` (quit), `Cmd+W` (close window), `Cmd+,` (Settings), `Cmd+H`/`Cmd+M` (standard AppKit) behaving as standard macOS conventions unless listed in §6.7.

---

## 3. Application State Model

### 3.1 Type map

| WPF type | File | Role | Suggested macOS type |
|---|---|---|---|
| `WorkbenchViewModel` | `Services/MainWindowViewModel.cs` | Bindable UI state (INotifyPropertyChanged) | `WorkbenchViewModel: NSObject` with KVO-observable `@objc dynamic` properties or an explicit observer block; owns session + selection |
| `EditorSession` | `Services/EditorSession.cs` | Document + command stack + draft line | `EditorSession` (class) |
| `SelectionService` | `Services/SelectionService.cs` | Selected feature set, `Changed` event | `SelectionService` |
| `EditCommandStack` | `Services/EditCommandStack.cs` | Undo/redo history of `IEditCommand`s | `EditCommandStack` |
| `EditorMode` (private enum in MainWindow) | `MainWindow.xaml.cs` | Active interaction mode (14 values incl. internal) | `enum EditorMode` |
| `FeatureRotation`, `FeatureMove`, `VertexMove`, `SegmentExtrude` (private classes) | `MainWindow.xaml.cs` | In-flight interactive transforms | Structs/classes `FeatureRotationSession` etc. |
| `MapLayer` (record), `TileLayerContext`, `LoadedTile`, `TileLayerLoadResult` | `MainWindow.xaml.cs` | Tile render bookkeeping | Internal types in the map controller |
| `AiTagSuggestionItem` | `MainWindow.xaml.cs` | Row model for AI suggestions (KVO/`@objc dynamic Selected`) | `AiTagSuggestionItem` |
| `MapDocument`, `MapFeature`, `MapImageLayer`, `MapDataLayer` | `Models/`, `Services/AppSettingsService.cs` | Domain (other specs) | Core model types |

### 3.2 `WorkbenchViewModel`

| Property | Type | Default | Notification | Source |
|---|---|---|---|---|
| `EditorSession` | `EditorSession` | new | — | Owned |
| `Selection` | `SelectionService` | new | — | Owned |
| `SelectedCount` | `int` (get) | `Selection.Count` | Raised when `Selection.Changed` fires | Computed |
| `History` | `IReadOnlyList<EditHistoryEntry>` (get) | `CommandStack.History` (entries: `Position` 1-based, `Description`, `IsApplied = index < position`) | Raised when `CommandStack.Changed` fires | Computed |
| `HistoryPosition` | `int` (get) | `CommandStack.HistoryPosition` | Same | Computed |
| `DocumentStatus` | `string` | `""` | Setter | Status bar col 0 |
| `EditorModeStatus` | `string` | `""` | Setter | Toolbar row right |
| `PointerStatus` | `string` | `""` | Setter | Status bar col 2 |
| `MeasurementStatus` | `string` | `""` | Setter | Status bar col 1 |
| `FeatureCount` | `string` | `"0"` | Setter | Features header |
| `ActiveLayerStatus` | `string` | `""` | Setter | Toolbar row centre |
| `IsRightPanelVisible` | `bool` | `true` | Setter (initialised from `settings.WorkbenchLayout`) | Not bound in XAML, mirrors panel state |
| `RightPanelWidth` | `double` | `380` | Setter clamps to **280–640** | Panel width |

`SetField` only raises `PropertyChanged` when the value actually changes. On macOS, `EditorModeStatus`, `DocumentStatus`, etc. can be direct delegate calls to labels, but keep the same change-only notification semantics to avoid redundant layout/voiceover work.

### 3.3 `EditorSession`

| Member | Meaning |
|---|---|
| `Dataset` (`MapEditDataset`) | Mutable feature store; `Dataset.Document` is the open `MapDocument?`; provides `AddFeature`, `RemoveFeature`, `AppendPoint`, `RemovePointAt`, `ReplaceParts(feature, parts, markDirty)`, `IndexOf` |
| `CommandStack` (`EditCommandStack`) | Undo history bound to `Dataset` |
| `Document` (get) | `Dataset.Document` |
| `DraftLine` (`MapFeature?`), `HasDraftLine` | The in-progress DrawLine draft (a `LineString` feature with `Parts=[[]]`, added to dataset with `markDirty:false`); the pen and building tools do **not** use it |
| `ReplaceDocument(document?)` | Cancels draft, replaces dataset document, clears command stack |
| `EnsureDocument()` | Creates an "Untitled map" document if none |
| `Execute(command)` / `Undo()` / `Redo()` | Delegates to `CommandStack` |
| `AddDraftLinePoint(point)` | Creates draft if needed, appends to part 0 (rejects invalid points, `markDirty:false`) |
| `FinishDraftLine(DraftCompletion)` → `MapFeature?` | Removes the draft from the dataset, then: `Line` → needs ≥2 points; `ClosedRing` → needs ≥3 **distinct** points, appends first point at end if needed, sets type Polygon, invalidates geometry; `SinglePoint` → 1 point becomes Point, else same as Line; then executes `AddFeatureCommand(completed, insertionIndex)` (so it becomes one undoable command). Returns the completed feature or null if invalid/command failed. |
| `RemoveLastDraftLinePoint()` | Removes last point of part 0 |
| `CancelDraftLine()` | Removes draft from dataset; returns whether one existed |

`DraftCompletion` enum: `Line`, `ClosedRing`, `SinglePoint` (JOSM behaviour: a lone vertex becomes a node).

**Draft lifecycle in the UI:** `HandleDrawClick` → `AddDraftPoint` → `Editor.AddDraftLinePoint`; finishing uses `MainWindow.FinishDraftLine(completion = SinglePoint)` (if the first vertex was snapped, `SinglePoint` is downgraded to `Line`, so a snapped single click just discards the draft). A lone unsnapped vertex becomes a Point feature.

### 3.4 `SelectionService`

- Internal `HashSet<MapFeature>`; `Features` (unordered), `Count`, `Changed` event.
- `Set(features)`: de-duplicates; toggles `Feature.IsSelected` on old/new members; fires `Changed` only if membership differs.
- `Clear()` = `Set([])`.

**Selection change routine** `SetSelectedFeatures(features, updateGrid = true)`:

1. Record `_previousSingleSelectedFeature`: if the current selection was exactly one feature and the new single selection is a different feature (or null), remember the old one (used by Shift+R paste-tags).
2. `Selection.Set(next)`; if changed, increment `_selectionRevision` (a counter passed to the vector layer to force re-render).
3. If `updateGrid`: guard `_isUpdatingFeatureSelection`; clear `FeatureDataGrid.SelectedItems`, then add up to **100** selected features that are currently displayed (filtered); scroll the first displayed selected row into view.
4. `RefreshAiTagAssistant()`; `UpdateFeaturePresetButton()`; `UpdateMeasurementStatus()`; `TagEditor.SetSelection(selection, document)`; `UpdateVectorLayer()`; `UpdateDocumentUi()`.

`PruneSelectionToDocument()` = `SetSelectedFeatures(Selection ∩ document.Features)` (used after undo/redo/topology/history restore).
`GetSelectedFeaturesInDocumentOrder()` returns selected features ordered as in `document.Features`.

### 3.5 `EditCommandStack`

- `IEditCommand { Description; Execute(dataset) → bool; Undo(dataset) }`.
- `_history: List<IEditCommand>`, `_position` (number of applied commands, 0…count). `Changed` event.
- `Execute`: runs `command.Execute`; on false returns false without recording; otherwise truncates redo tail, appends, `_position++`, fires `Changed`.
- `Undo` / `Redo`: move `_position`; redo failure still fires `Changed` and returns false.
- `History`: snapshot list of `EditHistoryEntry(Position = index+1, Description, IsApplied = index < _position)`.
- `MoveToHistoryPosition(target)`: repeatedly undo/redo until position equals target (bounds checked, throws if out of range). Used by History ▸ Restore selected state with `entry.Position`.
- `Clear()` (on New/Open/Import/OSM download via `ReplaceDocument`, after Save, after successful upload).
- `CanUndo`/`CanRedo`/`UndoDescription`/`RedoDescription` exist but the main window does not bind them (undo/redo buttons are always enabled).

### 3.6 MainWindow state (fields not in the view-model)

**Document & view**

| Field | Type | Meaning |
|---|---|---|
| `_document` (property) | `MapDocument?` | Getter = `Editor.Document`. **Setter resets almost all interaction state**: releases mouse capture if a transform is active, clears rotation/move/vertex-move/extrude, clears keyboard command, resets pen path and building tool, ends quick-select stroke (hides brush), calls `Editor.ReplaceDocument(value)` (cancels draft + clears undo stack), `SynchronizeActiveDataLayer()`, clears `_featureClipboard`, `_previousSingleSelectedFeature`, `_clipboardPasteCount = 0` |
| `_centerLat`, `_centerLon` | `double` | Viewport centre in display coordinates (WGS84 lon/lat after the display transform's inverse when stored; `_centerLat` clamped) |
| `_panOffsetX`, `_panOffsetY` | `double` | Temporary pan offset during a pan drag (0 when idle) |
| `_displayTransform` | `MapDisplayTransform` | Reversible display alignment (projection + offset) from settings; identity by default |
| `_isPanning`, `_panButton` (`Left`/`Right`), `_panStart` | — | Active pan drag |
| `_followDrawingViewport` | `bool` | When true, each added draft vertex centres the viewport on it (Ctrl+Shift+F) |
| `_selectionBounds` | `GeoBounds?` | Set by box selection (and by OSM download setup); cleared on new/import/download; drives ", download area selected" status and the OSM transfer plugin payload |
| `_selectionRevision` | `long` | Incremented whenever selection membership changes; passed to vector layer |
| `_hoveredFeature`, `_hoveredVertex` | `MapFeature?`, `VertexHit?` | Hover state drawn by the vector layer |
| `_keyboardEditCommand` | `string` | Command-entry buffer (§2.3) |
| `_featureClipboard` | `IReadOnlyList<MapFeature>` | Internal clipboard (cloned copies, not OS clipboard) |
| `_clipboardPasteCount` | `int` | Number of successive pastes (offset multiplier); reset on copy and on document change |
| `_previousSingleSelectedFeature` | `MapFeature?` | Source for Shift+R |
| `_boxSelectionStart` | `Point?` | Rubber-band start while dragging in BoxSelect |
| `_featureRotation`, `_featureMove`, `_vertexMove`, `_segmentExtrude` | session objects or `null` | Active interactive transform (§3.8) |
| `_pendingSegmentExtrudeConstraint` | `SegmentExtrudeConstraint` | Constraint armed by `ex`/`ey`/`es` command without distance; consumed by the next extrude drag |

**Editor mode**

| Field | Type | Meaning |
|---|---|---|
| `_editorMode` | `EditorMode` | Public tool mode; internal values `Rotate`, `Move`, `VertexMove` are active only while the corresponding session object exists |
| `EditorMode` enum | `Pan, Select, BoxSelect, DrawLine, Rotate, Move, VertexMove, Extrude, Pen, BuildBuilding, MagicWand, QuickSelect` | Initial mode: `Select` |

**Layers / imagery / tiles**

| Field | Meaning |
|---|---|
| `_settings` (`AppSettings`) | In-memory settings (loaded at construction, mutated & saved via `_settingsWriter.Save(_settings, this)`); see §3.12 |
| `_settingsWriter` | `AppSettingsSaveController` — saves; on failure shows MessageBox `Common.SaveFailed` / `Common.Error` and returns false |
| `_activeLayer`, `_fallbackLayer`, `_stagingLayer` (`MapLayer?`) | Tile layer elements in `MapLayerHost`: fallback = previous, active = current, staging = being loaded |
| `_tileLayers` (`IReadOnlyList<TileLayerContext>`) | Loaded tile sources `{LayerId, TileService, Source, Opacity}`; index 0 is top-most; empty when no raster layer |
| `_activeImageLayer`, `_activeSource` | Layer/source summary for the zoom limit text |
| `_lastPanPrefetchOffsetX/Y`, `_lastPanPrefetchAt` | Throttle state for pan prefetch (140 ms / 0.75 tile distance) |
| Constants | `RenderTileBuffer=0`, `PrefetchTileBuffer=1`, `MaxPrefetchTiles=24`, `MaxPrefetchWorkers=2`, `MaxConcurrentTileLoads=8`, `WheelRenderDelayMilliseconds=180`, `ResizeRenderDelayMilliseconds=120`, `LayerStackRefreshDelayMilliseconds=160`, `PanPrefetchIntervalMilliseconds=140`, `MinimumPromotableTileCoverage=0.98` |
| Cts fields | `_renderCts`, `_renderDebounceCts`, `_layerStackRefreshCts`, `_tileSourceCts`, `_autosaveCts`, `_aiTagCts` |
| `_autosaveTimer` (`DispatcherTimer`), `_isAutosaving` | Autosave schedule (`settings.AutosaveEnabled`, interval clamped 10…86400 s, default 300) |
| `_referenceImageBitmaps` (`Dictionary<string, BitmapSource>`), `_failedReferenceImages` (`HashSet<string>`) | Loaded reference preview bitmaps keyed by preview path |
| `_draggedReferenceImageLayer`, `_draggedReferenceImageCorner` (−1 = body move), `_movingReferenceImage`, `_referenceImageDragStart`, `_referenceImageDragOriginalCorners` | Reference image drag session |
| `_draggedLayer`, `_layerDragStart` | Layer-list drag reorder session |
| `_isUpdatingLayerList`, `_isUpdatingLayerDetails`, `_isUpdatingFeatureSelection` | Re-entrancy guards for list/grid selection sync |

**Tool-specific state**

| Field | Owner file | Meaning |
|---|---|---|
| `_drawSnap` (`SnapTarget?`), `_drawPointerGeo`, `_draftFirstVertexSnapped` | VertexEditing | Draw-mode hover and whether the draft's first vertex was snapped |
| Pen: `_penPath` (`BezierPenPath`), `_penSnap`, `_penPointerGeo`, `_penClosingHover`, `_penDragging`, `_penPressPosition`, `_penFirstAnchorSnapped` | PenTool | Constants: drag threshold 4 px; flatten tolerance 1.5 px → metres clamped 0.2–25 m |
| Building: `_buildingFirstCorner`, `_buildingSecondCorner`, `_buildingSnap`, `_buildingPointerGeo` | BuildingTool | |
| QuickSelect: `_quickSelectBrushRadius` (default 20, min 6, max 80, step 4), `_quickSelectStroking`, `_quickSelectSubtract`, `_quickSelectLastPoint` | SelectionTools | |
| AI: `_aiTagFeatureId`, `_aiTagSuggestions` (`IReadOnlyList<AiTagSuggestionItem>`) | xaml.cs | |
| `_pluginHost` (`PluginHost?`), `_pluginMenuItems` (`List<MenuItem>`), `_startupPluginActions`, `_startupUpdateCheck` | xaml.cs | Injected via constructor `MainWindow(pluginHost, startupPluginActions, startupUpdateCheck)` |
| `_osmAccountStore` (`OsmAccountStore`) | xaml.cs | Active OSM account + credentials |
| `_uploadNotifications` (`List<UploadNotificationToast>`), max 4 | xaml.cs | Toast list |
| `_nonTextInputImeGuard` | xaml.cs | Windows IME guard for non-text inputs (no macOS equivalent; omit) |
| `_lastNonMinimizedWindowState` | xaml.cs | Window state bookkeeping |
| `_isAutosaving` etc. | | |

### 3.7 Mode transitions (`SetEditorMode(mode)`)

Called by every tool button/shortcut. On transition **away** from the current mode, first:

| Leaving | Effect |
|---|---|
| `Rotate` (to another mode) | `CommitFeatureRotation()` |
| `Move` | `CommitFeatureMove()` |
| `VertexMove` | `CommitVertexMove()` |
| `Extrude` (with active extrude session) | `CommitSegmentExtrude()` |
| `DrawLine` | `FinishDraftLine()` + `ClearDrawHover()` |
| `Pen` | `FinishPenPath()` + `ClearPenHover()` |
| `BuildBuilding` | `ResetBuildingTool()` — **discards** the rectangle (no commit) |
| `QuickSelect` | `EndQuickSelectStroke(hideBrush: true)` |

Then: set `_editorMode`; clear the `Background` property of the 9 tool buttons; set `Background = Theme.SelectionBrush` on the mapped button (§1.5); set `EditorModeStatus` from the loc key below; set mouse cursor (`GetEditorModeCursor`); `UpdateMeasurementStatus()`.

| Mode | Status key → text | Cursor |
|---|---|---|
| Pan | `Main.Mode.Pan` "Pan mode" | Hand |
| Select | `Main.Mode.Select` "Select mode (S)" | Arrow |
| BoxSelect | `Main.Mode.BoxSelect` "Box select (V)" | Cross |
| DrawLine | `Main.Mode.DrawLine` "Draw line (A)" | Cross |
| Rotate | `Main.Mode.Rotate` "Rotate mode (R)" | SizeAll |
| Move | `Main.Mode.Move` "Move mode (M)" | SizeAll |
| VertexMove | `Main.Mode.Move` (same key) | SizeAll |
| Extrude | `Main.Mode.Extrude` "Extrude mode (E)" | SizeAll |
| Pen | `Main.Mode.Pen` "Pen mode (B)" | Pen |
| BuildBuilding | `Main.Mode.BuildBuilding` "Building mode" | Cross |
| MagicWand | `Main.Mode.MagicWand` "Magic wand (W)" | Cross |
| QuickSelect | `Main.Mode.QuickSelect` "Quick selection (Shift+W)" | Cross |

### 3.8 Interactive transform sessions

All record `PreviousMode` so commit/cancel can restore it (`previous == internal mode ? Select : previous`). All mutate `Editor.Dataset.ReplaceParts(..., markDirty: false)` for live preview and only push a single `SetFeaturePartsCommand` on commit; cancel restores snapshots.

| Class | Fields | Behaviour |
|---|---|---|
| `FeatureRotation` | `PreviousMode`, `Center` (geometry centre), `OriginalStates`, `Followers` (`TransformFollowers`: vertex share index + original follower snapshots), `LastPointerAngleRadians`, `ScreenAngleRadians` | Angle = `atan2(pointer − centreScreen)`; delta accumulates into `ScreenAngleRadians`; applied degrees = `−radians × 180/π`; followers preview via `ApplyFollowerPreview`; commit threshold 0.01° (or force); created by `BeginFeatureRotation` (requires non-empty selection, valid centre; captures mouse; leaves `_editorMode` set to `Rotate` via `SetEditorMode`) |
| `FeatureMove` | `PreviousMode`, `OriginalStates`, `Followers`, `StartPointer`, `CurrentPointer`, `StartPointerGeo` | Offset = current pointer geo − start pointer geo; followers preview; commit threshold 0.5 px (or force) |
| `VertexMove` | `PreviousMode`, `OriginalStates`, `Targets` (all shared copies of the hit vertex), `StartPointer`, `CurrentPointer` | Each target vertex set to pointer geo; commit threshold 0.5 px |
| `SegmentExtrude` | `PreviousMode`, `OriginalState` (feature snapshot), `Hit` (`SegmentHit`: feature, part, start/end point indices, screen points), `StartPointer`, `CurrentPointer`, `StartPointerGeo`, `Constraint` (`Free`/`Horizontal`/`Vertical`/`SegmentNormal`) | Offset = pointer geo delta; constraint filters offset (Horizontal→lat 0, Vertical→lon 0, SegmentNormal→project pointer delta onto segment normal); preview via `MapEditService.ExtrudeSegment`; commit threshold 0.5 px |

`TransformFollowers` propagation: a `VertexShareIndex` is built over the active layer's features intersecting the edited bounds; every other feature sharing a moved vertex is moved along during preview and committed in the same `SetFeaturePartsCommand` (before/after lists concatenated). Edits that change vertex count (e.g. Create circle) are refused when the selection shares nodes with other features (`Main.Align.SharedNodesUnsupported`).

Cancel = restore original states (+ follower originals), release capture, restore previous mode, refresh. Commit = take `SetFeaturePartsCommand` (with followers for rotation/move; vertex move/extrude plain), or restore on failure/under-threshold; release capture; restore previous mode; refresh list/vector/UI.

### 3.9 Status text formats

All formatted through the localization service with .NET composite formatting (`{0:N0}`, `{0:0.000000}`, `{0:yyyy-MM-dd HHmm}`, `{0:P0}`). macOS needs a small formatter shim (§6.12); keep the exact strings/order because translators rely on positional indices. `N0` = group-separated integer (e.g. `1,234` in en), `0.000000` = 6 decimals, `0.000` etc. as shown.

| Field | Format when | Key → pattern | Example |
|---|---|---|---|
| `DocumentStatus` | no document | `Main.Status.NoMapOpen` `{0}` (slot 0 = command suffix) | "No map data is open" |
| | document open | `Main.Status.Document` `{0}{1}: {2:N0} features{3}{4}{5}{6}` — 0 = `document.Name`, 1 = `" *"` if dirty else `""`, 2 = total features, 3 = `Main.Status.Selection` `, selected {0:N0}` or "", 4 = `Main.Status.DownloadAreaSelected` `, download area selected` or "", 5 = `Main.Status.Skipped` `, skipped {0:N0}` or "", 6 = command suffix | "Untitled map *: 120 features, selected 3, skipped 2, command r30" |
| | command suffix | `Main.Status.Command` `, command {0}` when `_keyboardEditCommand != ""` else "" | |
| | transient | `Main.Status.Importing` `Importing {0}...`, `Main.Status.ImportProgress` `{0}: {1:N0} features`, `Main.Status.Saving` `Saving {0}...`, `Main.Status.Autosaved` `Autosaved {0}.`, `Main.Status.AutosaveFailed` `Autosave failed: {0}`, OSM upload states (`Main.OsmUpload.*`), `Main.OsmUpload.Completed` / `CompletedMultiple`, revert completion `Osm.Revert.UploadNotification` | |
| `MeasurementStatus` | DrawLine, no draft | `Main.Measure.DrawHint` | "Click to place vertices · click a node or line to connect · click the first vertex to close an area · Enter or double-click finishes · Backspace removes the last vertex" |
| | DrawLine, draft exists | `Main.Measure.DrawSegment` `Segment {0} · bearing {1:0}° · total {2}` (length, bearing, total length; formatted by `GeoMeasurement.FormatLength`) | |
| | Pen | `Main.Measure.PenHint` | "Click places a corner · drag pulls out a curve · click the first anchor to close an area · Enter or double-click finishes · Backspace removes the last anchor" |
| | BuildBuilding | `Main.Measure.BuildingHint` | "Click the first corner · click the second corner · move perpendicular to set the depth · click finishes · Esc cancels" |
| | QuickSelect | `Main.Status.QuickSelectHint` | "Drag to paint features into the selection · Alt+drag removes · [ and ] change the brush size" |
| | other modes, selection empty | `""` | |
| | other modes, selection non-empty | `FeatureMeasurementService.Measure(selection)` → parts joined by two spaces: `Main.Measure.Length` `Length {0}`, `Main.Measure.Area` `Area {0}`, `Main.Measure.Vertices` `{0:N0} vertices` (only non-zero parts) | "Length 1.2 km  Area 3.4 ha  12 vertices" |
| `PointerStatus` | on every mouse move over the canvas | `Main.Status.Coordinates` `Lat {0:0.000000}  Lon {1:0.000000}` (two spaces) + `Main.Status.VertexHint` ` · vertex: drag to move, Del deletes, P splits` when a vertex is hovered (Select/default hover) | "Lat 52.370216  Lon 4.895168 · vertex: drag to move, Del deletes, P splits" |
| `ActiveLayerStatus` | layer list selection changes | selected layer `Name` or `""` | |
| `EditorModeStatus` | mode changes | `Main.Mode.*` (§3.7) | |
| `FeatureCount` | after `UpdateDocumentUi` | no search, hidden = 0: total (`"N0"`); no search, hidden > 0: `Main.FeatureCountWithHidden` `{0:N0} / hidden {1:N0}`; search active: `Main.FeatureSearchCount` `{0:N0} / {1:N0}` (displayed / total) or `Main.FeatureSearchCountWithHidden` `{0:N0} / {1:N0} / hidden {2:N0}` | "1,204 / hidden 3", "42 / 1,204" |
| Zoom limit | source summary | `Main.ZoomLimit` `Map 0-{0} / imagery 0-{1}` | "Map 0-19 / imagery 0-19" |
| `SelectedCount` | binding | `#{0:N0}` | "#3" |

### 3.10 UI refresh routines (contracts)

| Routine | Guarantees / side effects |
|---|---|
| `UpdateDocumentUi()` | Recomputes `FeatureCount`; sets `DocumentStatus` (and command suffix). Called by nearly every mutation. |
| `RefreshFeatureList()` | Guarded: `FeatureDataGrid.ItemsSource = null`, then filtered list; re-adds up to 100 displayed selected rows; `TagEditor.Refresh()`; `UpdateMeasurementStatus()`. |
| `UpdateVectorLayer()` | Sets `VectorLayer.Opacity`/visibility from the data layer (`IsVisible=false` → opacity 0 + hidden), then `VectorLayer.UpdateView(document, centerLat, centerLon, zoom, panX, panY, document.Revision, selectionRevision, displayTransform, hoveredFeature, hoveredVertex)`; refreshes draw/pen/building preview layers too. |
| `UpdateMeasurementStatus()` | See §3.9. |
| `UpdateMapHover(position)` | Vertex hit (tolerance 12) else feature hit (tolerance 10); updates cursor, `PointerStatus` (+ vertex hint), and vector layer if hover changed. |
| `ClearMapHover()` | Clears draw/pen/building hover + feature/vertex hover, restores mode cursor. |
| `UpdateDocumentUi` consumers | Every command handler ends with `RefreshFeatureList(); UpdateVectorLayer(); UpdateDocumentUi();` in that order (or `SetSelectedFeatures` which does vector + UI itself). |
| `UpdateSelectedLayerDetails()` | Guarded; sets `ActiveLayerStatus`, enables selected-layer options, sets check box, slider value, opacity text; updates reference-image adorner. |
| `RefreshLayerList(selected?)` | Guarded; rebinds `LayerListBox.ItemsSource = settings.ImageLayers`, selects resolved layer; `UpdateSelectedLayerDetails()`. |
| `RefreshRenderedLayerFromStack(selected?)` | `EnsureSinglePrimaryLayer`, `SynchronizeActiveDataLayer`, compute raster layers to render (`LayerRenderPlanner.GetLayersToRender`), refresh list, ref-image overlays/adorner, `LoadImageLayers`. |
| `RefreshLocalizedText()` | After language change: `SetEditorMode(current)`, `UpdateDocumentUi`, `UpdateSourceSummary`, `RefreshLayerList`, `RefreshPresetList`, `RebuildPresetToolbar`. |
| `UpdateSourceSummary(mapMax?, imageMax?)` | Sets `ZoomLimitTextBlock`, attribution. |
| `UpdateAttribution(zoom?)` | Builds attributions for all active tile layers (Bing gives per-tile attribution via service; otherwise source `AttributionText` or default "© OpenStreetMap contributors" for `tile.openstreetmap.org` sources); distinct; renders inline runs with `" | "` separators, http(s) URLs as links; hides border when empty. |
| `RefreshImageryMenu()` | Rebuild dynamic Imagery items. |
| `RefreshPluginMenus()`, `RefreshPluginToolbar()` | Rebuild plugin Tools items / toolbar buttons. |
| `RebuildPresetToolbar()` | Rebuild preset toolbar buttons + separator visibility. |
| `RefreshPresetList()` | Search presets with `PresetSearchTextBox.Text`, geometry filter when selection has exactly one geometry type; preserve selected preset id if still present else first. |
| `RefreshAiTagAssistant()` | Visibility of preset expander (selection > 0) and AI expander (single selection); reset/reload AI state when the single selected feature id changes. |
| `SetEditorMode`, `UpdateFeaturePresetButton`, `UpdateFeatureSearchUi`, `UpdateAiTagApplyButton` | See respective sections. |

### 3.11 Dirty state, undo, and document lifecycle

- `_document.IsDirty` is set by commands/dataset mutations; `MarkClean()` after New / OSM download (with condensed history). Status shows ` *` when dirty.
- `ConfirmDiscardChanges(message)` returns true if `!IsDirty` **and** no draft line **and** no active transform; otherwise a Yes/No warning dialog (title `Main.UnsavedChangesTitle`, default No).
- Save: after successful `SpatialDataService.SaveAsync`, the command stack is cleared (`Editor.CommandStack.Clear()`); snapshots (GPX/parent export) do not clear history and do not mark clean.
- New/Open/Import/OSM download replace `_document` → undo stack cleared, clipboard cleared, interactions cancelled, selection cleared, `_selectionBounds` cleared. Open/Import/Download fit the viewport; New does not.
- Undo/redo do not affect drafts: undo first cancels an in-progress draft/pen/building; redo is ignored while a draft exists.
- History restore (`MoveToHistoryPosition`) jumps by repeated undo/redo and prunes the selection.

### 3.12 Persisted settings and files touched by the main window

| Item | Where | Notes |
|---|---|---|
| `settings.json` (`AppSettings`) | app data dir | Fields used here: `ThemeId` (`system` default), `LanguageId` (`system` default), `ShowDownloadedArea` (true), `WorkbenchLayout { IsRightPanelVisible = true, RightPanelWidth = 380 }` (clamp 280–640), `PresetToolbarButtons` `[{Id, PresetId?, GroupKey?, Label, Icon?}]`, `ImageLayers`, `TileSources`, `ActiveLayerId`, `ActiveSourceName`, `TilePerformanceMode`, `TileCacheMaxAgeDays`, `AutosaveEnabled/IntervalSeconds/FilesPerLayer`, `KeepBackupFileOnSave`, `NotifyOnEverySave`, `DebugMode`, `DefaultImportProjectionId`, `CustomImportProjectionWkt`, display-alignment fields |
| `window_state.json` | app data dir | `{"WasFullScreen": bool}` |
| Themes directory | app data dir `Themes/<id>/` | User themes (`theme.json`, `icon.png`, `README.md`, optional `assets/`) |
| Backups / autosaves | backup dir | `DocumentBackupService` (other spec) |

Writes go through `AppSettingsSaveController.Save(settings, owner)`; on failure a MessageBox `Common.SaveFailed` ("Could not save changes: {0}") with title `Common.Error` is shown and callers normally roll back the in-memory change (documented per handler in §4).

---

## 4. Command Handlers

Format: **Handler** — trigger; preconditions; behaviour; dialogs/messages; state afterwards.

### 4.1 File menu & window lifecycle

| Handler | Behaviour |
|---|---|
| `New_Click` | `ConfirmDiscardChanges(Main.Discard.New)` ("The current map has not been saved. Discard changes and create a new map?"); then `_document = new MapDocument()` (Name "Untitled map"), `MarkClean()`, `_selectionBounds = null`, clear selection, refresh list/vector/UI. No viewport fit. |
| `Open_Click` | `ConfirmDiscardChanges(Main.Discard.Open)`; single-file open dialog (title `Main.ImportDialogTitle`, filter `SpatialDataService.OpenFileFilter`); `ImportDocumentAsync(fileName)`. |
| `ImportDocumentAsync(path)` | Disables the window; `DocumentStatus = Main.Status.Importing` (file name); progress → `Main.Status.ImportProgress` (stage, features read); `SpatialDataService.ImportAsync(path, {SourceProjectionId, CustomProjectionWkt})`. Success: `_document = doc` (full reset), clear `_selectionBounds`/selection, `FitDocumentToViewport()`, refresh. Failure: log + MessageBox error (`Main.ImportErrorTitle`). Always re-enables. |
| `Save_Click` / `SaveAs_Click` | `SaveDocumentAsync(false/true)`. |
| `SaveDocumentAsync(forceSaveAs)` | `PrepareDocumentForWrite()` (commits rotation/move/vertex/extrude, finishes draft; if no document → MessageBox info `Main.NoMapToSave`, title `Main.SaveDialogTitle`, return false). Path: Save dialog if `forceSaveAs` or `!SourcePath` or format is OsmPbf/Shapefile/Kmz; otherwise reuse `SourcePath`. Dialog: title `Main.SaveDialogTitle`, filter `SpatialDataService.SaveFileFilter`, default name `DocumentExportPathService.CreateDefaultFileName(doc, ".geojson")`, default ext `.geojson`, overwrite prompt. Then disable window; `Main.Status.Saving`; optional `DocumentBackupService.SaveKeepBackupAsync(path)` when `KeepBackupFileOnSave`; `SpatialDataService.SaveAsync(doc, path)`; `CommandStack.Clear()`; refresh list + UI. Failure: log + MessageBox `Main.SaveErrorTitle`. Re-enable. |
| `ExportGpxAsync` (Ctrl+E) | `PrepareDocumentForWrite`; path = sibling `<doc name>.gpx` (`DocumentExportPathService.CreateSiblingPath(doc, ".gpx")`) else Save dialog filter `GPX|*.gpx`; overwrite confirmation if file exists; `WriteDocumentSnapshotAsync(path)` (status saving, `SpatialDataService.WriteSnapshotAsync`, refresh, errors `Main.SaveErrorTitle`). |
| `ExportToParentPathAsync` (Ctrl+Alt+D) | `PrepareDocumentForWrite`; path = `DocumentExportPathService.CreateParentPath(doc)` else `ChooseSavePath`; overwrite confirm; `WriteDocumentSnapshotAsync`. |
| `ConfirmOverwriteExport(path)` | If exists: MessageBox "Overwrite {file name}?" (hard-coded English; **not** localised) title `Main.SaveDialogTitle`, Yes/No Warning, default No. |
| `MainWindow_Closing` | `ConfirmDiscardChanges(Main.Discard.Exit)` ("There are unsaved map changes. Discard them before exiting?"); cancel close if declined. Store `WorkbenchLayout.RightPanelWidth` (if actual > 0) and `IsRightPanelVisible`; `AppSettingsService.Save`. A second Closing handler writes `window_state.json`. **Note:** there is no "Save before exit?" option — only discard/keep editing. |
| `MainWindow_Closed` | Dispose IME guard, stop autosave timer & toast timers, cancel all CTS, clear tile image cache, dispose tile services. |
| `MainWindow_Loaded` | Refresh rendered layer + vector layer; rebuild plugin menus/toolbar & preset toolbar; attach IME guard; run startup plugin actions and publish `mainWindowLoaded` hook (actions applied); show startup update prompt on idle. |
| `ShowStartupUpdateNotification` | If update available: MessageBox Yes/No (title `Main.UpdateAvailableTitle`; `Main.UpdateAvailableMessage` "Version {0} is available.\nCurrent version: {1}\n\nOpen the download page?"); Yes → open `latest.ReleaseUrl` in browser if http/https. |
| `AutosaveTimer_Tick` | Skip if already autosaving, or document not dirty, or a draft exists. Save dirty autosaves (`DocumentBackupService.SaveDirtyAutosavesAsync(doc, AutosaveFilesPerLayer, ct)`); if `NotifyOnEverySave` and files written → status `Main.Status.Autosaved`; failure → `Main.Status.AutosaveFailed`. |
| `Window_StateChanged` | See §1.1. |

### 4.2 Edit menu

| Handler | Behaviour |
|---|---|
| `Undo_Click` → `UndoLastEdit` | (1) draft line exists → cancel draft, clear selection, refresh (no history touched); (2) Pen mode with non-empty path → cancel pen path; (3) BuildBuilding with first corner → cancel building rectangle; (4) `Editor.Undo()`; if false return; prune selection; refresh. |
| `Redo_Click` → `RedoLastEdit` | If draft exists or `Editor.Redo()` false → return; prune; refresh. |
| `CopySelected_Click` → `CopySelectedFeatures` | Selection in document order; if empty return silently; `_featureClipboard = MapEditService.CopyFeatures(selected)`; `_clipboardPasteCount = 0`. No status feedback. |
| `PasteFeatures_Click` → `PasteFeatures` | If clipboard empty return; `pasteCount = _clipboardPasteCount + 1`; `InsertFeatureCopies(clipboard, pasteCount)`; on success store count. |
| `InsertFeatureCopies(source, multiplier)` | `EnsureDocument()`; if no source return false; offset = `GetFeaturePasteOffset()` (24 px right & down at the current zoom/centre converted to lon/lat delta) × multiplier; `MapEditService.CreateNewCopies(source, existingIds, dLon, dLat)`; `AddFeaturesCommand(copies)`; if executed → `RefreshFeatureList()`, select copies, return true. |
| `PasteTags_Click` → `PasteTagsSelectedFeatures()` | Paste tags from `_featureClipboard`. |
| Shift+R → `PasteTagsFromPreviousSingleSelection` | Source = `_previousSingleSelectedFeature` if still in document (silently ignored otherwise). |
| `PasteTagsSelectedFeatures(sources)` | Needs non-empty sources and selection; `tags = MapEditService.CreatePasteTags(sources)`; if empty return; `SetFeaturesAttributesCommand(selected, tags)`; refresh. |
| `DuplicateSelected_Click` → `DuplicateSelectedFeatures` | Selected in doc order; `InsertFeatureCopies(selected, 1)` (24 px offset). |
| `EditTagsSelected_Click` → `EditTagsSelectedFeatures` | Commit pending modes (transforms + draft). 0 selected → return silently; >1 → MessageBox `Main.EditTagsSelectOne` ("Select one feature to edit tags.") title `FeatureTags.Title`; else `FeatureTagsWindow(feature)` modal; on OK `SetFeatureAttributesCommand(feature, window.Tags)`; refresh. |
| `EditRelationSelected_Click` → `EditRelationSelectedFeatures` | Commit pending modes. No document/selection → return. >1 → MessageBox `Main.EditRelationSelectOne` (title `Osm.Relation.Title`). Feature must have `Osm.PrimitiveType == Relation` else MessageBox `Main.EditRelationNotRelation`. `EnsureSyncedDocument()` (runs `OsmDocumentSync.Synchronize`; errors shown as MessageBox warning, title `Osm.Relation.Title`). Look up `document.Osm.Relations[id]`. `RelationEditorWindow(doc, relation, relation.Members, downloadMissingMembers: DownloadMissingRelationMembersAsync)`; on OK → `SetRelationMembersCommand(feature, window.Members)`; refresh. |
| `CreateRelationFromSelection_Click` → `CreateRelationFromSelection` | Commit pending modes. Empty selection → MessageBox `Main.CreateRelationSelectFeatures`. `EnsureSyncedDocument()`. Initial members = selected features with `Osm != null` mapped to `OsmRelationMember(type, id, "")`; none → MessageBox `Main.CreateRelationNoOsm`. `RelationEditorWindow(doc, relation: null, initialMembers, selectedFeatures)`; on OK → `CreateRelationCommand(window.Members, {"type":"multipolygon"})`; refresh; select `command.CreatedFeature`. |
| `DownloadMissingRelationMembersAsync(relation, ct)` | Uses active account's `ApiBaseUrl` (fallback default OSM API); `OsmRelationMemberDownloadService.DownloadMissingMembersAsync`; refreshes when downloaded count > 0. |
| `FindFeatures_Click` → `FocusFeatureSearch` | Clear keyboard command; show `FeatureSearchPanel`; focus `FeatureSearchTextBox`; select all. |
| `RotateSelected_Click` | Toggle: no active rotation → `BeginFeatureRotation()`; active → `CommitFeatureRotation()`. |
| `MoveSelected_Click` | Toggle: no active move → `BeginFeatureMove()`; active → `CommitFeatureMove()`. |
| `OrthogonalizeSelected_Click` → `OrthogonalizeSelectedFeatures` | Ignored while any transform active; finishes draft if any; selected non-point features; 0 → return silently; snapshots; `MapEditService.OrthogonalizeParts` per feature; `ExecuteGeometryChangeWithFollowers` (with shared-vertex followers); refresh. |
| `DeleteSelected_Click` → `DeleteSelectedFeatures` | Needs document and non-empty selection. Confirmation MessageBox Yes/No (title `Main.DeleteSelectedTitle`, warning, default **No**): `Main.DeleteSelectedConfirm` "Delete the {0:N0} selected features?". On Yes: `Editor.CancelDraftLine()`; `RemoveFeaturesCommand(selected)`; clear selection; refresh. |
| `HideSelected_Click` → `HideSelectedFeatures` | Needs selection; `SetFeatureHiddenCommand(selected, true)`; clear selection; refresh. No confirmation. |
| `ShowAllFeatures_Click` | If document: `SetFeatureHiddenCommand(all, false)`; refresh. (Not undo-confirmed; becomes one undoable command.) |

### 4.3 View & Window menus / status bar

| Handler | Behaviour |
|---|---|
| `FitDocument_Click` → `FitDocumentToViewport` | Needs valid `document.Bounds`. Centre = transformed bounds centre, lat clamped. Viewport for fit = max(320, actual W) × max(240, actual H). Zoom = `VectorMapInteraction.GetFitZoom(bounds, viewport, maxZoom 20, displayTransform)`, stored clamped in zoom box. `ApplyLayerTransforms()`; if tile layers exist `ScheduleRender(zoom, 0)`. Selection untouched. |
| `DownloadedArea_Click` | Read new `IsChecked`; save `ShowDownloadedArea`; if save fails revert setting + checkbox and return; else `VectorLayer.ShowDownloadedArea = value`. |
| `ToggleRightPanel_Click` | `show = RightPanel.Visibility != Visible`; if hiding, remember actual width (>0) in `RightPanelWidth`; toggle `RightPanel` + `RightPanelSplitter` visibility; `RightPanelColumn.Width = show ? RightPanelWidth : 0`; update `IsRightPanelVisible`; persist `WorkbenchLayout`; save (result ignored). |

### 4.4 Selection menu

| Handler | Behaviour |
|---|---|
| `MagicWandTool_Click`, `QuickSelectTool_Click` | `SetEditorMode(MagicWand / QuickSelect)`. |

(Find/Edit tags/Edit relation/Hide/Show all are shared with §4.2.)

### 4.5 Presets menu, presets panel and preset toolbar

| Handler | Behaviour |
|---|---|
| `ShowPresets_Click` | Ensure right panel visible; `PresetExpander.IsExpanded = true`; focus + select all in `PresetSearchTextBox`. |
| `PresetToolbarSetup_Click` | Modal `PresetToolbarSetupWindow(settings.PresetToolbarButtons, _presets)`; if OK and `Changed`: replace `settings.PresetToolbarButtons = window.Result`; save; `RebuildPresetToolbar()`. |
| `PresetSearchTextBox_TextChanged` | `RefreshPresetList()`. |
| `PresetComboBox_SelectionChanged` | No preset: clear summary, disable Apply/Pin, update feature button. Else summary = tags joined by two spaces `k=v` or `Main.Presets.NoFixedTags`; enable Apply/Pin; `UpdateFeaturePresetButton()`. |
| `UpdateFeaturePresetButton` | `ApplyPresetToFeaturesButton.IsEnabled = preset != null && selection has any feature whose geometry is supported by the preset` (`TagPresetCatalog.SupportsGeometry`). |
| `ApplyPreset_Click` (ApplyPresetButton & ApplyPresetToFeaturesButton) → `ApplyPresetToSelection(preset)` | No selection → MessageBox `Main.Presets.SelectFeatureFirst` (title `Main.Presets.MismatchTitle`). `targets` = selected features whose geometry the preset supports; none → `ShowPresetGeometryMismatch` (MessageBox `Main.Presets.MismatchMessage` with preset name, supported geometry list, selection geometry counts; title MismatchTitle; warning). Modal `PresetApplyWindow(preset, targets)`; on OK: `TagPresetApplicationService.BuildTagPatch(preset, dialog.FieldValues)` → `PatchFeaturesAttributesCommand(targets, patch)`; refresh. |
| `PinPresetToToolbar_Click` → `PinPreset(preset)` | Already pinned (same `PresetId`) → just rebuild. Else append `PresetToolbarButton { PresetId = preset.Id, Label = preset.Name, Icon = preset.Icon }`; save; rebuild. |
| `PresetToolbarButton_Click` | Single → `ApplyPresetToSelection(preset)`; Group → open context menu at button bottom. |
| `RemoveToolbarButton(id)` | Remove entry; save; rebuild. |
| `RebuildPresetToolbar` | `PresetToolbarPanel` + `PresetToolbarSeparator` visible iff resolved actions non-empty; recreate buttons (§1.4). |

### 4.6 Imagery menu and Layers panel

| Handler | Behaviour |
|---|---|
| `ImagerySettings_Click` | `ShowSettings(SettingsSection.Sources)`. |
| `RefreshImageryMenu` / `AddImageSourceMenuItem_Click` | See §1.3; click → `AddImageLayer(source)`. |
| `AddImageLayer(source)` | Resolve against `settings.TileSources` (reference or same `Name`); reuse existing `ImageLayers` entry with same `SourceName` or `Source`, else create `MapImageLayer.FromSource(source)` with `IsVisible = source.IsVisible` and insert at index 0; `EnsureSinglePrimaryLayer`; save; `RefreshRenderedLayerFromStack(layer)`. |
| `AddReferenceImageLayer_Click` | Open dialog (title `Main.Layers.AddReferenceImage`, filter images + `.pdf`); compute default 4 corners centred in the viewport; disable window; import (`ReferenceImageLayerService.Import`) + load preview bitmap; recompute corners preserving bitmap aspect; insert layer at 0; `EnsureSinglePrimaryLayer`; save — on save failure remove layer, reset primary/active layer, drop bitmap, delete generated preview; `RefreshRenderedLayerFromStack(layer)`. Errors: log + MessageBox (`Common.Error`). |
| `RemoveImageLayer_Click` | Needs selected layer; remove from `settings.ImageLayers`; new `ActiveLayerId` = last visible layer, else last layer, else `""`; `EnsureSinglePrimaryLayer`; save; if saved and reference image → drop bitmap/failed entry + delete preview; `RefreshRenderedLayerFromStack(active layer)`. |
| `PrimaryLayer_Click` | Set `IsPrimary` true only on clicked layer; `ActiveLayerId = layer.Id`; `SynchronizeActiveDataLayer()`; save; `RefreshLayerList(layer)`. |
| `LayerVisibilityButton_Click` | Toggle `layer.IsVisible`; save; reference image → update overlays/adorner + `RefreshLayerList(layer)`; else `RefreshRenderedLayerFromStack(layer)`. |
| `LayerListBox_SelectionChanged` | Guarded; `UpdateSelectedLayerDetails()` only (does not change primary/active). |
| `SelectedLayerVisibilityCheckBox_Click` | Guarded; set `layer.IsVisible` from checkbox; save; ref image → overlays/adorner; `Data` layer → `UpdateVectorLayer()` + `RefreshLayerList(layer)`; raster → `RefreshRenderedLayerFromStack(layer)`. |
| `LayerOpacitySlider_ValueChanged` | Guarded; value/100 clamped; update percent label; if selected layer and changed by ≥ 0.0001: set `layer.Opacity`; save; ref image → overlay update; `Data` → `UpdateVectorLayer()`; raster → `ScheduleLayerStackRefresh(layer)` (160 ms debounce). |
| Layer drag reorder handlers | `PreviewMouseLeftButtonDown`: remember start point; candidate = list item's layer unless the click was on a ButtonBase or Slider. `PreviewMouseMove`: if left button pressed and moved past `SystemParameters.MinimumHorizontalDragDistance`/`MinimumVerticalDragDistance` → standard drag-and-drop of the layer object. `DragOver`: Move effect if data present. `Drop`: determine target layer under pointer; insert before it, or after it if pointer Y > half item height; `AppSettingsService.MoveImageLayer`; `EnsureSinglePrimaryLayer`; save; `RefreshRenderedLayerFromStack(layer)`. |
| `ZoomIn_Click` / `ZoomOut_Click` | Parse zoom; in = clamp(z+1); out = max(MinZoom, z−1) → `SetZoomAndRender`. |
| `SetZoomAndRender(z, anchor?, debounce?)` | Clamp; no-op if unchanged. If anchor given (wheel): keep the geo under anchor fixed while scaling around viewport centre; clamp world pixel. Update zoom box; `ApplyLayerTransforms`; if tile layers exist + template non-empty + active image layer visible → `ScheduleRender(z, debounce ? 180 : 0)`. |
| `Window_KeyDown` `` ` `` → `ReorderImageryLayers` | `AppSettingsService.RotateRasterLayerOrder` (first raster moves to end; needs ≥2 raster layers); save; `RefreshRenderedLayerFromStack`. |
| `RefreshLayerList`, `UpdateSelectedLayerDetails`, `RefreshRenderedLayerFromStack`, `ScheduleLayerStackRefresh` | §3.10. |

### 4.7 Tools menu

| Handler | Behaviour |
|---|---|
| `PenTool_Click`, `BuildingTool_Click`, `ExtrudeTool_Click` | `SetEditorMode(Pen / BuildBuilding / Extrude)`. |
| `ReverseSelectedLine_Click` | Single selected feature (document order) or error `Main.Topology.SelectOne`. Ensure topology mapping current for it (syncs document if node references stale; may show sync error dialog). `TopologyEditService.CreateReverseLineCommand(dataset, feature)` → `ApplyTopologyResult`. |
| `SplitSelectedLine_Click` | Single selected feature; requires `_hoveredVertex` belonging to that same feature, else error `Main.Topology.HoverVertex`; `CreateSplitLineCommand(dataset, feature, vertex.PointIndex)`. |
| `CombineSelectedLines_Click` | Exactly two selected, else `Main.Topology.SelectTwo`; `CreateCombineLinesCommand(dataset, features[0], features[1])`. |
| `SimplifySelectedGeometry_Click` | Single selected, else `Main.Topology.SelectOne`; `CreateSimplifyCommand(dataset, feature, tolerance 1.0 m)`. |
| `ApplyTopologyResult(result)` | `result.Command == null` → MessageBox info (title `Main.Menu.Topology`) with `result.Error` or `Common.UnknownError`. Else execute; prune selection; refresh list/vector/UI. |
| `EnsureTopologyMappingCurrent(features)` | For each way feature: if `Osm.NodeReferences` count/points match `Parts[0]`, current; otherwise `EnsureSyncedDocument()` (sync + error dialog) and refresh list/vector. |
| `JoinNodeToWay_Click` → `JoinSelectedNodesToWay` | Commit pending modes; selected **point** features in doc order; none → info `Main.Topology.SelectNodes`; `NodeJoinService.JoinPointsToWays(points, candidates, projection, tolerance 14 px)`; 0 joined → `Main.Topology.NoWayNearby`; `SetFeaturePartsCommand(result.Before, result.After)`; refresh. |
| `DeleteHoveredVertex_Click` | `TryDeleteHoveredVertex()`; if false (nothing to do) → info `Main.Vertex.HoverToDelete` (title `Main.Menu.Topology`). |
| `AlignInCircle_Click` / `AlignInLine_Click` / `DistributeVertices_Click` / `MirrorSelected_Click` / `CreateCircle_Click` / `OrthogonalizeSelected_Click` | See `ApplyGeometryEdit` below and `OrthogonalizeSelectedFeatures` (§4.2). Mirror uses `MirrorAxis.Vertical`; create circle uses 16 vertices and `preservesVertexCount: false`. |
| `ApplyGeometryEdit(edit, preservesVertexCount=true)` | Ignored while a transform is active; finishes draft if any; selected non-point features; **0 → info dialog `Main.Topology.SelectOne`** (unlike Orthogonalize); snapshot each; `CaptureFollowerOriginals`; if `!preservesVertexCount` and followers exist → info `Main.Align.SharedNodesUnsupported`; run `edit(parts)` per feature, on failure info `result.Error`/`Common.UnknownError`; `ExecuteTransformWithFollowers` (single `SetFeaturePartsCommand` incl. follower moves); refresh. |
| `Layer_Click` | Modal `LayersWindow` (owner main). |
| `DataValidator_Click` | Modal `DataValidatorWindow(Editor, selection, feature => { select feature; centre on its bounds centre; })`; on close refresh list/vector/UI. |
| `OsmAccounts_Click` | Modal `OsmAccountsWindow(_osmAccountStore)`. |
| `Settings_Click` | `ShowSettings(SettingsSection.Appearance)`. |
| `Plugins_Click` | If `_pluginHost == null` → MessageBox info `Main.PluginHostNotReady` (title `Plugins.Title`); else modal `PluginsWindow(_pluginHost)`; afterwards `RefreshPluginMenus()` + `RefreshPluginToolbar()`. |

### 4.8 Toolbar & tool-rail buttons

All toolbar buttons route to the handlers above. Tool-rail: `PanTool_Click`→Pan, `SelectTool_Click`→Select, `BoxSelectTool_Click`→BoxSelect, `DrawLineTool_Click`→DrawLine, `PenTool_Click`→Pen, `BuildingTool_Click`→BuildBuilding, `MagicWandTool_Click`→MagicWand, `QuickSelectTool_Click`→QuickSelect, `AddNode_Click`→`AddNodeAtCenter`, `HideSelected_Click`→`HideSelectedFeatures`, `ExtrudeTool_Click`→Extrude, `OsmRevert_Click`→ see §4.11.

`AddNodeAtCenter()`: point = `_displayTransform.DisplayToDocument(GeoPoint(centerLon, centerLat))`; invalid → return; create Point feature; `AddFeatureCommand`; select it; refresh.

### 4.9 Features panel, search, history, grid, tag editor

| Handler | Behaviour |
|---|---|
| `FeatureSearchTextBox_TextChanged` | `RefreshFeatureList()`; `UpdateFeatureSearchUi()` (enable Clear button iff text non-whitespace); `UpdateDocumentUi()`. |
| `FeatureSearchTextBox_KeyDown` | `Escape` → `ClearFeatureSearch()` (clear text, collapse panel, focus map viewport). |
| `ClearFeatureSearch_Click` | `ClearFeatureSearch()`. |
| `FeatureDataGrid_SelectionChanged` | Guarded; `SetSelectedFeatures(SelectedItems.Cast<MapFeature>(), updateGrid: false)`. |
| `GetDisplayedFeatures()` | `FeatureSearchService.Filter(document.Features, FeatureSearchTextBox.Text)` (matches ID, type, OSM ID, tags per tooltip). |
| `HistoryListBox` + `RestoreHistory_Click` | Selected `EditHistoryEntry` → `CommandStack.MoveToHistoryPosition(entry.Position)`; if true prune selection + refresh list/vector/UI. |
| `TagEditor_CommandRequested(command)` | `Editor.Execute(command)`; on success refresh list/vector/UI. |
| `TagEditor_NavigateRequested(feature)` | If feature in document: select it; centre viewport on its bounds centre. |
| `UpdateAiTagApplyButton` | Enabled iff any suggestion is `Selected`. |
| `AiTagSuggest_Click` | Needs single selected feature (`Main.AiTags.SelectFeature` in status otherwise) and non-empty trimmed description (`Main.AiTags.EnterDescription`). Cancel previous request; create CTS; disable Suggest/Apply; status `Main.AiTags.Requesting`; clear list; build request (`BetterIdAiClient.CreateTagSuggestionRequest(description, feature.Attributes, geometryKind, location)`); `BetterIdAi.GetTagSuggestionsAsync(request, ct)`; if cancelled or selection changed → drop; normalize (`BetterIdAiTagSuggestionNormalizer.Normalize(response, feature.Attributes)`); map to items; set ItemsSource; status via `FormatAiTagStatus` (summary line, `Main.AiTags.NoSuggestions` or `SuggestionCount`, warnings, `Main.AiTags.Sources`); update Apply button. Errors (non-cancel): log + status `Main.AiTags.Failed`. Finally re-enable Suggest if not cancelled. |
| `AiTagSuggestionCheckBox_Click` | Update Apply button. |
| `AiTagApply_Click` | Requires single selected feature (`Main.AiTags.SelectFeature`). Build `changes: key → value` (`null` when `Action == "remove"`) for checked suggestions; empty → status `Main.AiTags.SelectSuggestion`; `SetFeatureAttributesCommand.CreatePatch(feature, changes)` (status `Main.AiTags.NoChanges` if nothing changed). On success: refresh the grid (`FeatureDataGrid.Items.Refresh()` — does **not** call `RefreshFeatureList`, so TagEditor/feature count are not refreshed here), `UpdateVectorLayer()`, `UpdateDocumentUi()`, status `Main.AiTags.Applied` (count), clear suggestions. |
| `RefreshAiTagAssistant` | Shows/hides `PresetExpander` (selection > 0) and `AiTagAssistantExpander` (single selection); updates `AiTagSuggestButton.IsEnabled`; when the single feature changes: cancel pending request, clear description box, status `Main.AiTags.Ready`; when feature is null clear results. |

`AiTagSuggestionItem` fields: `Key`, `Value`, `Action`, `ProposedText`, `DetailText` (confidence label `High/Medium/Low confidence` + optional `{score:P0}`; `Main.AiTags.CurrentValue` if `CurrentValue` non-null), `Reason` (`Main.AiTags.NoReason` fallback), `Selected` (mutable, default from server). Geometry kind for requests: relation → "relation", Point → "point", LineString → "line", Polygon → "area", else "feature". Location = bounds centre or first valid point.

### 4.10 Canvas mouse handlers (dispatch order)

**`MapCanvas_MouseWheel`**: always marks handled. Ignored while any transform active. `delta > 0` → clamp(zoom+1), else `max(MinZoom, zoom−1)`; `SetZoomAndRender(next, pointerPosition, debounceRender: true)` (180 ms debounce; anchor under pointer).

**`MapCanvas_MouseLeftButtonDown`** (in order):
1. `MapViewport.Focus()`.
2. If rotation / move / vertex move / extrude active → **commit** it, return.
3. If `_isPanning` → return.
4. If `TryBeginReferenceImageDrag(position)` → return (see below).
5. Dispatch by `_editorMode`:
   - **Select**: if `ClickCount == 2` and `TryInsertVertexAt(position)` succeeded → return; if `TryBeginVertexMove(position)` → return; if not Shift and `TryBeginSelectedFeatureDrag(position)` → return; else `SelectFeatureAt(position, extend: Shift)`.
   - **BoxSelect**: `_boxSelectionStart = position`; show zero-size `SelectionRectangle`; `CaptureMouse()`.
   - **DrawLine**: `HandleDrawClick(position, clickCount)`.
   - **Pen**: `HandlePenMouseDown(position, clickCount)`.
   - **BuildBuilding**: `HandleBuildingMouseDown(position, clickCount)`.
   - **MagicWand**: `SelectSimilarAt(position, extend: Shift, contiguous: !Ctrl)`.
   - **QuickSelect**: `BeginQuickSelectStroke(position, subtract: Alt)`.
   - **Extrude**: if `TryBeginSegmentExtrude(position)` → return; else `SelectFeatureAt(position, Shift)`.
   - **Pan**: `BeginPan(position, Left)`.

**`MapCanvas_MouseRightButtonDown`**: `MapViewport.Focus()`; rotation → cancel; move → cancel; vertex move → cancel; extrude → cancel; if box selection start, panning, pen dragging, or quick-select stroking → ignore; else `BeginPan(position, Right)`.

**`BeginPan(pos, button)`**: `_isPanning=true`, `_panButton=button`, `_panStart=pos`, offsets 0, prefetch state reset, `CaptureMouse()`, cursor Hand.

**`MapCanvas_MouseMove`**:
1. Always: `PointerStatus = Coordinates(GetPointerGeo(pointerPosition))`.
2. Reference-image drag active → `UpdateReferenceImageDrag`, return.
3. Rotation / move / vertex move / extrude active → `ClearMapHover()` + respective update, return.
4. Box selection start → `ClearMapHover()`, update `SelectionRectangle` to rect(start, current).
5. Not panning → per-mode hover: DrawLine `UpdateDrawHover`; Pen `UpdatePenHover(pos, leftPressed)`; BuildBuilding `UpdateBuildingHover`; QuickSelect `UpdateQuickSelectStroke`; default `UpdateMapHover`; then `UpdateReferenceImageCursor(position)`.
6. Panning → `ClearMapHover()`; offsets = current − start; `ApplyLayerTransforms()`; `SchedulePanPrefetch()`.

**`MapCanvas_MouseLeftButtonUp`** (in order): reference-image drag → `EndReferenceImageDrag()`; move → `CommitFeatureMove()`; vertex move → `CommitVertexMove()`; extrude → `CommitSegmentExtrude()`; box selection → finish (clear start, hide rect, release capture, `ApplyBoxSelection(rect, Shift)`); Pen → `EndPenDrag(pos)` (returns true if a drag was in progress); QuickSelect → `EndQuickSelectStroke(hideBrush: false)`; else `EndPan(Left)`.
**`MapCanvas_MouseRightButtonUp`**: `EndPan(Right)`.

**`EndPan(button)`**: if not panning with that button → false. Clear panning/button; release mouse capture; cursor = mode cursor. If offset non-zero: centre pixel −= offset (clamped to world), convert back to lat/lon, reset offsets, `ApplyLayerTransforms()`, `ScheduleRender(zoom, 0)`. Offsets always reset in `finally`. Errors logged.

**`SchedulePanPrefetch`**: only with tile layers, non-empty template, visible active image layer; trigger when pointer moved ≥ 0.75 tile (256 × 0.75 px) since last prefetch and ≥ 140 ms elapsed; resets throttle; `ScheduleRender(zoom, 0)`.

**`MapViewport_SizeChanged`**: `ApplyLayerTransforms()`; if loaded with tile layers and visible image layer: expanding → `ScheduleRender(zoom, 0)`, shrinking → delay 120 ms.

**`MapViewport_LostMouseCapture`**: ends an active reference-image drag (commits).

**`MapCanvas_MouseLeave`**: hides `BrushCursor`.

**Reference-image drag** (`TryBeginReferenceImageDrag`, `UpdateReferenceImageCursor`, `UpdateReferenceImageDrag`, `EndReferenceImageDrag`): only when the selected layer in the layer list is a visible reference image with valid corners. Corners projected via `ReferenceImageGeometry.ToScreenPoints`; corner hit radius 12 px; corner index 0/2 → NWSE cursor, 1/3 → NESW; body move allowed only in Pan mode when the pointer is inside the quad (cursor SizeAll). Drag: corner → set corner to pointer geo, or with Shift scale from the opposite corner; body → translate all corners by pixel delta (longitude wraps modulo world, latitude clamped). Every update validates the quadrilateral, writes `layer.ReferenceCorners`, updates overlays + adorner. End: release capture, restore mode cursor, save settings; if save fails revert corners and overlays.

**`SizeChanged`, transforms, tile render** are renderer/tile specs; the shell only owns the transform math shown in §1.6 order and `SetZoomAndRender`.

### 4.11 OSM commands, revert, notifications, plugins

| Handler | Behaviour |
|---|---|
| `OsmDownload_Click` → `DownloadOsmSelectionAsync` | Modal `OsmDownloadWindow(DownloadOsmBoundsAsync)`. |
| `DownloadOsmBoundsAsync(bounds, progress, ct)` | `ConfirmDiscardChanges(Main.Discard.OsmDownload)`; active account's API base (default OSM API); `OsmApiClient.DownloadMapAsync(apiBaseUrl, bounds, progress, ct)`; progress Importing; write temp `.osm` in `%TEMP%/WPF-OpenStreetmap-Editor` (macOS: `NSTemporaryDirectory()/WOSM`), import via `SpatialDataService.ImportAsync`; `document.Name = Main.OsmDownloadDocumentName` ("OSM download yyyy-MM-dd HHmm"); `ActiveDataLayer.DownloadBounds = bounds`; `SourcePath = null`; `SourceFormat = OsmXml`; `MarkClean(compactOsmHistory: true)`; set `_document` (resets), clear selection/`_selectionBounds`, fit viewport, refresh; always delete temp file. |
| `OsmUpload_Click` → `UploadOsmChangesAsync` | Commit pending modes. No document → info `Main.OsmUpload.NoMap` (title `Main.OsmUpload.Title`). No active account → open `OsmAccountsWindow` and retry; still none → return. No credential → warning `Main.OsmUpload.NoCredential`. `OsmChangeSerializer.Build(doc, 0)`; `TotalCount == 0` → info `Main.OsmUpload.NoChanges`. Modal `OsmUploadWindow(account, preview, rebuildCallback, metadataSetter = SetFeatureOsmMetadataCommand, doc, BetterIdAi)`. If metadata changed: mark dirty, refresh. If not confirmed → return. Then disable window; status `CreatingChangeset`; optional debug toast `DebugStarting`; create changeset; status `UploadingChanges` (count); `OsmChangeUploadCoordinator.UploadAsync(api, baseUrl, credential, changesetId, doc, changes, strategy, chunkSize, CancellationToken.None, createNextChangeset, debugProgressCallback)` (debug progress toast per update); `OsmChangeSerializer.ApplyDiffResult`; `CommandStack.Clear()`; refresh; status + toast `Completed`/`CompletedMultiple`. `OsmApiException`: log; refresh; status `Failed`; toast with status code, optional batch details and server body; if insufficient write permission or 401 → `OsmUploadErrorWindow` with the corresponding message. Other exceptions: log, status `Failed`, error toast. Finally close all created changesets and re-enable window. |
| `OsmRevert_Click` | Active account or run `OsmAccountsWindow` first (still none → return); credential else warning `Main.OsmUpload.NoCredential` (title `Osm.Revert.Title`); modal `OsmRevertWindow(OsmApiClient, account, credential, progress => ShowUploadNotification(msg, isError, 8 s))`; on success: `DocumentStatus` = `UploadWarning ?? Osm.Revert.UploadNotification(revertedId, uploadedId)`; toast same. |
| `ExecuteOsmPluginCommandAsync(commandId)` (Ctrl+Shift+Up/Down) | Payload `{bounds: _selectionBounds, documentName, sourcePath}`; if plugin `org.openstreetmap.transfer` ("OpenStreetMap transfer") is loaded → `ExecuteCommandAsync(pluginId, commandId, payload)` and apply actions; else built-in: `download` → `DownloadOsmSelectionAsync`, `upload` → `UploadOsmChangesAsync`, `accounts` → `OsmAccountsWindow`. |
| `ShowNotificationToast` | §1.9. |
| `PluginCommand_Click`, `PluginToolbarCommand_Click` | `ExecutePluginCommandAsync(pluginId, pluginName, commandId)` → `PluginHost.ExecuteCommandAsync`; apply each returned action; catch → log + MessageBox error (title = plugin name). |
| `ApplyPluginActionAsync(pluginId, pluginName, action)` | `showMessage` → info MessageBox (message, title default plugin name); `openUrl` → only absolute http/https else `Main.PluginHttpOnly`, opens browser; `addImagery` → requires `url` else `Main.PluginAddImageryMissingUrl`, `LoadLayer(type ?? "xyz", url)`; `enableNonTextInputImeGuard` → attach guard (Windows-only; no-op on macOS); `manageOsmAccounts` → `OsmAccountsWindow` modal; `downloadOsm` → download; `uploadOsm` → upload; `openPythonTerminal` → requires `command` else error "openPythonTerminal requires a command.", open `PythonTerminalWindow` non-modal; unknown → `Main.PluginUnsupportedAction`. |
| `LoadMapFromUrl(url)` / `LoadLayer(type, url)` / `LoadSource(source)` (public entry points used by Layers window) | Ignore blank; `LoadLayer` normalises `type:url` (prefix defaults to `xyz`, lower-cased, only when url starts with http(s)); `GetOrCreateCustomSource` finds by exact `Source` or creates `TileSourcePreset { Name = unique(custom base name), Source, MapMaxZoom = MaxZoom, ImageMaxZoom = MaxZoom, IsVisible = true, IsKnownSource = false }`, shows source-safety warning (`TileSourceSafetyService`), adds to `settings.TileSources`, saves, refreshes Imagery menu; `AddImageLayer(source)`. |

### 4.12 Draw, Pen, Building, Magic wand, Quick select handlers

**Draw mode (`MainWindow.VertexEditing.cs`)**

- `HandleDrawClick(position, clickCount)`: `clickCount >= 2` → `FinishDraftLine()` (UI default `SinglePoint`), return. `UpdateDrawHover(position)`; if the snap is on the draft itself: snap `PointIndex == 0` and draft has ≥ 3 points → `FinishDraftLine(ClosedRing)`, else `FinishDraftLine()`; return. Else `TryResolveSnapPoint(snap, position, out point)` (no snap → screen-to-geo; vertex snap → snap point; segment snap → insert a shared vertex into that feature first via `InsertVertexIntoFeature` and return false on failure); if no draft existed, `_draftFirstVertexSnapped = snap != null`; `AddDraftPoint(point)`; `UpdateDrawHover(position)` again.
- `AddDraftPoint`: `EnsureDocument`; `Editor.AddDraftLinePoint(point)`; select the draft feature; if follow viewport → centre on point; refresh.
- `UpdateDrawHover`: projection; pointer geo; snap = own draft endpoint snap (`TryGetDraftEndpointSnap`: checks last vertex then first vertex within 12 px → wins over other snaps) ?? `DrawSnapService.FindSnapTarget(candidates, position, projection, excludedFeature: draft)` (vertex 12 px, segment 8 px); cursor Cross; `UpdateDrawStatus` (hint or segment/bearing/total); clears select-mode hover highlights once on first hover.
- `FinishDraftLine(completion = SinglePoint)` (window): no draft → return; `SinglePoint` + `_draftFirstVertexSnapped` → `Line`; `Editor.FinishDraftLine(completion)`; reset flag; `ClearDrawHover`; select completed feature or clear; refresh.
- `RemoveLastDraftVertex`: removes last point; if none left cancels draft and clears selection; refresh list, hover, vector, UI.

**Pen tool (`MainWindow.PenTool.cs`)**

- `HandlePenMouseDown(pos, clickCount)`: `clickCount >= 2` → `FinishPenPath()`; return. `EnsureDocument`; `UpdatePenHover(pos, leftPressed:false)`; if `_penClosingHover` → `FinishPenPath(closeRing: true)`; return. If `IsOnLastPenAnchor(pos)` (within 12 px of last anchor) → `FinishPenPath()`; return. Resolve snap point (`TryResolveSnapPoint`); if path empty set `_penFirstAnchorSnapped = snap != null`; `_penPath.AddCorner(point)`; `_penDragging = true`; `_penPressPosition = pos`; capture mouse; update preview + UI.
- `UpdatePenHover(pos, leftPressed)`: if dragging with left pressed → if moved ≥ 4 px from press position → `SetLastHandle(pointerGeo)` (smooth anchor; symmetric handles), else handle = anchor; preview. Otherwise snap (or none when closing hover); `_penClosingHover` = path has ≥ 3 anchors and pointer within 12 px of anchor 0; cursor Pen; `Main.Measure.PenHint`; clear select-mode hover if any; preview.
- `EndPenDrag(pos)`: if not dragging return false; stop dragging; release capture; if moved < 4 px → reset last handle to its anchor; `UpdatePenHover(pos, false)`; return true.
- `RemoveLastPenAnchor`: `_penPath.RemoveLast()`; if false return false; end drag if any; refresh hover + UI; true.
- `FinishPenPath(closeRing=false)`: if empty return; snapshot anchors; flatten path (`_penPath.Flatten(tolerance, closeRing)`); reset path. `anchors.Count == 1`: create Point feature unless `_penFirstAnchorSnapped` (then feature = null → draft dropped). Else if `points.Count >= 2`: `isArea = closeRing && points.Distinct().Count() >= 3` → Polygon else LineString with `[points]`; `AddFeatureCommand`; on success select + refresh. Otherwise just refresh UI.
- `GetPenFlattenToleranceMeters`: 1.5 px × metres-per-pixel at centre latitude and current zoom, clamped 0.2 … 25 m.
- Preview: `PenPreview { flattened curve, pending segment to snap/pointer/first anchor, anchors, snap, closing target }`.

**Building tool (`MainWindow.BuildingTool.cs`)**

- `HandleBuildingMouseDown(pos, clickCount)`: `clickCount >= 2` → return (ignore). `EnsureDocument`; `UpdateBuildingHover(pos)`; no first corner → resolve snap point → store, preview; no second corner → resolve snap; edge length must be ≥ 0.01 m (`BuildingRectangleService.MinimumDimensionMeters`) else ignore; store second corner, clear snap, preview; both corners → if pointer geo and `BuildingRectangleService.TryCreateRectangle(first, second, pointer, out rect)` → `CommitBuildingRectangle(rect)`.
- `CommitBuildingRectangle`: feature Polygon with one part, attributes `{ "building": "yes" }`; `ResetBuildingTool`; `AddFeatureCommand`; select feature; refresh list/vector/UI. Failure: just refresh UI.
- `UpdateBuildingHover`: pointer geo; snap target to candidates while no second corner; cursor Cross; `Main.Measure.BuildingHint`; clears select-mode hover.
- `RemoveLastBuildingCorner`: removes second corner, else first; re-run hover; UI refresh; false if none.
- `FinishBuildingRectangle` (Return): if two corners + pointer + rectangle valid → commit; else `ResetBuildingTool`.
- `CancelBuildingRectangle`: reset if anything set; refresh UI.

**Magic wand / quick select (`MainWindow.SelectionTools.cs`)**

- `SelectSimilarAt(pos, extendSelection, contiguous)`: hit test tolerance 10 on rendered features (no doc → return). No seed → clear selection unless extending. `SimilarFeatureSelector.SelectSimilar(seed, document.Features, contiguous)` over the whole layer; extend → union; `SetSelectedFeatures`.
- `BeginQuickSelectStroke(pos, subtract)`: doc required; start stroke; Focus map; capture; apply brush; show brush cursor.
- `UpdateQuickSelectStroke(pos)`: update brush cursor; if stroking, sample along segment at most brush radius/2 spacing; update last point.
- `ApplyQuickSelectBrush(pos)`: `FindNear(candidates, pos, tolerance: radius)`; add (or remove when subtracting) hits to a copy of the selection; if changed → `Selection.Set` + `_selectionRevision++` + `UpdateVectorLayer()` (live map only; panels/grid sync at stroke end).
- `EndQuickSelectStroke(hideBrush)`: hides brush if asked; if not stroking false; stop; release capture; `SetSelectedFeatures(current)` (syncs everything once); true.
- `AdjustQuickSelectBrush(direction)` ±4 px clamped 6–80; refresh cursor.
- `UpdateBrushCursor(pos)`: render `BrushCursor` (ellipse diameter 2r, positioned at pointer − r); hidden unless mode is QuickSelect and (pointer over map or stroking).

### 4.13 Vertex editing, transforms, segment extrude handlers (`MainWindow.VertexEditing.cs` + xaml.cs)

| Handler / method | Behaviour |
|---|---|
| `TryInsertVertexAt(pos)` | Segment snap tolerance 10; must be a segment snap; inserts vertex before the segment's end point (`InsertVertexIntoFeature`); selects the feature; `UpdateMapHover`. |
| `InsertVertexIntoFeature(feature, part, segStart, point)` | Snapshot before; `VertexEditService.InsertVertex`; `SetFeaturePartsCommand`; refresh list/vector/UI. |
| `TryDeleteHoveredVertex()` | Requires `_hoveredVertex`, document, **pointer over the map** (`MapViewport.IsMouseOver`), no active transform. Targets = shared vertex targets on non-point features, grouped per feature; remove in descending part/point order; if any removal would collapse the geometry → info `Main.Vertex.DeleteWouldCollapse`, return true (handled, nothing changed). Single `SetFeaturePartsCommand` for all groups; clear hovered vertex; refresh list, hover, vector, UI. |
| `TryBeginVertexMove(pointer)` | Only in Select mode click path; not while rotation/move/extrude active; finishes draft; hit = `_hoveredVertex` or vertex hit tolerance 16; ensures hit feature selected; captures shared targets & original states; enter `VertexMove`, capture mouse. |
| `UpdateVertexMove` / `CommitVertexMove(force)` / `CancelVertexMove` | §3.8. |
| `TryBeginSelectedFeatureDrag(pos)` | Hit test rendered features (default tolerance 8) at pointer; only starts if hit feature is already selected → `TryBeginFeatureMove(pos)`. |
| `BeginFeatureMove` / `TryBeginFeatureMove(pointer)` | Not while rotation/vertex move/extrude active; finish draft; selected features non-empty; capture original states + followers; start geo; enter `Move`; capture mouse. |
| `UpdateFeatureMove` / `CommitFeatureMove(force)` / `CancelFeatureMove` | §3.8. |
| `BeginFeatureRotation` | Not while move/vertex move/extrude active; finish draft; selection non-empty; centre = `MapEditService.GetGeometryCenter`; focus map; initial pointer angle to centre; snapshots + followers; previous mode recorded; enter `Rotate`; capture mouse. |
| `UpdateFeatureRotation`, `ApplyFeatureRotation`, `CommitFeatureRotation(force)`, `CancelFeatureRotation`, `RestoreFeatureRotation` | §3.8. `RotateSelectedFeaturesByDegrees(deg)`: ensures rotation started, sets `ScreenAngleRadians = −deg × π/180`, applies, force commit. |
| `TryBeginSegmentExtrude(pointer)` | Not while rotation/move/vertex move active; finish draft; segment hit tolerance 14; selects hit feature if needed; consume `_pendingSegmentExtrudeConstraint`; snapshot + hit + start pointer/geo; enter `Extrude`; capture mouse. |
| `UpdateSegmentExtrude`, `ApplySegmentExtrudeConstraint`, `CommitSegmentExtrude(force)`, `CancelSegmentExtrude`, `RestoreSegmentExtrude` | §3.8. |
| `ExtrudeKeyboardSegmentByDecimeters(mode, dm)` | Target segment = hovered segment (tolerance 14) else first segment of first selected feature with ≥ 2 points (`TryGetKeyboardExtrudeSegment`); selects its feature; applies `MapEditService.ExtrudeSegmentByMeters` (X: easting m; Y: northing m at feature-centre latitude; Segment: normal) or `ExtrudeSegmentNormalByMeters`; `SetFeaturePartsCommand`; refresh. |
| `AddInnerSquareToSelectedPolygons(sideDm)` | Selected polygons; `MapEditService.AddInnerSquareRingByMeters(parts, sideMeters)`; `SetFeaturePartsCommand`; refresh; false if none selected or no change. |
| `MoveSelectedFeaturesByDecimeters(eastDm, northDm)` | Starts move if needed; moves by metres using `MapEditService.MovePartsByMeters` at selection-centre latitude; force-commits. |
| `ApplyGeometryEdit` / `ExecuteTransformWithFollowers` / `CaptureFollowerOriginals` / `ApplyFollowerPreview` / `RestoreSnapshots` | §3.8 and §4.7. |
| `SelectFeatureAt(point, extend)` | Hit test rendered features (tolerance 8); none → clear unless extending; extending toggles membership (remove if present, else add); otherwise replace with `[feature]`. |
| `ApplyBoxSelection(rect, extend)` | Ignore < 2 × 2 px; `FindWithin` rendered features; extend appends existing selection; `SetSelectedFeatures`; sets `_selectionBounds` from rect corners; `UpdateDocumentUi`. |
| `ShowSelectionRectangle(rect)` | Position/size `SelectionRectangle`, visible. |
| `UpdateMapHover`, `ClearMapHover`, `GetInteractionCandidates` (`VectorLayer.LastPlan?.Features ?? []`), `GetVertexInteractionCandidates` (selection ∪ visible) | see §3.6 / §3.10. |
| `CaptureFeatureParts(feature)` | Deep copy of parts for snapshots. |

### 4.14 Settings / theme / startup handlers

| Handler | Behaviour |
|---|---|
| `ShowSettings(initialSection)` | Modal `SettingsWindow(_settings, initialSection)`; accept = dialog result true; `settings = win.ResultSettings`. If not accepted and no appearance changes (`HasAppearanceChanges` compares `ThemeId`/`LanguageId`) → return (nothing applied). `EnsureDefaults(settings)`. Save via `_settingsWriter`: on failure revert live theme/language to `_settings` and return. Otherwise adopt `_settings = settings`; rebuild display transform; `ThemeService.ApplyTheme(ThemeId)`; `LocalizationService.Instance.ApplyLanguage(LanguageId)`; tile cache settings (`ApplyTileCacheSettings(forceDiskMaintenance: true)`); `ConfigureAutosaveTimer()`; `RefreshImageryMenu()`; capture active layer; `RefreshLocalizedText()`; `RefreshRenderedLayerFromStack(active layer)`; `UpdateVectorLayer()`. |
| `CreateDisplayTransform(settings)` | From display alignment options; on `InvalidDataException` logs and returns identity. |
| `ApplyTileCacheSettings(forceDiskMaintenance)` | Configure shared tile loader by `TilePerformanceMode`; schedule disk cache maintenance (max bytes, max age from `TileCacheMaxAgeDays` clamped 1…3650). |
| `ThemeComboBox_SelectionChanged` (Settings) | Immediate preview: set `ThemeId`, `ThemeService.ApplyTheme` (apply-live), update details. Cancel keeps theme/language (see `HasAppearanceChanges`). |
| `LanguageComboBox_SelectionChanged` (Settings) | Immediate preview: set `LanguageId`, `L.ApplyLanguage`, reload language list, refresh theme details. |
| `Back_Click` (Settings) | `ResultSettings.ThemeId/LanguageId = working`; `DialogResult = (theme or language changed vs original)`. |
| `Save_Click` (Settings) | Validates all tab fields (sources, projections, tile cache, backup, GPS), copies theme/language/sources/active source back into working settings, `EnsureDefaults`, `ResultSettings = clone`, `DialogResult = true`. |
| Theme actions in Settings | `ImportTheme_Click` (open `.wosm-theme/.zip/.7z`, `ThemeService.ImportTheme`, select+apply), `RemoveTheme_Click` (only `!IsBuiltIn`; confirm `Settings.DeleteThemeConfirm`; delete; fall back to `system`), `NewTheme_Click` (source = current theme; if `system` resolve to light/dark per current system mode; `ThemeEditorWindow(createNew: true, defaultName = Settings.NewThemeName)` → save new user theme), `EditTheme_Click` (built-in → `createNew: true`, defaultName `Settings.ThemeCopyName`; user theme → edit in place), `SaveTheme` (`ThemeCatalog.SaveUserTheme`, reload, apply, select), `LoadThemes` (fills combo, selected or `system`; shows `Settings.InvalidThemeFiles` if errors), `UpdateThemeDetails` (built-in metadata / author+version; description; Edit always enabled; Remove only for user themes). |
| `ThemeEditorWindow.Save_Click` | §5.9. |

---

## 5. Styling: Theme Tokens, Palettes, Control Styles, Sizes

### 5.1 Theme colour tokens (`Controls.xaml` defaults; overridden per theme by `ThemeService`)

| Resource key | theme.json key | Light default | Dark | Used for (main window) |
|---|---|---|---|---|
| `Theme.WindowBrush` | `window` | `#F4F6F8` | `#181A1D` | Window background fallback, settings previews |
| `Theme.WindowBackgroundBrush` | `window` (+ optional background image overlay) | `#F4F6F8` | `#181A1D` | Window background, main content row, settings/theme editor windows, TabControl bg |
| `Theme.SurfaceBrush` | `surface` | `#FFFFFF` | `#22252A` | Panel cards, menu popup, list/text/grid backgrounds, toast background, attribution card, status bar, tooltip popup |
| `Theme.SurfaceAltBrush` | `surfaceAlt` | `#E9EDF2` | `#2D3137` | Default button background, map area background behind canvas, selected-layer options card, combo hover, grid headers, tooltips, tab headers |
| `Theme.TextBrush` | `text` | `#171A1F` | `#F4F6F8` | Primary text, icons, caret, default button foreground, grid cell text |
| `Theme.MutedTextBrush` | `mutedText` | `#5B6470` | `#B4BBC4` | Secondary labels (layer status, mode status, counts, hints, tooltips titles, attribution?) |
| `Theme.BorderBrush` | `border` | `#B8C0CA` | `#59616C` | Panel borders, splitters, separators, button borders, grid lines, scrollbars, toast border (normal = accent instead) |
| `Theme.AccentBrush` | `accent` | `#0067C0` | `#4CC2FF` | Selection rectangle, brush cursor ring, toast border (non-error), focused input border, tab underline, settings preview primary button |
| `Theme.AccentTextBrush` | `accentText` | `#FFFFFF` | `#0B1B24` | Text on accent backgrounds |
| `Theme.SelectionBrush` | `selection` | `#CCE8FF` | `#155778` | Selected list/grid/menu items, **active tool button background**, quick-select brush fill (at 0.4 opacity), text selection highlight |
| `Theme.SelectionTextBrush` | `selectionText` | `#171A1F` | `#FFFFFF` | Text on selection |
| `Theme.MapBackgroundBrush` | `mapBackground` | `#D8DEE6` | `#343A42` | Map viewport background (behind tiles/vector) |
| `Theme.ErrorBrush` | `error` | `#C42B1C` | `#FF99A4` | Error toasts (text + border), error dialogs |
| `Theme.DownloadedAreaBrush` | (fixed) | `#F08A24` | `#F08A24` | Downloaded-area boundary (vector layer; other spec) |
| `Theme.ImageOverlayBrush` / `Theme.ImageOverlayTextBrush` | fixed | `#A0000000` / `#FFFFFF` | same | Image overlay captions |
| `Theme.SeasonalChineseNewYear*Brush` | derived from `baseTheme` | light `#C42B1C`/`#FFFFFF`/`#C42B1C`; dark `#8B1E1E`/`#FFFFFF`/`#FF8A80` | | Seasonal animation layer (other spec) |
| `Theme.FontFamily` | `fontFamily` (default `"Segoe UI"`) | Segoe UI | Segoe UI | Every window's font family |

Additional runtime-generated resources: `Theme.Map.{Area,Line,Point}*` tokens from `mapStyle` (other spec), and `Theme.GpsHeatmapBrush` (settings).

### 5.2 Built-in theme manifests (`Themes/BuiltIn/<id>/theme.json`, `README.md`, `icon.png`)

All three use `"schemaVersion": 1`, `"author": "WOSM"`, `"version": "1.0.0"`, and `"baseTheme"` = `light` for `light`/`system` and `dark` for `dark`.

| Key | `system` | `light` | `dark` |
|---|---|---|---|
| `id` | `system` | `light` | `dark` |
| `name` | 跟随系统 ("Follow system") | 浅色 ("Light") | 深色 ("Dark") |
| `window` | `#F4F6F8` | `#F4F6F8` | `#181A1D` |
| `surface` | `#FFFFFF` | `#FFFFFF` | `#22252A` |
| `surfaceAlt` | `#E9EDF2` | `#E9EDF2` | `#2D3137` |
| `text` | `#171A1F` | `#171A1F` | `#F4F6F8` |
| `mutedText` | `#5B6470` | `#5B6470` | `#B4BBC4` |
| `border` | `#B8C0CA` | `#B8C0CA` | `#59616C` |
| `accent` | `#0067C0` | `#0067C0` | `#4CC2FF` |
| `accentText` | `#FFFFFF` | `#FFFFFF` | `#0B1B24` |
| `selection` | `#CCE8FF` | `#CCE8FF` | `#155778` |
| `selectionText` | `#171A1F` | `#171A1F` | `#FFFFFF` |
| `mapBackground` | `#D8DEE6` | `#D8DEE6` | `#343A42` |
| `error` | `#C42B1C` | `#C42B1C` | `#FF99A4` |

Descriptions (`README.md`): light — "清爽明亮的默认配色，适合日间和光线充足的工作环境。"; dark — "低亮度深色配色，减少暗光环境中的界面眩光，同时保持地图编辑控件的清晰对比。"; system — "自动匹配 Windows 的浅色或深色外观，并在系统启用高对比度时优先使用系统颜色。" (`system` README says "Windows"; on macOS it should follow `NSApp.effectiveAppearance` and "Increase contrast" accessibility setting; update the text).

`system` semantics (`ThemeService.ApplyTheme`): if the active theme id is `system`, choose `dark` when the OS is in dark mode else `light`. If the OS is in high-contrast mode, system colours win over any theme.

### 5.3 Theme package contract (`docs/themes.md`, `ThemeCatalog`)

- Package layout (must be at archive root, no wrapper dir): `theme.json` (required), `icon.png` (square 32–512 px, ≤ 1 MB), `README.md` (UTF-8, non-empty, ≤ 32 KB and ≤ 8,000 chars), optional `assets/…` referenced by `backgroundImage`.
- `theme.json` UTF-8, ≤ 64 KB, unknown properties rejected. Keys: `schemaVersion` (must be 1), `id` (1–64 chars `[a-z0-9.-]`; `system`, `light`, `dark` reserved), `name`, `author`, `version`, `baseTheme` (`light`|`dark`), optional `fontFamily` (1–128 chars, valid font family), optional `backgroundImage` (relative PNG/JPEG), `backgroundImageOpacity` (0–0.35, default 0.18; image ≤ 8 MB, ≤ 4096 px per side, ≤ 8,388,608 pixels; re-encoded as PNG), `colors` (all 12 keys required, opaque `#RRGGBB`; `error` defaults to `#C42B1C` if absent in parser), optional `mapStyle` (area/line/point overrides — other spec).
- **Contrast requirements (4.5:1 minimum)**: `text` vs `window` and `surface`; `mutedText` vs `surface`; `accentText` vs `accent`; `selectionText` vs `selection`. Validation failures are shown as MessageBox (title `Settings.ThemeSaveErrorTitle`).
- Install formats: `.wosm-theme`, `.zip`, `.7z`. Installed under app data `Themes/<theme-id>/`. Never overwrite an existing id. Archive safety: ≤ 64 files, ≤ 20 MB compressed, ≤ 32 MB expanded, no encrypted archives, no executables/scripts/remote resources, paths case-sensitive, no duplicates. High-contrast system colours always win.
- Editing built-in themes creates a copy with `id = custom-<guid>` (UUID without dashes), `version = "1.0"`, `name` default `Settings.NewThemeName` ("My theme") / `Settings.ThemeCopyName` ("{0} (Custom)"). Third-party themes are stored with their own `theme.json` + files.
- `icon.png` is shown at 30 × 30 in the theme combo; `README.md` is shown as description text.

### 5.4 How themes are applied (`ThemeService`)

- `ApplyTheme(id)`: resolve id (case-insensitive, fallback `system`); if OS high contrast → set font family + `SystemColors` mapping (window/surface = WindowBrush, surfaceAlt = ControlBrush, text = WindowTextBrush, muted = GrayTextBrush, border = ActiveBorderBrush, accent/selection/downloadedArea = HighlightBrush, accentText/selectionText = HighlightTextBrush, mapBackground = ControlBrush, error = WindowTextBrush, image overlay = Window/WindowText, windowBackground = WindowBrush) + high-contrast map style; else if id is `system` substitute light/dark by OS mode; set all brush resources + font family + map style + `WindowBackgroundBrush` (solid `window` colour, or a `DrawingBrush` of `window` colour with the background image drawn at `opacity`, `UniformToFill`, falling back to solid on load error); re-apply to every open window.
- `ApplyWindowTheme(window)`: bind `FontFamily` to `Theme.FontFamily`; on Windows also set the DWM dark-titlebar attribute when `baseTheme == dark` and not high contrast. **macOS:** set `window.appearance = NSAppearance(named: .darkAqua / .aqua)` according to `_usesDarkColors` so the title bar and standard controls match; for `system` leave `nil` (follow system).
- `Theme.FontFamily` applies to all windows (including dialogs). Default "Segoe UI" is not present on macOS — map `"Segoe UI"` to the system font (`.systemFont`) and translate any theme-requested Windows-only fonts to a bundled font or system fallback (§6.9).

### 5.5 Control styles (`Themes/Controls.xaml`, implicit styles unless noted)

| Control | Style |
|---|---|
| `Window` | FontFamily `Theme.FontFamily` |
| `Button` | Background `SurfaceAltBrush`, Foreground `TextBrush`, BorderBrush `BorderBrush`, Padding `8,3`, MinHeight 24; standard system button chrome otherwise |
| `TextBox` / `PasswordBox` | Background `SurfaceBrush`, Foreground `TextBrush`, Border `BorderBrush`, Caret `TextBrush`, selection `SelectionBrush`/`SelectionTextBrush` |
| `ComboBox` | Custom template: 1 px border `BorderBrush`, radius 2, min height 26, padding `8,3,30,3`, chevron Path 8 × 4 right margin 10; hover bg `SurfaceAltBrush`; focus or open border `AccentBrush`; open bg `SurfaceAltBrush`; disabled opacity 0.56; popup border 1 px `BorderBrush`, bg `SurfaceBrush`, radius 2, min width = control width, fade animation |
| `ComboBoxItem` | Padding `8,4`; selected/highlighted bg `SelectionBrush`, fg `SelectionTextBrush`; disabled opacity 0.56 |
| `CheckBox`, `RadioButton` | Foreground `TextBrush` (native box/ring otherwise) |
| `ListBox`, `ListView` | Bg `SurfaceBrush`, fg `TextBrush`, border `BorderBrush`; items transparent, selected bg `SelectionBrush`, fg `SelectionTextBrush` |
| Menu (`Menu`, `MenuItem`, `ContextMenu`) | Custom templates: top-level items (`Padding=8,3`, `MinHeight=24`, stretch) with popup; submenu item 4 columns (icon 24, header, gesture auto, arrow 14), padding `8,4`, min height 26, check glyph 10 × 10 path, submenu arrow 5 × 8; highlighted/open bg `SelectionBrush`, fg `SelectionTextBrush`; disabled opacity 0.56; separator 1 px `BorderBrush` margin `8,3`; menu popup bg `SurfaceBrush`, 1 px `BorderBrush`, max height = work area height (`ScrollViewer`) |
| `ToolTip` | Bg `SurfaceAltBrush`, fg `TextBrush`, border `BorderBrush` |
| `Hyperlink` | Foreground `TextBrush` |
| `TabControl` / `TabItem` | Bg `WindowBackgroundBrush` / `SurfaceAltBrush`; TabItem padding `12,5`, border `1,1,1,0`; selected bg `SurfaceBrush` + border `AccentBrush`; hover border `AccentBrush`; disabled opacity 0.55 |
| `DataGrid` | Bg `SurfaceBrush`, fg `TextBrush`, border `BorderBrush`, horizontal grid lines `BorderBrush`; headers bg `SurfaceAltBrush`, border `BorderBrush`; cells selected bg `SelectionBrush`, fg `SelectionTextBrush` |
| `ScrollBar` | (system default; not restyled) |
| Disabled general | opacity 0.55–0.56 on template triggers |

### 5.6 Sizes, fonts, spacing (main window)

| Element | Size |
|---|---|
| Window | 1920 × 1080 initial, capped at 80% work area |
| Menu row | min height 30, padding `2,1`; top-level items padding `8,3`, min height 24; submenu items padding `8,4`, min height 26 |
| Toolbar row | min height 44, margin `6,4,6,6` |
| Toolbar buttons | 34 × 34, margin 2, icon 18; separator 1 × 24, margin `6,0` |
| Left rail | width 60, margin 4; buttons 44 × 44, margin 2, icon 21 |
| Zoom row | margin 6; zoom box width 48; +/- buttons 28 × 22 |
| Map viewport border | margin 6, 1 px border; attribution card margin 6, padding `5,2`, text 12 |
| Right panel | width 380 default (280–640), outer margin 6, splitters 6 px, row 2 min height 170 |
| Layer item | row padding `4,3`, grip col 18 (icon 15), visibility button min width 44 padding `6,1`, kind label max width 80 |
| Panel headers | margin `8,6,8,4` (layers) / `8,6,8,4` (features), title SemiBold |
| Inputs in panels | height 26 (search boxes, preset search); AI description height 64; AI list max height 180; history list max height 130; clear-search button 26 × 26 (icon 14); search icon 16 |
| Status bar | min height 28, padding `8,3`; gaps via `Margin=12,0`; toggle button 26 × 22 (icon 15) |
| Notification toast | max 620 × 160, padding `12,8,12,8`, margin bottom 8, inner scroll max height 140 |
| Fonts | window default = theme font (Windows 12 px Segoe UI); explicit 10 (opacity scale), 11 (preset short label, settings secondary), 12 (attribution), 15 (theme editor heading), 16 (settings section heading), 20 (preview title); Consolas for `PresetSummaryTextBlock` and AI `ProposedText` (macOS: monospaced system font) |

### 5.7 Icon inventory (Lucide via MahApps.Metro.IconPacks)

All icons are Lucide. Names used in this window:

- **Toolbar**: `FolderOpen`, `Save`, `Undo2`, `Redo2`, `Search`, `Tags`, `GitFork`, `Trash2`, `Square`, `Circle`, `Spline`, `AlignHorizontalDistributeCenter`, `FlipHorizontal`, `CirclePlus`, `Download`, `Upload`.
- **Tool rail**: `Hand`, `MousePointer2`, `LassoSelect`, `PenLine`, `PenTool`, `Building2`, `WandSparkles`, `Paintbrush`, `MapPinPlus`, `EyeOff`, `Spline`, `Undo2`.
- **Panels / dialogs**: `GripVertical` (15), `Search` (16), `X` (14), `PanelRight` (15), `Trash2` (13 in tag editor).
- **Dynamic**: plugin toolbar (`Toolbar.Icon` parsed as Lucide kind; fallback `Puzzle`); preset toolbar via `PresetIconCatalog.Resolve` (keyword → Lucide kind, e.g. ship/boat→`Ship`, sport→`Trophy`, wind→`Wind`, lighthouse→`Lamp`, water tower→`TowerControl`, factory→`Factory`, power→`Zap`, emergency→`Siren`, medical→`HeartPulse`, recycling→`Recycle`, drinking water→`Droplets`, information→`Info`, viewpoint→`Binoculars`, campsite→`TentTree`, bench→`Armchair`, playground→`Play`, road/highway→`Route`, bicycle→`Bike`, footway/path→`Footprints`, building→`Building2`, address→`Mail`, place→`MapPin`, water→`Waves`, forest/wood/park→`TreePine`, shop→`ShoppingBag`, restaurant/food→`Utensils`, school→`GraduationCap`, …); fallback = first 3 characters of the preset label.
- **Menu icons**: none.
- Theme metadata icons (`Themes/BuiltIn/*/icon.png`) are PNG thumbnails, not Lucide.

### 5.8 Settings → Appearance section (`SettingsWindow`)

Window: title `Settings.Title`, 860 × 660 (min 740 × 560), centered on owner, bg `WindowBackgroundBrush`. `TabControl` tabs: `Appearance` (`Settings.Appearance`, default or when opened from Tools ▸ Settings), `Data`, `GpsPoints`, `Sources` (`Settings.Sources` — opened by Imagery options / Layers Settings). On macOS a Settings window should use `NSTabView`/`NSToolbar`-style tabs or a toolbar-selected pane; keep the four sections and the `initialSection` parameter.

Appearance tab layout (two columns 110 / *):

1. Heading "Theme" (`Settings.Theme`, 16 SemiBold).
2. "App theme" (`Settings.InterfaceTheme`) → `ThemeComboBox` (width 390, left): each item is a 350-wide row with 30 × 30 theme `icon.png`, name (SemiBold) and "Author: {author}" (`Settings.AuthorLabel`, 11 pt muted). Changing selection applies the theme immediately (`ThemeService.ApplyTheme`).
3. Button row: `New theme` (`Settings.NewTheme`), `Edit theme` (`Settings.EditTheme`), `Import theme...` (`Settings.ImportTheme`), `Remove theme` (`Settings.RemoveTheme`, disabled for built-in themes).
4. Metadata text (`Settings.BuiltInThemeMetadata` "Built-in WOSM theme    Version: {0}" for built-ins; `Settings.ThemeMetadata` "Author: {0}    Version: {1}" for user themes), muted.
5. Description scroll area (`MaxHeight=84`) showing the theme `README.md` text.
6. "App language" (`Settings.InterfaceLanguage`) → `LanguageComboBox` (width 390; items: system, English, Simplified Chinese, Traditional Chinese, Japanese, German, Russian — from `Language.*` keys; `DisplayMemberPath=DisplayName`, `SelectedValuePath=Id`). Changing applies immediately (`LocalizationService.ApplyLanguage`).
7. Theme errors text (`Settings.InvalidThemeFiles` "Found {0} invalid theme files: {1}", first 3 joined by "; "), collapsed when none.
8. Live preview card (border `BorderBrush` 1 px, margin-top 14, padding 16): "WOSM" (20 SemiBold), "OpenStreetMap Editor" (muted), `Primary action` button tinted with `AccentBrush`/`AccentTextBrush`, `Secondary action` default button.
9. Footer row (right-aligned, `Margin=0,10,0,0`): `Settings.Back` "Back" (width 88, `Back_Click`) and `Common.Save` "Save" (width 88, `IsDefault=True`, `Save_Click`). There is no separate Cancel; closing via Back keeps live-applied theme/language only if they differ from the originals (that is what makes the main window treat them as changed).

Opening Settings from the main window (`ShowSettings`) keeps theme/language changes **even if the dialog is cancelled** (only when `HasAppearanceChanges`), whereas other tabs are applied only on Save. On Save failure the old theme/language are re-applied.

### 5.9 Theme editor (`ThemeEditorWindow`)

- Window: title `Settings.ThemeEditorTitle` "Theme editor", 680 × 720 (min 560 × 520), centered on owner, bg `WindowBackgroundBrush`.
- Form rows (label column 150): Name (`Settings.ThemeName`) → `NameTextBox`; Author (`Settings.ThemeAuthor`) → `AuthorTextBox`; Base appearance (`Settings.ThemeBase`) → `BaseThemeComboBox` (`Light`/`Dark` with tags `light`/`dark`); Font family (`Settings.ThemeFontFamily`) → editable `FontFamilyComboBox` populated with system fonts (on macOS: `NSFontManager.shared.availableFontFamilies`, plus the app's bundled fonts).
- Section "Interface colors" (`Settings.ThemeColors`, 15 SemiBold), hint `Settings.ThemeColorFormat` ("Enter colors as #RRGGBB. Text contrast is checked before saving.").
- 12 colour rows in this order, each: localised label, text box for `#RRGGBB`, 32 × 24 swatch button that opens the colour picker popup anchored under it. Keys/labels: `window` Window, `surface` Surface, `surfaceAlt` Alternate surface, `text` Text, `mutedText` Secondary text, `border` Border, `accent` Accent, `accentText` Accent text, `selection` Selection, `selectionText` Selection text, `mapBackground` Map background, `error` Error.
- Colour picker popup (`Popup`, 260 wide, bg `SurfaceBrush`, border `BorderBrush`, radius 4, padding 10, closes on outside click): 30-high preview; hue bar (22 high, horizontal rainbow gradient red→yellow→green→cyan→blue→magenta→red, drag to set hue 0–360); shade bar (22 high, white→hue→black, drag 0–1; ≤0.5 blends white→hue, >0.5 blends hue→black); R/G/B sliders 0–255 (snap to tick) with value labels; editing the hex text box or sliders updates all controls. All colours are opaque RGB (no alpha).
- Footer: Cancel (`Settings.ThemeCancel`, `IsCancel=True`, min width 90) and Save (`Settings.ThemeSave`, `IsDefault=True`, min width 90).
- Save: build `ThemeDefinition` (new id `custom-<guid>` when creating; keep id/version/backgroundImage/mapStyle/icon/description/sourcePath as applicable; font family from combo); validate with `ThemeCatalog.ValidateUserTheme` (invalid → MessageBox warning title `Settings.ThemeSaveErrorTitle`); set `ResultTheme`; `DialogResult = true`.
- Live labels refresh when the language changes while the dialog is open.

---

## 6. Port Notes (AppKit on macOS 10.13 High Sierra)

### 6.1 Hard constraints for 10.13

- **No SwiftUI** (10.15+), **no Combine** (10.14+), **no `async`/`await`** (Swift 5.5 runtime concurrency back-deploy is not available without shipping newer runtime; also the project requires the app to run on 10.13 with its bundled Swift runtime). Use GCD (`DispatchQueue`, `DispatchSourceTimer`, `DispatchGroup`), `URLSession` completion handlers, `OperationQueue`, `NSLock`/serial queues, and delegate/closure callbacks.
- **No SF Symbols** (`NSImage(systemSymbolName:)` is 11.0+). Bundle icons as PDF/SVG vector assets (§6.6).
- Avoid APIs introduced after 10.13: `NSColor.controlAccentColor` (10.14), `NSAppearance.Name.darkAqua` is fine (10.14? — dark mode was introduced in 10.14; on 10.13 there is no system dark appearance, so `system` theme resolves to light and setting `NSAppearance(named: .darkAqua)` is guarded by `if #available(macOS 10.14, *)`), `NSVisualEffectView` material `.underWindowBackground` is 10.14+, `NSTableView.style` (11.0), `NSControl.imageHugsTitle` (10.14?), `NSImage.SymbolConfiguration` (11.0). `NSColor` with sRGB initialiser is available (10.7+). `NSWindow.titlebarAppearsTransparent` is 10.10+. `NSWindow.toolbarStyle` is 11.0+ (don't use; the design does not use a system toolbar anyway).
- `NSUserNotification`/`NSUserNotificationCenter` works on 10.8–10.13 (deprecated 10.14; use `if #available(10.14, *)` `UNUserNotificationCenter` only if the app signs/entitlements allow, or simply rely on the in-window toast stack which is the primary fallback in the source).
- Keep the Swift runtime embedded (`ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES` is default for apps; verify with `otool -L` and on a 10.13 VM) — the app is already targeting 10.13 so this is a build-setting checklist item.
- Swift language level: use `@objc`/`@objc dynamic` and KVO where needed; avoid property wrappers that need newer runtime (they are pure Swift, OK). Avoid `Result`-builder heavy generics only if binary-size matters.

### 6.2 Application, main menu and action routing

- Use `NSApplication.shared`, `@main`-equivalent `main.swift` → `NSApplication.shared`, `AppDelegate`, `NSApp.setActivationPolicy(.regular)`, `NSApp.run()` (already in `Sources/WOSMApp/`).
- Build `NSApp.mainMenu` programmatically (`NSMenu` → `NSMenuItem` with `submenu`). Map §1.3 one-to-one. Standard macOS layout: **Application menu** (About, Preferences… ⌘,, Hide, Quit), **File**, **Edit**, **View**, **Selection**, **Presets**, **Imagery**, **Tools**, **Window**, **Help**. The WPF "Edit" menu is a *domain* Edit menu (Undo/Redo/Copy/Paste are app-level actions, not text-editor actions), so put it in the main menu after File; keep the standard text-editing items available through the responder chain for text fields.
- Menu item validation: implement `NSMenuItemValidation`/`validateMenuItem(_:)` for dynamic enablement: Imagery source items (enabled iff `TileSourceDefinition.IsSupported`), plugin items, and any items you wish to disable when selection is empty. The source keeps most items enabled and lets handlers no-op; preserve that as default, with the exceptions listed in §4.
- Key equivalents: assign `keyEquivalent` and `keyEquivalentModifierMask` from §2.2 with `.command` replacing Ctrl, `.shift` for Shift, `.option` for Alt. Set `keyEquivalent` to the lower-case character for letters (e.g. `"o"`, mask `[.command]`); for `Shift+W` use `"w"` + `[.shift]` (do **not** include `.command`); for `Ctrl+Shift+Down` use `NSDownArrowFunctionKey` + `[.command, .shift]`.
- Actions: `@objc func` actions on the window controller/AppDelegate, connected via target/action. Route through a single `MainWindowController` (the Swift counterpart of the partial `MainWindow`), or split into extensions per area (File, Edit, Tools, Presets, Canvas) mirroring the partial classes.
- **PreviewKeyDown parity**: AppKit has no tunnelling key handler. Use one of:
  1. `NSWindow` subclass overriding `sendEvent(_:)` and intercepting `.keyDown` before dispatch to `firstResponder`; or
  2. `NSEvent.addLocalMonitorForEvents(matching: .keyDown)` installed on window show, returning `nil` when handled.
  Then re-run the §2.1 pipeline: (a) handle always-on shortcuts, (b) if `firstResponder` is an `NSTextView`/`NSTextField` field editor and not a command → let it pass, (c) if first responder is inside the tag editor and modifiers != command → let it pass, (d) shortcut table, (e) command entry + plain keys. **Menu key equivalents fire before `keyDown` delivery to the window**; to keep the exact WPF ordering (e.g. Ctrl+F must work while typing, plain `H` must not fire while typing) do *not* bind plain-letter menu equivalents; put only modifier shortcuts on `NSMenuItem` and keep plain letters, Escape/Return/Backspace, `[`/`]`, `` ` `` and command-entry in the key monitor. The `Delete` key differs: WPF `Key.Delete` (forward delete) vs `Key.Back` (Backspace); on Mac the main `delete` key (keyCode 51) is Backspace and `Fn+Delete` (117) is forward delete. Bind **both** 51 (when no command entry / not in a text field; i.e. behaves like WPF Backspace/Delete in canvas) and 117 to "delete" semantics: first Backspace-specific draft/pen/building cancellation, then Delete (vertex / features). Document this deviation.
- Plain tool shortcuts (`S`, `V`, `B`, `W`, `A`, `R`, `M`, `E`, `Q`, `P`, `C`, `J`, `O`, `L`, `H`, `F1`) are not menu key equivalents; implement them in the key monitor so they only fire when the map/window is the first responder (not while editing text).

### 6.3 Window

- `NSWindow` with style mask `[.titled, .closable, .miniaturizable, .resizable]`, `title = "WOSM"` (AppInfo.name; the WPF title is "WPF OpenStreetmap Editor" — decide with product; `App.Title` key exists), `contentRect` 1920 × 1080 default (clamped by the startup service to 80% of `NSScreen.main.visibleFrame`, centred), `isReleasedWhenClosed = false`, `delegate = self`.
- `applicationShouldTerminateAfterLastWindowClosed` — source closes the app when main window closes (`App.xaml.cs` ShutdownMode default `OnLastWindowClose`); keep `true`.
- Startup args: inspect `ProcessInfo.processInfo.arguments` for the same full-screen/maximized list; persist `wasZoomed` in `window_state.json` in `~/Library/Application Support/WOSM/` (or matching `AppPaths` in `WOSMCore`). On macOS, "maximized" = `window.zoom(nil)` (with `window.isZoomed` read-back); no need for true full screen unless you want `toggleFullScreen`.
- 10.13 has no system dark mode: `effectiveAppearance` is aqua; `window.appearance` stays `nil` for `system`; a dark theme sets `NSAppearance(named: .darkAqua)` (10.14+ only; on 10.13 render custom chrome with theme colours and accept the standard aqua title bar).
- Window close: implement `windowShouldClose(_:)` → `confirmDiscardChanges("Main.Discard.Exit")`, store layout, save settings, save window state. **Important:** the WPF source's only options are discard/keep-editing; consider adding "Save" as a macOS HIG nicety, but flag it as a deviation.
- `Window.Menu` items → standard `NSMenu` "Window" with `NSApp.windowsMenu = windowMenu` for window list; "Toggle workspace panels" can be added to the View menu and Window menu.
- VoiceOver: `DocumentStatusTextBlock` live region → set `NSAccessibility.post(element:notification:.announcementRequested)` (10.9+) on status changes when the text changes (only for the polite status bar text).

### 6.4 Layout views

Root layout is easiest as a vertical `NSStackView` or manual Auto Layout in a root `NSView`:

| WPF element | AppKit replacement |
|---|---|
| Root grid rows | `NSStackView` (vertical, edge-to-edge) with menu as `NSApp.mainMenu` (not in window), toolbar row, main split, status bar; or Auto Layout constraints |
| Top toolbar row + notification stack overlay | Plain `NSView` toolbar strip with `NSStackView` of 34×34 `NSButton`s (borderless, image-only, `toolTip`), separator views (1 px `NSBox`/layer with `border` colour). Not `NSToolbar`: the design is an in-window strip with custom height (44) and plugin/preset extras; an `NSToolbar` would fight the custom look. The notification stack is a bottom-right pinned `NSStackView` (`max width 620`) in the main area, layered above with `wantsLayer`. |
| Left tool rail | Vertical `NSStackView` of 44×44 borderless `NSButton`s, 60 pt wide; active state = layer background `Theme.SelectionBrush` + `isBordered=false`, `image` template-tinted to `Theme.TextBrush`. |
| Map area | Container `NSView` with a top bar (`NSStackView`: "Zoom:" label, read-only centred `NSTextField` width 48, two 28×22 `NSButton`s) and the canvas `NSView` below (inset 6, 1 px border layer). |
| Right panel + vertical splitter | `NSSplitViewController`/`NSSplitView` with `isVertical = true`, holding the map area and a right pane container; divider ~6 pt (`dividerStyle = .thin` or custom thickness 6 layer); enforce min/max of 280–640 pt by `splitView(_:constrainMinCoordinate:ofSubviewAt:)` / `constrainMaxCoordinate`. Persist the panel width and collapsed state (`isCollapsed`) via `NSSplitViewItem.isCollapsed` (10.11+) and save on window close. Toggling the right panel = `splitViewItem.animator().isCollapsed = !isCollapsed` (or set width 0 + hidden, as the source does). When collapsed, the status bar's panel toggle re-shows it. |
| Right panel rows (layers / tag editor / features) | A vertical `NSSplitView` (`isVertical = false`, `dividerStyle = .thin`) with three subviews; initial proportions 3 : 4 : 3 with the middle min height 170. Inside each: Auto Layout stack. |
| Layers list | `NSTableView` (view-based, single column, row view with grip image view, radio `NSButton(radioButtonWithTitle:)` or custom radio, visibility toggle `NSButton` with text "Hide"/"Show", name `NSTextField`, kind label) inside `NSScrollView`; no header. Drag-and-drop reorder: `NSTableView` native drag/drop (`pasteboardWriterForRow`, `validateDrop`, `acceptDrop`) using the same insertion rule (above/below midpoint) and updating `settings.ImageLayers`. Selection change = `tableViewSelectionDidChange` → `updateSelectedLayerDetails()`. Radio group: bind `isPrimary`; handle click via button action. |
| Layer opacity slider | `NSSlider` (0…100, continuous, `isContinuous = true` for live updates; tick marks optional) + value label, plus small "0% / 50% / 100%" labels (10 pt). Debounce raster refresh 160 ms via `DispatchWorkItem` cancellable. |
| Feature grid | `NSTableView` view-based, 3 columns (Type 80, ID flexible, Hidden checkbox 54; `usesAlternatingRowBackgroundColors = false`, horizontal grid lines via row view/`gridStyleMask = .solidHorizontalGridLineMask`), `allowsMultipleSelection = true`, virtualised natively by `NSTableView`; header cells styled `SurfaceAlt`. Row model = `MapFeature`. Selection sync: guard flag `isUpdatingFeatureSelection`; on selection change call `setSelectedFeatures(selected, updateGrid: false)`; on model refresh reload data and re-select up to 100 visible selected rows, then `scrollRowToVisible`. `Hidden` column = disabled checkbox (`isEnabled=false`). |
| Command history list | `NSTableView` (or `NSOutlineView`) inside `NSScrollView` with row views = non-interactive checkbox (`isEnabled=false`) + description; max height 130; "Restore selected state" button. |
| Expanders | `NSDisclosureTriangle` + hidden container (or `NSBox`/custom) — WPF `Expander` header style. Default collapsed for Presets, AI assistant, History. Presets expander hidden unless selection non-empty; AI expander hidden unless exactly one selected. |
| Tag editor panel | Own spec. It contains an editable `NSTableView` (2 editable columns Key/Value + delete button column) — use `NSTableView` with view-based cells and field editors; `NSTextField` via `NSTextFieldCell` (`isEditable = true`, `edit` on click; commit on end editing) plus auto-complete (from `AutoCompleteTextBox`, own spec); "Add tag" row of two `NSTextField`s + Add button; memberships list. Keep `isEditing`/first-responder detection so the main window key monitor can skip plain keys while any field editor in this panel is first responder (check `window.firstResponder` is `NSTextView` whose delegate is a field in the panel, or a flag set on `controlTextDidBeginEditing`). |
| Feature search box / preset search / AI text view | `NSSearchField` (with built-in clear button; replicate "clear + collapse" on Escape by overriding `cancelOperation(_:)` or using `control(_:textView:doCommandBy:)` with `cancelOperation` selector) or `NSTextField` + custom clear button; AI description = `NSTextView` inside `NSScrollView` (height 64, no rich text) while editing; suggestions list = `NSTableView` inside `NSScrollView` (max height 180) with checkbox rows. |
| Status bar | Horizontal `NSStackView` in a 28 pt bar with top 1 px border, `SurfaceBrush`; labels as `NSTextField(labelWithString:)` with `lineBreakMode = .byTruncatingTail`, `textColor` muted; count label `#N`. Toggle button 26×22 at trailing. |
| Attribution card | Bottom-right overlay `NSView` with rounded layer/border; `NSTextField` (wrapping, attributed string with `NSLinkAttributeName` for http(s) URLs; handle link clicks via `NSTextView` delegate `textView(_:clickedOnLink:at:)` or an `NSAttributedString` with `NSLinkAttributeName` inside a selectable, non-editable `NSTextView`). Max width = viewport width; hidden when no attributions. |
| Splitters inside right panel | `NSSplitView` handles; avoid `GridSplitter`-style custom drag. |
| Tooltips | `view.toolTip = NSLocalizedString(key)`; also set `accessibilityLabel`/`accessibilityHelp` on buttons to mirror `AutomationProperties.Name`. |

### 6.5 Map canvas (custom `NSView`)

- Subclass `NSView` (`MapCanvasView`), `override var isFlipped: Bool { true }` so y grows downward like WPF. `acceptsFirstResponder = true`, `wantsLayer = true` (layer-backed; fine on 10.13), `layerContentsRedrawPolicy = .onSetNeedsDisplay`.
- Mouse events: `mouseDown`, `mouseDragged`, `mouseUp`, `rightMouseDown`, `rightMouseDragged`, `rightMouseUp`, `scrollWheel`, `mouseMoved` (needs `NSTrackingArea` with `.mouseMoved`, `.mouseEnteredAndExited`, `.activeInKeyWindow`, `.inVisibleRect`), `mouseExited`, `viewDidEndLiveResize`/`setFrameSize`. Convert `event.locationInWindow` with `convert(_:from: nil)`. Double-click: `event.clickCount == 2` on `mouseDown`. Modifier flags: `.shift`, `.option`, `.command`. Right-click drag: `rightMouseDown`/`rightMouseDragged`/`rightMouseUp` (no context menu on canvas).
- Mouse capture: AppKit keeps delivering drag/up events to the view that received `mouseDown`/`rightMouseDown` automatically; you don't need explicit capture. Track session state flags the way the source does (`isPanning`, `draggingReferenceImage`, pen drag, quick-select stroke). For "lost capture" semantics, release sessions in `mouseUp`/`rightMouseUp`/`resignFirstResponder`/window resign key.
- Cursor: override `resetCursorRects()`/`addCursorRect(_:cursor:)`, or set `NSCursor.arrow`, `openHand`, `closedHand`/`pointingHand`, `crosshair`, `resizeLeftRight`/`resizeUpDown`, `iBeam`. WPF `Cursors.SizeNWSE`/`SizeNESW` → `NSCursor.resizeUpLeftDownRight`? (AppKit has diagonal resize cursors only as private/system ones; use `NSCursor.resizeLeftRight`/`resizeUpDown` or a custom cursor image; simplest: `NSCursor.crosshair`/`openHand` and a bundled diagonal cursor image for corners). `Cursors.Pen` → `NSCursor.crosshair` or custom pen cursor image.
- Coordinate math: keep the source's formulas verbatim (they are pixel-centred, y-down, Web-Mercator tile pixels at zoom):
  - screen point = `(viewportW/2 + pixelX(centerLat,centerLon,zoom) − pixelX(point) + panOffsetX, viewportH/2 + ... )`; screen→geo inverse.
  - Pan commit: `newPixel = clamp(oldPixel − panOffset, 0, worldSize)` then back to lat/lon.
  - Zoom anchored at pointer: derive new centre from old centre + offset scaled by 2^(z−oldZoom) − offset, clamped to world.
  - Tile layer transform: `scale = 2^(zoom − layer.zoom)`, offset = viewport centre − scaled layer viewport centre + scaled (layer centre pixel − target centre pixel) + pan offset; snapped to device pixel (`round(offset * scale) / scale`).
  Use `CGFloat`/`Double` consistently; WPF `Point`/`Rect` are `CGPoint`/`CGRect`.
- Rendering: the cleanest 10.13-friendly structure is a stack of layer subviews/`CALayer`s matching the XAML child order (§1.6):
  1. `tileHostView` (content layer) containing one `CALayer`/`NSView` per raster tile layer; each tile layer draws its tiles (nearest-neighbour via `layer.magnificationFilter = .nearest` or `NSGraphicsContext.current?.imageInterpolation = .none`) and is transformed by `CATransform3DMakeAffineTransform(scale+translate)` or `view.layer.setAffineTransform`. Keep fallback/active/staging layer bookkeeping as in the source. (Tile decode/network is another spec; hand the canvas a "render result" object.)
  2. reference image overlay view (draw quads with `NSImage` clips or `CGContext` affine transform; opacity per layer).
  3. vector layer view (custom drawing; `layerContentsRedrawPolicy = .onSetNeedsDisplay`).
  4–6. preview views (draw line + snap marker, Bézier path + handles, building rectangle).
  7. reference-image adorner view (4 corner handles).
  8. interaction overlay: selection rectangle (fill `accent` at low alpha or just 1 px stroke per source) and brush cursor ring (1.5 px stroke accent, fill selection 0.4). Draw in the canvas's `draw(_:)` or a child overlay view.
  9. attribution card subview pinned bottom-right.
  Simpler alternative: one `NSView` that draws all layers back-to-front in `draw(_:)` with `CGContext`; still keep tile layers as `CGImage` caches so zooming old content is cheap. Either way maintain the same z-order.
- All mouse/keyboard `Point` math uses top-left origin (flipped view) — do **not** mix in unflipped coordinates when converting `NSEvent.locationInWindow` inside a flipped view (`convert(_:from:nil)` already handles the flip).
- `scrollWheel`: `event.scrollingDeltaY` > 0 → zoom in, else zoom out (the source uses wheel delta sign, no momentum handling); debounce tile rendering 180 ms with a cancellable `DispatchWorkItem`. Optionally treat trackpad pinch (`magnify(with:)`) as zoom too (not in source; optional enhancement).
- Cursor/labels: layer names etc. are drawn by the vector renderer (other spec). The canvas view should expose `viewportSize` fallback 1024×768 when bounds are zero (source does this everywhere: `actualWidth > 0 ? actualWidth : 1024`).
- Pixel snapping: round tile transforms to device pixels (`SnapToDevicePixel`); set `layer.isOpaque = false` for overlays.

### 6.6 Icons (no SF Symbols)

- Bundle the **Lucide** icons used (§5.7) as PDF (preferred: single-scale vector, template-rendered with `NSImage.SymbolConfiguration` not required) or SVG converted to PDF. Load with `NSImage(named:)` from `Resources/Assets/Icons/lucide/<Name>.pdf` (or `.imageset`). Mark template images with `image.isTemplate = true` and set `button.contentTintColor = themeTextColor` (available 10.14; use `image = image.tinted(...)` or `NSImage` template + `button.isBordered=false` with `attributedTitle`/custom drawing on 10.13 — a reliable 10.13 approach: `button.image = templateImage`, `button.contentTintColor` **is 10.14+**, so instead tint via `NSImage` copy with `lockFocus` + `sourceAtop` fill of `Theme.TextBrush`, or use `NSButton.imagePosition` and draw the icon in a small custom `NSButton` subclass).
- Sizes: 18 (toolbar/plugin/preset), 21 (tool rail), 15–16 (small), 13–14 (inline). At @1x/@2x the PDF scales crisply; set `image.size` explicitly.
- Preset icon resolution: port `PresetIconCatalog.Resolve` mapping table (keyword substring → Lucide name). Unknown icon → first 3 characters of label drawn as an 11 pt centered label; plugin icon unknown → `Puzzle`.
- Theme icons (`icon.png`) load via `NSImage(contentsOf:)` and display at 30×30 (maintain aspect, high quality).
- Fallback if a PDF is missing: draw a simple glyph with `NSBezierPath` (e.g. a rounded square) in `draw(_:)`; log once.

### 6.7 Menus and shortcuts on macOS

- Mapping (§2.2): Ctrl → ⌘; Shift stays Shift; Alt → ⌥. Do not expose "Ctrl+…" text in menus — macOS shows the glyphs automatically. Update tooltip strings that embed "(Ctrl+S)" etc. (e.g. `Main.Tooltip.SaveMap` = "Save map (Ctrl+S)", `Main.Tooltip.Select` = "Select features (S)"): add macOS-specific strings or strip the "(Ctrl+…)" part in the macOS localization file.
- Standard macOS expectations to honour (deviations from the Windows menu tree are acceptable and encouraged here):
  - Application menu: About WOSM, Preferences… (⌘, opens Tools ▸ Settings / Appearance), Services, Hide, Quit (⌘Q).
  - File: keep the WPF File items; move "Save"/"Save as…" to standard names, keep shortcuts; optionally "Close" (⌘W).
  - Edit: the WPF Edit menu is domain editing; keep the items and shortcuts exactly as in §1.3/§2.2 (⌘C/⌘V/⌘Z/⌘Y/⇧⌘V/⌘D/⌘T/⌘F). Standard text-field editing commands still work via the responder chain inside text views.
  - `Ctrl+N` = Layers is surprising on macOS (⌘N is conventionally New). Keep `⌘N` → Layers for parity or remap to `⌘L` and add `⌘N` → New. **Pick one and document it**; the source has no shortcut for New.
  - Help: `⌘?` (⌘⇧/) is the macOS Help convention; additionally bind F1 as in the source.
  - `Insert` key does not exist: expose "Add node at map center" as a menu item (e.g. Tools or Edit) and optionally ⌘I.
  - `Del`/`Backspace`: see §6.2.
  - `Ctrl+Shift+Down/Up` → `⇧⌘↓`/`⇧⌘↑`; these may conflict with text navigation only inside text fields (menu key equivalents fire first). Keep them on the menu items.
  - `Ctrl+E`, `Ctrl+Alt+D` have no menu items in the source; add them to the File menu as "Export GPX…" (⌘E) and "Export to parent folder…" (⌥⌘D) on macOS so they are discoverable.
  - `Shift+F`, `Shift+W`, `Shift+B`, `Shift+M`, `Shift+O`, `` ` `` are plain-key shortcuts; do not put them on menu items (no Shift-only key equivalents on macOS menus). Mention them in Help/tooltips.
  - Disable automatic window tabbing (`NSWindow.allowsAutomaticWindowTabbing = false`, 10.12+) so `⌘T` (Edit tags) is not stolen; or accept that macOS "Show Tab Bar" uses ⇧⌘T. Also `NSWindow.tabbingMode = .disallowed` (10.12+).
  - Menu items that are checkable: "Draw boundaries of downloaded data" → `state = .on/.off`, `toggleShowDownloadedArea`. Menu item titles: localise from `en.json`; `Main.Menu.Help` includes "(_H)" — strip the Win32 access-key marker on macOS.
  - Dynamic menus: Imagery submenu rebuild on `menuNeedsUpdate(_:)` or `refreshImageryMenu()`; Tools plugin items inserted before a separator before Plugins; PluginHost contributions map to `NSMenuItem` with `toolTip` = plugin name. Preset toolbar context menus → `NSMenu.popUp(positioning:at:in:)` (single click on a group button pops it at the button bottom).
- `NSClickGestureRecognizer`/`NSButton` actions for toolbar; set `imagePosition = .imageOnly` for 34×34 icon buttons and `.imageLeading` for plugin buttons with labels.

### 6.8 Notifications

- In-window toasts are the primary UI (§1.9): a bottom-right `NSStackView` pinned to the main content view with max width 620; each toast is a layer-backed `NSView` (rounded 3 pt, 1 pt border accent/error, background surface) containing a wrapping `NSTextField` (and bold title); cap 4, remove oldest; auto-remove with `DispatchSourceTimer`/`DispatchWorkItem` (6 s normal, 30 s error, custom durations). Announce with `NSAccessibility.post(element:notification:.announcementRequested)`.
- `NotificationDispatcher` (system notifications): wraps an `ISystemNotificationService.TryShow(title, message)` with a fallback closure and error callback. On macOS implement `MacSystemNotificationService` with `NSUserNotificationCenter` (10.8–10.13; usable on 10.14+ though deprecated) or `UNUserNotificationCenter` when available; if permission denied/unavailable return false so the caller displays the in-window toast (`ShowAppNotification(title, message, isError:false, duration: 12 s)`). Used by app-level rest reminders/seasonal reminders and possibly other specs; the main window exposes `showAppNotification(...)`.

### 6.9 Themes on macOS

- Keep `theme.json` compatibility and the same built-in manifests (they are already copied to `Sources/WOSMCore/Resources/Themes/BuiltIn`). Port `ThemeCatalog` validation (4.5:1 contrast, id rules, size limits, reserved ids) and user-theme install/edit/delete to `~/Library/Application Support/WOSM/Themes/<id>/` (or the `AppPaths` equivalent). Keep archive safety checks.
- Application: a `ThemeManager` singleton holds the active `ThemeDefinition` and posts a notification (`Notification.Name.wosmThemeChanged`) when applied. Views read colours through a small `ThemeColors` accessor (hex → `NSColor(srgbRed:green:blue:alpha:1)`), not through raw literals. Provide the same semantic tokens as §5.1; map them to native controls:
  - `window` → window/content background; `surface` → table/scroll/panel background; `surfaceAlt` → button bezel or custom button background, map area behind canvas, headers, tooltips; `text` → `labelColor` replacement everywhere; `mutedText` → `secondaryLabelColor` replacement; `border` → `separatorColor`/layer borders; `accent` → focus rings, selection rectangle, active tab, primary button; `selection` → `NSTableView.selectedContentBackgroundColor` (or custom row highlight), active tool button; `selectionText` → selected row text; `mapBackground` → canvas background; `error` → error toasts; `windowBackground` → window background (with theme background image overlay at its opacity, `NSImage` drawn `aspectFill`).
  - `accentText` on accent buttons; for `NSSegmentedControl`/`NSButton` bezels you may draw custom backgrounds to respect themes (the WPF look is flat: surfaceAlt fill, 1 px border, radius ~2–3). A small `ThemedButton`/`ThemedTextField` helper is justified.
  - `baseTheme` → `NSAppearance` on the window (10.14+ only): `dark` → `.darkAqua`, `light` → `.aqua`, `system` → `nil`. On 10.13 ignore.
  - High contrast / Increase Contrast: `NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast` (10.12+) → if true and theme is `system` (mirroring the source, which only applies system colours in high contrast even for custom themes) use `NSColor.windowBackgroundColor`, `controlBackgroundColor`, `labelColor`, `secondaryLabelColor`, `separatorColor`, `controlAccentColor`→ use `alternateSelectedControlColor`/`selectedControlColor` on 10.13, `selectedTextColor` etc. Re-apply on `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification` and on `distributedNotificationCenter` "AppleInterfaceThemeChangedNotification" (10.14+).
  - `Theme.FontFamily`: map "Segoe UI" (and empty) to `NSFont.systemFont(ofSize: 13)` (WPF 12 DIP Segoe UI roughly equals 13 pt SF on macOS for the same visual text size — choose 12 pt if you want literal size parity; call it out as a design decision); "Consolas" → `NSFont.monospacedSystemFont(ofSize:weight:)` is 10.15+ — use `NSFont(name: "Menlo", size:)` fallback `NSFont.userFixedPitchFont(ofSize:)`; any other family via `NSFont(name:size:)` fallback system font. Default label size 12–13 pt; explicit sizes in §5.6 as is.
  - Window background image: decode PNG/JPEG (10.13 has `NSImage(contentsOf:)`; do not rely on `NSImage` for WebP), validate limits, draw under content with opacity 0.0–0.35 (WPF draws it over the solid window colour, stretched `UniformToFill`).
- Theme editor (§5.9): reimplement as an `NSWindow` with `NSTextField`s, `NSPopUpButton` (base), editable `NSComboBox` (font family), a grid of colour rows, and an `NSPanel`/popover colour picker. Simplest: reuse the system `NSColorPanel` (with `NSColorPanel.shared`, `showsAlpha = false`, target/action; continuous updates) instead of re-implementing the hue/shade bars/RGB sliders; it exists on 10.13 and gives alpha-free RGB via `color.usingColorSpace(.sRGB)`. If visual parity is required, port the hue/shade bars as a custom view. Keep hex validation (`#RRGGBB`, 7 chars), live preview swatch, and the same validation on Save (contrast checks) with `NSAlert`.
- Settings appearance (§5.8): `NSWindow` with an `NSToolbar` or `NSTabView` (`tabViewType = .topTabsBezelBorder` or toolbar-style) for Appearance/Data/GPS points/Tile sources; theme `NSPopUpButton` whose menu items carry 30×30 icons (`NSMenuItem.image`) + title/author (two-line items need `NSMenuItem.attributedTitle` or a custom menu item view; simplest: image + "Name — Author"); buttons for New/Edit/Import/Remove; description in a scrollable `NSTextView`/wrapping label; language `NSPopUpButton`; live preview card. Live-apply on selection change as in §5.8; keep the "appearance changes survive Cancel" rule.

### 6.10 State, bindings and concurrency

- Replace `INotifyPropertyChanged` + XAML bindings with either (a) `@objc dynamic` properties on `WorkbenchViewModel` observed via KVO (`observe(\.documentStatus, options: [.new])`), or (b) explicit closures/delegate (`WorkbenchViewModel.onChange: ((WorkbenchKey) -> Void)?`). Given the small property set (12), explicit callbacks from the view-model setter to the window controller are the simplest and avoid KVO pitfalls on 10.13. Either way preserve: change-only notifications, `SelectedCount`/`History`/`HistoryPosition` derived from `Selection.Changed`/`CommandStack.Changed`.
- `WorkbenchViewModel` owns `EditorSession` and `SelectionService`. `EditorSession` owns the dataset and `EditCommandStack`; `EditCommandStack.Changed` → refresh History list (`reloadData`) and selection checkmarks (`IsApplied`). Entries are immutable snapshots (`Position`, `Description`, `IsApplied`); restoring = `moveToHistoryPosition(position)`.
- Replace `Task`/`CancellationTokenSource`/`DispatcherTimer` with:
  - Background work (tile loads, import/save, OSM API) → `URLSession` completion handlers + `DispatchQueue`; cancellable via `URLSessionTask.cancel()` / `DispatchWorkItem.cancel()`; represent "cancellation tokens" as a small `CancellationTokenSource` struct holding a `DispatchWorkItem`/flag, mirroring the source's six CTS fields (`render`, `renderDebounce`, `layerStackRefresh`, `tileSource`, `autosave`, `aiTag`).
  - Timers → `DispatchSourceTimer` on the main queue or `Timer.scheduledTimer`; debounce helpers (`scheduleRender`, `scheduleLayerStackRefresh`) with work items.
  - `IsEnabled = false` during import/save/upload → disable the window's main controls (or show a sheet/progress indicator; macOS convention is not to freeze the window, but parity suggests a busy state). Keep the window non-closable or guard close while busy as you see fit; the source just disables the whole window.
- Heavy work must not block the main thread; UI updates always on `DispatchQueue.main`. The canvas renderer should receive immutable render plans (like `VectorLayer.LastPlan`) built on a background queue and installed on main.
- Undo/redo/history logic stays purely in the model and can be unit-tested without AppKit.
- The plugin host (other spec) exposes menu and toolbar contributions plus action lists; port `applyPluginAction` switch exactly (message, open URL http/https only, add imagery, accounts, OSM download/upload, python terminal). `openUrl` → `NSWorkspace.shared.open(url)`; `openPythonTerminal` → run the bundled Python 3 with a PTY (`NSTask` + `NSPipe`/`PTY`) — other spec.

### 6.11 Keyboard monitor details

- Use `addLocalMonitorForEvents(matching: [.keyDown])`; return `nil` for handled events so AppKit doesn't beep. Check `event.modifierFlags.intersection(.deviceIndependentFlagsMask)` for exact sets. Ignore key-down events with `.command` where a menu key equivalent already handled them (local monitors run *before* menu key-equivalent dispatch? — In AppKit, key equivalents are matched in `NSWindow.sendEvent`/`performKeyEquivalent` before the monitor sees the event, depending on ordering. To be deterministic, implement the whole shortcut dispatch in your own monitor/window `sendEvent` override and set menu items' `keyEquivalent` only for display, or handle menu-only actions via target/action and call the same methods from the monitor. A practical approach: let menus own the modifier shortcuts (they show the glyphs and participate in validation); use the local monitor for non-menu keys (plain keys, Escape, Return, Backspace/Delete, `[`/`]`, `` ` ``, command-entry, and F1 if not on a menu). Document any ordering differences; verify no double-fire (if a monitor also handles a key that has a menu equivalent, the monitor returning `nil` may suppress menu handling or vice versa — test each).
- Command-entry state:
  - Maintain `keyboardEditCommand: String`. Map key codes/chars to command text: letters `e,x,y,s,d,m` (case-insensitive; use `event.charactersIgnoringModifiers` lowercased, no modifiers), digits top row and keypad, space, `.` (47/65), `-` (27/78), `+` (24/69). Note Shift is a modifier: the source only accepts command characters with **no** modifiers, so uppercase letters from Shift are not command text; since `charactersIgnoringModifiers` gives lowercase letters for letter keys on a US layout, match on key codes for A–Z and number row rather than characters to avoid layout issues (or accept `charactersIgnoringModifiers` lowercased — document).
  - `Return` (36/76) → apply; `delete` (51) while command non-empty → pop last char (only if not consumed by draw/pen/building undo); double-tap `r`/`m`/`e` applies; `a` sets `"a"` + DrawLine; `r` begins rotation and sets `"r"` only if rotation began (requires selection); `m` likewise; `e` sets `"e"` + Extrude or applies if an extrude drag is active; `q` orthogonalises and clears.
  - Parse with the grammar in §2.3 (strip whitespace, lowercase, then `a|r<num>|m((x|y)<num>dm?)+|e[x|y|s[ s]?]<num>?`).
  - Status shows ", command {text}" — update the document status label on every change.
- `Escape` (53): cancel active interaction as in §2.5. Note in AppKit Escape is also `cancelOperation:`; handle in monitor/`keyDown` override before the responder chain.
- While the feature-search field or any text field is editing, plain keys must not switch tools: check `window.firstResponder` — a field editor is an `NSTextView` (`isFieldEditor == true` or `window.fieldEditor(false, for: nil) === firstResponder`) or a non-field-editor `NSTextView` (AI description, tag editor custom text views). For the tag editor, mirror the rule: only ⌘-modified shortcuts pass through; every other key goes to the editor.
- Set `window.initialFirstResponder = mapCanvas` after load so tool keys work immediately.

### 6.12 Localization and formatting

- Load `Localization/<lang>.json` into a `[String: String]` dictionary; `L(key)` returns the value or the key; `L.format(key, args…)` handles positional `{0}`, `{1}` with format specifiers used here: `{n}`, `{n:N0}` (grouped integer), `{n:0.000000}` (fixed decimals), `{n:0.000}`, `{n:0.####}`, `{n:0}`, `{n:0.#####}`, `{n:P0}` (percent 0 decimals), `{n:yyyy-MM-dd HHmm}` (date), `{n:0.00}`. Write a small formatter that:
  - parses `{index[,format]}` tokens (no alignment syntax is used), looks up the argument by index, applies the format via `NumberFormatter`/`DateFormatter` (or `String(format:)` for simple cases), and leaves literal text untouched;
  - `N0` → `NumberFormatter` with `.decimal` style, 0 fraction digits, grouping on, locale = `.current`;
  - `P0` → percent format (multiply by 100, 0 decimals);
  - `yyyy-MM-dd HHmm` → `DateFormatter` with `en_US_POSIX`-like fixed pattern (or current calendar; the source uses `DateTime.Now` with invariant-ish pattern).
- Strings that embed Windows key names must be adapted for macOS: `Main.Tooltip.SaveMap` ("Ctrl+S"), `Help.Keyboard.*` mention Ctrl — Help window is its own spec, but the main-window tooltips should use a macOS override table (e.g. "Save map (⌘S)") or neutral text ("Save map"). Decide and record. The menu `InputGestureText` is not needed on macOS (menus show key equivalents).
- `Main.Menu.Help` ("Help (_H)") → "Help" on macOS (remove access key marker).
- `Main.Status.Document` relies on positional placeholders with empty strings — keep exact.
- Numbers in `FeatureCount`: without search → `total.ToString("N0", CurrentCulture)` (grouped); with hidden etc. as §3.9.

### 6.13 Behavioural quirks checklist (preserve or knowingly change)

1. `Ctrl+N` opens Layers, not New.
2. `Delete` prefers the hovered vertex (only while pointer is over the map and no transform is dragging); otherwise deletes selected features after confirmation.
3. Undo cancels an in-progress draft/pen/building before touching history; Redo is a no-op while a draft exists.
4. Switching away from BuildBuilding discards the rectangle; switching away from DrawLine/Pen commits (finishes) the draft/path.
5. Clicking the map during Rotate/Move/VertexMove/Extrude **commits**; right-click cancels. Rotation also commits when switching modes or when a menu command runs.
6. `Shift+F` enters DrawLine; `Ctrl+Shift+F` toggles follow-viewport; DrawLine is also entered by `A` (which sets command text "a").
7. Typing `r`/`m`/`e` once enters an interactive transform (when possible) and also starts a command text; digits typed afterwards (`r30`, `mx10`) run on Return; pressing the same letter again applies immediately.
8. `E` enters Extrude mode even without selection; drawing a segment drag needs a hit segment (14 px) or falls back to selecting.
9. Add node (Insert) acts at the **display-transformed** centre (inverse display transform), not raw lon/lat.
10. Duplicate/Paste offsets are 24 screen pixels at current zoom (converted to lon/lat), multiplied by paste count for successive pastes from the same copy.
11. `Shift+R` tags source is the previously single-selected feature (tracked on selection changes), not the clipboard.
12. Copy/Cut: there is no Cut. Copy/Paste uses an internal clipboard only.
13. Paste tags pastes **all** source tags onto every selected target (overwriting same keys, keeping others), one undoable command; `Main.EditTagsSelectOne` prevents multi-feature tag editing through the dialog, but the inline TagEditor edits multi-selection.
14. TagEditor has focus → plain keys go to tag editing (including Delete, letters, Return); only Ctrl(⌘) shortcuts pass to the window. This is the main trap for the key monitor.
15. Search box: Escape clears and collapses the search panel; opening via Ctrl+F selects existing text; closing restores focus to the map.
16. Layer visibility button label is the action ("Hide" while visible).
17. Selecting a layer in the list does not make it primary/active; only the radio does.
18. Reference image corners are draggable whenever the selected layer is a visible reference image (any mode except when a transform session is active); body drag only in Pan mode.
19. Raster layer list order: top = drawn on top; the first opaque raster layer (opacity 1, no transparency, not Data kind) hides lower raster layers. Backtick rotates raster order; primary/layer settings persist immediately.
20. `ConfirmOverwriteExport` and theme package error messages are partly hard-coded English/Chinese in the source; localise them on macOS.
21. Save clears the undo stack; New/Open/Import/OSM download clear clipboard and previous-selection memory.
22. Window close only offers discard/keep-editing; closing a dirty document never prompts to save.
23. Ctrl+S etc. are handled before the text-input guard, so they fire while typing in search/AI/tag fields; other shortcuts don't.
24. Toasts: at most 4, oldest evicted; error toasts persist 30 s vs 6 s; progress toasts in debug mode 8 s.
25. Toolbar plugin buttons are hidden if no `PluginHost` is supplied; the Tools separator is hidden too.
26. `FeatureDataGrid` selection sync only handles the first 100 selected features; selecting "all" (e.g. via Ctrl+A in the grid) still updates the model fully, but only 100 rows highlight.
27. `AiTagApply_Click` refreshes grid items directly and does not call `RefreshFeatureList`, so feature count/TagEditor refresh may lag behind until the next action; consider calling the full refresh on macOS (document the change).
28. Settings dialog cancellation still applies theme/language changes (if changed); other sections need Save.
29. `ShowDownloadedArea` lives in settings (not workbench layout); default true.
30. The map's `MouseMove` always updates the pointer lat/lon status even during drags; while a vertex is hovered in Select/default mode it appends the vertex hint.

### 6.14 Suggested Swift type map

| C# | Swift (suggested) |
|---|---|
| `MainWindow` (partial across 5 files) | `MainWindowController: NSWindowController, NSWindowDelegate` + extensions: `+FileActions`, `+EditActions`, `+ToolActions`, `+CanvasMouse`, `+DrawTool`, `+PenTool`, `+BuildingTool`, `+SelectionTools`, `+VertexEditing`, `+LayersPanel`, `+FeaturesPanel`, `+Notifications` |
| `WorkbenchViewModel` | `final class WorkbenchViewModel: NSObject` (explicit `onChange` or `@objc dynamic`) |
| `EditorSession` | `final class EditorSession` |
| `SelectionService` | `final class SelectionService` with `var onChange: (() -> Void)?` or `NotificationCenter` |
| `EditCommandStack` | `final class EditCommandStack` (`protocol EditCommand { var description: String { get }; func execute(_ dataset: MapEditDataset) -> Bool; func undo(_ dataset: MapEditDataset) }`) |
| `EditorMode` | `enum EditorMode { case pan, select, boxSelect, drawLine, rotate, move, vertexMove, extrude, pen, buildBuilding, magicWand, quickSelect }` |
| `MapCanvasView` | Custom `NSView` (`isFlipped = true`) + `CanvasInteractionState` holder |
| `ThemeService` / `ThemeCatalog` | `ThemeManager` (`apply(themeId:)`, `applyWindowTheme(_:)`, `activeTheme`), `ThemeCatalog` (load/validate/install/save/delete) |
| `LocalizationService` | `Localization` singleton with `string(_:)`, `format(_:_:)`, `applyLanguage(_:)` |
| `NotificationDispatcher` + `UsersNotificationToast` | `NotificationDispatcher` (system) + `ToastCenter`/`ToastView` (in-window stack) |
| `WindowStartupService` | `WindowStartup` helper (args parsing, `wasZoomed` persistence, 80% cap, centering) |
| `EditKeyboardCommandParser` | `EditKeyboardCommandParser` (pure Swift, unit-testable) |
| `AppSettingsSaveController` | `SettingsStore` with `save(_:presenting:) -> Bool` (NSAlert on error) |

### 6.15 Acceptance checklist (shell)

- [ ] Menu bar tree, labels, dynamic Imagery items and plugin Tools items match §1.3; checkable downloaded-area item reflects settings.
- [ ] Toolbar row, tool rail, right panel (layers / tag editor / features), status bar, canvas z-order and notifications match §1.4–§1.9.
- [ ] Every shortcut in §2.2–§2.4 works with the same guards (text input, tag-editor focus, command entry); Escape/Return/Backspace/Delete behave per mode.
- [ ] Selecting, editing, undo/redo, history restore, feature search, presets, AI tags, layer visibility/opacity/order/primary, reference images, zoom/pan all update the same status texts and settings.
- [ ] Theme switching (system/light/dark + imported + user theme) recolours all shell surfaces, persists, survives relaunch; theme editor saves valid themes and rejects bad contrast.
- [ ] Settings Appearance section live-applies theme/language; cancel semantics match; Sources section opens from Imagery options.
- [ ] Window startup size/centering/maximized persistence; close confirm; settings and workbench layout persist.
- [ ] Runs on 10.13 (no 10.14+/11+ APIs, embedded Swift runtime verified, icons render without SF Symbols).
