# 08 — Dialogs, Secondary Windows, Startup Flow and Welcome (macOS Port Spec)

**Audience:** Swift / Objective-C implementers of WOSM for macOS. You are not expected to read the C# source; everything needed to rebuild these windows is below.
**Target:** macOS 10.13 High Sierra minimum, Swift + AppKit (no SwiftUI, no Combine, no `async`/`await`; see §19).
**Source of truth:** `/Users/wsm/work/WPF-OpenStreetmap-Editor/src/WPF-OpenStreetmap-Editor/` (`https://github.com/KaltsitEsperantor/WPF-OpenStreetmap-Editor`).
**Cross-references:** `05-osm-network.md` (OAuth/account store §6, revert §5.3, download/upload §14); `06-presets-settings-i18n.md` (settings schema §1, presets §2, localization §4, help/notifications/seasonal §5); `07-main-window-ui.md` (§1.10 dialog table, §5.8–5.9 Settings Appearance + Theme editor, §6 port notes); `09-plugins-cli.md` (plugin host).

| Area | Source file(s) |
|---|---|
| App startup, rest reminder, system notifications, Welcome trigger, New Year, shutdown | `App.xaml.cs`, `Program.cs` |
| Splash | `Views/StartupWindow.xaml(.cs)`, `Services/StartupDiagnosticsService.cs` |
| Welcome + seasonal | `Views/WelcomeWindow.xaml(.cs)`, `Controls/SeasonalAnimationLayer.cs`, `Services/SeasonalAnimationField.cs`, `Services/SeasonalEventService.cs` |
| Settings | `Views/SettingsWindow.xaml(.cs)`, `Services/AppSettingsService.cs`, `Services/AppSettingsSaveController.cs`, `Services/SettingsFieldParser.cs`, `Services/TileSourceSafetyService.cs`, `Services/ProjectionService.cs`, `Services/MapDisplayTransform.cs`, `Services/ThemeService.cs` |
| Layer manager / data validator / tags / relations | `Views/LayersWindow.*`, `Views/DataValidatorWindow.*`, `Views/FeatureTagsWindow.*`, `Views/RelationEditorWindow.*`, `Services/LayerService.cs`, `Services/ValidationService.cs`, `Services/ValidationRules.cs`, `Models/ValidationIssue.cs`, `Services/RelationEditCommands.cs`, `Services/OsmRelationCompleteness.cs`, `Services/EditCommands.cs` |
| OSM download / upload / metadata / error / accounts / revert | `Views/OsmDownloadWindow.*`, `Views/OsmUploadWindow.*`, `Views/OsmFeatureMetadataWindow.*`, `Views/OsmUploadErrorWindow.*`, `Views/OsmAccountsWindow.*`, `Views/OsmRevertWindow.*`, `Services/OsmApiClient.cs`, `Services/OsmPlaceSearchService.cs`, `Services/OsmAccountStore.cs`, `Services/OAuth20Service.cs`, `Services/OsmRevertService.cs`, `Services/OsmDownloadErrorFormatter.cs`, `Services/BetterIdAiClient.cs`, `Services/OsmChangeSerializer.cs`, `Services/OsmChangeUploadCoordinator.cs` |
| Plugins / Python terminal | `Views/PluginsWindow.*`, `Views/PythonTerminalWindow.*`, `Plugins/PluginHost.cs`, `Plugins/PluginInstaller.cs`, `Plugins/PluginProtocol.cs`, `Plugins/PluginManifest.cs`, `Plugins/PluginRuntime.cs` |
| Preset apply / preset toolbar | `Views/PresetApplyWindow.*`, `Views/PresetToolbarSetupWindow.*`, `Models/TagPreset.cs`, `Services/TagPresetApplicationService.cs`, `Services/PresetSource.cs`, `Services/PresetToolbarService.cs`, `Services/PresetIconCatalog.cs` |
| Help / localization | `Views/HelpWindow.*`, `Services/HelpContentService.cs`, `Services/LocalizationService.cs`, `Services/LocExtension.cs`, `Localization/Strings.en.xaml` |

**Conventions**

- Sizes are WPF device-independent pixels (DIP). Treat 1 DIP = 1 pt. WPF `Width`/`Height` include window chrome; on macOS map them to the content/frame target and let the native title bar add its own chrome (or use borderless panels where the source is borderless).
- `Loc <key>` names are flat keys of the macOS `en.json` (converted from `Strings.en.xaml`; see 06 §4.3). English text is quoted where useful. All keys named below exist in `en` (424 distinct keys are referenced by these files).
- "Modal" means WPF `ShowDialog()` with `Owner = MainWindow` (or parent dialog); "modeless" means `Show()`. See §19.2 for the AppKit presentation strategy.
- `Ctrl` in source strings means Windows Control; on macOS shortcuts read ⌘ per 07 §2.6/§6.7.
- "MessageBox" = WPF `System.Windows.MessageBox.Show`. On macOS use `NSAlert` (§19.3). Button captions OK/Yes/No/Cancel/Close are OS-localized in WPF unless stated; use system-standard captions.
- Every window calls `ThemeService.ApplyWindowTheme(this)` in its constructor: sets the window font from `Theme.FontFamily` and (Windows only) the dark DWM title bar. On macOS, apply the theme's font/appearance to the window; all `Theme.*Brush` tokens (§19.3) are replaced by the `ThemeManager` colour accessor.
- `Loc` XAML/binding values update live when `LocalizationService.ApplyLanguage` runs (dynamic resources). On macOS, controllers must implement `refreshLocalizedText()` and observe `.wosmLanguageChanged` (or re-read strings in `viewWillAppear`) — see §18/§19.10.
- All string formatting uses .NET composite format (`{0:N0}` grouping, `{0:0.####}` fixed decimals, `{0:0.#####}`). Implement a small formatter (§19.10).
- Persistence root on macOS: `~/Library/Application Support/WOSM/` (see 05 §13, 06 §1.1). File names and JSON schemas stay identical (`settings.json`, `layers.json`, `osm.accounts.json`, `plugins.state.json`, `window_state.json`).

---

## 0. Window catalogue (quick reference)

| Window | Title (key) | Size / min (pt) | Opened by | Presentation & result |
|---|---|---|---|---|
| `StartupWindow` | `App.Title` (no title bar) | 760×500, no resize | `App.OnStartup` | Modeless borderless splash; no result |
| `WelcomeWindow` | `Welcome.Title` (or `"{event} - App.Title"`) | 760×500 / 620 (min 720×470), no resize | `App.OnStartup` (first launch or seasonal); Settings debug previews | Modal dialog over MainWindow; `SelectedAction` (`EditNow`/`Tutorial`) |
| `SettingsWindow` | `Settings.Title` | 860×660 (min 740×560) | Tools ▸ Settings (`Appearance`); Imagery ▸ Imagery options and Layers ▸ Settings (`Sources`) | Modal; `ResultSettings` + dialog result semantics in §4.1 |
| `LayersWindow` | `Layers.Title` | 480×420 | Tools ▸ Layers, Ctrl+N | Modal; no result (calls `MainWindow.LoadLayer`/`LoadMapFromUrl` on Load) |
| `FeatureTagsWindow` | `FeatureTags.Title` | 560×420 (min 480×320) | Edit tags (Ctrl+T) | Modal; `Tags` dictionary |
| `DataValidatorWindow` | `DataValidator.Title` | 860×640 (min 680×420) | Tools ▸ Data validator | Modal; fixes applied via undo stack; Locate callback |
| `RelationEditorWindow` | `Osm.Relation.Title` | 760×560 (min 640×420) | Edit relation / Create relation | Modal; `Members` list |
| `OsmDownloadWindow` | `Osm.Download.Title` | 1000×720 (min 720×520) | File ▸ Download OSM data, toolbar, plugin action | Modal; `SelectedBounds`; downloads via callback; `true` on success |
| `OsmUploadWindow` | `Osm.Upload.Title` | 860×560 (min 720×460) | File ▸ Upload to OSM, toolbar, plugin action | Modal; confirm flag + comment/source/strategy/chunk/review + `MetadataChanged` |
| `OsmFeatureMetadataWindow` | `Osm.Metadata.Title` | 560×420 (min 500×360) | Upload ▸ Edit raw ID | Modal child of upload; `Metadata` (or null) |
| `OsmUploadErrorWindow` | `Main.OsmUpload.Title` | 440 wide, auto height (360–560), no resize | 401/403 after upload; 401/403 during revert | Modal message box replacement; no result |
| `OsmAccountsWindow` | `Osm.Accounts.Title` | 860×560 (min 760×480) | Tools ▸ OSM accounts, upload/revert pre-check, plugin action | Modal; no result (store mutated directly) |
| `OsmRevertWindow` | `Osm.Revert.Title` | 900×680 (min 720×560) | Revert toolbar button, File/menu | Modal; `RevertedChangesetId`, `UploadedChangesetId`, `UploadWarning`; `true` when uploaded |
| `PluginsWindow` | `Plugins.Title` | 760×570 (min 620×360) | Tools ▸ Plugins | Modal; no result (host mutated; MainWindow refreshes menus/toolbar) |
| `PresetApplyWindow` | `PresetFields.Title` | 520×620 (min 420×380) | Apply preset / Modify preset | Modal; `FieldValues` |
| `PresetToolbarSetupWindow` | `PresetToolbar.Title` | 800×580 (min 680×420) | Presets ▸ Preset toolbar | Modal; `Result` + `Changed` |
| `PythonTerminalWindow` | plugin-supplied `title` | 720×420 (min 520×320) | Plugin action `openPythonTerminal` | **Modeless** (`Show`), owned by MainWindow |
| `HelpWindow` | `Help.Title` | 840×640 (min 680×520) | Help menu, F1, Welcome "Start tutorial", Settings debug | Modal; no result |

All windows paint `Foreground = Theme.TextBrush`. Window background token: `Theme.WindowBackgroundBrush` for Startup, Welcome, Settings, Layers, DataValidator, Plugins, PythonTerminal, Help; `Theme.WindowBrush` for FeatureTags, RelationEditor, OsmDownload, OsmUpload, OsmUploadError, OsmAccounts, OsmRevert, OsmFeatureMetadata, PresetApply, PresetToolbarSetup. (See 07 §6.9 for token mapping.)

---

## 1. Startup flow, splash, diagnostics, rest reminder, notifications, seasonal/new year

### 1.1 Entry and `App.OnStartup` sequence

`Program.Main(args)`: parse CLI (`AppCommandLine.Parse`); CLI mode runs `CliApplication` (09 §2). GUI mode detaches console, stores args (`App.SetStartupArguments` → `App.StartupArguments`), creates `App` and runs.

`OnStartup` is `async void`. Timings are real; the splash is the only UI during the first phase.

1. `appStartedAt = DateTime.Now` (used by the rest reminder; captured **before** settings load).
2. `settingsPath = ResolveReadPath(settings.json, legacy <BaseDirectory>/settings.json)`; `isFirstLaunch = !File.Exists(settingsPath)`.
3. `settings = AppSettingsService.Load()` (06 §1.6); `LocalizationService.Instance.Initialize(settings.LanguageId)`; `ThemeService.Initialize(settings.ThemeId)`.
4. `stopwatch = Stopwatch.StartNew()`; create `StartupWindow`; set as `Application.MainWindow`; `Show()`.
5. `using diagnostics = new StartupDiagnosticsService()` (loads settings again, `EnsureDefaults`); `progress = new Progress<StartupProgressUpdate>(splash.ApplyProgress)`; `await diagnostics.RunAsync(progress)`; capture `diagnostics.LastUpdateCheckResult`.
   - On exception: `Logger.Startup("启动诊断异常：…")` (hardcoded Chinese) and report `("diagnostics-error", Startup.Diagnostics.Title "Startup diagnostics", Startup.Diagnostics.Error "Startup checks encountered an error. The app will continue opening and details were written to the log.", Warning, 0.96)`.
6. Hold the splash for at least **1200 ms** (`MinimumSplashDuration`) measured from the stopwatch start: if remaining > 0, `await Task.Delay(remaining)`.
7. `await _pluginHost.ReloadAsync()`; `startupPluginActions = await _pluginHost.PublishAsync("application.started")` (hook `PluginHooks.ApplicationStarted`). Exceptions are logged and swallowed; actions list stays empty.
8. `mainWindow = new MainWindow(_pluginHost, startupPluginActions, startupUpdateCheck)`; set as `Application.MainWindow`; `mainWindow.Show()`; `splash.Close()` (main window becomes visible **before** splash closes).
9. `StartRestReminder(mainWindow, appStartedAt)` (§1.4).
10. If `SeasonalEventService.IsNewYearDay(DateTime.Now)` (local Jan 1): `ShowSystemNotification(Notification.NewYear.Title, Notification.NewYear.Message, mainWindow)` (§1.3, §1.5).
11. `seasonalEvent = SeasonalEventService.GetActiveEvent(DateTime.Now)`; if `isFirstLaunch || seasonalEvent != None`: create `WelcomeWindow(settings, seasonalEvent: seasonalEvent) { Owner = mainWindow }`, `ShowDialog()`, `startupChoice = welcome.SelectedAction`.
12. If `startupChoice == Tutorial`: `mainWindow.Dispatcher.BeginInvoke(() => mainWindow.ShowHelpWindow())` — Help opens after the Welcome dialog has closed and the main window is active again.

Notes: `Application.MainWindow` is temporarily the splash; closing it must not terminate the app. The splash has no close/cancel affordance; no max duration (plugin reload can extend it). Diagnostics runs on every launch (not only first launch).

### 1.2 Splash — `StartupWindow`

- **Purpose:** branded progress display while startup diagnostics, plugin reload, and main-window construction run.
- **Presentation:** 760×500, `ResizeMode=NoResize`, `WindowStyle=None` (no title bar, not draggable — no drag handler), `CenterScreen`, `ShowInTaskbar=False`. Border 1 px `Theme.BorderBrush`.
- **Layout:** two columns 320 / *.
  - Left (padding 34,30,28,28; rows Auto, *, Auto):
    - "Wosm" (hardcoded, 32 pt Bold), `App.Title` (16 pt), `VersionTextBlock` = `Format("Startup.Version", version)` → "Version {0}" (12 pt, muted).
    - Middle: `StatusTitleTextBlock` (15 pt SemiBold, ellipsis) default `Startup.Starting` "Starting"; `StatusTextBlock` (12 pt, muted, MinHeight 38, wrap, line height 18) default `Startup.Preparing` "Preparing the app...".
    - Bottom: label `Startup.Progress` "Startup progress" (11 pt muted) with right-aligned `PercentTextBlock` initial "0%" (11 pt muted); `StartupProgressBar` (Height 4, Min 0, Max 100, Value 0; background `Theme.SurfaceAltBrush`, foreground `Theme.AccentBrush`).
  - Right: `Assets/StartupMap.jpg` stretched `UniformToFill`, high-quality scaling, clipped; bottom-right overlay with `Theme.ImageOverlayBrush` (#A0000000) and `Theme.ImageOverlayTextBrush` (white) = `Startup.ImageSource` "Source: Esri World Imagery" (10 pt).
- **Version text:** `HelpContentService.GetVersionText(assembly)`: informational version up to first `+`; else `Major.Minor.Max(0,Build)`; else `0.1.0`. macOS: `CFBundleShortVersionString` (strip after `+`), fallback `0.1.0`.
- **`ApplyProgress(StartupProgressUpdate update)`** (may be called from any thread; marshals to UI): `percent = clamp(update.Progress * 100, 0, 100)`; bar value = percent; `PercentTextBlock.Text = "{percent:0}%"`; `StatusTitleTextBlock.Text = update.Title`; `StatusTextBlock.Text = update.Detail`. **`update.State` and `update.StepId` are ignored** — no colour/icon change for Warning/Failed.

### 1.3 Diagnostics — `StartupDiagnosticsService.RunAsync(progress, ct)`

Steps are sequential except tile probes. Progress is 0..1; gaps between steps are normal (bar jumps).

| Step id | Title key (text) | Progress start → end | Windows implementation | macOS implementation |
|---|---|---|---|---|
| `paths` | `Startup.Step.Paths.Title` "Initialize app folders" | 0.04 → 0.14 | Create `Cache/tiles`, settings dir, log dir; write/delete `.startup_write_probe_<guid>.tmp` in data dir. Detail = `Startup.Step.Paths.Detail` "Log: {0}" (`startup.log`). | Same with `~/Library/Application Support/WOSM` and log file path. |
| `hardware` | `Startup.Step.Hardware.Title` "Check hardware" | 0.16 → 0.28 | `Environment.ProcessorCount`, process architecture, `RuntimeInformation.OSDescription`. Detail = `Startup.Step.Hardware.Detail` "{0} logical processors, {1}, {2}". | `ProcessInfo.processInfo.activeProcessorCount`, `NSProcessInfo`/`sysctl` arch (`hw.machine`), `ProcessInfo.operatingSystemVersionString`. |
| `memory` | `Startup.Step.Memory.Title` "Check memory" | 0.30 → 0.43 | Windows `GlobalMemoryStatusEx` (total, avail, load %); on other OS, GC info (total available, total − used, no load). Detail: `Startup.Step.Memory.Detail` "{0} available / {1} total" or `.DetailWithLoad` "{0} available / {1} total, load {2}%"; unavailable → `Startup.Step.Memory.Unavailable` "Could not read physical memory status" (Warning). Low → Warning if available < 512 MiB **or** available/total < 0.08. | `host_statistics64` (`vm_statistics64`: free + inactive + speculative pages × page size; total = `hw.memsize`); compute load % if desired. Keep thresholds/strings; `FormatBytes` uses 1024 units B..TB with `{0:0.#}`. |
| `disk` | `Startup.Step.Disk.Title` "Check disk" | 0.45 → 0.56 | `DriveInfo(root of data dir)`: root unknown → Warning `Startup.Step.Disk.UnknownDrive` "Could not determine the app drive"; not ready → Failed `Startup.Step.Disk.NotReady` "{0} is not ready"; Detail = `Startup.Step.Disk.Detail` "{0} {1} available / {2} total"; low → Warning if free < 512 MiB or free/total < 0.05. | `statfs`/`URLResourceValues` (`.volumeAvailableCapacityKey`, `.volumeTotalCapacityKey`) on the data volume. |
| `tiles` (+ `tile:<Name>` per source) | `Startup.Step.Tiles.Title` "Check tile layer network" | 0.58 preparing; 0.60 per probe; each completion `0.60 + done/total × 0.32`; aggregate 0.94 | See below. | Same; reuse tile source parsing / HTTP client. |
| `updates` | `Startup.Step.Updates.Title` "Check for updates" | 0.95 → 0.98 | `AppUpdateService.CheckCurrentAssemblyAsync`: GitHub Releases check. Detail = result.Detail (e.g. `Update.UpToDate` "You are already on the latest version {0}.", `Update.Available` "New version {0} is available.", `Update.*` failures). State: `UpToDate` → Passed; anything else → Warning. | Same endpoint/version logic (spec 01/06). |
| `ready` | `Startup.Step.Ready.Title` "Prepare main window" | 1.0 | Detail `Startup.Step.Ready.Detail` "Startup checks complete"; Passed. | Same. |

Tile probing (each `TileSourcePreset` in settings order):
- No sources → single skipped result `("tiles", title, Startup.Step.Tiles.NoSources "No tile layers configured", Skipped)` reported at 0.94; no 0.58/0.60 updates.
- Otherwise report `("tiles", title, Format("Startup.Step.Tiles.Preparing", n) "Preparing to test {0} tile layers", Running, 0.58)`. At most **4** probes concurrently (`SemaphoreSlim(4)`). Before probing a source report `("tile:<Name>", source.Name, Startup.Step.Tiles.Probing "Testing connectivity", Running, 0.60)`.
- Probe: empty `Source` → Skipped `Startup.Step.Tiles.EmptyUrl` "URL is empty, skipped". If URL contains `{access_token}` or `{token}` (case-insensitive) or source parses as Bing, and `AccessToken` is blank → Skipped `Startup.Step.Tiles.TokenSkipped` "Access token required, connectivity test skipped". Otherwise create a temporary `TileService`, parse the URL template, apply `MapMaxZoom`/`ImageMaxZoom`/`NoTileEtags`/`NoTileMd5s`, `InitializeSourceAsync(AccessToken)` (may fetch Bing metadata), zoom = clamp(1, 0, max(0, imageMaxZoom)), tile `(x,y) = (2^zoom/2, 2^zoom/2)`, `BuildTileUrl`; blank URL → Warning `Startup.Step.Tiles.ProbeUrlFailed` "Could not build probe tile URL".
- HTTP GET with `ResponseHeadersRead`, **4 s** timeout (linked CTS; caller cancellation propagates). `host` = URI host after query redaction (`access_token|token|key|api_key` → `***`), or `Startup.Step.Tiles.UnknownHost` "Unknown host".
  - Status 200–399: content type absent or starts with `image/` → Passed `"{host} HTTP {code}"`; non-image → Warning `Format("Startup.Step.Tiles.NonImageResponse", host, mediaType)` "{0} returned {1}, which may not be a tile image".
  - Other status → Warning `"{host} HTTP {code} {reason}"`.
  - Timeout (inner CTS only) → Warning `Startup.Step.Tiles.Timeout` "Connection timed out". Other exception → Warning `Format("Startup.Step.Tiles.ConnectFailed", redactedMessage)` "Could not connect: {0}" (message redacted via `Logger.RedactSensitiveData`).
- Aggregate: `("tiles", title, detail, state)` at 0.94; state = Warning if any Warning/Failed else Passed. Detail = `Startup.Step.Tiles.Completed` "Completed {0} tile layer tests" or `Startup.Step.Tiles.CompletedWithIssues` "Completed {0} tile layer tests, {1} warnings, {2} skipped". Returned results list = aggregate + per-source results.
- Each step logs a `Logger.Startup` line ("{title}: {state} - {detail}"). Step failures for local steps are caught and returned as Failed with `ex.Message`.
- `IsMemoryLow`/`IsDiskLow` are pure helpers (unit-tested); keep them unit-testable.

### 1.4 Rest reminder

- `RestReminderService(startedAt, delay = 1 hour)`: `TryConsumeReminder(now)` returns false while `now - startedAt < delay` or once already shown; on first qualifying call marks shown and returns true (**one-shot**).
- `App.StartRestReminder(mainWindow, appStartedAt)` runs after the main window is shown: create service with `appStartedAt` (start of `OnStartup`), start a **30 s** timer (`DispatcherTimer`, `RestReminderCheckInterval`). On each tick: if `TryConsumeReminder(DateTime.Now)`, **stop the timer** and call `ShowSystemNotification(Notification.Rest.Title "Time for a break", Notification.Rest.Message "You have been mapping for over an hour. Rest your eyes, stretch, and take a short break.", mainWindow)`.
- Timer runs regardless of window focus/activity; no idle detection; no repeat; no persistence across launches; no user setting for the delay.
- Debug trigger: Settings ▸ Data ▸ Debug actions ▸ "Send rest reminder" (§4.4) calls the same notification immediately.

### 1.5 System notifications and fallback

- `NotificationDispatcher(ISystemNotificationService, onError?)`: `Notify(title, message, fallback)` → `TryShow(title,message)`; true → return true (no fallback). Exception → `onError` (logged as "Failed to show system notification"), then fallback. False → fallback. Returns bool (true only if system notification shown). `Dispose` disposes the service if `IDisposable`.
- `App.ShowSystemNotification(title, message, fallbackWindow = null)` (static): when `Application.Current is App app`, delegates to `app._notifications.Notify`; fallback = `fallbackWindow?.ShowAppNotification(title, message, duration: 12 s)` (`AppNotificationFallbackDuration = 12 s`). If no `App` instance: invoke fallback directly and return false.
- Windows service: `WindowsSystemNotificationService` shows a tray balloon (`NotifyIcon`, info icon, tooltip "WPF OpenStreetmap Editor", `ShowBalloonTip(10 s)`), recreating the icon per notification; hide timer at 10 s + 1 s; `Dispose` stops/removes it. Always returns true.
- In-app fallback (MainWindow): toast stack bottom-right, max 4 (oldest evicted), max width 620 / height 160, 1 px border accent (normal) or error brush (error), surface background, rounded 3 pt, scrollable text (title SemiBold + message when title given); auto-dismiss after given duration (default 6 s normal / 30 s error). App-level fallback passes 12 s.
- macOS: see §19.6 (`NSUserNotification` on 10.13; `UNUserNotificationCenter` only under `#available(macOS 10.14, *)`; return false when unavailable/denied so the in-window toast appears).

### 1.6 Seasonal events, New Year, and Welcome trigger

- `SeasonalEventKind { None, Christmas, ChineseNewYear }`; `GetActiveEvent(localDateTime)` uses `.Date`:
  - Christmas: Dec **24, 25, 26** inclusive (checked first).
  - Chinese New Year: `localDate` within `[CNY(year) − 1 day, CNY(year) + 6 days]` inclusive (constants −1 / +6), where `CNY(year)` = lunar 1/1 via `ChineseLunisolarCalendar` (known: 2025-01-29, 2026-02-17). Lunar conversion error → not active.
- `IsNewYearDay`: local date is **January 1** only. The New Year notification is sent once at startup (step 10 in §1.1); nothing fires at midnight while the app stays open.
- Welcome is shown when `isFirstLaunch` (settings file absent before load) **or** an active seasonal event exists; it is always owned by MainWindow and shown after the main window is visible, rest reminder started, and New Year notification sent. Seasonal Welcome also appears on non-first launches so it reappears each day in the period.
- Welcome seasonal presentation and animation: §2.5. Settings debug previews: §4.4.

### 1.7 Shutdown (`App.OnExit`)

Stop and null the rest-reminder timer/service; `_notifications.Dispose()`; `ThemeService.Shutdown()` (unsubscribes Windows system-event listeners); synchronously publish `application.stopping` to plugins and dispose the plugin host (errors logged "Failed to stop plugins"); `base.OnExit`.

---

## 2. `WelcomeWindow`

**Purpose:** first-launch introduction / privacy choice, and seasonal greeting card. **Opened by:** `App.OnStartup` (§1.6) and Settings debug previews (`persistSettings: false`, optional forced event). **Modal**, owned by MainWindow (or SettingsWindow for previews), centered on owner, `WindowStyle=None`, `ResizeMode=NoResize`, `ShowInTaskbar=False`.

**Constructor:** `WelcomeWindow(AppSettings settings, bool persistSettings = true, SeasonalEventKind? seasonalEvent = null)` (`settings` must not be null). `SelectedAction` defaults to `EditNow`; `WelcomeAction { EditNow, Tutorial }`.

**Chrome:** 760×500 (min 720×470); seasonal height 620 clamped: `Height = workingHeight > 0 ? min(620, max(470, workingHeight − 16)) : 620` (non-seasonal resets to 500; min-height clamp applies).

| Control | Loc key / text | Type | Default / behaviour |
|---|---|---|---|
| Title line | `App.Title` | label 22 pt SemiBold | — |
| Version | `Startup.Version` | label muted | `Version {version}` |
| `Close` (30×30, X icon) | tooltip `Common.Close` | button | `Close_Click`: `DialogResult = true`; `SelectedAction` stays `EditNow` |
| Warning box | `Welcome.Warning` "This is a self-hosted OpenStreetMap editor. Check every edit carefully before uploading it." | info-styled border (system Info colours) + wrapped label | always visible |
| Description | `Welcome.Description` | wrapped label | always visible |
| Privacy expander | `Welcome.PrivacyTitle` "Your privacy settings" | Expander, **expanded by default** | — |
| `ThirdPartyIconsCheckBox` | `Welcome.ShowThirdPartyIcons` "Show third-party icons" | CheckBox | initial = `settings.ShowThirdPartyIcons` (default true). Checked/Unchecked → `TutorialIcon`/`EditNowIcon` visibility = Visible/Collapsed (buttons keep text; only 56×56 icons hide). Persisted: `AppSettings.ShowThirdPartyIcons`. |
| `SeasonalPanel` | `SeasonalPanelTitle` / `SeasonalPanelMessage` | bordered panel with 34×34 icon | hidden when event `None` (§2.5) |
| Tutorial button (height 124, half width) | `Welcome.StartTutorial` "Start tutorial" | button, icon `BookOpen` | `Tutorial_Click`: `SelectedAction = Tutorial`, `DialogResult = true` |
| Edit button (height 124, half width) | `Welcome.EditNow` "Start editing" | button, icon `MousePointer2` | `EditNow_Click`: `SelectedAction = EditNow`, `DialogResult = true` |
| `SeasonalAnimationLayer` | — | non-hit-testable overlay spanning all rows (drawn behind the content) | event kind set in `ApplySeasonalEvent` |

**Defaults / state:** settings are not cloned; the checkbox is applied back to the passed `settings` object.

### 2.1 Closing and persistence

`OnClosing`: `_settings.ShowThirdPartyIcons = (ThirdPartyIconsCheckBox.IsChecked == true)`; if `_persistSettings` (true from App startup, false for previews) → `AppSettingsService.Save(_settings, out error)`; on failure `PersistenceErrorPresenter.Show(this, error)` (MessageBox title `Common.Error` "Error", text `Common.SaveFailed` "Could not save changes: {0}" or `Common.UnknownError` "Unknown error", error icon) — closing continues anyway. Then `base.OnClosing`.

- No `IsCancel`/`IsDefault` bindings: **Esc does not close**; Enter does not activate a button unless focused. The borderless window provides only the X button / the two action buttons.
- Closing via X returns `EditNow` (`DialogResult = true` via `Close_Click`). If the window is closed by another route (OS close), `DialogResult` is null and `SelectedAction` remains `EditNow`.
- App maps `Tutorial` → open Help after the dialog returns (§1.1 step 12); `EditNow` → nothing.
- The App passes the `settings` object loaded in `OnStartup`; MainWindow holds its own copy loaded separately. `ShowThirdPartyIcons` is not consumed anywhere else in this snapshot — it only controls the two Welcome icons (and takes effect on the Welcome screen only at next construction).

### 2.2 Seasonal UI

When `seasonalEvent != None` (explicit argument, else `GetActiveEvent(now)`):
- `Title = "{eventTitle} - {App.Title}"`; `SeasonalPanel` shown; window height 620 clamped per above.
- Panel icon: `TreePine` for Christmas, `Sparkles` for Chinese New Year. Title = `Seasonal.Christmas.Title` "Merry Christmas!" / `Seasonal.ChineseNewYear.Title` "Happy Chinese New Year!"; message = `Seasonal.Christmas.Message` "Wishing you a warm Christmas and happy mapping." / `Seasonal.ChineseNewYear.Message` "Wishing you good fortune and a joyful new year."
- Palette: Chinese New Year → panel background `Theme.SeasonalChineseNewYearPanelBrush`, icon/title/message `Theme.SeasonalChineseNewYearTextBrush`; Christmas → `Theme.SelectionBrush` / `Theme.SelectionTextBrush`. CNY palette from the active theme base: light panel/accent `#C42B1C`, dark panel `#8B1E1E` + accent `#FF8A80`, text `#FFFFFF` (see 06 §5.4 / 07 §6.9).
- `SeasonalAnimationLayer.EventKind = event`; animation model/rendering is specified in 06 §5.4 and summarised here for the view:
  - Particle field: `targetCount = clamp(width / 40, 8, 32)`; size 8–15 pt; fall speed 35–70 pt/s; drift ±8 pt/s; phase random 0..2π. Kind: 4-in-5 base (Christmas `Star`, CNY `Blessing` = glyph "福"), 1-in-5 special (Christmas `Snowflake`, CNY `Lantern`). Blessings receive incrementing `Variant` (0,1,2,…) used for font style; reset when event changes. Advance `Y += fallSpeed·dt`, `X += drift·dt`, `Phase += dt`; respawn above the top when `Y > height + 30`, `X < −30`, or `X > width + 30`. Animate at **50 ms** frames only while visible and event ≠ None.
  - Opacity per particle `= clamp(min(Y, height − Y) / 40, 0, 1) × 0.55`; skip below 0.01.
  - Brushes: CNY primary and secondary both `Theme.SeasonalChineseNewYearAccentBrush`; Christmas primary `Theme.AccentBrush`, secondary `Theme.SelectionBrush`; 1.4 pt round pens.
  - Shapes: Star = pulsing 4-point star (`pulse = 0.82 + 0.18·sin(2·Phase)`); Snowflake = 3 crossing lines radius `0.8·Size` + 1.6 pt dot; Lantern = ellipse `0.55·Size × 0.7·Size` with 4 pt/5 pt vertical stems; Blessing = "福" at `1.45·Size` centred. The four WPF fonts (`Microsoft YaHei`, `KaiTi`, `PMingLiU`, `DFKai-SB` stacks) are Windows-only — substitute macOS CJK fonts (§19.7).
- Settings debug previews force `Christmas` / `ChineseNewYear` regardless of date, with `persistSettings: false`.

**Known quirks:** (a) X-close equals "Start editing"; (b) no Esc; (c) seasonal event is computed at startup only; (d) Welcome writes the whole `AppSettings` snapshot it was given (App-level copy), not just the checkbox.

---

## 3. `SettingsWindow`

**Purpose:** edit application settings in four tabs. **Opened by:** Tools ▸ Settings (`SettingsSection.Appearance`), Imagery ▸ Imagery options and Layers ▸ Settings (`Sources`); modal, owned by MainWindow, `CenterOwner`. **Title** `Settings.Title` "Settings"; **860×660**, min 740×560; resizable.

> **Scope note:** This snapshot has exactly four tabs: **Appearance** (theme + app language), **Data** (import projection, map alignment, tile storage/performance, file backup, debug), **GPS points**, **Tile sources** (imagery). There is **no** General, Plugins or Accounts tab: plugins are managed in `PluginsWindow` (§13) and OSM accounts in `OsmAccountsWindow` (§11). The theme-editor internals (`ThemeEditorWindow`) are specified in 07 §5.9.

### 3.1 Shell, constructor, and Save/Back/Close semantics

Constructor `SettingsWindow(AppSettings settings, SettingsSection initialSection = SettingsSection.Appearance)`; `SettingsSection { Appearance, Data, GpsPoints, Sources }`.

- `_workingSettings = settings.Clone()`; `AppSettingsService.EnsureDefaults(_workingSettings)` (may add default sources/layers, fill IDs, normalize); record `_originalThemeId`, `_originalLanguageId`; `ResultSettings = _workingSettings.Clone()`.
- `_sources` = observable clone of `_workingSettings.TileSources`; `_projections = ProjectionService.GetDefinitions()`; `_themes` starts empty.
- Loads tile-cache, backup, projection, GPS, theme, language fields. On `Loaded`, select the source whose `Name == _workingSettings.ActiveSourceName` else the first source.
- Footer: **Back** (`Settings.Back`, width 88, `Back_Click`) and **Save** (`Common.Save`, width 88, `IsDefault=True`, `Save_Click`). No Cancel button; window X also closes.
- **Cancel-like outcomes:** switching theme or language applies immediately (live preview) and writes IDs into both `_workingSettings` and `ResultSettings`; all other tabs only mutate `_workingSettings` on Save.
  - **Back:** `ResultSettings.ThemeId/LanguageId = _workingSettings.ThemeId/LanguageId`; `DialogResult = (theme or language differs from originals)`.
  - **Window X:** `DialogResult = null`; `ResultSettings` keeps the live-previewed theme/language IDs (initial clone for everything else).
  - **Save:** validates in order `SaveCurrentSourceFields → SaveProjectionFields → SaveTileCacheFields → SaveBackupFields → SaveGpsFields`; on first failure (MessageBox warning with `Settings.Title`) aborts with the dialog open. Then: theme/language taken from combos (fallbacks `system`), `TileSources = [.._sources]`, `ExperimentalSmoothZoom`, `ActiveSourceName = selected source name ?? first ?? ""`, `MapMaxZoom = selected source.MapMaxZoom ?? 22`, `EnsureDefaults`, `ResultSettings = _workingSettings.Clone()`, `DialogResult = true`.
- **MainWindow post-dialog (`ShowSettings`):** `accepted = (ShowDialog() == true)`; `settings = ResultSettings`; if `!accepted && !HasAppearanceChanges(_settings, settings)` return (nothing applied). Else `EnsureDefaults(settings)`, save via `AppSettingsSaveController`; on save failure re-apply old `ThemeId`/`LanguageId` and return. On success adopt `settings`, rebuild display transform, re-apply theme + language, apply tile-cache config (forces disk maintenance), reconfigure autosave timer, refresh imagery menu, refresh localized text, reload active layer, update vector layer.
- Persisted fields/defaults/ranges and JSON rules are in 06 §1.3; `EnsureDefaults` on every load/save keeps default sources (see §3.6 quirks).

### 3.2 Appearance tab (theme + language; theme actions summarised — details in 07 §5.8)

Two columns 110 / *. Order: heading `Settings.Theme` "Theme" → `Settings.InterfaceTheme` "App theme" + `ThemeComboBox` (width 390; item = 30×30 theme icon + name SemiBold + "Author: {author}" via `Settings.AuthorLabel`) → button row `New theme` (`Settings.NewTheme`), `Edit theme` (`Settings.EditTheme`), `Import theme...` (`Settings.ImportTheme`), `Remove theme` (`Settings.RemoveTheme`, disabled for built-in) → `ThemeMetadataTextBlock` → description in scroll (`MaxHeight 84`) → `Settings.InterfaceLanguage` "App language" + `LanguageComboBox` (width 390; `DisplayMemberPath=DisplayName`, `SelectedValuePath=Id`) → `ThemeErrorsTextBlock` → preview card ("WOSM" 20 SemiBold, "OpenStreetMap Editor" muted, `Settings.PreviewPrimaryAction` accent button and `Settings.PreviewSecondaryAction` default button — **no click handlers**, decorative).

| Control / action | Behaviour |
|---|---|
| `ThemeComboBox` change | sets `_workingSettings.ThemeId` and `ResultSettings.ThemeId`; `ThemeService.ApplyTheme(id)` (live preview of all open windows); `UpdateThemeDetails`. |
| `LanguageComboBox` change | sets both `LanguageId`s; `LocalizationService.ApplyLanguage(id)` (live; XAML relabels); rebuilds language list in the new language; refreshes theme metadata text. |
| `LoadLanguages(id)` | Normalizes `id`; items: `system`→`Language.System`, `en`→`Language.English`, `zh-Hans`→`Language.SimplifiedChinese`, `zh-Hant`→`Language.TraditionalChinese`, `ja`→`Language.Japanese`, `de`→`Language.German`, `ru`→`Language.Russian`; `uk` "Українська", `be` "Беларуска", `ce` "Нохчийн мотт", `sr` "Српски" are hardcoded native names. Missing key falls back to the key? No — these seven keys exist; the list is rebuilt on every language change. |
| `LoadThemes(selectedId)` | Catalog = `ThemeService.GetAvailableThemes()`; select matching id (OrdinalIgnoreCase) else `system`; errors text `Settings.InvalidThemeFiles` "Found {0} invalid theme files: {1}" (first 3 errors joined "; ") visible only when errors exist. |
| `UpdateThemeDetails(theme)` | Metadata: built-in → `Settings.BuiltInThemeMetadata` "Built-in WOSM theme    Version: {0}"; user → `Settings.ThemeMetadata` "Author: {0}    Version: {1}". Description = theme description. `EditThemeButton` always enabled; `RemoveThemeButton` enabled only when `!IsBuiltIn`. |
| `ImportTheme_Click` | `NSOpenPanel` (title `Settings.ImportThemeDialogTitle` "Import WOSM theme"; filter `Settings.ImportThemeFilter` = `*.wosm-theme;*.zip;*.7z`, single file). `ThemeService.ImportTheme(path)` → `LoadThemes(installed.Id)`, apply, set theme IDs. Catches `InvalidDataException`/`IOException`/`UnauthorizedAccessException` → warning `ex.Message` title `Settings.ImportThemeErrorTitle` "Theme cannot be imported". |
| `RemoveTheme_Click` | Only for selected non-built-in theme. Confirm Yes/No (default No, warning) `Settings.DeleteThemeConfirm` "Remove the third-party theme "{0}"? The theme folder and its resources will be removed from this device.", title `Settings.DeleteThemeTitle`. `ThemeService.DeleteTheme` → `LoadThemes(system)`, apply `system`, set IDs. Catches `IOException`/`UnauthorizedAccessException`/`InvalidOperationException` → warning title `Settings.DeleteThemeErrorTitle` "Theme cannot be removed". |
| `NewTheme_Click` | Source = selected theme, except `system` resolves to the current `light`/`dark` definition per system theme. Opens `ThemeEditorWindow(source, createNew: true, defaultName: Settings.NewThemeName "My theme")`; on OK `SaveTheme(result, existing: null)`. |
| `EditTheme_Click` | Built-in → copy (`createNew: true`, default name `Settings.ThemeCopyName` "{0} (Custom)"); user theme → edit in place. Opens `ThemeEditorWindow`; on OK `SaveTheme(result, existing: built-in ? null : selected)`. |
| `SaveTheme(theme, existing)` | `ThemeCatalog.SaveUserTheme(theme, ThemesDirectory, existing)` → `LoadThemes(saved.Id)`, apply, set IDs. Catches `InvalidDataException`/`IOException`/`UnauthorizedAccessException`/`InvalidOperationException` → warning title `Settings.ThemeSaveErrorTitle` "Theme cannot be saved". |

### 3.3 Data tab

Scrollable, two columns 130 / *. Sections in order (heading keys are 16 pt SemiBold):

**A. Import projection (`Settings.ImportProjection`)**

| Control | Type | Default | Validation / persistence |
|---|---|---|---|
| `ImportProjectionComboBox` | non-editable combo of `ProjectionDefinition(Name)`; items = `Wgs84Id` epsg:4326, `epsg:3857`, `epsg:4490`, `cgcs2000:mercator`, `epsg:6668`, `epsg:4612`, `epsg:4258`, `epsg:25832`, `epsg:25833`, `custom:wkt` "Custom WKT" | `DefaultImportProjectionId` normalized (default `epsg:4326`) | Selection → enables `CustomProjectionWktTextBox` only for `custom:wkt`. |
| `CustomProjectionWktTextBox` | multiline TextBox (Height 160, wrap, AcceptsReturn) | `CustomImportProjectionWkt` (default "") | Trimmed content. If `custom:wkt` selected, `ProjectionService.CreateImportTransform(id, wkt)` validates (empty/unparsable WKT → `InvalidDataException`; messages currently hardcoded English in `ProjectionService`); failure → warning, Save aborts. |
| Help label | `Settings.ImportProjectionHelp` | — | Static. |

**B. Map alignment (`Settings.DisplayAlignment`)**

| Control | Type | Default | Validation / persistence |
|---|---|---|---|
| `DisplayAlignmentProjectionComboBox` | same projection list | `DisplayAlignmentProjectionId` (default `epsg:4326`) | Enables custom WKT box only for `custom:wkt`. |
| `DisplayAlignmentOffsetXTextBox`, `…YTextBox` | single-line, width 110 each | `0` (`ToString("R", InvariantCulture)`) | Both must parse as double (`SettingsFieldParser.TryParseDouble`: current culture then invariant). Failure → `Settings.DisplayAlignmentOffsetRequired` "Enter numeric display offset values." |
| `CustomDisplayAlignmentProjectionWktTextBox` | multiline (Height 110) | `CustomDisplayAlignmentProjectionWkt` (default "") | Trimmed. |
| Help label | `Settings.DisplayAlignmentHelp` | — | Static. |

Save validation: `MapDisplayTransform.Create(new MapDisplayAlignmentOptions { ProjectionId, CustomProjectionWkt, OffsetX, OffsetY })` — identity when WGS84 with both offsets ~0; otherwise validates projection/WKT; `InvalidDataException` → warning, abort. Persists all five fields.

**C. Tile storage and performance (`Settings.TileStoragePerformance`)**

| Control | Type | Default | Validation / persistence |
|---|---|---|---|
| `TilePerformanceModeComboBox` | combo items Tag `Responsive` (`Settings.TilePerformanceResponsive` "More responsive"), `MemorySaver` (`Settings.TilePerformanceMemorySaver` "Use less memory"); order Responsive first | `TilePerformanceMode.Responsive` | Unparsable → Responsive. |
| `TileCacheDaysTextBox` | text, width 80 | `30` | Integer `1..3650` (`AppSettings.Min/MaxTileCacheMaxAgeDays`); failure → `Settings.TileCacheDaysRange` "Cache days must be an integer from {0} through {1}." (1, 3650). |
| Help | `Settings.TileStorageHelp` | — | Static. |

**D. File backup (`Settings.FileBackup`)**

| Control | Type | Default | Validation / persistence |
|---|---|---|---|
| `AutosaveEnabledCheckBox` | CheckBox `Settings.EnableAutosave` "Enable autosave" | `true` | → `AutosaveEnabled` |
| `AutosaveIntervalSecondsTextBox` | text width 80 | `300` | Integer `10..86400`; failure `Settings.AutosaveIntervalRange` "Autosave interval must be an integer from {0} through {1} seconds." |
| `AutosaveFilesPerLayerTextBox` | text width 80 | `1` | Integer `1..100`; failure `Settings.AutosaveFilesPerLayerRange` "Autosave files per layer must be an integer from {0} through {1}." |
| (help) | `Settings.AutosaveHelp` | — | Static. |
| `KeepBackupFileOnSaveCheckBox` | CheckBox `Settings.KeepBackupFileOnSave` "Keep a backup file when saving data" | `false` | → `KeepBackupFileOnSave` |
| (help) | `Settings.KeepBackupHelp` | — | Static. |
| `NotifyOnEverySaveCheckBox` | CheckBox `Settings.NotifyOnEverySave` "Notify on every save" | `false` | → `NotifyOnEverySave` |
| `DebugModeCheckBox` | CheckBox `Settings.DebugMode` "Debug mode" | `false` | Checked/Unchecked → shows/hides `DebugActionsPanel`. → `DebugMode`. |
| (help) | `Settings.DebugModeHelp` | — | Static. |
| `DebugActionsPanel` (WrapPanel, collapsed unless DebugMode) | 5 buttons | — | See below. |

Debug buttons (visible only when DebugMode is checked; operate on `_workingSettings` clones, so unsaved edits are reflected):
- `WelcomePreviewButton` `Settings.PreviewWelcome` "Show welcome screen" → `WelcomeWindow(_workingSettings.Clone(), persistSettings: false) { Owner = this }.ShowDialog()`.
- `DebugRestReminderButton` `Settings.DebugRestReminder` "Send rest reminder" → `App.ShowSystemNotification(Notification.Rest.Title, Notification.Rest.Message, Owner as MainWindow)`.
- `DebugNewYearNotificationButton` `Settings.DebugNewYearNotification` "Send New Year notification" → same with `Notification.NewYear.*`.
- `ChristmasPreviewButton` `Settings.PreviewChristmas` → `WelcomeWindow(clone, persistSettings: false, seasonalEvent: Christmas)`.
- `ChineseNewYearPreviewButton` `Settings.PreviewChineseNewYear` → same with `ChineseNewYear`.

### 3.4 GPS points tab (`Settings.GpsPoints`)

Header `Settings.GpsPoints` (16 Semibold), description `Settings.GpsPointsDescription` (italic muted), MapPin icon. Two columns 180 / *.

| Control | Loc key | Type | Default | Persisted / rules |
|---|---|---|---|---|
| `GpsDrawLinesBetweenPointsCheckBox` | `Settings.GpsDrawLinesBetweenPoints` | CheckBox | `false` | `GpsDrawLinesBetweenPoints` |
| `GpsLineMinimumDistanceTextBox` | `Settings.GpsLineMinimumDistancePixels` | text width 310 | `40` | Integer ≥ 0 (`GpsLineMinimumDistancePixels`); errors `Settings.GpsLineMinimumDistanceRequired`, `Settings.GpsNonNegativeRequired`. `EnsureDefaults` clamps 0..10000. |
| `GpsDrawLargePointsCheckBox` | `Settings.GpsDrawLargePoints` | CheckBox | `false` | `GpsDrawLargeGpsPoints` |
| `GpsTrackDrawingWidthTextBox` | `Settings.GpxTrackDrawingWidth` | text width 310 | `0` (`ToString("R", Invariant)`) | Double ≥ 0 (`GpsTrackDrawingWidth`); errors `Settings.GpsTrackDrawingWidthRequired`, `Settings.GpsNonNegativeRequired`. `EnsureDefaults` clamps 0..100. |
| Heading | `Settings.GpsTrackPointColors` "Track and point colors" | label | — | — |
| `GpsSingleColorRadioButton` | `Settings.GpsColorSingle` | radio group `GpsTrackColorMode` | selected default | `GpsTrackColorMode.SingleColor` |
| `GpsSpeedColorRadioButton` + `GpsSpeedProfileComboBox` | `Settings.GpsColorSpeed`; items Tag `Car`/`Bicycle`/`Walk` (`Settings.GpsSpeedProfileCar/Bicycle/Walk`) | radio + combo width 310 | profile `"Car"` | `GpsTrackColorMode.Speed`; profile stored as string. Profile combo enabled only when Speed selected. |
| `GpsFixedValueColorRadioButton` | `Settings.GpsColorFixedValue` | radio | — | `FixedValue` |
| `GpsReferenceIdColorRadioButton` | `Settings.GpsColorReferenceId` | radio | — | `ReferenceId` |
| `GpsTimestampColorRadioButton` | `Settings.GpsColorTimestamp` | radio | — | `Timestamp` |
| `GpsHeatmapColorRadioButton` + `GpsHeatmapBlendModeComboBox` | `Settings.GpsColorHeatmap`; items Tag `Normal`/`Additive`/`Multiply` (`Settings.GpsHeatmapBlendNormal/Additive/Multiply`) | radio + color swatch (22×22 `Theme.GpsHeatmapBrush`) + combo width 280 | blend `Normal` | `Heatmap`; blend enum. |
| `GpsHeatmapOverlayAdjustmentSlider` | `Settings.GpsHeatmapOverlayAdjustment` | Slider Min −10, Max 10, `TickFrequency=5` (not snapped, no tick marks shown; decorative labels −10, −5, 0, 5, 10 beneath) | `0` | Double `GpsHeatmapOverlayAdjustment`; `EnsureDefaults` clamps −10..10. |
| `GpsHeatmapUseTargetColorCheckBox` | `Settings.GpsHeatmapUseTargetColor` | CheckBox (indented 40) | `false` | `GpsHeatmapUseTargetColor` |

Enabling rule (`UpdateGpsOptionAvailability`, runs on construction and on any radio `Checked`): `GpsSpeedProfileComboBox` enabled iff Speed; `GpsHeatmapBlendModeComboBox`, slider, and target-colour checkbox enabled iff Heatmap. Radio `Checked` events also fire during load — guarded by idempotent updates. Validation order in `SaveGpsFields`: integer parse → double parse → non-negative check, each with its own MessageBox title `Settings.Title`. Loading uses invariant `"R"`/`ToString` for doubles and default for int; save stores the parsed values (clamping then happens in `EnsureDefaults` at the end of `Save_Click`).

### 3.5 Tile sources tab (`Settings.Sources`)

Two columns 250 / 10 / *. **Left:** label `Settings.Sources` "Tile sources", `SourcesListBox` (`DisplayMemberPath=Name`), right-aligned buttons `Common.Add` and `Common.Delete`. **Right:** scrollable editor for the selected source.

Editor fields (top to bottom; values shown for selected source, blank/defaults when none):

| Field | Loc key | Type | Default when creating (Add) | Validation / persisted property |
|---|---|---|---|---|
| Name | `Settings.SourceName` "Name" | TextBox | `Settings.NewSource` "New source", made unique via `TileSourceNameService.CreateUniqueName` | Trimmed, required (`Settings.SourceNameRequired`), unique among other sources (`Settings.SourceNameDuplicate`). `Name`. |
| URL | `Settings.SourceUrl` "URL" | multiline Height 72 wrap | `xyz:https://tile.openstreetmap.org/{z}/{x}/{y}.png` | Trimmed, required (`Settings.SourceUrlRequired`). `Source`. Help: `Settings.UrlHelp`. |
| Map max zoom | `Settings.MapMaxZoom` | text width 80 | `22` (`GeoConverter.MaxZoom`) | `SettingsFieldParser.TryParseZoom`: integer; values clamped to 0..22 silently; non-integer → `Settings.ZoomRangeRequired` "Zoom level must be an integer from {0} through {1}." (0, 22) for either zoom. `MapMaxZoom`. |
| Imagery max zoom | `Settings.ImageMaxZoom` | text width 80 | `22` | same. `ImageMaxZoom`. |
| API key / Token | `Settings.ApiKeyToken` | PasswordBox | "" | Trimmed → `AccessToken`. **Not persisted** (`[JsonIgnore]`; legacy values stripped on load) — session-only. |
| Attribution text | `Settings.AttributionText` | TextBox | "© OpenStreetMap contributors" | Trimmed → `AttributionText`. |
| Attribution URL | `Settings.AttributionUrl` | TextBox | `https://www.openstreetmap.org/copyright` | Trimmed → `AttributionUrl`. |
| No-tile ETag | `Settings.NoTileEtag` | multiline Height 70 | "" | Joined by newline when loaded; parsed by `SettingsFieldParser.ParseSignatures` (split on newlines, `,`, `;`, trimmed, empties removed). `NoTileEtags`. |
| No-tile MD5 | `Settings.NoTileMd5` | multiline Height 70 | "" | same → `NoTileMd5s`. |
| `VisibleCheckBox` | `Settings.VisibleByDefault` | CheckBox | `true` | `IsVisible`. |
| `KnownSourceCheckBox` | `Settings.KnownSource` "Known source; do not auto-detect maximum imagery zoom" | CheckBox | `false` | `IsKnownSource`. |
| `ExperimentalSmoothZoomCheckBox` | `Settings.ExperimentalSmoothZoom` "Experimental: smooth zoom" | CheckBox | from settings (`false`) | Top-level `AppSettings.ExperimentalSmoothZoom`; loaded in constructor, saved in `Save_Click` (not part of source fields). |

List actions and rules:
- `SourcesListBox_SelectionChanged`: when switching, first commit the previous source via `SaveCurrentSourceFields`; on validation failure re-select the previous item (guarded by `_loadingFields`) and keep editing it; otherwise load the newly selected source's fields and remember its current safety-warning kind. No dirty tracking for unsaved source edits on Back/X: edits to `_sources` are discarded unless Save is pressed.
- `AddSource_Click`: commits current fields (abort on failure); appends a new source with defaults above and selects it. `SaveCurrentSourceFields` runs when the selection changes, so invalid edits block adding.
- `RemoveSource_Click`: if selected is null → no-op. If `_sources.Count <= 1` → info MessageBox `Settings.KeepOneSource` "Keep at least one tile source." title `Settings.Title`. Otherwise remove selected (no confirmation), clear `_selectedSource`, select `min(oldIndex, count − 1)` (selection event loads that source).
- `SaveCurrentSourceFields` (also called by Save): validates name/URL/zooms (messages above), trims token/attribution, parses signatures, writes into the selected `TileSourcePreset`, refreshes the list display, then `TileSourceSafetyService.GetWarningKind(name, url)`; if the kind is not None **and differs from the kind recorded when the source was loaded**, show warning MessageBox `TileSourceSafetyService.GetWarningMessage(kind)` title `Common.Warning` "Warning"; then record the new kind. Initial load never warns.
  - Safety kinds (`TileSourceSafetyService`, see 06 §1.9 for detection tables): Google (`Settings.SourceSafetyGoogle`), Amap (`…Amap`), Baidu (`…Baidu`), Gcj02 (`…Gcj02`), Proprietary (`…Proprietary`).
- `Save_Click` writes `_workingSettings.TileSources = [.._sources]`. Removed defaults return via `EnsureDefaults` (§3.6).

### 3.6 Persisted settings touched by this window

| Property | Default | Normalization in `EnsureDefaults` |
|---|---|---|
| `ThemeId` | `"system"` | blank → `"system"` |
| `LanguageId` | `"system"` | `NormalizeLanguageId`; unknown → `"system"` |
| `ActiveSourceName` | `"Esri 世界影像"` | resolved from active layer after source merge |
| `MapMaxZoom` | 22 | clamp 0..22 |
| `ExperimentalSmoothZoom` | false | — |
| `TilePerformanceMode` | `Responsive` | invalid enum → Responsive |
| `TileCacheMaxAgeDays` | 30 | clamp 1..3650 |
| `DefaultImportProjectionId` | `"epsg:4326"` | alias normalization; unknown → WGS84 |
| `CustomImportProjectionWkt` | `""` | trim |
| `DisplayAlignmentProjectionId` | `"epsg:4326"` | alias normalization |
| `CustomDisplayAlignmentProjectionWkt` | `""` | trim |
| `DisplayAlignmentOffsetX/Y` | 0 | non-finite → 0 |
| `GpsDrawLinesBetweenPoints` | false | — |
| `GpsLineMinimumDistancePixels` | 40 | clamp 0..10000 |
| `GpsDrawLargeGpsPoints` | false | — |
| `GpsTrackDrawingWidth` | 0 | non-finite → 0; clamp 0..100 |
| `GpsTrackColorMode` | `SingleColor` | invalid → SingleColor |
| `GpsSpeedProfile` | `"Car"` | blank → `"Car"` |
| `GpsHeatmapBlendMode` | `Normal` | invalid → Normal |
| `GpsHeatmapOverlayAdjustment` | 0 | non-finite → 0; clamp −10..10 |
| `GpsHeatmapUseTargetColor` | false | — |
| `ShowThirdPartyIcons` | true | (Welcome only) |
| `AutosaveEnabled` / `AutosaveIntervalSeconds` / `AutosaveFilesPerLayer` | true / 300 / 1 | interval clamp 10..86400; files clamp 1..100 |
| `KeepBackupFileOnSave`, `NotifyOnEverySave`, `DebugMode` | false | — |
| `TileSources` | 6 defaults (Esri 世界影像, Esri 清晰世界影像（测试版）, Mapbox 卫星, OpenAerialMap 融合图层，由 Kontur.io 提供, OpenStreetMap（标准）, OpenTopoMap) | missing defaults re-added; matched defaults renamed/upgraded; zooms clamped 0..22; AccessToken never serialized |

**Quirks:** (1) `EnsureDefaults` re-adds any missing default tile source on every settings load, Settings open, and Save — default sources cannot be permanently deleted. (2) `AccessToken` is never written to `settings.json`. (3) Zoom out-of-range is clamped, not rejected. (4) Saving a source selection can change `ActiveSourceName` and top-level `MapMaxZoom`. (5) Source deletion has no confirmation and no undo. (6) Selecting a different theme/language survives Back/X by design. (7) Theme/language preview calls `ThemeService.ApplyTheme` / `LocalizationService.ApplyLanguage` before any validation; a subsequent Save failure inside the dialog leaves the preview active until the dialog closes.

---

## 4. `LayersWindow`

**Purpose:** manage saved tile-layer URL bookmarks and load one into the main map. **Opened by:** Tools ▸ Layers, Ctrl+N. **Modal** (owned by MainWindow); no `WindowStartupLocation` (WPF default manual); 480×420; resizable; title `Layers.Title` "Layer manager".

| Control | Loc key | Type | Notes |
|---|---|---|---|
| URL label | `Layers.Url` "Layer URL:" | label | — |
| `LayerUrlTextBox` | — | TextBox width 320 | Cleared after a successful Add. |
| `LayerTypeComboBox` | — | ComboBox width 80, items `XYZ`, `TMS` (hardcoded, default index 0) | — |
| `LayersListBox` | — | ListBox | Items are plain strings `"[TYPE] URL"`. No multi-select, no context menu, no double-click handler. |
| Add | `Common.Add` | button width 80 | `AddLayer_Click` |
| Remove selected | `Layers.RemoveSelected` | button width 80 | `RemoveLayer_Click` |
| Load selected | `Layers.LoadSelected` | button width 100 | `LoadSelected_Click` |

**Actions**
- `Loaded` → `LayerService.LoadLayers()` (reads `layers.json`, a JSON array of strings; resolve current/legacy path; corrupt/missing → empty; errors logged) → fills list.
- `AddLayer_Click`: `url = text.Trim()`; blank → warning MessageBox `Layers.UrlRequired` "Enter a layer URL." with title **`Common.Settings` "Settings"** (quirk). Item text = `$"[{type}] {url}"`. Append; clear textbox; persist via `SaveLayersToFile()`; on save failure remove the item and show `PersistenceErrorPresenter`.
- `RemoveLayer_Click`: requires selection; remove item; persist; on failure re-insert at the same index and show `PersistenceErrorPresenter`.
- `SaveLayersToFile`: `LayerService.SaveLayers(items, out error)` → `AtomicFile.WriteAllText(layers.json, JSON pretty)`; failure → `PersistenceErrorPresenter.Show(this, error)` and returns false.
- `LoadSelected_Click`: no selection → info `Layers.SelectLayer` "Select a layer to load." title `Layers.Title`. Parse the item string: if it starts with `[` and has `]` at index > 1 → `type` = inside trimmed, `url` = remainder trimmed; otherwise `type = ""`, `url = item`. If `type` equals `"WMS"` (case-insensitive) → warning `Layers.UnsupportedWms` "WMS layers are not implemented yet. Add an XYZ or TMS tile layer." title `Layers.UnsupportedTitle` "Unsupported layer". If `Owner is MainWindow main`: call `main.LoadLayer(type, url)` when `type` non-empty, else `main.LoadMapFromUrl(url)`; then `Close()` (dialog result remains null/false). If owner is not MainWindow → error `Layers.MainWindowMissing` title `Common.Error`.
  - `MainWindow.LoadMapFromUrl(url)`: creates/gets a custom source named `Main.CustomSource` and adds an imagery layer at the top of `ImageLayers` (saves settings immediately). `LoadLayer(type, url)` normalizes the source string with the layer type and uses `Main.CustomLayer` as source name. Neither clears the current document.
- `Closed` → `SaveLayersToFile()` again (so X-close also persists; failures show an error after the dialog is closing).

**Close semantics:** no OK/Cancel; mutations are saved immediately and on close. Loading a layer closes the window without setting `DialogResult`; MainWindow does nothing after `ShowDialog` returns.

---

## 5. `FeatureTagsWindow`

**Purpose:** edit one feature's tags as `key=value` lines. **Opened by:** Edit tags (Edit menu / Selection menu / Ctrl+T / toolbar). MainWindow commits pending modes, requires exactly one selected feature (0 → silent; >1 → info `Main.EditTagsSelectOne` title `FeatureTags.Title`), then opens this dialog modally, centered on owner. Title `FeatureTags.Title` "Edit Tags"; 560×420, min 480×320; resizable.

| Control | Type | Default | Notes |
|---|---|---|---|
| `FeatureTextBlock` | label SemiBold wrap | `FeatureTags.FeatureFormat` "Feature: {0}    Geometry: {1}" with `feature.Id` (32-char GUID) and **enum name** `GeometryType` (`Point`, `LineString`, `Polygon` — not localized) | — |
| `TagsTextBox` | multiline TextBox, AcceptsReturn, NoWrap, both scrollbars auto | `FormatTags(feature.Attributes)`: one `key=value` per line, keys sorted Ordinal, `Environment.NewLine` separators; empty string if no tags | No syntax highlighting, no autocomplete. |
| Save | button `Common.Save`, `IsDefault=True` | — | `Save_Click` |
| Cancel | button `Common.Cancel`, `IsCancel=True` | — | Closes with null/false; no changes. |

**Parsing (`ParseTags`, on Save):** split on `\r\n` and `\n` with each line trimmed (TrimEntries); skip empty lines; for each non-empty line find the first `'='`; if index ≤ 0 (no `=` or starts with `=`) → `InvalidDataException` `FeatureTags.LineRequiresKeyValue` "Line {0:N0} must use key=value." (line number = 1-based index in the split array, so blank lines count). `key = text[..sep].Trim()`; if empty → `FeatureTags.EmptyKey` "Line {0:N0} has an empty key." (practically unreachable because trimmed lines start with a non-space and `sep > 0`). `value = text[(sep+1)..].Trim()`. Dictionary is Ordinal: **later duplicate keys overwrite earlier ones**; an `=` inside the value is kept; there is no escaping/quoting; a trailing `=` yields an empty value. On parse error → warning MessageBox `ex.Message` title `FeatureTags.Title`, dialog stays open. On success → `Tags` set to the parsed dictionary and `DialogResult = true`.

**Result:** `Tags : IReadOnlyDictionary<string,string>` (Ordinal). MainWindow executes `SetFeatureAttributesCommand(feature, window.Tags)` (replaces the whole attribute map as one undoable command; returns false if no changes), then refreshes list/canvas/UI.

---

## 6. `DataValidatorWindow`

**Purpose:** run OSM data validation rules against the document (or only the currently selected features) and offer one-click fixes. **Opened by:** Tools ▸ Data validator. **Modal**, owned by MainWindow, centered on owner. Title `DataValidator.Title` "Data validator"; 860×640, min 680×420; resizable.

**Constructor:** `DataValidatorWindow(EditorSession? editor = null, IReadOnlyCollection<MapFeature>? selection = null, Action<MapFeature>? navigate = null)`. Runs `RunValidation()` immediately.

| Control | Loc key | Type | Notes |
|---|---|---|---|
| Heading | `DataValidator.Title` | label 18 SemiBold | Plus description `DataValidator.Description` "OSM data validator, able to detect common errors caused by users and editor programs." and `ShieldCheck` accent icon (34×34). |
| Run | `DataValidator.Run` "Run validation" | button | `Run_Click` → `RunValidation()` |
| Locate | `DataValidator.Locate` | button | `Locate_Click` → `LocateSelectedIssue()` |
| Fix | `DataValidator.Fix` | button | `Fix_Click`; always enabled |
| `IssueDataGrid` | — | read-only single-select DataGrid, `AutomationProperties.Name = DataValidator.Results`, double-click → `LocateSelectedIssue()` | Columns: `Common.Status` (width 100, `SeverityText`), `DataValidator.Target` "Object" (180, `TargetText`), `DataValidator.Message` "Problem" (*, `Message`), `DataValidator.Fix` (220, `FixText`). WPF DataGrid default header-click sorting is enabled. |
| `SummaryTextBlock` | — | muted label, live region Polite | `NoDocument` / `NoIssues` / `IssueCount` / exception message |
| Close | `Common.Close`, `IsCancel=True`, width 88 | button | closes with null; nothing else |

**Rows (`ValidationIssueItem`):** `SeverityText = issue.Severity.ToString()` (`Information`, `Warning`, `Error` — unlocalized enum names); `TargetText = "{issue.Target.Type} {issue.Target.Id}"` (`Feature <guid>` or `Node|Way|Relation <osmId>`; enum names unlocalized); `Message`; `FixText = issue.SuggestedFix?.Description ?? ""`.

**`RunValidation()`**
- `Document = editor?.Document`. Null → empty list, summary `DataValidator.NoDocument` "Open map data before running validation."
- Take `snapshot = document.CreateSnapshot()`; `OsmDocumentSync.Synchronize(snapshot)` — validates what an upload would send (new features get OSM identities, moved vertices final positions) without touching the live document. Any exception → empty list, summary = `ex.Message`.
- Store `_validatedSnapshot = snapshot`. Feature set = snapshot features whose `Id` is in the captured selection (selection captured at dialog construction); if no selection → all snapshot features.
- `new ValidationService().Validate(new ValidationContext(features, snapshot.Osm))` → default rules (tag, geometry, relation, duplicate node, untagged object, highway connectivity; `ValidationRules.cs`, 02 spec). Results are sorted: severity descending, then `RuleId` Ordinal, then target type, then target id Ordinal.
- Summary: `DataValidator.IssueCount` "Found {0:N0} validation issues." or `DataValidator.NoIssues` "No validation issues found.".

**`FindFeature(target)`:** if `target.Type == Feature` → live document feature with `Id == target.Id`; otherwise parse `target.Id` as long OSM id, map `Node/Way/Relation` to primitive type, find matching feature by `Osm.PrimitiveType` + `Osm.Id` in `_validatedSnapshot` (fallback live document), then map back to the live document feature with the same `Id`. Returns null if absent.

**`Locate` / double-click:** selected row → `FindFeature`; if found call `_navigate(feature)` — MainWindow selects that feature and centers the viewport on `feature.Bounds.Center`. No feedback when not found.

**`Fix_Click`:** requires a selected row, `_editor != null`, a resolved live feature, and a `SuggestedFix`. Supported kinds (`ValidationFixKind`):
- `RemoveTag` with non-empty `TagKey` → `SetFeatureAttributesCommand.CreatePatch(feature, { tagKey: null })` (removes the tag).
- `RemoveConsecutiveDuplicatePoints` → `SetFeaturePartsCommand` removing consecutive equal points in each part.
- `ClosePolygon` → `SetFeaturePartsCommand` appending the first point to the end of each non-empty part not already closed.
- Geometry fixes return null when nothing would change; unknown kinds return null.
If the command is null or `_editor.Execute(command)` returns false → return silently (no message). Otherwise re-run validation (rows and summary refresh), then `_navigate(feature)`.

**Close semantics:** all fixes are undoable commands on the main editor's stack and take effect immediately, even if the window is later closed; MainWindow refreshes feature list, vector layer, and UI after the dialog returns. Fix state, validation results, and `Locate` selections are not persisted.

---

## 7. `RelationEditorWindow`

**Purpose:** edit an OSM relation's ordered member list (or create a new relation from selected features), resolve missing members from the API. **Opened by:** Edit relation / Create relation (07 §4.5). **Modal**, centered on owner. Title `Osm.Relation.Title` "Edit relation"; 760×560, min 640×420; resizable.

**Constructors:**
`RelationEditorWindow(MapDocument document, OsmRelation? relation, IEnumerable<OsmRelationMember> initialMembers, IReadOnlyList<MapFeature>? selection = null, Func<OsmRelation, CancellationToken, Task<OsmRelationMemberDownloadResult>>? downloadMissingMembers = null)`
- Edit: `relation` = existing `OsmRelation`, `initialMembers = relation.Members`, `downloadMissingMembers` callback (MainWindow) — edit path.
- Create: `relation = null`, `initialMembers` from selected features (those with `Osm != null`), `selection = selectedFeatures`, no download callback.
- Result: `Members : IReadOnlyList<OsmRelationMember>` (type, id, trimmed role), set on Save.

**Header**
| Element | Text | Visibility |
|---|---|---|
| `HeaderTextBlock` | `Osm.Relation.HeaderNew` "New relation" or `Osm.Relation.HeaderFormat` "Relation: {0}    Type: {1}" (`relation.Id`, value of tag `type` or "") | always |
| `MemberCountTextBlock` | `Osm.Relation.MemberCount` "Members: {0:N0}" | always |
| `IncompleteMembersTextBlock` | `Osm.Relation.IncompleteMembers` "{0:N0} relation members are not downloaded locally. Their references are still preserved in this list; edit with care." (count = `OsmRelationCompleteness.FindMissingMembers(document.Osm, relation).Count`) | only when edit and missing > 0 |
| `DownloadMissingMembersButton` | `Osm.Relation.DownloadMissingMembers` | only when edit, missing > 0, and callback provided |
| Cancel (download) | `Common.Cancel` | visible only while downloading |
| `DownloadStatusTextBlock` | status text | always (empty initially) |

**Left: members grid**
- `MembersDataGrid` (`ObservableCollection<RelationMemberRow>`, single selection, row/column virtualization, single-line): columns **Type** (70, read-only, localized `Osm.Upload.Primitive.Node/Way/Relation`, captured at row creation), **ID** (`Main.Features.Id` "ID", 90, read-only, OSM id long), **Role** (80, **editable** text cell updating `RelationMemberRow.Role`), **Info** (*, read-only `Description`). Header-click sorting is enabled by DataGrid default (sorts the view only).
- Buttons: `Common.Remove`, `Osm.Relation.MoveUp` "Move up", `Osm.Relation.MoveDown` "Move down" — act on the selected row; Move buttons are no-ops at the ends. Row count text updates on add/remove (not on move).

**Right panel (width 270, 1 px border):**
| Control | Loc key | Notes |
|---|---|---|
| Object type | `Osm.Relation.CandidateType` | label |
| `TypeComboBox` | — | items `Node`, `Way`, `Relation` (enum values; default `Way`); change → `RefreshCandidates` |
| Available objects | `Osm.Relation.Candidates` | label; `CandidateListBox` (`DisplayMemberPath=Display`, single select) sits in the same grid row with a top margin so the label overlays above it; no double-click |
| Role | `Osm.Relation.Role` | label + `RoleTextBox` (not cleared after adding; trimmed when used) |
| `Add member` | `Osm.Relation.AddMember` | `AddMember_Click` — adds selected candidate |
| `Add selected` | `Osm.Relation.AddSelected` | `AddSelected_Click` — adds every selected main-window feature |

**Candidates (`RefreshCandidates`):** all `document.Features` (active data layer; hidden features are not filtered out) with `Osm != null`, `Osm.PrimitiveType` matching the chosen type, ordered by `Osm.Id`, excluding pairs `(Type, Id)` already in `_members`. Display (`Describe(feature)`): `"{id} · {name}"` when tag `name` is non-blank; else for Way `"{id} · {0:N0} nodes"` (`Osm.Relation.WayNodeCount`); else for Relation with tag `type` `"{id} · type={relationType}"`; else `"{id}"`. Refreshed on construction, type change, add, remove, and after a member download.

**Rows (`RelationMemberRow`):** `Type`, `Id` immutable; `Role` and `Description` raise `INotifyPropertyChanged`. Initial description (`DescribeMember`): a matching local document feature → `Describe(feature)`; else if the member exists in `document.Osm` → the id string; else `Osm.Relation.MemberNotDownloaded` "Not downloaded locally".

**Actions**
- `AddMember_Click`: no candidate selected → info `Osm.Relation.EmptySelection` "Select an object to add." title `Osm.Relation.Title`. Else append row `(candidate.Type, candidate.Id, RoleTextBox.Text.Trim(), candidate.Display)`, update count, refresh candidates.
- `AddSelected_Click`: for each captured `_selection` feature with `Osm != null`, map primitive → member type (skip failures), skip if `(type, Osm.Id)` already present (including ones added earlier in the loop), append row with role `RoleTextBox.Text.Trim()` and `Describe(feature)`. Update count, refresh candidates. Never adds duplicates; silently ignores features without OSM identity.
- `RemoveMember_Click`: remove selected row; update count; refresh candidates.
- `MoveUp_Click` / `MoveDown_Click`: `ObservableCollection.Move(index, index ± 1)`; no-op at boundaries; selection follows the row; candidate list unaffected.
- `DownloadMissingMembers_Click` (async): requires non-null relation & callback. Dispose old CTS, new CTS; disable download button; show cancel button; status `Osm.Relation.DownloadingMembers` "Downloading relation members...". `await callback(relation, token)` → update every row's `Description = DescribeMember(type, id)`; update incomplete display; status `Osm.Relation.DownloadResult` "Downloaded {0:N0} objects; {1:N0} members are still unavailable." (`result.DownloadedPrimitiveCount`, `result.StillMissingMembers.Count`). `OperationCanceledException` → `Osm.Relation.DownloadCanceled` "Member download was canceled."; other exception → log "Failed to download missing members for relation {id}" and `Osm.Relation.DownloadFailed` "Member download failed: {0}". Finally: hide cancel, dispose/null CTS, re-enable download, refresh incomplete display (button hides if nothing is missing any more). MainWindow's callback downloads via `OsmRelationMemberDownloadService` using active account's API base URL (or default) into `_document.Osm` and refreshes the main window if primitives were added.
- `CancelMemberDownload_Click`: cancels the CTS.
- `Closed`: cancels the CTS (in-flight download aborts; result ignored).

**Save / Cancel**
- Save (`Common.Save`, `IsDefault=True`): `Members = rows.Select(m => new OsmRelationMember(m.Type, m.Id, m.Role.Trim())).ToList()`; `DialogResult = true`. No validation (duplicate members impossible through UI; empty member list is allowed).
- Cancel (`Common.Cancel`, `IsCancel=True`): closes with null/false.
- MainWindow on OK: edit path → `Editor.Execute(new SetRelationMembersCommand(feature, window.Members))` and refresh; create path → `CreateRelationCommand(window.Members, {"type": "multipolygon"})`, refresh, select created feature.

---

## 8. `OsmDownloadWindow`

**Purpose:** pick a geographic rectangle on an OSM standard-tile preview map (with place search) and trigger OSM data download. **Opened by:** File ▸ Download OSM data (Ctrl+Shift+Down), toolbar, plugin action. **Modal**, owned by MainWindow, centered on owner. Title `Osm.Download.Title` "Download OpenStreetMap data"; 1000×720, min 720×520; resizable. Full workflow context: 05 §14.1; error mapping: 05 §2.10.

**Constructor:** `OsmDownloadWindow(Func<GeoBounds, IProgress<OsmDownloadStage>, CancellationToken, Task<bool>> downloadAsync)` — MainWindow passes `DownloadOsmBoundsAsync`. Public result: `SelectedBounds : GeoBounds?`.

### 8.1 Controls

| Region | Control | Loc key / text | Behaviour |
|---|---|---|---|
| Header | Title | `Osm.Download.StandardMap` "OpenStreetMap Standard" (15 SemiBold) | — |
| Header | `SearchTextBox` | tooltip `Osm.Download.SearchTooltip` "Search for a place or address to center the map"; min width 220, height 26 | `TextChanged` → `UpdateSearchControls`; Enter (`KeyDown`) → `SearchAsync` (handled, so it does **not** trigger the default Download button) |
| Header | `SearchButton` | tooltip `Osm.Download.SearchButton` "Search"; 26×26 search icon | enabled when query non-blank and idle; click → `SearchAsync` |
| Header | `ClearSearchButton` | tooltip `Osm.Download.ClearSearch` "Clear search"; 26×26 X icon | enabled when query non-blank and idle; cancels search, clears text, restores selection/no-selection status |
| Header | `ZoomTextBlock` | `Osm.Download.ZoomLevel` "Zoom level {0}" | updates on every zoom change; initial "Zoom level 1" |
| Map | `MapViewport` | automation name `Osm.Download.MapAutomationName` "OSM download area map"; background `Theme.MapBackgroundBrush`; crosshair cursor, focusable | left-drag = select area; right-drag = pan; wheel = zoom; size change → re-render (120 ms). Hosts `TileLayer` (`TileLayerElement`, non-hit-testable), `SelectionRectangle` (accent 2 px border + `Theme.SelectionBrush` at 0.65 opacity), zoom buttons, gesture hint `Osm.Download.MapGestureHint` "Right-drag to pan · Left-drag to select area" (bottom-left), attribution link "© OpenStreetMap contributors" → opens `https://www.openstreetmap.org/copyright` in the default browser (bottom-right) |
| Map | Zoom in / out | tooltips `Osm.Download.ZoomIn` / `Osm.Download.ZoomOut`; 34×34 buttons stacked top-left | anchor = viewport center; render delay 0 |
| Footer | `SelectionStatusTextBlock` | default `Osm.Download.NoSelection` "No download area selected" | `.Text` + foreground `Theme.ErrorBrush` for errors, else `Theme.MutedTextBrush` |
| Footer | `DownloadButton` | `Common.Download` "Download" + Download icon; `IsDefault=True` | enabled iff idle and `SelectedBounds != null`; click → `Download_Click` |
| Footer | `CancelButton` | `Common.Cancel` | click → `Cancel_Click` |
| Footer | `DownloadProgressBar` | Height 3, indeterminate | visible only while downloading |

### 8.2 Map state and interaction

- State: `_center` (GeoPoint, initial `(0, 0)`), `_zoom` (initial **1**), clamp **1..19** (`MinimumZoom`/`MaximumZoom`), `_selectionStart`, `_panStart`, transforms, wheel remainder, CTSs (`_renderCts` for tile loading, `_renderDebounceCts` for delay, `_downloadCts`, `_searchCts`), `_isDownloading`, `_isSearching`.
- Tiles: `_tileService.TileTemplate = "https://tile.openstreetmap.org/{z}/{x}/{y}.png"`; `ApplySourceOptions(19, 19)`; uses the shared `TileImageLoader` (global memory/disk cache and `TilePerformanceMode`). Rendering: visible tile range for the viewport at `_zoom` with **1-tile buffer**; requests enumerated by distance from center; load with **2** parallel workers (`Parallel.ForEachAsync`, `MaxDegreeOfParallelism = 2`), skipping cancelled/failed/null tiles; on completion (if not superseded) sort tiles by Top then Left and `TileLayer.SetTiles(...)`; reset pan preview to anchor if a pan is in progress. If zero tiles loaded and no selection → status `Osm.Download.TileUnavailable` "Standard map tiles are temporarily unavailable".
- Left mouse down (ignored if a pan/selection is already active): focus viewport, record start, show zero-size selection rectangle, capture mouse. Left up: rect from start to current; release capture; if `width < 4 || height < 4` → `ClearSelection()`; else `SelectedBounds = VectorMapInteraction.ScreenRectToGeoBounds(rect, center, zoom, viewportSize)` and `UpdateSelectionStatus()`.
- Right mouse down (ignored while selecting/panning): `BeginPan` (record start; cursor Hand); move applies a translation preview (`RenderTransform` offset from `_panBaseTransform`); right up: `_center = GetCenterAfterPan(_center, delta, _zoom)`, release, cursor Cross, `ClearSelection()`, `ScheduleRender()`. During pan, if the un-rendered delta from the pan anchor reaches **160 px**, commit that delta into `_center`, reset the anchor to the pointer, and `ScheduleRender(120)`.
- Wheel: if panning, commit pending pan and end pan first. `ConsumeMouseWheelDelta(ref remainder, e.Delta)` (120 units per step, remainder carried); for each step call `ChangeZoom(sign, pointerPosition, renderDelay: 180 ms)`. Wheel up/forward (positive delta) = zoom in. Must be handled (`Handled = true`).
- `ChangeZoom(delta, anchor, delay)`: clamp to 1..19; if unchanged return; `_center = GetCenterAfterZoom(_center, oldZoom, newZoom, anchor, viewport)` (pointer-anchored); apply a preview scale `2^(new−old)` about the anchor; `_zoom = newZoom`; `ClearSelection()`; update zoom label; `ScheduleRender(delay)`.
- `ScheduleRender(delay)`: cancel pending render + debounce; new debounce CTS; after delay (if still current) run `RenderTilesAsync`. `SizeChanged` (when loaded) → `ScheduleRender(120)`.

### 8.3 Selection status and validation

- `ClearSelection()`: `SelectedBounds = null`, hide rectangle, status `Osm.Download.NoSelection` (muted), `UpdateSearchControls()`.
- `UpdateSelectionStatus()`: area = `(maxLon − minLon) × (maxLat − minLat)` in square degrees. Calls `OsmApiClient.ValidateDownloadBounds(bounds)` (coordinates in range and non-degenerate; area ≤ **25** sq°, `MaximumOverpassDownloadArea`):
  - throws `InvalidDataException` (message currently hardcoded Chinese in `OsmApiClient`, e.g. for > 25 sq°) → status = `ex.Message` in error colour; download stays disabled only by the same validity rule as below (see below).
  - area > **0.25** sq° (`MaximumDownloadArea`) → status `Osm.Download.AreaOverpass` "Area is {0:0.####} square degrees and exceeds the OSM standard API limit. It will be downloaded through Overpass API." shown in **error colour** (quirk) though Download remains enabled.
  - else → `Osm.Download.AreaSelected` "Area: {0:0.#####}, {1:0.5#####} - {2:0.#####}, {3:0.#####} - {4:0.####} square degrees" with args (minLon, minLat, maxLon, maxLat, area) (muted).
- `UpdateSearchControls()`: `busy = _isDownloading || _isSearching`; search box enabled = !busy; search & clear buttons enabled = !busy && query non-blank; Download enabled = !busy && `SelectedBounds != null`.
- Note: `SelectedBounds` remains set even if `ValidateDownloadBounds` threw for > 25 sq°, so Download is clickable and will fail again in `Download_Click` with the same error message.

### 8.4 Place search (`SearchAsync`, Nominatim)

- No-op if downloading, already searching, or trimmed query empty. Cancel/dispose previous search CTS; new CTS; `SetSearchState(true)` (locks search/clear/download); status `Osm.Download.Searching` "Searching for {0}...".
- `OsmPlaceSearchService.SearchAsync(query, token)`: GET `https://nominatim.openstreetmap.org/search?format=jsonv2&addressdetails=1&limit=1&q=<query>&accept-language=<CurrentUICulture.Name>` (URL-escaped), UA `WPF-OpenStreetmap-Editor/1.0`, 20 s timeout; first result; parse `lat`, `lon`, optional 4-value `boundingbox` (south, north, west, east); display name or query fallback.
- Result null → error status `Osm.Download.SearchNoResults` "No place was found for "{0}"."; result → `_center = result.Center`, reset tile transform and pan base, `_zoom = fit bounds` (`VectorMapInteraction.GetFitZoom` with max 19, clamped 1..19; largest zoom where the bbox fits within 85% of viewport width/height) when bounds valid, else `14`; update zoom label; `ClearSelection()`; `ScheduleRender()`; status `Osm.Download.SearchResult` "Showing {0}".
- `OperationCanceledException` ignored; other exception → log "OSM place search failed", status `Osm.Download.SearchError` "Could not search for places. Check the network and try again.".
- Finally: clear CTS if current; `SetSearchState(false)` (re-enables controls by the rules above; a successful search leaves `SelectedBounds` null until the user selects).
- `ClearSearch_Click`: cancel search; clear text; update controls; status = NoSelection if no selection else `UpdateSelectionStatus()` (no exception path: valid existing selection re-validates).

### 8.5 Download / cancel / close

- `Download_Click`: requires `SelectedBounds`; re-run `ValidateDownloadBounds` (failure → catch path below); `SetDownloadState(true)` (map disabled, Cancel enabled, indeterminate progress visible, search controls disabled); new `_downloadCts`; progress callback `SetStatus(GetProgressMessage(stage))`:
  - `StandardApi` → `Osm.Download.Progress.StandardApi` "Downloading data from OpenStreetMap...";
  - `OverpassFallback` → `Osm.Download.Progress.Overpass` "The standard API cannot handle this area. Retrying with Overpass API...";
  - `Importing` → `Osm.Download.Progress.Importing` "Download complete. Importing map data...";
  - default → `Osm.Download.Progress.Default` "Downloading map data...".
  `await downloadAsync(bounds, progress, token)`: `true` → `SetDownloadState(false)`; `DialogResult = true` (window closes); `false` → status `Osm.Download.CanceledRetry` "Download canceled. Adjust the selected area and try again.". `OperationCanceledException` → same `CanceledRetry` status. Other exception → log "OSM download failed"; status = `OsmDownloadErrorFormatter.GetMessage(ex)` in error colour. Finally: dispose/null CTS; if window still visible → `SetDownloadState(false)`.
  - `OsmDownloadErrorFormatter.GetMessage`: `SpatialDataLimitException`/`InvalidDataException` → `ex.Message`; `OsmDownloadFallbackException` → `Osm.Download.Error.FallbackFailed`; HTTP 400 → `…BadRequest`; 429 → `…TooManyRequests`; other HTTP status → `…HttpStatus` "The OSM server returned HTTP {0}. Try again later."; `TaskCanceledException`/`TimeoutException` → `…Timeout`; other `HttpRequestException` → `…Connection`; default → `…Generic`. **Quirk (05 §2.10):** because `OperationCanceledException` is caught before `Exception`, .NET HTTP timeouts surface as "Download canceled…"; on macOS map `URLError.timedOut` → timeout string and `URLError.cancelled` → canceled string.
  - MainWindow's `DownloadOsmBoundsAsync` first asks `ConfirmDiscardChanges("Main.Discard.OsmDownload")`; declining returns `false` → the dialog shows the "canceled" status and stays open. On success it downloads via `OsmApiClient.DownloadMapAsync` (standard API, Overpass fallback when area > 0.25 sq°), imports to a temp `.osm` file, replaces the document, fits the viewport, and returns `true`.
- `Cancel_Click`: if `_isDownloading` → disable Cancel, status `Osm.Download.Canceling` "Canceling download...", cancel `_downloadCts` (do **not** close; completion path closes or reports). Otherwise `DialogResult = false` (closes).
- `SetDownloadState(isDownloading)`: `_isDownloading`; disable/enable map viewport; `CancelButton.Enabled = true`; show/hide progress; update search controls.
- `OnClosing`: if downloading → cancel the close (`e.Cancel = true`) and invoke `Cancel_Click` (starts cancellation; user must close again after completion). Otherwise proceed.
- `Closed`: cancel/dispose download, search, debounce, render CTSs; dispose `TileService` and `OsmPlaceSearchService`.
- **Result:** only `DialogResult = true` on callback success; MainWindow ignores `SelectedBounds` (the callback already owns the bounds) and simply closes. Any other close leaves the map unchanged.

**Quirks:** initial view is world at (0,0), zoom 1; selection is cleared on zoom, pan, and search; overpass notice uses error colour; error messages from `OsmApiClient` bounds validation are Chinese-only; the "Download cancelled" message is shown both for user cancel and for declining the discard-changes confirmation.

---

## 9. `OsmUploadWindow`, `OsmFeatureMetadataWindow`, `OsmUploadErrorWindow`

### 9.1 `OsmUploadWindow`

**Purpose:** review the pending OSM change set (create/modify/delete), set changeset metadata, optionally regenerate with AI, optionally edit raw OSM metadata on selected objects, then confirm upload. **Opened by:** File ▸ Upload to OSM (Ctrl+Shift+Up), toolbar, plugin action — after account/credential checks and a non-empty preview (07 §4.1, 05 §3.8). **Modal**, centered on owner. Title `Osm.Upload.Title` "Upload to OpenStreetMap"; 860×560, min 720×460; resizable.

**Constructor (used by MainWindow):** `OsmUploadWindow(OsmAccount account, OsmChangeBuildResult preview, Func<OsmChangeBuildResult> previewFactory, Func<MapFeature, OsmFeatureMetadata?, bool> metadataUpdater, MapDocument? document = null, BetterIdAiClient? aiClient = null)`. Convenience overloads: `(account, preview)` (preview factory returns the same preview; updater mutates `feature.Osm` directly, no undo) and `(account, preview, previewFactory)`. `_document`/`_aiClient` are null in the convenience forms (AI button disabled).

**Outputs (read after `ShowDialog`):** `Comment` (trimmed text), `Source` (trimmed text), `ReviewRequested` (bool), `UploadStrategy` (enum; fallback `SingleRequest`), `ChunkSize` (int; unparsable → 0), `MetadataChanged` (bool). `DialogResult == true` means confirmed upload.

**Left column (260 wide)** — three equal GroupBoxes with `DisplayMemberPath=Label` ListBoxes:
- `CreateGroupBox` / `CreateListBox`, header `Osm.Upload.CreateCount` "Objects to create: {0:N0}" (initially `Osm.Upload.Create` "Create").
- `ModifyGroupBox` / `ModifyListBox`, header `Osm.Upload.ModifyCount` "Objects to modify: {0:N0}" (initially `Osm.Upload.Modify` "Modify").
- `DeleteGroupBox` / `DeleteListBox`, header `Osm.Upload.DeleteCount` "Objects to delete: {0:N0}" (initially `Osm.Upload.Delete` "Delete").
- Selection is exclusive across the three lists (`ChangeList_SelectionChanged` clears the other two). Initial selection (`SelectFirstChangeItem`) picks the first non-empty list in order **Modify → Create → Delete** and selects its index 0.
- Rows are built by reparsing `preview.Xml` (`<osmChange>` root; sections `create`/`modify`/`delete`; child elements `node`/`way`/`relation`; attribute `id`): label = `"{PrimitiveLabel} {id} {details}"`, primitive labels `Osm.Upload.Primitive.Node/Way/Relation` ("node"/"way"/"relation"), details = Way `Osm.Upload.WayDetails` "({0:N0} nodes)" (`<nd>` count), Relation `Osm.Upload.RelationDetails` "({0:N0} members)" (`<member>` count), Node `""`. A row's `Feature` is resolved from `preview.References` grouped by `(Type, OldId)` (first reference's `Feature`); null for shared nodes or primitives without a 1:1 source feature (including deleted ones that have no source feature).

**Right column (top → bottom):**
| Control | Loc key / format | Type / default | Notes |
|---|---|---|---|
| `AccountTextBlock` | `Osm.Upload.AccountFormat` `Upload to "{apiBaseUrl}"    Account: {displayName}    Authentication: {authName}` | SemiBold wrap | `authName` = `OsmAuthenticationMethodDisplay.GetName` ("User name and password" / "OAuth 2.0") from the account. |
| `ChangeSummaryTextBlock` | `Osm.Upload.Summary` "Create {0:N0}, modify {1:N0}, delete {2:N0}" (`preview.CreateCount/ModifyCount/DeleteCount`) | SemiBold wrap | Refreshed with preview. |
| Changeset comment label | `Osm.Upload.ChangesetComment` | label | — |
| `CommentComboBox` | suggestions `Osm.Upload.DefaultComment.Update` "Update OpenStreetMap data", `.Fix` "Fix map features", `.Add` "Add missing map features" | editable ComboBox (`IsEditable=True`, no initial text — empty until typed or generated); max dropdown 160 | `Comment` = trimmed text; required on Upload. |
| `AiSummaryButton` | `Osm.Upload.GenerateAi` "Generate with AI" | button, right of comment | Enabled iff `_document != null && _aiClient != null`; tooltip `Osm.Upload.AiAvailable` "Generate a changeset comment from the current upload preview." or `Osm.Upload.AiUnavailableTooltip` "AI generation is available when upload is opened from the main window." |
| `ReviewRequestedCheckBox` | `Osm.Upload.RequestReview` "Request review from other mappers" | CheckBox, default false | Adds `review_requested=yes` to the changeset (handled by MainWindow/API). |
| Strategy label | `Osm.Upload.Strategy` "Upload strategy" | label | — |
| `UploadStrategyComboBox` | options `Single` → `Osm.Upload.Strategy.Single` "Upload all objects in one request", `Chunked` → `...Chunked` "Upload in chunks", `Individual` → `...Individual` "Upload each object individually" (`DisplayMemberPath=Label`, `SelectedValuePath=Strategy`) | default **Chunked** | Change → shows/enables `ChunkSizeTextBox` only for Chunked. |
| `ChunkSizeTextBox` | — | text width 72, initial `"1000"`, collapsed & disabled unless Chunked | `ChunkSize` = `int.TryParse` invariant, else 0; must be > 0 when Chunked. |
| `IncompleteRelationsWarningTextBlock` | `Osm.Upload.IncompleteRelationsWarning` "{0:N0} relations in this upload reference {1:N0} member objects that are not downloaded locally. Verify their membership before uploading." | muted wrap, collapsed unless report non-empty | Computed from `OsmRelationCompleteness.FindIncompleteUploadedRelations(document, preview)` (only when `_document != null`) on each `RefreshPreview`. |
| Source label | `Osm.Upload.Source` "Source" | label | — |
| `SourceComboBox` | suggestions `survey`, `local knowledge`, `Bing aerial imagery`, `OpenStreetMap` (hardcoded) | editable ComboBox, empty initially | `Source` = trimmed text; optional (no validation). |
| `SettingsTextBlock` | `Osm.Upload.SettingsText` "Objects will be uploaded to a new changeset.\nThis upload contains {0:N0} raw OSM objects.\nBefore uploading, you can select objects in the current document and edit their raw OSM ID and version." | muted wrap | Multi-line literal in the resource. |
| `StatusTextBlock` | — | muted wrap | AI/metadata status. |
| `EditMetadataButton` | `Osm.Upload.EditRawId` "Edit raw ID" | button (footer) | Enabled iff selected change item resolves to a `Feature`. |
| Upload | `Osm.Upload.UploadChanges` "Upload changes" | button, `IsDefault=True` | `Upload_Click`. |
| Cancel | `Common.Cancel` | button, `IsCancel=True` | closes with null/false; no handler. |

**Actions**
- `RefreshPreview()` (constructor and after metadata edit): rebuild lists/headers/summary/settings text/incomplete report; `SelectFirstChangeItem()`; `UpdateEditButton()`. `Edit metadata` state comes only from the current selection.
- `EditMetadata_Click`: selected item has no `Feature` → info `Osm.Upload.SelectEditableFeature` "Select an object in the current document. Deleted items and shared nodes cannot be edited here." title `Osm.Upload.EditRawIdTitle`. Opens `OsmFeatureMetadataWindow(feature) { Owner = this }`; if it returns true:
  - `_metadataUpdater(feature, window.Metadata)` (MainWindow: `Editor.Execute(new SetFeatureOsmMetadataCommand(feature, metadata))`; returns false if no change / not applied). If false → stop silently.
  - If true: `MetadataChanged = true`; `_preview = _previewFactory()`; `RefreshPreview()`; `StatusTextBlock.Text = Osm.Upload.MetadataUpdated` "Raw OSM metadata was updated and the upload preview was refreshed.".
  - Exceptions: status = `ex.Message`; error MessageBox title `Osm.Upload.RefreshPreviewTitle` "Refresh upload preview". Metadata edits mutate the open document through the undo stack **before** upload; they persist even if the user cancels the upload (MainWindow marks dirty and refreshes when `MetadataChanged`).
- `AiSummary_Click` (async): missing doc/client → status `Osm.Upload.AiUnavailable` "AI generation is not available." and return. Cancel previous CTS; new CTS; disable button; status `Osm.Upload.AiGenerating` "Requesting a changeset comment from BetterID AI..."; rebuild preview via `_previewFactory()`; `summary = OsmAiChangesetSummaryBuilder.Build(document, preview)`; `comment = await _aiClient.SummarizeChangesAsync(summary, ct)`; `CommentComboBox.Text = comment`; status `Osm.Upload.AiGenerated` "The AI changeset comment was generated. Review it before uploading.".; cancelled → silent; error → log "Failed to generate AI changeset summary", status `Osm.Upload.AiFailed` "AI generation failed: {0}"; finally: if not cancelled and doc/client present re-enable button. `Closed` cancels the CTS. (BetterID AI is an external HTTP service at `https://map.osm.asia/api/osm-ai/`; see 01/06.)
- `Upload_Click` — validation in order, each failure keeps the dialog open:
  1. `Comment` blank → warning `Osm.Upload.CommentRequired` "Enter a changeset comment." (title `Osm.Upload.Title`).
  2. `_preview.TotalCount == 0` → info `Osm.Upload.NoChanges` "There are no changes to upload.".
  3. `UploadStrategy == Chunked && ChunkSize <= 0` → warning `Osm.Upload.InvalidChunkSize` "Chunk size must be a positive whole number.".
  4. `_incompleteRelationReport.HasIncompleteRelations` → Yes/No warning MessageBox (title `Common.Warning`) `Osm.Upload.IncompleteRelationsConfirm` "{0:N0} relations in this upload contain {1:N0} member objects that are not downloaded locally. Check that no relation members were removed by mistake. Continue uploading?" (`Relations.Count`, `MissingMemberCount`); not Yes → abort.
  5. `DialogResult = true`.
- Cancel closes without upload (but metadata edits remain; see above).
- MainWindow after close (05 §3.8): if `MetadataChanged` → mark dirty and refresh. If not confirmed → return. Otherwise disable the main window, create changeset(s), upload via `OsmChangeUploadCoordinator` with the returned strategy/chunk size/comment/source/review flag, apply diff result, clear undo stack, refresh, close changesets. On `OsmApiException`: 403/insufficient write permission → `OsmUploadErrorWindow(Main.OsmUpload.WritePermissionRequired)`; 401 → `OsmUploadErrorWindow(Main.OsmUpload.AuthenticationFailed)`.

### 9.2 `OsmFeatureMetadataWindow`

**Purpose:** manually bind/unbind a local feature to raw OSM identity (type, ID, version, way node IDs) so uploads modify existing OSM objects. **Opened by:** Upload ▸ Edit raw ID. **Modal**, owned by `OsmUploadWindow`, centered on owner. Title `Osm.Metadata.Title` "Edit raw OSM metadata"; 560×420, min 500×360; resizable.

| Control | Loc key / text | Type | Default | Rules |
|---|---|---|---|---|
| Feature line | `Osm.Metadata.FeatureFormat` "Feature: {0}    Geometry: {1}" | label SemiBold | feature id + geometry enum | — |
| OSM type | `Osm.Metadata.PrimitiveType` | ComboBox items `Node`, `Way`, `Relation` | existing `feature.Osm.PrimitiveType`, else `Node` for Point, else `Way` | — |
| OSM ID | literal "OSM ID" | TextBox | existing id if > 0 else `""` | Trimmed invariant long > 0 → `Osm.Metadata.IdRequired` "OSM ID must be a positive integer." |
| Version | `Osm.Metadata.Version` | TextBox | existing version if > 0 else `"1"` | Trimmed invariant int > 0 → `Osm.Metadata.VersionRequired` "Version must be a positive integer." |
| Help | `Osm.Metadata.NodeReferencesHelp` "Way node references (one per line: nodeId or nodeId:version; leave empty to create new nodes from the current geometry)" | wrapped label | — | — |
| Node references | — | multiline TextBox, NoWrap, scrollbars | existing refs as `"{id}:{version}"` lines (empty if none) | Only parsed when type == Way; see below. |
| Clear binding | `Osm.Metadata.ClearBinding` | button | — | `Clear_Click`: `Metadata = null`; `DialogResult = true`. |
| Save | `Common.Save`, `IsDefault=True` | button | — | `Save_Click`. |
| Cancel | `Common.Cancel`, `IsCancel=True` | button | — | `DialogResult` null/false; `Metadata` stays the initial clone (ignored by caller because result ≠ true). |

**Constructor:** `Metadata = feature.Osm?.Clone()` (exposed property, updated only on Save/Clear).

**Save parsing:** `primitiveType` = combo selection or geometry default. Validate ID and Version. If `Way`: split `NodeReferencesTextBox` on `\r\n`/`\n`, trim, drop empties; zero lines → `[]` (upload will create new nodes from geometry). Else `points = feature.Parts.Count == 1 ? feature.Parts[0] : []`; line count must equal `points.Count`, else `Osm.Metadata.NodeReferenceCount` "The number of node references must match the number of geometry points ({0:N0})." (so **any** non-empty references on a multi-part feature fail with count 0). Each line split on `:` with trimmed parts: part 0 = positive long node id (`Osm.Metadata.NodeIdInvalid` "Line {0:N0} has an invalid node ID."), optional part 1 = positive int version (`Osm.Metadata.NodeVersionInvalid` "Line {0:N0} has an invalid node version."; default 1); parts beyond index 1 are ignored. Each reference pairs `(nodeId, version, points[i])`. For `Node`/`Relation`, `NodeReferences = []`. Errors → warning MessageBox `ex.Message` title `Osm.Metadata.Title`; dialog stays open. Success → `Metadata = new OsmFeatureMetadata { PrimitiveType, Id, Version, NodeReferences }`; `DialogResult = true`.

### 9.3 `OsmUploadErrorWindow`

**Purpose:** simple modal error message replacing a MessageBox for upload/revert authorization failures. **Opened by:** MainWindow (401/403 upload) and `OsmRevertWindow` (401/403). **Modal**, owned by the caller, centered on owner. Title `Main.OsmUpload.Title` "Upload to OSM"; width 440, height sizes to content, min 360, max 560, `ResizeMode=NoResize`.

- `MessageTextBlock`: red (`Theme.ErrorBrush`), 14 pt, wrapped, initial text = constructor `message`.
- Close button: `Common.Close`, min width 88, right-aligned, `IsDefault=True` and `IsCancel=True` (Enter or Esc closes).
- Constructor `(string message)`. No result. Messages come from callers: `Main.OsmUpload.WritePermissionRequired`, `Main.OsmUpload.AuthenticationFailed`, `Osm.Revert.AuthorizationFailed`.

---

## 10. `OsmAccountsWindow`

**Purpose:** manage OSM accounts (display name, API URL, Basic auth or OAuth 2.0, credentials, active account) and validate credentials. **Opened by:** Tools ▸ OSM accounts; upload/revert flows when no active account/credential; plugin action `manageOsmAccounts`. **Modal**, owned by MainWindow, centered on owner. Title `Osm.Accounts.Title` "OSM account manager"; 860×560, min 760×480; resizable. Store/OAuth details: 05 §6.

**Constructor:** `OsmAccountsWindow(OsmAccountStore store)`. The window mutates the store directly; there is no returned result. Callers re-query `store.GetActive()`.

### 10.1 Accounts list (`AccountsListView`, view-style ListView with GridView; single selection, no sorting)

| Column | Loc key | Width | Binding |
|---|---|---|---|
| Current | `Osm.Accounts.Current` | 56 (centered, accent colour) | `CurrentText` = `"*"` if `IsActive` else `""` |
| Account name | `Osm.Accounts.DisplayName` | 170 | `DisplayName` |
| Platform | `Osm.Accounts.Platform` | 120 | always literal `"OpenStreetMap"` |
| Authentication | `Osm.Accounts.AuthMethod` | 110 | `OsmAuthenticationMethodDisplay.GetName`: `Osm.Accounts.BasicPassword` "User name and password" or `"OAuth 2.0"` |
| OSM API URL | `Osm.Accounts.ApiBaseUrl` | 260 | `ApiBaseUrl` |
| Credential | `Osm.Accounts.Credential` | 90 | `Osm.Accounts.Saved` "Saved" / `Osm.Accounts.NotSaved` "Not saved" — snapshot from `store.HasCredential(account)` at refresh time |

### 10.2 Account form

| Field | Loc key | Type | Default (New account) | Rules / notes |
|---|---|---|---|---|
| `DisplayNameTextBox` | `Osm.Accounts.DisplayName` "Account name" | TextBox | `""` (focused on New) | Required 1–100 chars (`OsmAccountStore.Validate`, error text hardcoded Chinese); trimmed. |
| `AuthenticationMethodComboBox` | `Osm.Accounts.AuthMethod` | ComboBox, `SelectedValuePath=Method`, `DisplayMemberPath=LocalizedDisplayName` | `BasicPassword` | Items: `BasicPassword` → `Osm.Accounts.BasicPassword`; `OAuth2` → literal "OAuth 2.0". Change → `UpdateCredentialFields`. |
| `UserNameTextBox` + label `UserNameLabelTextBlock` | `Osm.Accounts.UserName` "User name" | TextBox | `""` | Enabled only for Basic (label dimmed to 0.55 opacity for OAuth). Required 1–100 for Basic; stored as `""` for OAuth. |
| `ApiBaseUrlTextBox` | `Osm.Accounts.ApiBaseUrl` "OSM API URL" | TextBox | `https://api.openstreetmap.org/` | Must be absolute `https://`, or `http://` loopback (`idx.IsLoopback`); error Chinese hardcoded. |
| `CredentialLabelTextBlock` | `Osm.Accounts.Password` "Password" or `Osm.Accounts.Authorization` "Authorization" | label | — | Switches with auth method. |
| `CredentialPasswordBox` | — | PasswordBox | `""` | Visible only for Basic. Never pre-filled when selecting an account. `Save` sends raw text if non-blank; `Validate` uses it if non-blank. Stored in the OS credential store (Windows Credential Manager `WPF-OpenStreetmap-Editor/OSM/<accountId>`; macOS Keychain). |
| `OAuthPanel` | — | container | hidden for Basic | Contains authorize row + advanced expander. |
| `AuthorizeButton` | `Osm.Accounts.AuthorizeNow` "Authorize now" | button (min width 120) | — | `Authorize_Click`; disabled while authorizing. |
| `CancelAuthorizationButton` | `Common.Cancel` | button | hidden unless authorizing | `CancelAuthorization_Click` cancels CTS. |
| `OAuthStatusTextBlock` | — | wrap label, max width 420 | `""` | Authorization status. |
| `OAuthAdvancedExpander` | `Osm.Accounts.AdvancedSettings` "Advanced settings" | Expander, collapsed | — | Contains hint `Osm.Accounts.OAuthHint` "Register an OAuth 2 application at openstreetmap.org and use its Client ID. The redirect URI shown here must match the one you registered (default: http://127.0.0.1:8111/oauth_authorization)." + fields below. |
| `OAuthClientIdTextBox` | `Osm.Accounts.ClientId` "Client ID" | TextBox | default client id (`OAuth20Service.DefaultClientId`, see 05 §6.1) | Required non-blank before Authorize (`Osm.Auth.MissingClientId`). |
| `HasClientSecretCheckBox` | `Osm.Accounts.ClientSecretToggle` "This client uses a client secret" | CheckBox | checked iff existing secret non-blank | Toggles visibility of secret label + box; unchecking clears the box. |
| `ClientSecretLabelTextBlock` / `OAuthClientSecretBox` | `Osm.Accounts.ClientSecret` "Client secret (optional)" | label + PasswordBox | `""` | Shown only when toggle checked. Stored **in plaintext** in `osm.accounts.json` (`OAuthClientSecret`, trimmed). |
| `OAuthRedirectUriTextBox` | `Osm.Accounts.RedirectUri` "Redirect URI" | TextBox | `http://127.0.0.1:8111/oauth_authorization` | If non-blank, must be absolute loopback URI (05 §6.2). |
| `OAuthPortTextBox` | `Osm.Accounts.LocalPort` "Local port" | TextBox | `8111` | Parsed int else default port; validation requires 1..65535 for OAuth. |

### 10.3 Footer

`StatusTextBlock` (muted wrap, left) and buttons (right): `Common.Add` (`New_Click`), `Osm.Accounts.Test` "Validate" (`Test_Click`), `Common.Save` (`Save_Click`), `Osm.Accounts.Activate` (`Activate_Click`), `Common.Delete` (`Delete_Click`), `Common.Close` (`IsCancel=True`). No `IsDefault` button.

### 10.4 Behaviour

- **Construction:** set method items → `RefreshAccounts()` (loads all accounts + credential presence; selects nothing) → `NewAccount()`. `NewAccount()`: `_editingAccount = null`; clear list selection; clear form fields; API URL = default; method = `BasicPassword`; clear password and status texts; `LoadOAuthConfig(new OsmAccount())` (defaults); `UpdateCredentialFields()`; focus DisplayName.
- **Selecting a row:** `_editingAccount = item.Account`; fill display name, API URL, username, method; clear password box; clear `StatusTextBlock` and `OAuthStatusTextBlock`; `LoadOAuthConfig(account)` (fills Client ID, secret + toggle, redirect URI, port); `UpdateCredentialFields()`.
- **`BuildAccount()`:** `Id = editing?.Id ?? new GUID "N"`; trimmed display name/API URL/username (username only for Basic); OAuth fields read from the form **regardless of method** (client ID trimmed, secret trimmed if toggle checked else `""`, redirect URI trimmed, port parsed or default); `IsActive = editing?.IsActive ?? false`; `OsmAccountStore.Validate(account)` (throws `InvalidDataException` with hardcoded Chinese messages: name 1–100, auth enum valid, Basic username 1–100, API URL https or loopback http, OAuth port 1..65535, redirect URI absolute loopback).
- **`Save_Click`:** `BuildAccount()`; `store.SaveAccount(account, GetEnteredCredentialSecret())` where secret = raw password text or null if whitespace-only. The store keeps an existing credential when no secret is entered and auth method + username are unchanged; deletes the credential when method/username changed and no new secret was entered; trims OAuth secrets. First saved account, or any saved account with `IsActive`, becomes the active one (`EnsureSingleActive`). Then `_editingAccount = account`; clear password box; `RefreshAccounts(account.Id)` (re-selects and reloads the form); `StatusTextBlock.Text = Osm.Accounts.SavedStatus` "Account saved.".
- **`Activate_Click`:** requires selected row; `store.SetActive(account.Id)`; `RefreshAccounts(account.Id)`; errors → `ShowError`.
- **`Delete_Click`:** requires selected row; Yes/No warning (default No) `Osm.Accounts.DeleteConfirm` "Delete account "{0}" and its local credentials?" title `Osm.Accounts.DeleteTitle` "Delete OSM account"; `store.Delete(account.Id)` (removes metadata + credential; if the active account was deleted, the first remaining account becomes active); `RefreshAccounts()` (no selection); `NewAccount()`. Errors → `ShowError`.
- **`Test_Click` (Validate, async):** `BuildAccount()`; `ResolveCredential(account)`: entered password if non-blank, else if `_editingAccount` exists with the same auth method and username → `store.GetCredential(_editingAccount)`, else null → throw `InvalidDataException` (`Osm.Accounts.PasswordRequired` "Enter a password first." for Basic; `Osm.Accounts.AuthorizeFirst` "Authorize this account first." for OAuth). Disable the entire window; `HttpClient` timeout 20 s; `new OsmApiClient(client).GetUserDisplayNameAsync(account.ApiBaseUrl, credential)`; `StatusTextBlock.Text = Osm.Accounts.TestSucceeded` "Validation succeeded: {0}" (`displayName`); any error → `ShowError`; finally re-enable window. (On macOS re-enable before presenting any alert — §19.5.)
- **`Authorize_Click` (async):** `BuildAccount()` (so display name and all store validation must already pass — notable: you cannot leave the name blank and fill it from OAuth in the UI); blank Client ID → throw `Osm.Auth.MissingClientId`; build `OsmAuthorizationRequest(ClientId, ClientSecret, RedirectUri, Port, OAuth20Service.DefaultScopes)`; new CTS; `SetAuthorizingState(true)` (disable authorize, show cancel, disable list, form, and OAuth fields); `OAuthStatusTextBlock.Text = Osm.Accounts.Authorizing` "Opening your browser, please complete the authorization…"; `await new OAuth20Service().SignInAsync(account, request, token)` (browser + loopback callback, 05 §6); if display name blank set from result (normally unreachable); `store.SaveAccount(account, result.AccessToken)`; `_editingAccount = account`; `RefreshAccounts(account.Id)`; set both `OAuthStatusTextBlock` and `StatusTextBlock` to `Osm.Accounts.AuthorizeSucceeded` "Signed in as {0}". `OperationCanceledException` → OAuth status `Osm.Accounts.AuthorizeCancelled` "Authorization cancelled."; other error → OAuth status `Osm.Accounts.AuthorizeFailed` "Authorization failed: {0}" + `ShowError`. Finally dispose/null CTS; `SetAuthorizingState(false)` (re-enable everything; if not authorizing re-run `UpdateCredentialFields`).
- **`ShowError(ex)`:** `StatusTextBlock.Text = ex.Message`; error MessageBox `ex.Message` title `Osm.Accounts.DialogTitle` "OSM account".
- **Close:** `Common.Close` (`IsCancel`) closes; no unsaved-change prompt. Unsaved form edits are lost; only Save/Authorize/Activate/Delete mutate the store. Note that Activate/Delete autosave account metadata directly.

**Quirks:** display name is required before Authorize; OAuth fields are saved even for Basic accounts; the `Platform` column is always "OpenStreetMap"; validation messages from `OsmAccountStore.Validate` are hardcoded Chinese; `OsmAccount.AuthenticationMethod` defaults to OAuth2 in the model but NewAccount selects BasicPassword; client secret lives in plaintext JSON; `Test` disables the whole window including controls needed by the error alert.

---

## 11. `OsmRevertWindow`

**Purpose:** preview and upload an inverse change set for an existing OSM changeset (creates a new changeset; never rewrites history). **Opened by:** Revert toolbar button; MainWindow ensures an active account (opens `OsmAccountsWindow` if none) and a stored credential, then passes a new `OsmApiClient` and a notify callback for toasts. **Modal**, owned by MainWindow, centered on owner. Title `Osm.Revert.Title` "Revert OSM changeset"; 900×680, min 720×560; resizable. Detailed service contract: 05 §5.1–5.3.

**Constructor:** `OsmRevertWindow(OsmApiClient api, OsmAccount account, OsmAccountCredential credential, Action<string,bool>? notify = null)`; creates `OsmRevertService(api)`. Results: `RevertedChangesetId` (`_plan?.ChangesetId ?? 0`), `UploadedChangesetId`, `UploadWarning` (string or null).

| Control | Loc key | Type / default | Behaviour |
|---|---|---|---|
| Description | `Osm.Revert.Description` "Review a proposed inverse of an OSM changeset. This creates a new changeset; it does not remove or rewrite the original history." | muted wrap | static |
| `ChangesetIdTextBox` | label `Osm.Revert.ChangesetId` "Changeset ID" | TextBox width 180 | parsed only on Review: `long.TryParse(text, NumberStyles.None, Invariant)` (no whitespace/signs) and > 0, else status `Osm.Revert.InvalidChangesetId` "Enter a valid positive changeset ID." (no dialog). |
| `ReasonTextBox` | label `Osm.Revert.Reason` "Reason" | TextBox, `MaxLength=200` | passed to upload; service validates non-blank (`Osm.Revert.ReasonRequired`) and length (`Osm.Revert.ReasonTooLong`), but UI surfaces these as generic `Osm.Revert.Error`. |
| `ReviewButton` | `Osm.Revert.Review` "Review" | button | `Review_Click` |
| `PlanSummaryTextBlock` | initial `Osm.Revert.NoPreview` "Enter a changeset ID and select Review." | SemiBold wrap | loading → `Osm.Revert.Loading` "Downloading changeset and checking current object versions..."; success → `Osm.Revert.Summary` "Ready to revert: {0:N0}; skipped as changed or missing: {1:N0}" (`ReadyCount`, `SkippedCount`) |
| `RevertItemsListView` | columns `Osm.Revert.Column.Object` "Object" (220), `…Action` "Revert action" (150), `…Status` "Status" (300) | ListView+GridView, single selection, not sortable | rows: Object = `"{node|way|relation} {id}"` (localized primitive names); Action = `Osm.Revert.Action.Delete` "Delete" / `.Modify` "Restore previous version" / `.Restore` "Restore deleted object"; Status = `Osm.Revert.Status.Ready` "Ready" / `.Changed` "Skipped: changed since target changeset" / `.Missing` "Skipped: current version unavailable" (keys produced by `OsmRevertService`) |
| Safety warning | `Osm.Revert.SafetyWarning` "Objects changed since the target changeset are skipped. The OSM server checks object versions and references during upload; if any planned edit is no longer safe, it rejects the complete changeset. The open local map is not modified." | muted wrap | static |
| `ConfirmCheckBox` | `Osm.Revert.Confirm` "I reviewed the proposed changes and want to upload this revert." | CheckBox, disabled until a plan with `ReadyCount > 0` | reset to unchecked on every Review |
| `StatusTextBlock` | — | muted wrap (left) | operation/errors |
| `UploadButton` | `Osm.Revert.Upload` "Create and upload revert" | button, disabled initially | enabled iff `!_isBusy && plan.ReadyCount > 0 && ConfirmCheckBox.IsChecked` |
| `CancelButton` | `Common.Cancel` | button | `Cancel_Click` → `Close()` only when not busy |

**Actions**
- `Review_Click` (async): clear `_plan`, uncheck & disable Confirm, disable Upload, clear list, reset summary to `NoPreview`. Invalid ID → status `InvalidChangesetId`, return. `SetBusy(true)` (disables ID/reason/review/confirm/cancel; Upload per rule; wait cursor), summary = Loading, status = "". `_plan = await _revertService.PrepareAsync(account.ApiBaseUrl, changesetId)` (anonymous read of changeset + current versions). Populate rows; summary = `Osm.Revert.Summary`; Confirm enabled iff `ReadyCount > 0`; status = `Osm.Revert.ReviewComplete` "Review complete. Confirm the preview to upload." if ready > 0 else `Osm.Revert.NothingSafeToUpload` "No objects can be safely reverted automatically."; `UpdateUploadButton()`. `OsmApiException` → log "Failed to prepare revert for OSM changeset {id}", summary `NoPreview`, status `Osm.Revert.RequestFailed` "Could not review the changeset (HTTP {0}). {1}" (`(int)ResponseStatusCode`, `ResponseBody.Trim()`). Other exception → log, summary `NoPreview`, status `Osm.Revert.Error` "Revert failed: {0}". Finally `SetBusy(false)`.
- `Upload_Click` (async): requires plan and Confirm checked. `SetBusy(true)`. `UploadedChangesetId = await _revertService.UploadAsync(apiBaseUrl, credential, plan, ReasonTextBox.Text)`. Status `Osm.Revert.Uploaded` "Revert uploaded in changeset {0}."; `_allowClose = true`; `DialogResult = true`.
  - `OsmRevertCloseException` (uploaded but close failed): `UploadedChangesetId = ex.ChangesetId`; `UploadWarning = Osm.Revert.UploadedCloseFailed` "The revert was uploaded as changeset {0}, but it could not be confirmed as closed: {1}. Check its status in OSM." (`changesetId`, inner message); status = warning; `_allowClose = true`; `DialogResult = true`.
  - `OsmApiException`: log; status = `Osm.Revert.UploadFailed` "Revert upload failed (HTTP {0}).{1}" (`statusCode`, `"\n" + body.Trim()` when body non-empty); `_notify(status, true)` (MainWindow toast, 8 s); if status 401 or 403 → modal `OsmUploadErrorWindow(Osm.Revert.AuthorizationFailed "(HTTP {0})…") { Owner = this }`.
  - Other exception: log; status = `Osm.Revert.Error` (`ex.Message`); `_notify(status, true)`.
  - Finally `SetBusy(false)` (dialog is closing on success paths; on failure re-enables fields, keeps plan and confirm state).
- `SetBusy`: toggles `_isBusy`; ID/reason/review/cancel enabled = !busy; confirm enabled = !busy && ready > 0; `UpdateUploadButton()`; wait cursor while busy.
- `Window_Closing`: `cancel = _isBusy && !_allowClose` (busy Review/Upload cannot be cancelled by closing; there is no cancel-upload path).
- `Cancel_Click`: `Close()` if not busy (result null/false).

**MainWindow after OK:** message = `UploadWarning ?? Osm.Revert.UploadNotification` "Reverted changeset {0} in new changeset {1}."; sets document status; shows upload toast with `isError = UploadWarning != null`. The local open map is never modified.

---

## 12. `PluginsWindow`

**Purpose:** list installed plugins, show details/errors, install plugin packages (file picker or drag-and-drop), trust native plugins, rescan. **Opened by:** Tools ▸ Plugins (if plugin host unavailable, MainWindow shows info `Main.PluginHostNotReady` instead). **Modal**, owned by MainWindow, centered on owner. Title `Plugins.Title` "Plugins"; 760×570, min 620×360; resizable. `AllowDrop=True` on the window. Host/package format/security: 09 §1.

**Constructor:** `PluginsWindow(PluginHost pluginHost)`; calls `RefreshList()`.

| Control | Loc key | Type | Behaviour |
|---|---|---|---|
| Description | `Plugins.Description` "Native DLL plugins run in the main process and must be confirmed again after files change. Process plugins are isolated in AppContainer." | wrapped label | **Windows-specific wording** (DLL/AppContainer); requires macOS wording (see 09 §1.15). |
| `PluginsDataGrid` | columns `Plugins.Column.Name` "Name" (2*), `…Version` "*", `…Type` "*", `…Status` "Status" (2*) | read-only single-select DataGrid (no add rows); header-click sorting by DataGrid default; rows = `PluginHost.Plugins` | Bindings: `Name`, `Version`, `Kind` (raw manifest `kind`, `"unknown"` when manifest null), `StatusText` (`Plugins.Status.Loaded` "Loaded"; `Plugins.Status.Untrusted` "Native DLL risk confirmation required"; `Plugins.Status.Failed` "Load failed: {0}" with error). |
| `PluginDetailsPanel` (collapsed when nothing selected) | — | 80 / * grid | 72×72 icon frame with `PluginIconImage` (64×64, `Uniform`, loaded from `descriptor.IconPath` decoded to 64 px; failures logged); title = `Name` or `"Name Version"`; description in scroll max height 76 = `Description`, or `Error` if description blank, or `Description` + blank line + `Error`; icon cleared when manifest null or path blank. |
| Install | `Plugins.Install` "Install..." (width 88) | button | `Install_Click` |
| `TrustButton` | `Plugins.TrustAndLoad` "Trust and load" (width 104) | button, enabled only for selected `Status == Untrusted && Manifest != null` | `Trust_Click` |
| Reload | `Plugins.Reload` "Rescan" (width 88) | button | `Reload_Click` |
| Close | `Common.Close` (width 88, `IsCancel`) | button | closes with null; no result |

**Install flow (`Install_Click` and drag/drop → `InstallPackageAsync(sourcePath)`):**
- File picker: `OpenFileDialog` title `Plugins.SelectPackageTitle` "Select plugin package", filter `Plugins.PackageFilter` (WPF pipe syntax `WOSM plugin|plugin.json5;*.wosm-plugin;*.zip;*.jar|Plugin manifest|plugin.json5|Plugin package|*.wosm-plugin;*.zip;*.jar|All files|*.*`; on macOS: extensions `json5`, `wosm-plugin`, `zip`, `jar`, single file). Note the dialog filter's `plugin.json5` entry is not a wildcard; `PluginInstaller.PreparePackage` accepts a selected file literally named `plugin.json5` regardless of extension.
- Drag/drop (`Window_DragOver` / `Window_Drop`): exactly one dropped file, exists on disk, extension in `{ .json5, .zip, .wosm-plugin, .jar }` (case-insensitive) → drop effect Copy; otherwise None (silently ignored). Directories are rejected.
- `InstallPackageAsync`: `candidate = host.Installer.Inspect(source)` (reads/validates manifest; `.jar` without `plugin.json5` is wrapped via Java compatibility builder; archive limits; 09 §1). If `candidate.RequiresCodeExecutionConsent` (kind `native`): Yes/No warning (default No) `Plugins.NativeRiskMessage` `"{name}" includes a native DLL that runs in the main process. It can read or change files available to the current user, access the network, control the host app, and start other programs. Continue only if you trust the source. Install and allow it to run?` title `Plugins.NativeRiskTitle` "Native DLL plugin risk"; decline → abort; accept → `allowCodeExecution = true`. `host.Installer.Install(source, allowCodeExecution)` → copies package into `Plugins/<id>` (fails if already installed, or if trust not granted for native), trusts native fingerprint → `await host.ReloadAsync()` → `RefreshList()`. Any exception → error MessageBox `ex.Message` title `Plugins.InstallErrorTitle` "Plugin cannot be installed".
- **Trust (`Trust_Click`):** for a selected untrusted plugin with manifest: Yes/No warning (default No) `Plugins.NativeTrustMessage` `"{name}" is a native DLL plugin that was placed manually in the plugins folder or whose content has changed. After confirmation, it will run with the current user's permissions. Trust the current files and load it?` title `Plugins.NativeTrustTitle` "Confirm native DLL plugin"; `await host.TrustAndReloadAsync(id)` (records package fingerprint in `plugins.state.json` and reloads) → `RefreshList()`. Errors → error MessageBox title `Plugins.LoadErrorTitle` "Plugin cannot be loaded".
- **Rescan (`Reload_Click`):** `await host.ReloadAsync()` → `RefreshList()`; errors → title `Plugins.ScanErrorTitle` "Plugins cannot be scanned".
- `RefreshList`: clear and re-assign `ItemsSource = host.Plugins`; disable Trust; clear details/collapse panel.
- `SelectionChanged`: enable Trust iff `Status == Untrusted && Manifest != null`; update details.
- MainWindow after close: refreshes plugin menu items and plugin toolbar from the host.

**Quirks:** changing the plugin list/trust happens immediately and persists on disk; cancelling the window does not undo installs/trust; the list only refreshes on explicit actions (no file watching).

---

## 13. `PresetApplyWindow`

**Purpose:** show the fields of a tag preset, pre-fill from the selected features, and return a `key → value?` map for tag application. **Opened by:** MainWindow Apply preset / Modify preset after filtering the selection by geometry (see 06 §2.7). **Modal**, owned by MainWindow, centered on owner. Title `PresetFields.Title` "Apply preset"; 520×620, min 420×380; resizable.

**Constructor:** `PresetApplyWindow(TagPreset preset, IReadOnlyList<MapFeature> features)` (both required). Result: `FieldValues : IReadOnlyDictionary<string,string?>` (Ordinal; `null` = leave unchanged).

| Region | Loc key / text | Notes |
|---|---|---|
| Header | `preset.DisplayName` (16 SemiBold wrap) | localized preset name (06 §2.5). |
| Description | `PresetFields.Description` "Fill in the preset fields. Blank fields are left unchanged; fixed tags are applied." | muted wrap. |
| Fixed tags | `PresetFields.FixedTagsFormat` "Fixed tags: {0}" | mono (Consolas), muted; tags joined with three spaces as `key=value`; hidden when preset has no fixed tags. |
| `FieldsPanel` (inside vertical ScrollViewer) | — | One row per `preset.Fields` in preset order: Grid with 170-wide label column + `*` editor column, margin bottom 8, right 8. |
| Recommended hint | `PresetFields.RecommendedHint` "* Recommended fields are optional but useful." | appended once after all fields iff any field has `Importance == Recommended`. |
| Apply | `PresetFields.Apply` "Apply", `IsDefault=True` | `Apply_Click`. |
| Cancel | `Common.Cancel`, `IsCancel=True` | closes with null/false. |

**Field rendering**
- **Label:** for known keys (case-insensitive) use localized `PresetFields.Field.*`: `name`, `maxspeed`, `lanes`, `lanes:forward`, `lanes:backward`, `ref`, `bridge`, `tunnel`, `ford`, `embankment`, `cutting`, `layer`, `surface`, `access`, `oneway`, `width`, `height`, `building:levels`. If the localized string is missing/equals the key, fall back to `field.Label`. Recommended fields append `" *"`. Checkbox fields hide the label column (label becomes checkbox content).
- **Editors by `TagPresetFieldKind`:**
  - `Choice`: editable ComboBox (`IsEditable=True`, text search enabled, `DisplayMemberPath=Label`, `SelectedValuePath=Value`), items = blank `("", "")` first, then `field.Choices`. Initial: if initial value non-null → `SelectedValue = initial`; if no item matches → `Text = initial`.
  - `Checkbox`: three-state CheckBox (`IsThreeState=True`); initial `IsChecked = null` when initial value null, else `!IsNegativeValue(initial)`; `Tag = initial`.
  - `Text` / `Number`: TextBox (MinHeight 28); same handling (no numeric validation or spinner).
- **Initial value (`GetInitialValue(key)`):** collect each target feature's attribute value or `null`; if all values are equal: non-whitespace string → use it; all `null` and preset has a fixed tag for that key → use the fixed value; otherwise `null`. Mixed values or all-empty → `null`.
- **Output on Apply:**
  - CheckBox: `null` if indeterminate; if `Tag` is a string initial value and `IsNegativeValue(initial) == !isChecked` (negative = trimmed lowercase `no`, `false`, `0`) → return the **original** initial string; else `"yes"` when checked, `"no"` when unchecked.
  - ComboBox: if a `TagPresetChoice` is selected and the box text equals the choice label → choice value (empty → `null`); otherwise trimmed text (`null` if blank).
  - TextBox: trimmed text (`null` if blank).
- **Apply:** build `FieldValues` for every field; `DialogResult = true`. No validation.
- **MainWindow post-processing (06 §2.7):** `TagPresetApplicationService.BuildTagPatch(preset, dialog.FieldValues)` = copy of `preset.Tags` then each field in order with non-null, non-blank trimmed value overrides; blank/`null` fields are skipped so existing feature tags are **not** removed and fixed tags are not cleared. Patch is applied to all geometry-compatible targets with `PatchFeaturesAttributesCommand` (one undo step; no-op if nothing changes).

---

## 14. `PresetToolbarSetupWindow`

**Purpose:** pin preset groups or single presets to the main toolbar, remove pinned buttons. **Opened by:** Presets ▸ Preset toolbar. **Modal**, owned by MainWindow, centered on owner. Title `PresetToolbar.Title` "Preset toolbar"; 800×580, min 680×420; resizable.

**Constructor:** `PresetToolbarSetupWindow(IReadOnlyList<PresetToolbarButton> current, PresetService presets)`; clones `current` into `_buttons`. Results: `Result : List<PresetToolbarButton>` (default empty), `Changed : bool` (default false; set true only in `Save_Click`).

| Region | Loc key / text | Behaviour |
|---|---|---|
| Description | `PresetToolbar.Description` "Browse preset groups and items, then pin single presets or whole groups to the main toolbar. Clicking a pinned preset opens its fields before applying tags to the selected objects." | muted wrap |
| Left label | `PresetToolbar.Presets` "Presets" | — |
| `PresetTree` | TreeView (border 1 px) | Root nodes = `presets.RootGroups`, each expanded initially. Group node header = 15×15 Lucide icon (from `PresetIconCatalog.Resolve(group.Icon ?? preset.Icon, group.Name ?? preset.Name)`, muted colour, omitted when unresolved/invalid) + localized display name; children = group items first, then child groups, in catalog order. Lazy loading: a node with children gets a placeholder child and on `Expanded` replaces children once (`ChildrenLoaded`). Single selection; no context menu; no multi-select. |
| `PinGroupButton` | `PresetToolbar.PinGroup` "Pin group" | enabled iff selected node is a group; `PinGroup_Click` |
| `PinItemButton` | `PresetToolbar.PinItem` "Pin item" | enabled iff selected node is a preset; `PinItem_Click` |
| Right label | `PresetToolbar.Pinned` "Pinned to toolbar" | — |
| `PinnedListBox` | ListBox (`DisplayMemberPath=Display`, border 1 px) | entries in pin order; display = resolved current localized name (`presets.FindPreset(PresetId)?.DisplayName` / `FindGroup(GroupKey)?.DisplayName`, fallback stored `Label`) + `"  [" + PresetToolbar.Group "group" | PresetToolbar.Item "item" + "]"`. |
| `RemoveButton` | `Common.Remove` | enabled iff a pinned entry is selected; `Remove_Click` |
| Save | `Common.Save`, `IsDefault=True` | `Save_Click` |
| Cancel | `Common.Cancel`, `IsCancel=True` | closes with null/false; `Changed` stays false |

**Actions**
- `PinGroup_Click`: requires selected group; if `PresetService.FlattenItems(group)` is empty (no items at any depth) → no-op; if no existing button with the same `GroupKey` → append `PresetToolbarButton { GroupKey = group.Key, Label = group.Name, Icon = group.Icon }` (new GUID `Id`); refresh pinned list.
- `PinItem_Click`: requires selected preset; if no existing button with the same `PresetId` → append `{ PresetId = preset.Id, Label = preset.Name, Icon = preset.Icon }`; refresh pinned list. Pinning a preset that belongs to an already-pinned group is still allowed (dedupe is only by identical `PresetId`/`GroupKey`).
- `Remove_Click`: removes the selected pinned entry from `_buttons`; refresh.
- `RefreshPinnedList`: rebuild entries from `_buttons` in order; restore `RemoveButton` enabled state.
- `Save_Click`: `Result = _buttons`; `Changed = true`; `DialogResult = true`.
- No reordering of pinned buttons; order = pin order. Labels/icons are captured from the catalog at pin time (`Name`/`Icon`); resolution to `DisplayName` happens when rendering the list.
- MainWindow on OK (`Changed` true): `_settings.PresetToolbarButtons = window.Result`, save settings immediately, rebuild toolbar (`PresetToolbarService.Resolve`, stale entries skipped). Persistence shape and resolve rules: 06 §2.8.

---

## 15. `PythonTerminalWindow`

**Purpose:** interactive REPL-style front-end for a plugin command (`openPythonTerminal` action) — sends each entered line to the plugin and appends returned messages. **Opened by:** MainWindow when a plugin action is `openPythonTerminal` (requires argument `command`; optional `title`, `intro`). **Modeless** (`Show()`), owned by MainWindow, centered on owner. Title = `title` argument or plugin name (XAML placeholder "你好Python，你好世界" is overwritten in the constructor). 720×420, min 520×320; resizable.

| Control | Text | Type | Notes |
|---|---|---|---|
| `IntroTextBlock` | `intro` argument (may be empty) | wrap label SemiBold | Set from constructor. |
| `OutputTextBox` | initial `">>> "` | read-only multiline TextBox, mono (Consolas) 13, NoWrap, both scrollbars | Shows transcript; caret moved to end and scrolled into view after each append. |
| `CommandTextBox` | — | single-line TextBox, mono 13, MinHeight 30 | Enter (`KeyDown`) → `ExecuteCommandAsync()` (handled). Not disabled while executing. |
| Execute button | hardcoded `"执行"` (Chinese "Execute") | button width 88 | `Execute_Click` → `ExecuteCommandAsync()`. Not localized. |

**`ExecuteCommandAsync()`:** `code = CommandTextBox.Text.Trim()`; blank → return. Clear input; append `">>> {code}"`. `await pluginHost.ExecuteCommandAsync(pluginId, commandId, new { code })` (09 §1.9 JSON-RPC; payload `{"code": "..."}`); for each returned action with `Type == "showMessage"` append the string argument `"message"` if present (other action types are ignored here). Exception → append `"{pluginName}: {ex.Message}"`. Output entries are joined with newlines in a `StringBuilder`; blank `showMessage` messages append an empty line (newline separator added before each new entry).

**Close semantics:** standard window close (no result); no cleanup handler; closing the main window closes this owned window. Cancellation is not supported for an in-flight command.

---

## 16. `HelpWindow` and `HelpContentService`

**Purpose:** Help/Usage, About (program info), and full GPL v3 license. **Opened by:** Help ▸ Help and About (F1), Welcome "Start tutorial" (via `MainWindow.ShowHelpWindow`), Settings debug preview (no), plugins? no. **Modal**, owned by MainWindow, centered on owner. Title `Help.Title` "Help and About"; 840×640, min 680×520; resizable.

**Constructor:** parameterless; sets `DataContext = HelpContentService.Create()` (fresh content each open).

| Tab | Header key | Content |
|---|---|---|
| Help | `Help.Usage` "Help" | ScrollViewer with `ItemsControl` bound to `Sections`: each section = title (16 Semibold) + list of items, each item rendered as a `-` bullet (muted) + wrapped text with 7 pt spacing; sections separated by 18 pt. |
| About | `Help.ProgramInfo` "About" | `ProgramName` (24 SemiBold), `VersionText` (muted), `ProgramInfo` rows in a 96 / * grid: name (SemiBold) and value (wrap), 10 pt spacing; then bordered box (`Theme.SurfaceBrush`, `Theme.BorderBrush`) with `Help.GplNotice` "This program is distributed under GPL v3. You can view the full license text on the License tab.". |
| License | `Help.License` "GPL v3 License" | `LicenseName` (16 SemiBold) + read-only multiline TextBox bound to `LicenseText` (mono Consolas 12, NoWrap, both scrollbars, padding 8). |

Footer: `Common.Close` button (width 88, `IsCancel=True`). No other actions. No result.

**`HelpContentService.Create()`** — `HelpContent(ProgramName, Version, VersionText, LicenseName, LicenseText, Sections, ProgramInfo)`:
- `ProgramName` = `"WPF OpenStreetmap Editor"` (hardcoded; macOS: product name or `App.Title`); `Version` = `GetVersionText(assembly)` (§1.2; macOS from bundle); `VersionText` = `Format("Help.VersionFormat", version)` "Version {0}"; `LicenseName` = `"GNU General Public License v3.0"`; `LicenseText` = embedded `LICENSE.txt` (UTF-8, BOM detected); missing resource → `"GPL v3 license text is not available in this build. See https://www.gnu.org/licenses/gpl-3.0.txt"`. macOS bundle the repo `LICENSE.txt`.
- `Sections` in order:
  1. `Help.Section.GetStarted` "Getting started": `Help.GetStarted.Open`, `.Save`, `.Layers`.
  2. `Help.Section.MapEditing` "Map editing": `Help.MapEditing.Tools`, `.Zoom`, `.Selection`.
  3. `Help.Section.SourcesThemes` "Sources and themes": `Help.SourcesThemes.Settings`, `.Imagery`, `.Attribution`.
  4. `Help.Section.OsmPlugins` "OSM and plugins": `Help.OsmPlugins.Plugins`, `.Accounts`, `.DownloadUpload`.
  5. `Help.Section.Keyboard` "Keyboard shortcuts": 18 items in order `F1`, `Save`, `Edit`, `Search`, `Tags`, `Modes`, `JosmDrawing`, `Snapping`, `PenTool`, `BuildingTool`, `SelectionTools`, `Vertices`, `Transform`, `Topology`, `ImageryOrder`, `TypedCommands`, `Drag`, `Nodes` (all `Help.Keyboard.*`; full English text in `en.json`, e.g. `F1` "F1 opens Help and About.", `Save` "Ctrl+S saves the current map.", `JosmDrawing` "Shift+F enters fast line drawing; Ctrl+Shift+F toggles viewport following while drawing lines.", `PenTool` "B enters pen mode: a click places a corner anchor, press-and-drag pulls out Bézier handles, and the curve is converted to nodes when you finish with Enter or a double-click.").
- `ProgramInfo` rows: `Help.Info.Program` → `"WPF OpenStreetmap Editor"`; `Help.Info.Version` → version; `Help.Info.License` → `"GPL v3"`; `Help.Info.Runtime` → `".NET " + Environment.Version` (macOS: e.g. `"macOS <ver> (Swift 5.x)"`); `Help.Info.Features` → localized `Help.Info.FeaturesValue` "WPF map editing, OSM download/upload, imagery layers, plugins, and theme support" (adapt wording for macOS).
- Help strings are plain text (no HTML/Markdown); keyboard help is Windows-centric (`Ctrl`, `Shift`, `F1`, `Insert`, `` ` ``) — decide product-wide whether to keep verbatim or localize to macOS keys (06 §5.1). Missing keys return the key itself.

---

## 17. `LocalizationService` surface and strings used by these windows

**Files:** `Localization/Strings.<id>.xaml` for `en`, `zh-Hans`, `zh-Hant`, `ja`, `de`, `ru`, `uk`, `be`, `ce`, `sr` (no `system`). Converted to flat `en.json` etc. in `Sources/WOSMCore/Resources/Localization/` (06 §4.1–4.3). Full counts/status/alias tables: 06 §4.1.

**API surface:** singleton `Instance`; constants `SystemLanguageId = "system"`; `Languages` (hardcoded native names); `LanguageId`, `ResolvedLanguageId`; `Initialize(id)` = `ApplyLanguage(id)`; `ApplyLanguage(id)`:
1. normalize (`NormalizeLanguageId`: blank/unknown → `system`; alias map → canonical) → resolve (`system` uses the **UI culture captured when the singleton was constructed**, i.e. at first Localization access — on macOS capture at process start; maps `zh*` → `zh-Hans`/`zh-Hant`, `ja/de/ru/uk/be/ce/sr*` → code, else `en`);
2. set thread culture/UI culture to the resolved language (affects `Format`, numeric/date formatting);
3. load dictionaries (`en` base then resolved overlay);
4. swap merged dictionaries / raise change notifications so `Loc` bindings update live.
`GetString(key)` returns the key itself when missing; `Format(key, args)` uses current culture; indexer `this[key]`. In WPF, XAML `{services:Loc Key}` is a dynamic resource lookup; C# uses `L.GetString`/`L.Format` (cached at call time — computed texts only refresh when the view rebuilds them).

**Language list shown in Settings (Appearance):** `system` (`Language.System`), `en` (`Language.English`), `zh-Hans` (`Language.SimplifiedChinese`), `zh-Hant` (`Language.TraditionalChinese`), `ja` (`Language.Japanese`), `de` (`Language.German`), `ru` (`Language.Russian`), then hardcoded `uk` "Українська", `be` "Беларуска", `ce` "Нохчийн мотт", `sr` "Српски". `ru` lacks `Language.Russian` so that row falls back to English "Russian" in the Russian UI (not used by the Settings list, which hardcodes "Српски" etc. — `ru`'s label comes from `Language.Russian`, so it displays English under `ru`). Keep IDs exactly.

**Partial languages:** `uk`/`be`/`sr` (~125 keys) and `ce` (~75) contain only core strings; every missing key falls back per key to `en`. Windows-specific strings in this scope that need macOS wording or new translations: `Plugins.Description`, `Plugins.NativeRiskMessage`, `Plugins.NativeRiskTitle`, `Plugins.NativeRiskMessage`, `Plugins.NativeTrustMessage`, `Plugins.NativeTrustTitle`, `Plugins.Status.Untrusted` ("Native DLL risk confirmation required"), `Help.Info.FeaturesValue`, `Help.Keyboard.*`, `Welcome.Warning` / `App.Title`, `Startup.ImageSource` (keep attribution), and any tooltip mentioning Ctrl. Hardcoded source strings that are currently **not localized** (consider adding keys): Python terminal button "执行" and XAML title; `OsmAccountStore.Validate` messages (Chinese); `OsmApiClient.ValidateDownloadBounds`/`ValidateCoordinates`/`ValidateBounds` messages (Chinese); `ProjectionService` WKT error messages (English); `PluginHost`/`PluginInstaller` error messages (English, e.g. "Plugin '…' is already installed."); `OsmDownloadWindow` `ShowSourceSafety`? none; `StartupDiagnosticsService` log strings "启动诊断开始/完成"; `Welcome` "Wosm" brand; Settings preview card "WOSM"/"OpenStreetMap Editor"; account Platform "OpenStreetMap"; auth label "OAuth 2.0"; DataValidator severity/target/geometry enum names; feature info `Geometry` enum names; `Osm.Download` overpass notice uses localized key but `InvalidDataException` from bounds validation is Chinese.

**Formatting used in this scope:** `{0:N0}` (integers with grouping), `{0:0.####}`, `{0:0.#####}`, `{0:0.#}` (bytes), `{0:0}` (percent), plain `{0}`/`{1}`; `ScreenRectToGeoBounds` etc. use current culture. Implement a composite formatter (06 §4.3 note). Numeric text fields parse with current culture first, then invariant (`SettingsFieldParser.TryParseDouble`/`TryParseInteger`); display of stored settings uses `InvariantCulture` where noted, default culture in source-load fields.

**Keys referenced by in-scope files:** 424 distinct keys (`App.*`, `Startup.*`, `Welcome.*`, `Settings.*`, `Language.*`, `Common.*`, `Layers.*`, `FeatureTags.*`, `DataValidator.*`, `Osm.Download.*`, `Osm.Upload.*`, `Osm.Metadata.*`, `Osm.Accounts.*`, `Osm.Relation.*`, `Osm.Revert.*`, `Plugins.*`, `PresetFields.*`, `PresetToolbar.*`, `Help.*`, `Notification.*`, `Seasonal.*`, `Main.Features.Id`, `Main.OsmUpload.Title`); all resolve in `en.json`.

---

## 18. Port notes — AppKit on macOS 10.13 High Sierra

### 18.1 Hard constraints

- **Deployment target 10.13.** With Xcode 26's SDK this needs the 10.13 deployment target and **embedded Swift standard libraries** ("Always Embed Swift Standard Libraries" = YES / copy `libswift*.dylib` into `WOSM.app/Contents/Frameworks`, `@rpath`/`LD_RUNPATH_SEARCH_PATHS`). Verify launch on a 10.13 VM.
- **No `async`/`await`**, no `Task`/actors, no Combine (10.15+), no SwiftUI (10.15+), no `@main` AppKit lifecycle unless toolchain supports it (use `main.swift` + `NSApplicationMain` equivalent), no `NSColor.controlAccentColor` (10.14+), no `NSFont.monospacedSystemFont` (10.15+ — use `Menlo`/`userFixedPitchFont`), no SF Symbols / `NSImage(systemSymbolName:)` (11+), no `UTType`/`UniformTypeIdentifiers` (11+ — use `allowedFileTypes` / `NSOpenPanel.allowedFileTypes`), no `NSWindow.tabbingMode` reliance for shortcuts (it is 10.12+, keep `.disallowed`), no `NWListener` (10.14+), no `URLSession` async methods, no `NSUserNotificationCenter` replacement requirement: `NSUserNotification`/`NSUserNotificationCenter` exist since 10.8 and still work on 10.14+ (deprecated); `UNUserNotificationCenter` requires 10.14 → call only under `if #available(macOS 10.14, *)`.
- Use **ObjC (`WOSMNative`)** for: Keychain wrapper (replacing Windows Credential Manager), `NSUserNotification` delivery helper if needed, low-level `host_statistics64`/`statfs`, and anything needing C-level APIs. The rest is Swift.
- AppKit pieces required by this spec: `NSWindow`/`NSWindowController`/`NSViewController` with sheets (`beginSheet`/`endSheet` or `beginSheetModal(for:completionHandler:)`), `NSAlert` (sheet or `runModal`), `NSPanel` (optional for borderless/floating splash or non-activating utility windows), `NSTableView` (view-based) + `NSOutlineView` for the preset tree, `NSTabView`/`NSTabViewController`, `NSProgressIndicator`, `NSStackView`, `NSButton`, `NSTextField`/`NSSecureTextField`/`NSTextView`, `NSPopUpButton`/`NSComboBox`, `NSColorWell` (theme colour controls; not used by the windows here except the Settings preview card), `NSOpenPanel`/`NSSavePanel` (`NSSavePanel` is not needed by any in-scope window; MainWindow Save As uses it), `NSColorPanel`, `NSBox`, `NSSlider`, `NSImageView`, `NSDisclosureTriangle`, `NSMenu`.
- Do **not** enable App Sandbox if GUI and CLI must share `~/Library/Application Support/WOSM`, `Plugins/`, `plugins.state.json`, credentials (09).

### 18.2 Window → AppKit modularization

Recommended structure under `Sources/WOSMApp/` (one controller/view-controller per window; logic lives in `WOSMCore`, UI in `WOSMApp`; `WOSMNative` for Keychain/system bindings):

| WPF window | Swift type(s) | Presentation |
|---|---|---|
| `StartupWindow` | `StartupWindowController` + `StartupProgressView` (draws layout in one `NSView` or stack views) | Borderless `NSWindow` (`.borderless`, non-resizable, centered on `NSScreen.main.visibleFrame`), shown with `showWindow(nil)`; not in the Window menu; app keeps running if it closes (`applicationShouldTerminateAfterLastWindowClosed` = false). |
| `WelcomeWindow` | `WelcomeWindowController`, `WelcomeAction` enum, `SeasonalAnimationView` + `SeasonalEventField` (core) | Modal over main window: `beginSheet` on the main window or `NSApp.runModal(for:)` with a borderless window (visual parity). Custom X button (closes), no title bar. Resize/height via frame and height constraint. Preview instances owned by `SettingsWindowController`. |
| `SettingsWindow` | `SettingsWindowController` (shell, footer, result semantics) + four child `NSViewController`s: `SettingsAppearancePane`, `SettingsDataPane`, `SettingsGpsPane`, `SettingsSourcesPane`; `SettingsSection` enum; pure `SettingsValidation` helpers | `NSTabView` (top tabs) or toolbar-style tabs; modal sheet (`beginSheet`) on MainWindow. Keep live appearance preview + Back/X semantics (§3.1) exactly; expose `ResultSettings` and `accepted` to caller via completion closure. |
| `LayersWindow` | `LayersWindowController` | Sheet/modal; synchronous save per mutation; calls `mainWindowController.loadLayer(type:url:)` / `loadMap(fromUrl:)`. |
| `FeatureTagsWindow` | `FeatureTagsWindowController` | Sheet/modal; returns `[String:String]?` via completion. |
| `DataValidatorWindow` | `DataValidatorWindowController` + `ValidationIssueRow` (core model or app) | Sheet/modal; calls `onLocate: (MapFeature) -> Void`; undoable fixes on `EditorSession`. |
| `RelationEditorWindow` | `RelationEditorWindowController`, `RelationMemberRow` (NSObject/struct), `RelationMemberCandidate` | Sheet/modal; `onDownloadMissingMembers` callback; returns `[OsmRelationMember]?`. |
| `OsmDownloadWindow` | `OsmDownloadWindowController`, `OsmDownloadMapView` (custom `NSView`), tile layer subview/CALayer, selection overlay | Sheet/modal; returns `GeoBounds` on success (`.OK`) / cancel; callback performs download. |
| `OsmUploadWindow` | `OsmUploadWindowController`, `UploadChangeItem`, `OsmFeatureMetadataWindowController`, `OsmUploadErrorWindowController` | Sheet/modal; expose `comment/source/reviewRequested/strategy/chunkSize/metadataChanged/confirmed`. |
| `OsmAccountsWindow` | `OsmAccountsWindowController`; `MacCredentialStore` in `WOSMNative` | Sheet/modal; mutates shared `OsmAccountStore`; no result. |
| `OsmRevertWindow` | `OsmRevertWindowController` | Sheet/modal; result struct (`revertedChangesetId`, `uploadedChangesetId`, `warning`). |
| `PluginsWindow` | `PluginsWindowController`; `PluginRow` view model | Sheet/modal; drag & drop via `registerForDraggedTypes([.fileURL])`. |
| `PresetApplyWindow` | `PresetApplyWindowController`, `PresetFieldRowView` factory | Sheet/modal; returns `[String: String?]`. |
| `PresetToolbarSetupWindow` | `PresetToolbarSetupWindowController` (`NSOutlineView` data source/delegate with lazy children) | Sheet/modal; returns `([PresetToolbarButton], changed)`. |
| `PythonTerminalWindow` | `PythonTerminalWindowController` | Modeless `NSWindow` (`showWindow`), `addChildWindow`-like ownership by main window (or `windowDidClose` cleanup). |
| `HelpWindow` | `HelpWindowController`, `HelpContentBuilder` (core) | Sheet/modal; `NSTabView` with three panes. |

Shared helpers: `AlertPresenter` (NSAlert wrappers: `info/warning/error(title:message:)`, `confirm(title:message:defaultNo:) -> Bool`, `present(on:)`), `SheetPresenter` (`present(_:on:completion:)`, `runModal(_:)`), `ThemedControls` (theme colours/fonts, custom flat `NSButton`/border views), `CompositeFormat` (core), `ToastCenter` (main window in-app notifications), `Localization` (core) + `refreshLocalizedText()` in each controller, `ThemeManager` (core) + `.wosmThemeChanged`, `SettingsStore` (`save(_:presenting:) -> Bool` with alert on failure), `CancellationToken` + `CancellationSource`, `Debouncer`.

Concurrency/async rules (no `async`/`await`):
- Service APIs take completion closures `(Result<T, Error>) -> Void` (or `(T?, Error?)`) and an optional `CancellationToken` (class with `isCancelled`, `cancel()`, `onCancel`/`DispatchWorkItem`); cancellation replaces `CancellationTokenSource`. Deliver completions on the main queue unless documented otherwise.
- `Task.Delay` → `DispatchQueue.main.asyncAfter` or a cancellable `DispatchWorkItem`; `Parallel.ForEachAsync` → `OperationQueue` (`maxConcurrentOperationCount = 2` or `4`) or `DispatchGroup` + `DispatchQueue.global()`.
- `DispatcherTimer` → `Timer` added to `RunLoop.main` with `.common` modes (fires while sheets/alerts/modal panels are up) or `DispatchSourceTimer` on `DispatchQueue.main`; invalidate on stop/deinit.
- `async void` handlers → `@objc` action methods that start a callback chain and disable/re-enable controls as the source does.
- `Progress<T>` → plain `(T) -> Void` invoked on main; `Progress` callbacks may arrive off-thread in the source — hop to main.
- Keep `StartupCoordinator` as an explicit step chain (settings → splash → diagnostics → min-duration delay → plugin reload/publish → create/show main window → close splash → rest reminder → New Year notify → Welcome → optional Help). Ensure the 1200 ms minimum is measured from before diagnostics; never block the main thread with HTTP (use `URLSession` with completion handlers or `OperationQueue`).
- `Locale`/formatting: resolve the system language **once at launch** from `Locale.preferredLanguages` (or `Locale.current.identifier`) using the source's alias rules; changing language in Settings applies immediately (`Localization.applyLanguage`) and posts `.wosmLanguageChanged`; do not re-detect the system language mid-run.

### 18.3 Control mapping (WPF → AppKit 10.13)

| WPF | AppKit (10.13) | Notes |
|---|---|---|
| `Window` + `ShowDialog` | `NSWindow`/`NSWindowController` + `beginSheet`/`runningModal` | Use sheets for main-window-owned dialogs; return codes `.OK`/`.cancel`; map `DialogResult`. Borderless panels (`NSPanel`, `.borderless`, `isFloatingPanel=false`) only for Startup/Welcome visual parity. |
| `Grid`/`StackPanel`/`WrapPanel`/`DockPanel` | Auto Layout constraints + `NSStackView` (10.9+) | `NSStackView` for button rows/forms; `NSGridView` is 10.12+ (available on 10.13) but manual constraints are safest. |
| `Border` | `NSBox` (custom) or layer-backed `NSView` (`layer.cornerRadius`, `borderWidth`, `borderColor`) | `wantsLayer = true` before setting. |
| `TextBlock` | `NSTextField` label (`isEditable=false`, `isBordered=false`, `drawsBackground=false`, `lineBreakMode`, `maximumNumberOfLines` 10.11+) | `attributedStringValue` for mixed weights/point sizes; `selectable=false` except where text must be copied. |
| `TextBox` multi-line (`AcceptsReturn`) | `NSTextView` in `NSScrollView` (`isRichText=false`, `isAutomaticQuoteSubstitutionEnabled=false`, `isAutomaticDashSubstitutionEnabled=false`, `isAutomaticTextReplacementEnabled=false`, `isVerticallyResizable=true`) | Honor `NoWrap` (`textContainer.widthTracksTextView = false`, horizontal scroller) vs wrap (`widthTracksTextView = true`). |
| `TextBox` single-line / `PasswordBox` | `NSTextField` / `NSSecureTextField` | Trim in code, not via formatter. |
| `ComboBox` non-editable | `NSPopUpButton` | `addItems(withTitles:)` + `selectItem(at:)`; for objects store index mapping or use `NSMenuItem.representedObject`. |
| `ComboBox` editable (`IsEditable=True`) | `NSComboBox` | `usesDataSource=false`; `addItems(withObjectValues:)`; `stringValue` for text; `completes=false` for upload comments. |
| `CheckBox` (2-state) | `NSButton(checkboxWithTitle:target:action:)` | Read `.state == .on`. |
| `CheckBox` 3-state | `NSButton` checkbox with `allowsMixedState = true` | `.on`/`.off`/`.mixed`. |
| `RadioButton` group | `NSButton(radioButtonWithTitle:target:action:)` sharing one action/superview | macOS groups radios by target/action + superview; or `NSMatrix` (legacy); update dependent-enable rules in the shared action. |
| `Button` (`IsDefault`/`IsCancel`) | `NSButton` (`bezelStyle = .rounded` or themed custom) | `keyEquivalent = "\r"` for default, `"\u{1b}"` for cancel. Note: a default button in a sheet shows blue; ensure search-field Enter handling (`control(_:textView:doCommandBy:)` `insertNewline:`) consumes Return instead of the default button in `OsmDownloadWindow`. |
| `TabControl` | `NSTabView` (`.topTabsBezelBorder`) or `NSTabViewController` (10.10+) | Keep tab order; appearance tab default. |
| `DataGrid` / `ListView` + `GridView` | View-based `NSTableView` in `NSScrollView` | One `NSTableColumn` per column; `identifier` = field; `viewFor tableColumn:` returns `NSTableCellView` with text field. Editable Role cell: either editable `NSTextField` in the cell (action on end editing) or double-click-to-edit; keep the row object as source of truth. Header-click sorting: implement `sortDescriptors` + `tableView(_:sortDescriptorsDidChange:)` sorting the row array copy for parity with WPF DataGrid defaults (Validator, Relation, Plugins); list views (`Accounts`, `Revert`) have no headers sorting. No context menus. |
| `ListBox` | Single-column `NSTableView` without header (or custom stack of rows) | Use the table view for Sources, Candidates, Pinned, Upload Create/Modify/Delete lists; selection delegate drives form loading. |
| `TreeView` | `NSOutlineView` | Data source items = `PresetTreeNode` (group/preset, children lazy); `outlineView(_:isItemExpandable:)`, `outlineView(_:numberOfChildrenOfItem:)`, `outlineView(_:child:ofItem:)`, `outlineView(_:viewFor:item:)` with 15×15 icon + label; expand roots initially; load children on expand once. |
| `Expander` | `NSDisclosureTriangle` + container view (custom `DisclosureSection`) | Welcome privacy section expanded by default; OAuth advanced collapsed. |
| `ProgressBar` | `NSProgressIndicator` | Determinate: `isIndeterminate=false`, `minValue=0`, `maxValue=100`, `doubleValue`; indeterminate (download): `isIndeterminate=true`, `usesThreadedAnimation=true`, `startAnimation(nil)`; bar style `.bar`, controlSize `.small`. |
| `Slider` | `NSSlider` (`minValue=-10`, `maxValue=10`, `isContinuous=true`) | Slider ticks are not shown in the source; labels −10/−5/0/5/10 are static labels. |
| `GroupBox` | `NSBox` (`boxType=.primary` or custom) | Upload create/modify/delete boxes; title updates with counts. |
| `Image` (`UniformToFill`) | `NSImageView` with `imageScaling = .scaleProportionallyUpOrDown` + layer `contentsGravity = .resizeAspectFill` clipped, or custom draw | Splash image is right-column fill; theme icons 30×30, plugin icon 64×64. |
| `Hyperlink` | `NSButton` styled as link (`isBordered=false`, attributed underlined title, `contentTintColor` unavailable → use attributed string colour) or non-editable `NSTextView` link | Opens `NSWorkspace.shared.open(URL)`; only OSM attribution link in scope. |
| Tooltip | `view.toolTip = string` | Localize and refresh on language change. |
| `MessageBox.Show` | `NSAlert` | `alertStyle`: `.informational` (OK/info), `.warning` (Yes/No, warning OK), `.critical` (error). `messageText` = title (or short headline), `informativeText` = body (source passes the message as the MessageBox text and the title as caption — consider putting title in `messageText` and message in `informativeText` for native look; preserve exact text). Buttons: OK → `addButton(withTitle:)` (use system-localized "OK" via `NSLocalizedString`/bundle `Localizable.strings`, or omit? NSAlert requires a title; use common system strings); Yes/No → first button "Yes" (default), second "No"; map `.alertFirstButtonReturn`. Error-style default button should be the accepting button. Present as sheet on the owning window (`beginSheetModal(for:completionHandler:)`) when it has a window; otherwise `runModal()`. Re-enable disabled windows before presenting sheets. |
| `OpenFileDialog` | `NSOpenPanel` | Theme import: `allowedFileTypes = ["wosm-theme","zip","7z"]`; plugin install: `["json5","wosm-plugin","zip","jar"]` (also allow a file named `plugin.json5`); single selection; `beginSheetModal(for:completionHandler:)`; title via `panel.title`/`message`. |
| `NSSavePanel` | — | Not used by in-scope windows (MainWindow Save As). |
| `NSColorWell` | — | Not used by in-scope windows; ThemeEditor uses it / `NSColorPanel` (07 §6.9). |
| `ContextMenu` | `NSMenu.popUp(positioning:at:in:)` | None of the in-scope dialogs has a context menu. |

### 18.4 Table/list details per window

- **DataValidator / Relation / Plugins**: view-based `NSTableView`, single selection, `allowsMultipleSelection=false`, `allowsEmptySelection=true`; double-action on the Validator table (`doubleAction` → locate, guard `clickedRow >= 0`); alternating row colours off; row height 22–24; column widths per §6–§7/§12 (use `width` + `minWidth`; last text column `autoresizingMask` expands); header-click sorting for parity (`sortDescriptors`). Text cells wrap where the source wraps (`Plugins` description is outside the table; validator `Message` and `Fix` columns truncate in WPF grid with no wrap → single-line truncation).
- **Accounts / Revert**: view-based `NSTableView` with header row (columns fixed widths from §10/§11), read-only, no sorting; account table selection triggers form load; credential column shows Saved/Not saved snapshot (refresh after save/delete/authorize).
- **ListBox cases**: Sources (name only), Relation candidates (`Display`), Pinned entries (`Display`), Upload change lists (three separate single-column tables with exclusive selection coordinated in `tableViewSelectionDidChange`). No context menus or double-click actions anywhere in these windows.
- **Preset tree**: `NSOutlineView` with group/preset nodes; lazy child loading; keep pin buttons enabled state in `outlineViewSelectionDidChange`.
- Selection styling uses theme `selection`/`selectionText`; implement via `NSTableView` row view override or `selectionHighlightStyle = .regular` with theme-mapped `selectedContentBackgroundColor` (10.10+ on `NSTableView`; fall back to custom row drawing if needed).

### 18.5 Validation, alerts, dialogs

- Centralize alert strings/presenters so every MessageBox in §2–§16 maps 1:1: title + body + style + button set + default. Where WPF relies on OS-localized Yes/No/OK/Cancel/Close captions, use the system-provided localized NSAlert button titles or the product's localized `Common.*` values — pick one and apply consistently.
- Multi-step Save order in Settings (§3.1) must abort on the first failure; do not mutate visible previews after abort. Re-enable windows before alerts if the source disabled them (accounts `Test`, revert busy states, upload).
- Error persistence presenter (`PersistenceErrorPresenter`): error NSAlert with title `Common.Error` "Error", body `Common.SaveFailed` "Could not save changes: {0}" (or `Common.UnknownError` "Unknown error"). Used by Welcome close-save, Layers save, and (via `AppSettingsSaveController`) MainWindow.

### 18.6 Notifications

- `SystemNotificationService` protocol → `MacSystemNotificationService`: on 10.13 deliver `NSUserNotification` (`title`, `informativeText`, `soundName = nil`, `userInfo`) via `NSUserNotificationCenter.default`; set a delegate implementing `userNotificationCenter(_:shouldPresentNotification:) -> Bool` returning `true` so banners show while the app is active; return `true` after delivery. On 10.14+ you may runtime-switch to `UNUserNotificationCenter` (request `.alert` authorization once; if not authorized → return `false` so the in-window fallback shows). If you stay on `NSUserNotification` for all versions, accept that a user with notifications disabled for WOSM will not see the rest reminder unless you also show the in-window fallback — recommended: deliver via `NSUserNotification` **and** return `false` when the app is frontmost? No — keep source semantics (system notification suppresses fallback); optionally always show the in-window toast too if product decides. Record the decision.
- App-level flow: rest reminder (§1.4), New Year (§1.1 step 10), debug buttons (§3.3). Fallback calls the main window's toast center: title + message, non-error, **12 s**, capped stack of 4, accessible announcement.
- Notification content is localized at fire time; no click action required.

### 18.7 Welcome and seasonal animation

- `SeasonalAnimationView: NSView` (`isFlipped = true`, `wantsLayer = true`, `hitTest` returns nil or `isHidden` when no event, `clipsToBounds` via layer `masksToBounds`), placed behind the content (`positioned: .below` or added first as subview). Frame timer 50 ms on `RunLoop.main` `.common` modes, started in `viewDidMoveToWindow` when `window != nil && event != .none`, stopped when removed/hidden; `needsDisplay = true` each tick.
- Draw with `NSGraphicsContext.current?.cgContext` or `NSBezierPath`; flip coordinate system so Y grows down (`isFlipped = true` makes `draw(_:)` y-down; when using CG directly apply the flip transform). Draw order = particle order; apply per-particle alpha. Star: 4-point filled path with pulsing radii from `Phase`; Snowflake: 3 lines + dot, 1.4 pt round cap; Lantern: filled ellipse + stems; Blessing: draw `"福"` centred with `NSAttributedString`/`NSString.draw(at:)` at `1.45·Size` using font style `Variant % 4`: e.g. `PingFang SC Semibold`, `Kaiti SC Regular`, `PingFang TC Regular`, `Songti SC Bold` (verify installed on 10.13; fall back to `NSFont.systemFont(ofSize:)`). Honour `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion` (10.12+) by rendering a static frame if desired.
- Seasonal view height: set window frame height `min(620, visibleFrame.height - 16)` but not below 470 (source `MinHeight`); non-seasonal 500. Re-layout with constraints or recompute frames; center on the owner window's screen. Checkbox toggle hides/shows icon image views only (button titles remain).
- CNY palette tokens must be available from `ThemeManager` for both light and dark base themes (`#C42B1C`/`#FFFFFF` and `#8B1E1E`/`#FFFFFF`/`#FF8A80`), plus the high-contrast fallback (`selectedControlColor`/`alternateSelectedControlColor` equivalents).

### 18.8 OSM download preview map (`OsmDownloadMapView`)

- `NSView` (`isFlipped = true`, `acceptsFirstResponder = true`, `wantsLayer = true`), background from theme `mapBackground`. Structure: a tile-host subview/layer for loaded tiles + selection rectangle overlay (layer or custom draw) + pinned controls (zoom buttons, gesture hint, attribution link) as subviews above the map.
- Tiles: reuse the shared tile image service/cache (03 spec). On render request: compute center pixel at zoom via `GeoConverter.latLonToPixelXY`, visible tile range with 1-tile buffer, sorted by distance, load up to **2** concurrently (OperationQueue) through the shared loader/cache, cancel superseded requests with a generation counter/`CancellationToken`; on main queue place tiles by `TileRenderLayout.GetTilePlacement` into a `CALayer`/view tree; apply a `CATransform3D`/affine transform for pan/zoom previews (`anchorPoint` at origin, `isGeometryFlipped`), resetting to identity on new tile set. If zero tiles and no selection → show tile-unavailable status.
- Mouse: `mouseDown` (left) starts selection unless panning; `mouseDragged` updates rubber-band rect; `mouseUp` commits if both dimensions ≥ 4 pt else clears. `rightMouseDown`/`rightMouseDragged`/`rightMouseUp` = pan with live translation preview, commit center with `VectorMapInteraction.getCenterAfterPan(center, delta, zoom)`; commit-and-re-render every 160 pt; cursor crosshair ↔ open/closed hand. Ignore left-down during pan and right-down during selection.
- Wheel: WPF uses `e.Delta` (120 per notch, positive = up = zoom in). On macOS use `event.scrollingDeltaY` with a 120-unit accumulator (`ConsumeMouseWheelDelta`); when `event.hasPreciseScrollingDeltas` (trackpad), accumulate and treat positive Y (content moves down when scrolling up) as zoom in; account for `event.isDirectionInvertedFromDevice` so "scroll up = zoom in" holds with natural scrolling toggled. Debounce render 180 ms; zoom anchored at pointer (`getCenterAfterZoom`), clamp 1..19, clear selection. Optionally also handle `magnify(with:)` (pinch) as continuous zoom steps.
- Search: `NSTextField`/`NSSearchField` + buttons; set the field's `action` or capture `insertNewline:` so Return triggers search and does **not** activate the default Download button. Disable controls while searching/downloading; clear button cancels the search task.
- Download: `NSProgressIndicator` indeterminate bar; `Download` button default (`keyEquivalent = "\r"`), disabled until selection; `Cancel` cancels the download task and shows "Canceling…", staying open for retry or close. Implement `windowShouldClose` → if downloading, start cancel and return false. On success end the sheet with `.OK`; on cancel close `.cancel`.
- Validation: call the core `OsmApiClient.validateDownloadBounds` / `requiresOverpassFallback`; map bounds errors to localized strings (fix the hardcoded Chinese source messages) and show Overpass notice with the same text/colour semantics (decide whether to keep error colour or use warning colour; parity = error colour).
- Attribution link → `NSWorkspace.shared.open(URL(string: "https://www.openstreetmap.org/copyright")!)`.

### 18.9 Settings window implementation notes

- Use `NSTabView` (or `NSTabViewController`) with four panes; keep `SettingsSection` initial-tab selection. Each pane is a scrollable form (`NSScrollView` + flipped document view with Auto Layout); form labels wrap where noted.
- Bindings: plain target/action or `controlTextDidChange`/`controlTextDidEndEditing` callbacks; no Cocoa Bindings required. Validate only on Save (Settings) per source. `NSPopUpButton` for theme/language/projection/performance/GPS enums; for the theme list, build menu items with 30×30 `NSImage` icon and a title like "Name — Author: X" (or attributed two-line title via custom `NSMenuItem.view`).
- Live preview: theme popup change → `ThemeManager.apply(themeId)`; language popup change → `Localization.applyLanguage` and rebuild the popup titles; update metadata/description. Maintain `workingSettings`, `resultSettings`, `originalThemeId`, `originalLanguageId` exactly as §3.1, with the subtle rule that `result.themeId/languageId` mirror live changes so Back/X hand appearance changes back to the caller.
- GPS radio group: one action updates the dependent controls; slider continuous; decimal/integer parsing with current locale then `en_US_POSIX`; status/error alerts via `AlertPresenter`. Sources tab: commit fields on list selection change and Add; revert selection on validation failure; safety warning when the detected kind changes; remove guard for the last source; keep `NoTileEtags`/`NoTileMd5s` text lines joined with `\n`.
- `ExperimentalSmoothZoom` belongs to the Sources pane (below Known source), saved only via Save.
- Window closing (red close button) must behave as WPF X-close: `windowShouldClose` → return true; the caller's completion sees `accepted == false` and `resultSettings` with live appearance IDs.

### 18.10 Localization, formatting, and resources on macOS

- Use the generated `en.json` and per-language JSON (`Localization` singleton in `WOSMCore`). Missing key → key string; load `en` then overlay selected language. `AppSettings.LanguageId` normalized as in §17.
- Each view controller registers for `.wosmLanguageChanged` and re-applies every string captured in code (window titles, button titles, dynamic headers, labels set programmatically, tooltips, column headers, alert texts), then re-lays out (section/paragraph widths change). XAML `Loc` bindings have no direct AppKit equivalent — a small `LocalizedLabel`/`applyLocalizedStrings()` pass is recommended.
- Composite formatter: `{index[:format]}`; support `N0` (grouping), `0.#`, `0.####`, `0.#####`, `0.###`, `0`, `yyyy-MM-dd HHmm` (Help/other specs), default. Locale for formatting = resolved UI language; preserve `en` for stable machine formats where the source uses invariant.
- Text handling: disable smart quotes/dashes/spelling in all multi-line/plain text fields (tag lines, WKT, WKB? no, node refs, changeset comments, source names/URLs) to avoid autocorrect corrupting input; WPF `AcceptsReturn` text boxes have no autocorrection.
- Copy the root `LICENSE.txt` into the app bundle's Resources for Help; copy `StartupMap.jpg` and Lucide PDF icons into Resources; theme built-ins as in 07 §6.9.

### 18.11 Persistence & platform substitutions

- `settings.json`: Windows `AppPaths.DataDirectory` → `~/Library/Application Support/WOSM`; keep PascalCase JSON and `EnsureDefaults`/token-sanitization logic (06 §1.6). `layers.json`: same (array of strings). `osm.accounts.json`: same schema; **credentials** → Keychain (`kSecClassGenericPassword`, service `WOSM`, account = `<accountId>`; mirror the target prefix `WPF-OpenStreetmap-Editor/OSM/` if compatibility with exported data matters); implement `CredentialStore` in ObjC (`SecItemAdd`/`SecItemCopyMatching`/`SecItemDelete`, `kSecAttrAccessibleAfterFirstUnlock`). Client secret stays in JSON for schema compatibility (optionally migrate to Keychain).
- `window_state.json`, `plugins.state.json`, `Plugins/`: owned by other specs; keep relative names. `layers.json` legacy path logic is irrelevant on macOS (no old base-directory copy expected) — read current path only.
- `SystemThemeService.GetCurrentTheme()` → detect dark mode: on 10.14+ `NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])`; on 10.13, use `defaults read -g AppleInterfaceStyle` / distributed notification `AppleInterfaceThemeChangedNotification` (10.14+) as fallback; re-apply theme on change. High contrast: `NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast` (10.12+).
- Notifications service, credential store, Keychain, file-drop (`NSFilenamesPboardType`/`.fileURL`), and `NSWorkspace.open` are the only platform-specific pieces in this scope; keep them behind protocols.

### 18.12 Behavioural quirks checklist (preserve or knowingly change)

1. Settings has no Plugins/Accounts tabs; Plugins (`PluginsWindow`) and OSM accounts (`OsmAccountsWindow`) are separate modal windows.
2. Settings Back/X keeps live theme/language changes (if changed) and discards all other edits; Save failure reverts appearance.
3. Default tile sources re-appear via `EnsureDefaults` after save/reopen; source `AccessToken` is never persisted.
4. Zoom fields silently clamp out-of-range integers to 0..22; non-integers error with range 0..22.
5. Selecting a source and saving changes `ActiveSourceName` and top-level `MapMaxZoom`; removing a source has no confirmation; the last source cannot be removed.
6. Source-safety warnings appear only when the detected provider kind changes from the loaded kind.
7. Welcome X = EditNow; no Esc; seasonal height capped to screen minus 16; icons hide (buttons remain) when third-party icons are off; Welcome persists the whole settings snapshot it was given.
8. Rest reminder fires once after 1 h from app start (30 s poll), then stops; never resets; not persisted. New Year notification only at startup on Jan 1.
9. Diagnostics runs every launch; tile probe uses zoom 1 centre tile with 4 s timeout, 4 concurrent; splash ignores check state; minimum 1.2 s measured after settings/theme init.
10. Layers: blank-URL alert uses title "Settings"; Load closes without result and only after calling MainWindow; WMS entries are rejected; `Closed` saves again.
11. Feature tags: first `=` splits; later duplicate keys win; blank lines skipped but counted for error line numbers; no escaping/quoting.
12. Validator: severity and target names are unlocalized enum names; rows sorted severity→rule→target; only the snapshot (after `OsmDocumentSync.Synchronize`) is validated; Fix is always enabled and silently no-ops when unavailable; selected-feature set is fixed at open.
13. Relation editor: candidates exclude existing members (hidden features included); Add selected ignores non-OSM features; role box not cleared; initial members without local data are kept and labelled "Not downloaded locally"; download button only for existing relations with a callback.
14. OSM download: starts at (0,0) zoom 1; overpass notice in error colour; >25 sq° shows raw (Chinese) bounds message; Download callback returning false (e.g. user declines discard confirm) looks like a cancel; timeouts currently look like cancels (fix on macOS); search Enter does not trigger Download; selection cleared on zoom/pan/search; closing blocked while downloading.
15. OSM upload: comment and source start empty; default strategy Chunked with chunk size 1000; initial selection Modify→Create→Delete; metadata edits mutate the document before confirmation and set `MetadataChanged`; AI uses external BetterID service; cancel of AI on close leaves button disabled.
16. Accounts: display name required before Authorize; OAuth fields saved even for Basic accounts; `Validate` disables the whole window; deleting active account promotes the first remaining; platform literal "OpenStreetMap"; Basic password stored untrimmed, OAuth secret trimmed.
17. Revert: changeset id is parsed without trimming; reason errors surface as generic `Revert failed: …`; close is blocked while busy; close-failure still returns success with a warning; failures invoke toast callback.
18. Plugins: file-drop accepts exactly one file of `.json5/.zip/.wosm-plugin/.jar`; native install asks for consent and records trust at install, manual placement asks at Trust; duplicate id install fails; Windows-specific wording (DLL/AppContainer) must change.
19. Preset apply: only sets/overwrites tags; blank fields leave tags unchanged; fixed tags always applied; checkbox preserves original string when polarity unchanged; recommended hint only if any recommended field.
20. Preset toolbar: no reordering; group pin requires at least one flattened item; duplicates ignored; pinned labels/icons captured at pin time; stale entries skipped at resolve.
21. Python terminal: modeless, title/intro from plugin args, hardcoded "执行" button and XAML title, no busy lock, only `showMessage` responses printed.
22. Help: rebuilt each open; runtime/features strings mention .NET/WPF and shortcuts mention Ctrl — adapt wording deliberately.

### 18.13 Acceptance checklist

- [ ] Splash appears centered/borderless, shows version, updates title/detail/percent/progress from diagnostics, stays ≥ 1.2 s, closes after main window shows; diagnostics steps/order/progress values and tile-probe rules match §1.3; failure path reports the diagnostics-error step.
- [ ] Rest reminder fires once at 1 h (test with injected clock/short delay) and stops; New Year notification on Jan 1; debug buttons trigger rest/New Year notifications; fallback in-window toast (12 s) appears when system notifications are unavailable/denied.
- [ ] First launch and active seasonal dates show Welcome after the main window; EditNow/X return to editing, Tutorial opens Help; third-party checkbox toggles icons and persists; seasonal title/height/panel/colours/animation (stars+snowflakes for Christmas; 福+lanterns for CNY) match §2.2/§18.7.
- [ ] Settings: four tabs, all defaults/ranges/messages in §3; Back/X/Save semantics including live appearance retention; main-window reconfiguration after OK; safety warnings; theme/language actions delegate to theme code as in 07 §5.8.
- [ ] Every dialog in §4–§16 reproduces its controls, validations, results and close semantics; all modals are sheets/modal panels owned by the right window; Python terminal is modeless.
- [ ] Tables/lists support single selection, correct columns, editable role, double-click locate, header sorting where stated, and multi-column exclusivity in Upload.
- [ ] All alerts/prompts use localized strings and correct default buttons; no hardcoded Chinese/English leaks remain except documented brand/technical tokens.
- [ ] Settings/accounts/plugins/layers/presets persist to `~/Library/Application Support/WOSM/`; credentials in Keychain; no `AccessToken` in `settings.json`.
- [ ] Builds and runs on macOS 10.13 with embedded Swift runtime; no async/await, Combine, SwiftUI, 10.14+/11+ APIs (runtime-gated exceptions documented).
