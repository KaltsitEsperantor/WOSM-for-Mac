# 06 — Presets, Settings, Localization & Supporting Services (macOS port spec)

Source repo: `/Users/wsm/work/WPF-OpenStreetmap-Editor` (C#/WPF). Target: native macOS (Swift + minimal ObjC/C), macOS 10.13+, in `/Users/wsm/work/WOSM-macOS`.

Scope: app settings/persistence, built-in and JOSM XML presets, preset names/icons/toolbar, tag editor + autocomplete, `FeatureFilterDefinition`, localization resources, help content, notifications, rest reminder, seasonal events/animation, and window startup state. This document is the behavioral contract for Swift/ObjC implementers. Where repository documentation disagrees with source/tests, source + tests win (see §8).

Conventions: “JSON” means a settings/resource file, not necessarily `Codable`; “ordinal” means case-sensitive UTF-16 code-unit comparison (`.NET StringComparer.Ordinal`); “blank” means empty or whitespace-only. Status labels: **must match** (covered by tests or persisted format), **recommended port** (platform adaptation), **quirk** (source behavior worth preserving or deliberately improving).

---

## 1. Settings, paths, persistence

### 1.1 AppPaths (`Services/AppPaths.cs`)

`BaseDirectory` = app executable/base directory. `DataDirectory` = `Environment.SpecialFolder.LocalApplicationData` + `"WPF-OpenStreetmap-Editor"`. `Combine` calls `Path.GetFullPath`; `ResolveReadPath(current, legacy)` returns `current` if it exists *or* legacy does not exist, otherwise legacy.

| Property | Windows value | macOS recommendation |
|---|---|---|
| `BaseDirectory` | `AppDomain.CurrentDomain.BaseDirectory` | executable directory (read-only inside `.app`; legacy only) |
| `DataDirectory` | `%LOCALAPPDATA%\WPF-OpenStreetmap-Editor` | `~/Library/Application Support/WOSM/` (use `FileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)` + `WOSM`; sandbox container if sandboxed) |
| `TileCacheDirectory` | `<Data>/Cache/tiles` | `<Data>/Cache/tiles` |
| `ReferenceImagesDirectory` | `<Data>/ReferenceImages` | `<Data>/ReferenceImages` |
| `ThemesDirectory` | `<Data>/Themes` | `<Data>/Themes` |
| `LayersFile` | `<Data>/layers.json` | `<Data>/layers.json` |
| `SettingsFile` | `<Data>/settings.json` | `<Data>/settings.json` |
| `WindowStateFile` | `<Data>/window_state.json` | `<Data>/window_state.json` |
| `TileRequestsLogFile` | `<Data>/tile_requests.log` | `<Data>/tile_requests.log` (or `~/Library/Logs/WOSM` if product prefers; source uses Data) |
| `StartupLogFile` | `<Data>/startup.log` | `<Data>/startup.log` |
| `PluginsDirectory` | `<Data>/Plugins` | `<Data>/Plugins` |
| `PluginStateFile` | `<Data>/plugins.state.json` | `<Data>/plugins.state.json` |
| `OsmAccountsFile` | `<Data>/osm.accounts.json` | `<Data>/osm.accounts.json` |
| `DocumentBackupsDirectory` | `<Data>/Backups` | `<Data>/Backups` |
| `LegacyLayersFile` | `<Base>/layers.json` | optional read-only `<bundle>/Contents/MacOS/layers.json`; never write there |
| `LegacySettingsFile` | `<Base>/settings.json` | optional read-only legacy; optionally also read from an older `WPF-OpenStreetmap-Editor` app-support folder if providing migration |
| `LegacyWindowStateFile` | `<Base>/window_state.json` | same |

`presets.xml` is **not** in `AppPaths`; `XmlTagPresetSource` hardcodes `<DataDirectory>/presets.xml`.

### 1.2 Settings JSON encoding rules

- .NET `System.Text.Json` with `WriteIndented = true`; property names are **PascalCase**, case-sensitive on read; unknown properties are ignored and dropped on the next normal `Save`.
- Enums are serialized as **integers** (no string-enum converter). Missing properties take C# initializer defaults; explicit `null` for a non-nullable list is not guarded (see quirks).
- No `JsonIgnoreCondition`; nullable strings serialize as `null`. `TileSourcePreset.AccessToken` and `MapImageLayer.IsReferenceImage/VisibilityLabel/KindLabel` are `[JsonIgnore]`.
- `GeoPoint` serializes as `{"Longitude":<double>,"Latitude":<double>}`.
- Non-finite doubles (`NaN`, `±Infinity`) cannot be represented in JSON; `EnsureDefaults` repairs in-memory values. Swift decoding should treat malformed/non-finite values as load failure or repair in `ensureDefaults`.
- Example (abridged; a normal save contains every field):

```json
{
  "ThemeId": "system", "LanguageId": "system",
  "ActiveSourceName": "Esri 世界影像", "ActiveLayerId": "",
  "MapMaxZoom": 22, "TilePerformanceMode": 1, "TileCacheMaxAgeDays": 30,
  "WorkbenchLayout": { "IsRightPanelVisible": true, "RightPanelWidth": 380 },
  "TileSources": [ { "Name": "Esri 世界影像", "Source": "tms:https://...", "MapMaxZoom": 22, "ImageMaxZoom": 18,
    "AttributionText": "Source: Esri World Imagery", "AttributionUrl": "https://...", "IsVisible": true, "IsKnownSource": true,
    "NoTileEtags": ["\"vvvvvvvvvvvvf\""], "NoTileMd5s": ["f27d9de7f80c13501f470595e327aa6d"] } ],
  "ImageLayers": [], "PresetToolbarButtons": []
}
```

Integer enum values to preserve:

| Enum | Values |
|---|---|
| `TilePerformanceMode` | `MemorySaver=0`, `Responsive=1` (default) |
| `GpsTrackColorMode` | `SingleColor=0`, `Speed=1`, `FixedValue=2`, `ReferenceId=3`, `Timestamp=4`, `Heatmap=5` |
| `GpsHeatmapBlendMode` | `Normal=0`, `Additive=1`, `Multiply=2` |
| `MapLayerKind` | `Raster=0`, `Data=1` |
| `TagPresetGeometry` (flags) | `None=0`, `Point=1`, `Line=2`, `Area=4`, `Any=7` |
| `TagPresetCategory` | `Road=0`, `Path=1`, `Building=2`, `Address=3`, `Place=4`, `Amenity=5`, `Shop=6`, `LandUse=7`, `Natural=8`, `PublicTransport=9`, `Custom=10` |
| `TagPresetFieldKind` | `Text=0`, `Number=1`, `Choice=2`, `Checkbox=3` |
| `TagPresetFieldImportance` | `Recommended=0`, `Optional=1` |
| `FeatureFilterEffect` | `Hide=0`, `Dim=1` |
| `SeasonalEventKind` | `None=0`, `Christmas=1`, `ChineseNewYear=2` |
| `SeasonalParticleKind` | `Star=0`, `Snowflake=1`, `Blessing=2`, `Lantern=3` |

### 1.3 `AppSettings` schema — every field, default, normalization

`EnsureDefaults(settings)` is **not** called by `Save`; callers must invoke it. It mutates the object in place.

| JSON field | Type | Default | `EnsureDefaults` / UI validation |
|---|---|---|---|
| `ThemeId` | string | `"system"` | blank → `"system"`; no theme-ID validation here |
| `LanguageId` | string | `"system"` | `NormalizeLanguageId`: trim; `"system"` (case-insensitive) or known alias → canonical; unknown/blank → `"system"` |
| `ActiveSourceName` | string | `"Esri 世界影像"` | recomputed at end from active layer's source, else active source; renamed when matching default source is renamed |
| `ActiveLayerId` | string | `""` | recomputed at end: active layer's `Id` (or `""`) |
| `MapMaxZoom` | int | `22` | clamp `0...22` (`GeoConverter.MinZoom/MaxZoom`) |
| `ExperimentalSmoothZoom` | bool | `false` | none |
| `TilePerformanceMode` | enum int | `Responsive` (`1`) | undefined value → `Responsive` |
| `TileCacheMaxAgeDays` | int | `30` | clamp `1...3650` (constants on `AppSettings`) |
| `DefaultImportProjectionId` | string | `"epsg:4326"` | `ProjectionService.NormalizeProjectionId`: aliases (`wgs84`, `epsg4326`, `webmercator`, `epsg3857/900913/102100`, `utm33n`, `epsg25833`, `custom`) → IDs; unknown/blank → `epsg:4326` |
| `CustomImportProjectionWkt` | string | `""` | `Trim()`; null → `""` |
| `DisplayAlignmentProjectionId` | string | `"epsg:4326"` | same projection normalization |
| `CustomDisplayAlignmentProjectionWkt` | string | `""` | `Trim()`; null → `""` |
| `DisplayAlignmentOffsetX` / `Y` | double | `0` | non-finite → `0`; no range clamp |
| `GpsDrawLinesBetweenPoints` | bool | `false` | none |
| `GpsLineMinimumDistancePixels` | int | `40` | clamp `0...10_000`; UI requires integer ≥ 0 |
| `GpsDrawLargeGpsPoints` | bool | `false` | none |
| `GpsTrackDrawingWidth` | double | `0` | non-finite → `0`; clamp `0...100`; UI requires double ≥ 0 |
| `GpsTrackColorMode` | enum int | `SingleColor` (`0`) | undefined → `SingleColor` |
| `GpsSpeedProfile` | string | `"Car"` | blank → `"Car"`; UI offers `Car`, `Bicycle`, `Walk`; unknown strings are not rejected by `EnsureDefaults` |
| `GpsHeatmapBlendMode` | enum int | `Normal` (`0`) | undefined → `Normal` |
| `GpsHeatmapOverlayAdjustment` | double | `0` | non-finite → `0`; clamp `-10...10` |
| `GpsHeatmapUseTargetColor` | bool | `false` | none |
| `ShowThirdPartyIcons` | bool | `true` | none (welcome screen toggles it) |
| `ShowDownloadedArea` | bool | `true` | none |
| `AutosaveEnabled` | bool | `true` | none |
| `AutosaveIntervalSeconds` | int | `300` | clamp `10...86_400`; UI validates range |
| `AutosaveFilesPerLayer` | int | `1` | clamp `1...100`; UI validates range |
| `KeepBackupFileOnSave` | bool | `false` | none |
| `NotifyOnEverySave` | bool | `false` | none |
| `DebugMode` | bool | `false` | none; enables Settings debug/preview buttons |
| `WorkbenchLayout` | object | `{IsRightPanelVisible:true, RightPanelWidth:380}` | null → new object; non-finite width → `380`; clamp `280...640` (`Default/Min/MaxRightPanelWidth`) |
| `TileSources` | array | `TileSourcePreset.CreateDefaults()` (6 entries) | merges defaults (see §1.4) and clamps per-source zooms |
| `ImageLayers` | array | `[]` | if empty, append `MapImageLayer.FromSource(GetActiveSource())`; reconcile each layer; ensure one primary (see §1.5) |
| `PresetToolbarButtons` | array | `[]` | null → `[]`; blank `Id` gets 32-char lowercase GUID (`Guid.NewGuid().ToString("N")`) |

`WorkbenchLayoutSettings`: `IsRightPanelVisible` bool default `true`; `RightPanelWidth` double default `380`, clamp `280...640`.

Important derived rules in `EnsureDefaults`:
- `GetActiveSource()` = first source whose `Name == ActiveSourceName`, else first source, else default[0] (does not mutate); `GetActiveLayer()` = first `IsPrimary`, else `Id == ActiveLayerId`, else last visible, else last; `GetSourceForLayer(layer)` = source matching layer `SourceName`, else source whose `Source` equals layer `Source` (ordinal).
- `EnsureSinglePrimaryLayer` picks: first primary → first `Kind == Data` → layer with `Id == ActiveLayerId` → first layer; sets `IsPrimary` true only for that layer. Thus if no layer is primary, a data layer beats the active-layer ID fallback.
- After reconciliation, `ActiveLayerId` is overwritten with `GetActiveLayer()?.Id ?? ""`, and `ActiveSourceName` with the active layer's matched source name, else `GetActiveSource().Name`. This can change `ActiveSourceName` if the active layer points elsewhere.
- `MapImageLayer.Opacity` is clamped `0...1`; blank layer `Id` gets a GUID; `ReferenceImagePath/PreviewPath` null → `""`; `ReferenceCorners` null → `[]`; for non-Data layers with a matched source, `SourceName`/`Source` are overwritten from the source and blank `Name` becomes the source name.
- `HasAppearanceChanges(baseline, updated)` compares `ThemeId` and `LanguageId` case-insensitively (ordinal) only.
- `Clone()` deep-copies `WorkbenchLayout`, each `TileSourcePreset`, each `MapImageLayer`, `ReferenceCorners`, and each `PresetToolbarButton`; `AccessToken` is copied in memory. Tests mutate a cloned corner and verify isolation; cloning also preserves all settings fields.

**Quirk / hardening:** `EnsureDefaults` dereferences `settings.TileSources` and `settings.ImageLayers` without null guards; `NoTileEtags`/`NoTileMd5s` are also dereferenced. A JSON `"TileSources": null` or `"ImageLayers": null` throws inside `Load`, whose catch returns fresh defaults, silently discarding the whole file. Also, `TileSources` defaults are re-added when absent, so built-in sources cannot be permanently deleted by editing the array (matching-name user source is preserved if URL differs; see below). macOS port should treat null arrays as empty (recommended improvement; note deviation), or at least not lose the file.

### 1.4 `TileSourcePreset` and default sources

Fields: `Name` `""`, `Source` `""`, `MapMaxZoom` `22`, `ImageMaxZoom` `22`, `AccessToken` `""` (**`[JsonIgnore]`**, never written; legacy property ignored on read), `AttributionText` `""`, `AttributionUrl` `""`, `IsVisible` `true`, `IsKnownSource` `false`, `NoTileEtags` `[]`, `NoTileMd5s` `[]`.

`CreateDefaults()` order and exact values:

| Name | Source | Map / Image max zoom | Attribution |
|---|---|---|---|
| `Esri 世界影像` | `tms:https://{switch:services,server}.arcgisonline.com/arcgis/rest/services/World_Imagery/MapServer/tile/{zoom}/{y}/{x}` | 22 / 18 | `Source: Esri World Imagery`; `https://www.esri.com/en-us/legal/terms/full-master-agreement` |
| `Esri 清晰世界影像（测试版）` | `tms:https://clarity.maptiles.arcgis.com/arcgis/rest/services/World_Imagery/MapServer/tile/{zoom}/{y}/{x}` | 22 / 18 | `Source: Esri World Imagery (Clarity)`; same Esri URL |
| `Mapbox 卫星` | `xyz:https://api.mapbox.com/styles/v1/mapbox/satellite-v9/tiles/256/{z}/{x}/{y}?access_token={access_token}` | 22 / 22 | `© Mapbox © OpenStreetMap contributors`; `https://www.mapbox.com/about/maps/` |
| `OpenAerialMap 融合图层，由 Kontur.io 提供` | `xyz:https://tiles.openaerialmap.org/5a9c5d7c6d1a6b0010b81b70/0/{z}/{x}/{y}.png` | 22 / 19 | `© OpenAerialMap contributors`; `https://openaerialmap.org/` |
| `OpenStreetMap（标准）` | `xyz:https://tile.openstreetmap.org/{z}/{x}/{y}.png` | 22 / 19 | `© OpenStreetMap contributors`; `https://www.openstreetmap.org/copyright` |
| `OpenTopoMap` | `xyz:https://{switch:a,b,c}.tile.opentopomap.org/{z}/{x}/{y}.png` | 22 / 17 | Map data/SRTM/OpenTopoMap CC-BY-SA text; `https://opentopomap.org/about` |

All defaults: `IsVisible=true`, `IsKnownSource=true`, empty token, empty no-tile lists except first two, which have `NoTileEtags = ["\"vvvvvvvvvvvvf\""]` (the string contains literal double quotes) and `NoTileMd5s = ["f27d9de7f80c13501f470595e327aa6d"]`. No Bing default exists (test asserts no `bing:`/`virtualearth.net`).

Default-merge algorithm in `EnsureDefaults` (iterate defaults in order):
1. Find existing by `SourcesMatch(existing.Source, preset.Source)`, where `NormalizeSourceForDefaultMatch` trims and strips the prefix before `://` (so `tms:https://...`, `xyz:https://...`, `https://...` compare equal). If none, find existing by exact `Name == preset.Name`.
2. If none, append the preset.
3. Otherwise capture `oldName`/`oldSource`. `isLegacyKnownSource` = old source has an embedded max-zoom prefix (`[` and `]` before `://`, e.g. `tms[19]:`) **and** matches preset source. If source matched the preset or is a legacy known source, overwrite `Name`, `Source`, `AttributionText`, `AttributionUrl` from the default. (If only the name matched, e.g. user edited the URL, keep the user's Name/Source/Attribution.)
4. If `ActiveSourceName == oldName`, update it to the new `existing.Name`.
5. `existing.IsKnownSource |= preset.IsKnownSource`; `existing.MapMaxZoom = max(existing, preset)`.
6. Set `existing.ImageMaxZoom = preset.ImageMaxZoom` when legacy-known, or when `(old source has embedded max-zoom prefix || existing.ImageMaxZoom == 22)` and `preset.ImageMaxZoom != 22`. Thus a user left at 22 is upgraded to 18/19/17; a custom 21 stays.
7. If existing `NoTileEtags`/`NoTileMd5s` are empty, copy the default list.
8. For every source after defaults merging, clamp `MapMaxZoom` and `ImageMaxZoom` to `0...22`.

Legacy name migration is tested: an old source named `Esri World Imagery` with `tms[19]:...` becomes `Esri 世界影像`, `MapMaxZoom=22`, `ImageMaxZoom=18`, `IsKnownSource=true`, attribution filled, and active name follows. A legacy Bing source/layer is left untouched. `TileSourcePreset` serialization never contains `AccessToken` (case-insensitive), while `Clone()` retains it.

### 1.5 `MapImageLayer`, factories, ordering

Fields: `Id` string (new 32-char lowercase GUID `"N"`), `Name` `""`, `SourceName` `""`, `Source` `""`, `IsVisible` `true`, `IsPrimary` `false`, `Kind` `Raster`, `Opacity` `1.0` (clamp 0...1), `HasTransparency` `false`, `DataPath` `""`, `ReferenceImagePath` `""`, `ReferencePreviewPath` `""`, `ReferenceCorners` `[]` (list of `{Longitude, Latitude}`). Computed `[JsonIgnore]`: `IsReferenceImage` (both paths non-whitespace), `VisibilityLabel`, `KindLabel`.

Factories: `FromSource(TileSourcePreset)` → name/sourceName/source from source, visible, Raster, opacity 1; `FromDataFile(path)` → name `Path.GetFileName(path)`, `IsPrimary=true`, `Kind=Data`, `DataPath=path`; `FromReferenceImage(source, preview, corners)` → name file name, visible, Raster, opacity `0.65`, `HasTransparency=true`, both paths, corners.

Order helpers:
- `MoveImageLayer(settings, layer, insertIndex)`: locate by reference or `Id`; clamp insert index `0...Count`; if moving down (`insert > old`) decrement insert; if unchanged return `false`; remove old and insert at clamped index. Test: `[a,b,c,d]` move `a` to index 3 → `[b,c,a,d]`; move `d` to 1 → `[a,d,b,c]`; moving `b` to 2 → unchanged/false.
- `RotateRasterLayerOrder(settings)`: collect indices of `Kind == Raster` in place; if fewer than 2 return `false`; move first raster layer to the end of raster slots while non-raster layers keep their positions. Test `[a,data,b,c]` → `[b,data,c,a]`; one raster → false.

### 1.6 Load, save, migration, token sanitization

`Load()` (`AppSettingsService` static, synchronous):
1. Resolve read path: current `settings.json` if it exists or legacy is absent; else legacy.
2. Missing file → `new AppSettings()` (not saved yet; `MainWindow`, `StartupDiagnosticsService`, and the settings dialog call `EnsureDefaults`).
3. Read text; `ContainsPersistedAccessToken(json)` scans the entire JSON tree for any property named `AccessToken` case-insensitively (before deserializing).
4. `Deserialize<AppSettings>`; null → new; `EnsureDefaults(settings)`.
5. If a token was present, `TryRemovePersistedAccessTokens(settingsPath, json)` rewrites that file with matching properties removed (using `JsonNode`, preserving unknown fields, indented).
6. If token was present **or** the read path differed from `AppPaths.SettingsFile` (case-insensitive), call `Save(settings)` to write the normalized/current file.
7. Any exception is caught, `Logger.Error("Failed to load settings", ex)`, and returns `new AppSettings()`. Corrupt files are not overwritten by `Load` itself.

`Save(settings)` / `Save(settings, out error)`: serialize with `WriteIndented=true` and `AtomicFile.WriteAllText(AppPaths.SettingsFile, ...)`; on error log `"Failed to save settings"`, set `error`, return false. `AtomicFile`: create destination directory; write a temp file `.<filename>.<guid:N>.tmp` in the same directory; `File.Move(temp, fullPath, overwrite: true)`; delete temp in `finally`. UTF-8 **without BOM**. `window_state.json` uses the same atomic writer.

Legacy migration:
- `settings.json`: legacy base-directory file is read when current is absent; successful load triggers save to current path (and legacy token cleanup if needed).
- `window_state.json`: legacy is read when current absent; no rewrite until window closes (then current is written).
- `layers.json` is outside this scope; AppPaths defines its legacy path.
- `presets.xml` is read from current `DataDirectory` only; no legacy fallback.
- No Windows-to-macOS path import is defined; if migration is desired, copy `settings.json`/`window_state.json` into the new app-support directory before first launch. Do not write into the app bundle.

Security: tile-source `AccessToken` is deliberately non-persistent in settings. If macOS needs persistence, use Keychain rather than adding a JSON field (matching source behavior means tokens must be re-entered after restart); `Logger` redacts `access_token`, `token`, `key`, `api_key`, `subscription-key` query values, JSON keys `accessToken/access_token/token/apiKey/api_key/subscription-key`, and `Authorization`/`x-api-key` header values to `***`.

### 1.7 `AppSettingsSaveController` and actual save triggers (no debounce)

`AppSettingsSaveController.Save(settings, owner)` calls `AppSettingsService.Save(settings, out error)`; on failure it shows a modal error (`PersistenceErrorPresenter`): message `LocalizationService.Format("Common.SaveFailed", error?.Message ?? GetString("Common.UnknownError"))`, title `Common.Error`, OK button, error icon; returns false. **There is no debounce, throttle, timer, or background writer in this class.** The only timers in this area belong to autosave/render/notifications, not settings.

Call sites to preserve:
- `MainWindow` constructor: loads settings, `EnsureDefaults`, applies layout/tile cache/display transform/window state.
- Settings dialog (`SettingsWindow`, §1.9): edits a clone; on OK returns a clone; pins/unpins toolbar buttons and closing the main window call save directly.
- `MainWindow` closing: first confirm discard (if canceled, no settings save by that handler), then update `WorkbenchLayout.RightPanelWidth` (from actual column width) / `IsRightPanelVisible`, then `AppSettingsService.Save(_settings)`.
- `WelcomeWindow` closing: writes `ShowThirdPartyIcons` and saves via `Save(settings, out error)`; on failure shows the same presenter.
- If a macOS implementation adds coalescing (recommended for sliders/live changes), implement a serial main-queue writer with e.g. 250 ms coalescing and flush on `applicationWillTerminate`; this is a product choice, not source parity.

### 1.8 `SettingsFieldParser` (`Services/SettingsFieldParser.cs`)

| Function | Behavior |
|---|---|
| `TryParseZoom(text, out zoom)` | trim; `int.TryParse` (current culture); clamp `0...22` and return true if parsed; invalid → `zoom=22`, false. |
| `TryParseDouble(text, out value)` | trim; try current culture with `NumberStyles.Float`, then invariant culture with `NumberStyles.Float`. Test with de-DE accepts `" 1,5 "` → 1.5 and `"2.25"` → 2.25. |
| `TryParseInteger(text, out value)` | trim; try current culture, then invariant, `NumberStyles.Integer`. |
| `TryParseIntegerInRange(text, min, max, out value)` | parse via `TryParseInteger`; if invalid or `< min` or `> max`, set `value = min` and return false. |
| `ParseSignatures(text)` | split on `\r\n`, `\n`, `\r`, `,`, `;`; trim entries; drop empty; preserve order **and duplicates**. Test returns `["first","second","third","fourth","fifth","first"]`. |

The current culture is changed to the resolved UI language by `LocalizationService.ApplyLanguage`; mimic that for decimal parsing if exact behavior matters. On macOS implement locale-aware decimal parse first (`Locale.current` / selected UI locale), then POSIX/invariant fallback; reject grouping separators and non-finite values where the original would reject them.

### 1.9 Settings dialog and source-safety behavior (context for settings)

`SettingsWindow` sections: `Appearance`, `Data`, `GpsPoints`, `Sources`. It clones settings and calls `EnsureDefaults`; theme/language selection preview live (`ThemeService.ApplyTheme`, `LocalizationService.ApplyLanguage`) and `Back` returns a result containing the previewed appearance IDs; `Save` validates in order: selected source fields → projection fields → tile cache → backup → GPS → theme/language/source list/`MapMaxZoom` → `EnsureDefaults` → clone result. On OK/cancel `MainWindow.ShowSettings`:
- If not accepted and `!HasAppearanceChanges(_settings, result)`, return.
- Otherwise `EnsureDefaults(result)`; save; if save fails, revert theme/language to old values and return; else replace `_settings`, rebuild display transform, apply theme/language, tile-cache config, autosave timer, imagery menu, localize text and redraw.
Thus a canceled dialog whose live preview changed theme/language still persists those appearance changes; other settings are discarded.

Validation/error keys: blank source name `Settings.SourceNameRequired`; duplicate name `Settings.SourceNameDuplicate`; blank URL `Settings.SourceUrlRequired`; zoom invalid `Settings.ZoomRangeRequired` (with 0, 22); cache `Settings.TileCacheDaysRange` (1, 3650); autosave `Settings.AutosaveIntervalRange` (10, 86400), `Settings.AutosaveFilesPerLayerRange` (1, 100); display offsets nonnumeric `Settings.DisplayAlignmentOffsetRequired`; GPS integer/double/nonnegative `Settings.GpsLineMinimumDistanceRequired`, `Settings.GpsTrackDrawingWidthRequired`, `Settings.GpsNonNegativeRequired`; projection custom WKT and display transform validated by `ProjectionService`/`MapDisplayTransform` with their own messages; keep at least one source `Settings.KeepOneSource`. Warning kinds and detection rules:

| Warning kind | Detection (combined name+URL text, or URL host) |
|---|---|
| Google | `google`, `谷歌`; hosts containing `google`, `googleapis`, `gstatic` |
| Amap | `amap`, `高德`, `autonavi`, `gaode`; hosts `amap`, `autonavi` |
| Baidu | `baidu`, `百度`, `bdimg`; hosts `baidu`, `bdimg` |
| Gcj02 | `tencent maps`, `qq maps`, `soso maps`, `sogou`, `go2map`, `qihu`, `qihoo`, `360地图`, `腾讯`, `搜狗`, `搜搜地图`; hosts `qq.com`, `gtimg.com`, `soso.com`, `sogou.com`, `go2map.com`, `map.so.com`, `qihucdn.com`, `qhimg.com` |
| Proprietary | `apple maps`, `apple mapkit`, `苹果地图`, `here maps`, `heremaps`, `tomtom`, `yandex maps`, `yandex map`; hosts `maps.apple.com`, `apple-mapkit.com`, `here.com`, `hereapi.com`, `tomtom.com`, `tomtom.com.cn`, `yandex.ru`, `yandex.net`, `yandex.com` |

Messages use keys `Settings.SourceSafetyGoogle/Amap/Baidu/Gcj02/Proprietary`; warning title `Common.Warning`. `SaveCurrentSourceFields` (called when switching sources, adding/removing a source, and on Save) shows the warning when the warning kind changed from the loaded kind; initial load does not show it.

Settings debug controls (only visible when `DebugMode` is on): send rest reminder, send New Year notification, preview Welcome (with `persistSettings=false`), preview Christmas screen, preview Chinese New Year screen. Language combo in settings uses localized `Language.System`, `Language.English`, `Language.SimplifiedChinese`, `Language.TraditionalChinese`, `Language.Japanese`, `Language.German`, `Language.Russian` for the first seven options and hardcoded native names for `uk`, `be`, `ce`, `sr`.

### 1.10 Logger (`Services/Logger.cs`)

- Files: `tile_requests.log` for `Log/Info/Error`, `startup.log` for `Startup`; both under `DataDirectory`. Lines: `[yyyy-MM-dd HH:mm:ss] ...` local time.
- `Log(url, status)`: status + request origin (`Uri.GetLeftPart(UriPartial.Authority)`, i.e. scheme/host/port only; invalid URL → redacted text); never logs path/query/token. `Info`: `INFO: message`; `Error`: `ERROR: message` + ` | TypeName: message` when exception; `Startup`: plain message.
- Redaction regexes: query keys `access_token|token|key|api_key|subscription-key`, JSON keys `accessToken|access_token|token|apiKey|api_key|subscription-key`, header names `authorization|x-api-key` (optional `Bearer`), each value replaced with `***`. Empty input unchanged.
- Thread-safe with a lock; creates parent directory; write failures swallowed; also writes `Debug.WriteLine`. Use a serial queue or lock in Swift and swallow I/O errors.

---

## 2. Presets, icons, toolbar, autocomplete

### 2.1 Data model (`Models/TagPreset.cs`)

- `TagPresetGeometry` flags: `None=0`, `Point=1`, `Line=2`, `Area=4`, `Any=Point|Line|Area`. Mapping from `MapGeometryType`: Point→Point, LineString→Line, Polygon→Area; `SupportsGeometry` returns `(preset.Geometries & flag) != 0`.
- `TagPresetChoice(Value, Label)`.
- `TagPresetField(Key, Label, Kind, Importance = Optional, Choices = null)`.
- `TagPreset(Id, Name, Category, Geometries, Tags, Fields, SearchTerms, Icon = null, NameContext = null)` with computed `DisplayName` = `PresetNameLocalizer.GetName(Name, NameContext)`.
- `TagPresetGroup(Key, Name, Icon, Groups, Items, NameContext = null)` with computed `DisplayName`.
- `PresetToolbarButton` mutable: `Id` (GUID `"N"` default), `PresetId?`, `GroupKey?`, `Label=""`, `Icon?`; `Clone()` copies all.

### 2.2 Built-in catalog (`Services/TagPresetCatalog.cs`)

20 static presets, read-only, IDs unique, all categories except `Custom`. Field helpers: `Name()` = `Required("name","Name")`; `Required` actually creates `Text` + **`Recommended`** importance (the helper name is misleading); `Field` defaults `Optional`; `Choice` is `Optional`; `Checkbox` is `Optional`. Recommended fields are displayed with ` *` in the apply dialog, not required at apply time.

| ID | Category | Geometry | Fixed tags | Fields (default Optional unless `*`) | Search extras |
|---|---|---|---|---|---|
| `road.residential` | Road | Line | `highway=residential` | `name*`; `maxspeed` Number; `lanes` Number; `ref` Text; `bridge`, `tunnel`, `ford`, `embankment`, `cutting` Checkbox; `layer` Choice (`5,4,3,2,1,-1,-2,-3,-4,-5`); `surface` Choice | street, highway |
| `road.service` | Road | Line | `highway=service` | `name*`; `access` Choice; `surface` Choice | driveway, alley |
| `path.footway` | Path | Line | `highway=footway` | `name*`; `surface` Choice; `access` Choice | walk, sidewalk |
| `path.cycleway` | Path | Line | `highway=cycleway` | `name*`; `surface` Choice; `foot` Choice (label “Pedestrian access”) | bicycle, bike |
| `building.generic` | Building | Area | `building=yes` | `name*`; `building:levels` Number; `height` Number | structure |
| `building.house` | Building | Area | `building=house` | `name*`; `building:levels` Number; `addr:housenumber` Text | home, residential |
| `address` | Address | Point\|Area | none | `addr:housenumber*`; `addr:street*`; `addr:city` Text; `addr:postcode` Text | postal, house number |
| `place.locality` | Place | Point\|Area | `place=locality` | `name*`; `population` Number | named place |
| `place.village` | Place | Point\|Area | `place=village` | `name*`; `population` Number | settlement |
| `amenity.restaurant` | Amenity | Point\|Area | `amenity=restaurant` | `name*`; `cuisine` Text; `takeaway` Checkbox | food, dining |
| `amenity.school` | Amenity | Point\|Area | `amenity=school` | `name*`; `operator` Text; `website` Text | education |
| `amenity.parking` | Amenity | Point\|Area | `amenity=parking` | `name*`; `access` Choice; `capacity` Number | car park |
| `shop.supermarket` | Shop | Point\|Area | `shop=supermarket` | `name*`; `brand` Text; `opening_hours` Text | grocery, store |
| `shop.convenience` | Shop | Point\|Area | `shop=convenience` | `name*`; `brand` Text; `opening_hours` Text | grocery, minimart |
| `landuse.residential` | LandUse | Area | `landuse=residential` | `name*` | housing, neighbourhood |
| `landuse.forest` | LandUse | Area | `landuse=forest` | `name*`; `leaf_type` Text | forestry, woodland |
| `natural.wood` | Natural | Point\|Area | `natural=wood` | `name*`; `leaf_type` Text | forest, trees |
| `natural.water` | Natural | Area | `natural=water` | `name*`; `water` Text | lake, pond, reservoir |
| `public_transport.platform` | PublicTransport | Point\|Line\|Area | `public_transport=platform` | `name*`; `ref` Text; `shelter` Checkbox | bus stop, railway, transit |
| `public_transport.stop_position` | PublicTransport | Point | `public_transport=stop_position` | `name*`; `ref` Text | bus, tram, train, transit |

Choice sets: `Access` = `yes` Allowed, `no` Prohibited, `private` Private, `permissive` Permissive. `Surface` = `asphalt` Asphalt, `concrete` Concrete, `paved` Paved, `gravel` Gravel, `dirt` Dirt, `ground` Ground. Search terms are matched by `TagPresetCatalog.Search`.

Search semantics (`Search(source, query, geometry?)`):
- Split query on whitespace (trim/remove empty); **all** terms must match; each term matches case-insensitively as substring of: preset ID, name, `Category.ToString()`, any search term, any tag key/value or `key=value`, any field key/label.
- Optional geometry filters by `SupportsGeometry`; order by `Category` enum then `Name` (`OrdinalIgnoreCase`); returns a new list. Empty query matches all. Tests: `"GROCERY"` finds `shop.supermarket`; `"highway=residential"` finds `road.residential`; `"opening hours"` finds `shop.convenience`; `"public transport"` with Polygon finds only `public_transport.platform`.

### 2.3 JOSM preset XML parser (`Services/TagPresetXmlParser.cs`)

Parsed schema (JOSM tagging-preset 1.0; namespace is ignored, only local names are compared). There is no `<preset>` element in this parser: the root is `<presets>`, presets are `<item>`, and `<preset_link preset_name=...>` is skipped (see below).

```xml
<presets xmlns="http://josm.openstreetmap.de/tagging-preset-1.0">
  <chunk id="base_tags"><key key="source" value="survey" /></chunk>
  <group name="Highways" icon="..." name_context="...">
    <group name="Streets">
      <item name="Motorway" icon="..." type="way" name_context="...">
        <reference ref="base_tags" />
        <key key="highway" value="motorway" />
        <combo key="surface" text="Surface" values="asphalt,concrete" />
        <optional><text key="ref" text="Reference" /></optional>
      </item>
    </group>
  </group>
</presets>
```

Algorithm / facts:
- Root children: collect `<chunk id="...">` into a map (drop empty id); then process root `<group>` and `<item>` in document order. Top-level `<item>` presets are added to `Presets` but **not** to `RootGroups`; top-level groups are `RootGroups`.
- Group: `Name` default `"Group"`; key = `name` at root, else `parentKey/name`; attrs `icon`, `name_context`; children come from effective children; only `<group>`/`<item>` are processed; every group is retained even if empty; items are added to both group `Items` and flattened `Presets` in document order.
- Item: `Name` default `"Untitled preset"`; attrs `icon`, `name_context`, `type` (ignore `preset_name_label`, `match_expression`); effective children:
  - `<key key=... value=...>` or `<tag key=... value=...>` (fallback attr names `k`, `v`): fixed tag, requires both; `TryAdd` means first duplicate key wins.
  - Valid field elements have a `key` attr (see below); label = `text` attr else `title` else `description` else key.
  - ID = `"xml:" + (groupPath empty ? name : groupPath + "/" + name)`; duplicate IDs within one parse get `#2`, `#3`, ... appended (global `HashSet` in parse context). Tests expect `xml:Highways/Streets/Residential` and duplicate `#2`.
- `GetEffectiveChildren` expansion (recursive, per call shared `visited` set):
  - `<reference ref="id">`: if chunk exists and not visited in this traversal, inline its effective children; a chunk is expanded at most once per traversal (prevents cycles/duplicate refs).
  - `<optional>`, `<checkgroup>`, `<conditional>`, `<set>`: recurse into children (wrapper attrs/text ignored).
  - skip entirely: `<space>`, `<separator>`, `<link>`, `<label>`, `<preset_link>`, `<role>`, `<comment>`, `<deprecated>`.
  - `<roles>` is **not** in the skip list; it is yielded to `ParseField`, has no `key` attr, so it is dropped (its `<role>` children are never visited). Tests/no requirement cover roles; `role`s are not modeled.
  - any other element is yielded.
- Field parsing for yielded elements with `key` attr:
  - `combo`, `multiselect`, `multi_select` → `Kind=Choice`, `Importance=Optional`.
    - If any `<list_entry value=...>` children exist: value required; label = `display_value` ?? `short_description` ?? value; icons/regions ignored.
    - Else parse `values` attr: delimiter = non-empty `delimiter` attr, else `,` for `combo`, else `;` for multiselect; split with trim + remove empty. If `display_values` splits to the same count as values, use those labels; else label = value.
    - Ignored attrs include `values_context`, `values_sort`, `values_searchable`, `values_no_i18n`, `values_from`, `default`, `match`, `length`, `rows`, `text_context`.
  - `check`, `checkbox` → `Kind=Checkbox`; attrs `value_on`, `disable_off`, `default`, `icon`, `match`, `text_context`, `regions` ignored.
  - everything else with `key` (including `text`, `textarea`, etc.) → `Kind=Number` if `IsNumericKey(key)` else `Text`. `IsNumericKey`: key contains `"max"` or `":lanes"` case-insensitively, **or** key is exactly one of `lanes`, `capacity`, `levels`, `height`, `width`, `length`, `population`, `ele`. Note `building:levels` is **Text** in XML parsing (not equal to `levels`, no `max`); built-in catalog declares it Number separately.
  - Fields are kept in encounter order; duplicates are allowed.
- Geometry from `type` attr (comma-split, trim, case-sensitive switch):
  - `node` → `Point`; `way` → `Line`; `closedway` → `Line|Area`; `area` or `multipolygon` → `Area`; missing/blank `type` → `Any`; unknown tokens ignored. `relation` is **not mapped at all** (a `type="relation"` item gets `None`); combined types OR flags (`node,way,area` → Any). Tested: node, way, closedway, area, multipolygon, node+way+area, null. Bundled tokens include `relation` (95 items), so those items can never satisfy `SupportsGeometry` unless combined with other tokens.
- Category (`Categorize(tags, groupPath)`), scanning fixed tags in insertion order:
  - key starts with `addr` → `Address`; `highway` → `Path` if value is `footway|cycleway|path|steps|bridleway|track|pedestrian`, else `Road`; `building` → `Building`; `place` → `Place`; `amenity` → `Amenity`; `shop` → `Shop`; `landuse` → `LandUse`; `natural` → `Natural`; `public_transport|railway|aerialway|aeroway|waterway|route` → `PublicTransport`.
  - Otherwise group-path substring heuristics (case-insensitive): `Address`; `Build`/`House`; `Foot`/`Path`/`Bicycl`/`Pedestrian`; `Highway`/`Street`/`Road`; `Transport`/`Rail`/`Aerial`/`Airport`; `Shop`/`Store`; `Amenit`/`Facilit`; `Land`; `Natural`/`Water`/`Forest`/`Wood`/`Coast`; `Place`/`City`/`Town`/`Village`; else `Custom`.
- Search terms (`BuildSearchTerms`): name, for each tag `key`, `key=value`, `value`, for each field `key`, `label` (unsorted, duplicates possible).
- `Parse(string)` / `Parse(Stream)` / `Parse(XDocument)` throw on malformed XML; callers handle.

Bundled `Assets/defaultpresets.xml` statistics (from the actual file): root `presets`; 12 top-level groups; 73 groups total; 913 items (all inside groups); 122 chunks; 1,546 `reference` elements; 1,016 `space`; 972 `key`; 914 `link`; 769 `text`; 760 `combo`; 528 `check`; 279 `list_entry`; 275 `optional`; 213 `preset_link`; 156 `role`; 113 `label`; 97 `separator`; 58 `checkgroup`; 39 `roles`; 26 `multiselect`; 3 `name_context` groups; 55 `name_context` items. Item `type` tokens: `node` 684, `closedway` 661, `multipolygon` 555, `way` 176, `relation` 95. Root group item/subgroup counts: Highways 110/6, Water 38/2, Transport 89/8, Facilities 159/13, Sports 72/6, Man Made 148/11, Shops 117/8, Offices 23/0, Craft 25/0, Geography 92/5, Annotation 9/0, Relations 31/2. Parser test expects 12 root groups, >900 presets, and `FindPreset("xml:Highways/Streets/Motorway")` with `highway=motorway`, geometry `Line`.

**Quirks to know:** role/role-membership data, labels, separators, wiki links, preset links, default values, value contexts, match rules, and non-field attributes are all discarded; `relation` geometry is dropped; user `presets.xml` replaces the bundled file wholesale rather than merging; duplicate IDs across separate parses are not deduplicated. Preserve these semantics unless product explicitly extends the schema.

### 2.4 Preset sources and service (`Services/PresetSource.cs`)

- `ITagPresetSource`: `Id`, `Name`, `RootGroups`, `Presets`, `FindPreset(string id)`, `FindGroup(string key)`.
- `BuiltInPresetSource.Instance`: `Id="builtin"`, `Name="Built-in"`, presets = `TagPresetCatalog.All`, single root group `Key="builtin"`, `Name="Built-in"`, `Items=All`, no child groups; lookups by exact ID/key.
- `XmlTagPresetSource`: `Id="xml"`, `Name="JOSM XML presets"`, holds `TagPresetSet(RootGroups, Presets)`. `CreateBundled()` reads embedded resource `WPF_OpenStreetmap_Editor.Assets.defaultpresets.xml`; if `AppPaths.DataDirectory/presets.xml` exists, reads and uses that XML instead (if reading the user file throws, logs `"Failed to read user preset file"` and falls back to bundled; malformed user XML parse errors are not caught here and propagate). `FromXml(xml)` for tests. Dictionaries: preset ID → preset (`ToDictionary`; duplicates impossible after parser), group key → group (first key wins, recursive `TryAdd`).
- `PresetService`: default singleton `new PresetService([BuiltInPresetSource.Instance, XmlTagPresetSource.CreateBundled()])`. `Sources`, `RootGroups` (concatenated), `Presets` (concatenated in source order; `DistinctBy(Id)` only for lookup dictionary, so duplicate IDs can remain in the list). `FindPreset(id)`/`FindGroup(key)` exact ordinal, null-safe. `FlattenItems(group)` = group `Items` first, then recursively each child group's flattened items (pre-order). `CollectGroups` first key wins.

### 2.5 Preset name localization (`Services/PresetNameLocalizer.cs`)

- Embedded resources: `WPF_OpenStreetmap_Editor.Assets.PresetNames.{lang}.xml` for `de`, `ja`, `ru`, `zh-Hans`, `zh-Hant` only; English returns the raw name (no file). Partial UI languages (`uk`, `be`, `ce`, `sr`) have no preset translation files → English names.
- XML shape: root `<PresetNames lang="de">`; children `<Entry Name="..." Context="..." Value="..." />`; files have UTF-8 BOM. All 5 files have **966 entries**, 57 with non-empty `Context`; `Context=""` for plain names. Root `lang` is not validated. `Parse` uses `TryAdd` on key `Name + U+001F + (Context ?? "")` (first wins); requires `Name` and `Value`, skips others.
- `GetNameForLanguage(languageId, name, context)`: null/whitespace name → name or `""`; empty/`"en"` (case-insensitive) → raw name; load/cache entries for language (cache per language, lock-protected; missing file or `IOException`/`XmlException` → empty); lookup `(name, context)` pair; missing → raw name. `GetName(name, context)` uses `LocalizationService.Instance.ResolvedLanguageId`; `GetName(TagPreset)` / `GetName(TagPresetGroup)` use entity name + `NameContext`.
- `ClearCache()` internal for tests. Tests: de `Motorway→Autobahn`, `Highways→Straßen`; ru `Motorway→Автомагистраль`; ja `Pedestrian Crossing→横断歩道`; de `Island` plain→`Insel`, context `traffic_calming`→`Verkehrsinsel`; missing names fall back; en/empty language return raw; null name returns `""`; parser exposes item and group `name_context` and `DisplayName` equals raw English name (because test UI resolved language is likely en; explicit `GetNameForLanguage("de", ...)` returns translation).

### 2.6 Preset icon catalog (`Services/PresetIconCatalog.cs`)

No image assets are resolved; `Resolve(icon, name)` returns a **Lucide icon-kind string** (from MahApps `PackIconLucideKind`) or `null`. On macOS bundle/map those names to template PDF/PNG assets or draw them (SF Symbols are not available on 10.13). Hint = `"\(icon) \(name)"` lowercased with `_` and `-` replaced by spaces. Keyword matching is word/phrase-bounded (boundary = start/end or adjacent char not letter/digit), case-insensitive, in this **exact order**:

| Order | Keywords (any match) | Result kind |
|---|---|---|
| 1 | ferry, ship, boat, harbour, harbor, boatyard, maritime | `Ship` |
| 2 | soccer, football, basketball, tennis, volleyball, sport, sports, stadium, pitch | `Trophy` |
| 3 | wind turbine, windmill, windpump | `Wind` |
| 4 | lighthouse | `Lamp` |
| 5 | water tower | `TowerControl` |
| 6 | man made, factory, works, industrial, chimney, crane, silo, kiln | `Factory` |
| 7 | power, electricity, generator, transformer | `Zap` |
| 8 | emergency, fire station, ambulance, hydrant | `Siren` |
| 9 | medical, hospital, clinic, doctor, dentist, pharmacy | `HeartPulse` |
| 10 | recycling, waste, rubbish, sanitary dump | `Recycle` |
| 11 | drinking water, fountain, spring | `Droplets` |
| 12 | information, tourist info, guidepost | `Info` |
| 13 | viewpoint, lookout | `Binoculars` |
| 14 | camp site, camp pitch, tent, shelter | `TentTree` |
| 15 | bench, picnic table | `Armchair` |
| 16 | playground, leisure, recreation, attraction, golf, climbing | `Play` |
| 17 | motorway, trunk, primary, secondary, tertiary, unclassified, highway, road, street | `Route` |
| 18 | cycleway, bicycle, bike | `Bike` |
| 19 | footway, footpath, path, steps, pedestrian, bridleway, trail, hiking | `Footprints` |
| 20 | building, house, residential, apartment | `Building2` |
| 21 | addr, address, postal, housenumber | `Mail` |
| 22 | place, village, town, city, locality, hamlet, suburb | `MapPin` |
| 23 | water, river, lake, stream, harbour, wetland, dam, canal | `Waves` |
| 24 | forest, wood, tree, natural, park, garden, grass | `TreePine` |
| 25 | shop, store, supermarket, market, mall | `ShoppingBag` |
| 26 | restaurant, cafe, food, fast food, bar, pub, bakery | `Utensils` |
| 27 | school, kindergarten, university, college, library | `GraduationCap` |
| 28 | parking, garage | `SquareParking` |
| 29 | railway, station, train, tram, subway, aerialway | `TrainFront` |
| 30 | bus, taxi, ferry, transport, platform | `BusFront` |
| 31 | religion, church, mosque, temple, worship, cemetery | `Church` |
| 32 | office, administration, government | `Building` |
| 33 | craft, workshop, carpenter, blacksmith | `Hammer` |
| 34 | landuse, land use, field, farm, meadow, orchard | `Sprout` |
| 35 | amenity, facility | `CircleDot` |
| fallback | — | `"Tags"` if `name` is non-null and non-empty, else `null` |

Rendering sites/test expectations:
- Main toolbar button: 34×34 button, 2 px margin; icon 18×18 PackIconLucide with no explicit foreground (inherits the button/theme text brush); if resolve fails, first 3 characters of the display label at font size 11; button tooltip from `PresetToolbar.*`.
- Toolbar setup tree: 15×15 icon, `Theme.MutedTextBrush` foreground, 6 px right margin; labels use localized `DisplayName`.
- Tests resolve soccer/stadium→Trophy, works→Factory, windmill→Wind, lighthouse→Lamp, water_tower→TowerControl, playground→Play, fire_station→Siren, power→Zap, way_primary→Route, ferry→Ship, rail→TrainFront, and verify every result parses as `PackIconLucideKind`. Note `ferry` appears in rule 1 and rule 30 (rule 1 wins).

### 2.7 Applying presets to features (`TagPresetApplicationService`, `PresetApplyWindow`, MainWindow)

Flow (`MainWindow.ApplyPresetToSelection`):
1. No selected features → info dialog `Main.Presets.SelectFeatureFirst`, title `Main.Presets.MismatchTitle`.
2. `targets = selected features where SupportsGeometry(preset, feature.GeometryType)`. If none → warning with `Main.Presets.MismatchMessage` (preset display name, preset geometry words from `Main.Presets.GeometryPoint/Line/Area/None`, selection geometry groups like `points (2)`), title `Main.Presets.MismatchTitle`.
3. Open `PresetApplyWindow(preset, targets)`; cancel aborts. Only matching targets receive tags; mismatched selected features are silently skipped.
4. On apply: `BuildTagPatch(preset, dialog.FieldValues)`; execute `PatchFeaturesAttributesCommand(targets, patch)` through the undo stack; refresh list/vector layer/UI.

`BuildTagPatch` (merge rules):
- Start with copy of `preset.Tags` (fixed tags, string values).
- For each field in `preset.Fields` **in order**: if `fieldValues` contains key and value is non-null, trim it; if non-empty, `patch[key] = normalized` (overrides a fixed tag with same key). Blank/whitespace or null values are skipped, so a fixed tag is not removed and an existing feature tag is left untouched.
- Fields not declared in `preset.Fields` are ignored even if present in the input dictionary. Explicit `"no"` is preserved (test: unchecked structure field `"no"` survives).
- The resulting patch is a shared set-command: all targets get the same keys; keys absent from patch remain on each feature; no conflicting tags are removed (e.g. applying Building to a feature already tagged `highway=residential` leaves `highway` intact). Preset application itself can only set/overwrite keys, never remove them (removal happens via the tag editor or a blank value in `TagEditorModel`); a field left blank leaves existing values untouched. There is **no auto-tagging/inference from geometry** in preset application; geometry is only a compatibility filter. (Outside this scope, the Building drawing tool creates polygons with `building=yes`; no other geometry-to-tag automation exists in the inspected code.)

`PresetApplyWindow` details:
- Shows `preset.DisplayName`; fixed tags line uses `PresetFields.FixedTagsFormat` (`"Fixed tags: {0}"`) joining `key=value` with three spaces; hidden if no fixed tags. Fields in preset order; if any `Recommended`, append hint `PresetFields.RecommendedHint` (`"* Recommended fields are optional but useful."`).
- Field label: localized mapping for known keys (case-insensitive): `name`, `maxspeed`, `lanes`, `lanes:forward`, `lanes:backward`, `ref`, `bridge`, `tunnel`, `ford`, `embankment`, `cutting`, `layer`, `surface`, `access`, `oneway`, `width`, `height`, `building:levels` → `PresetFields.Field.*`; if that resource is missing/equals key, use `field.Label`. Recommended fields get `" *"` suffix. Checkbox label is the checkbox content (label column hidden).
- Initial values: collect each target's value for field key (`null` if absent). If all equal and that value is non-whitespace, use it; if all equal `null` (all absent) and preset has a fixed tag for that key, use the fixed value; otherwise `null`.
- Editors: `Choice` = editable ComboBox with blank item first then each `TagPresetChoice` (DisplayMemberPath Label, SelectedValuePath Value), initial selects matching value or sets text; `Checkbox` = three-state CheckBox (`null` = untouched, else checked when initial is not negative); default = TextBox.
- Checkbox output: `null` if indeterminate; if initial `Tag` is a string and `IsNegativeValue(initial) == !isChecked` (negative values: trimmed lowercase `no`, `false`, `0`), return the **original** initial string; else return `"yes"` if checked, `"no"` if unchecked. So toggling `false`→checked→unchecked yields `yes` then `false` if it returns to initial unchecked; untouched stays null.
- Choice output: if selected `TagPresetChoice` and ComboBox text equals its label, return its value (blank value → null); otherwise trimmed text or null if blank. Text output: trimmed, null if blank.
- On Apply, `FieldValues` is set and dialog returns true. `TagEditorModel`/`PatchFeaturesAttributesCommand` details: patch command filters whitespace keys, ignores no-change targets; if no target changes, `Execute` returns false and no undo entry is created; otherwise one undo entry restores every affected feature's complete previous tag map and dirty state. Test coverage: fixed tags + field values, blank/null skipped, explicit `"no"` preserved.

### 2.8 Preset toolbar (`Services/PresetToolbarService.cs`, settings `PresetToolbarButtons`)

Persisted shape: `AppSettings.PresetToolbarButtons`: array of `{ "Id": "...", "PresetId": "...", "GroupKey": "...", "Label": "...", "Icon": "..." }`; nullable fields serialize as `null`. `EnsureDefaults` fills blank `Id`; pinning avoids duplicates by `PresetId` (single) or `GroupKey` (group); labels/icons stored as raw English `preset.Name`/`preset.Icon` or `group.Name`/`group.Icon`. Pinning a single preset saves settings immediately (`_settingsWriter.Save`); toolbar setup dialog edits a clone list and saves on OK. `RemoveUnresolvable` exists in service but is not called automatically in MainWindow; stale entries remain persisted and are skipped by `Resolve`. Tests construct `PresetService` with built-in + XML.

`Resolve(buttons, service)`:
- Iterate buttons in order. If `PresetId` is non-empty: find preset; if missing → skip (even if `GroupKey` is also non-empty); else emit `Single` action: `ButtonId=Id`, `Label` = button.Label if non-whitespace else preset.Name, `Icon` = button.Icon ?? preset.Icon, `Preset`.
- Else if `GroupKey` non-empty: find group; if missing → skip; `items = PresetService.FlattenItems(group)`; if empty → skip; emit `Group` action: label default group.Name, icon default group.Icon, `GroupPresets=items`.
- Group with only child groups containing items resolves; group with zero flattened items is skipped by `Resolve`.
- `RemoveUnresolvable(buttons, service)`: walk backwards; keep if `(non-empty PresetId && FindPreset != null) || (non-empty GroupKey && FindGroup != null)`; otherwise remove. Note inconsistency: a button with a missing `PresetId` but valid `GroupKey` is kept by `RemoveUnresolvable`, yet skipped by `Resolve` (preset branch takes precedence). Tests: built-in single default label; group flattened count 2; skip missing; prune stale; no-change returns false.

Toolbar UI behavior: buttons 34×34 (2 px margin); group button click opens a menu; menu items apply each preset; single preset button click applies preset; single context menu has `PresetToolbar.RemoveFromToolbar`; group context menu header plus all items; tooltips `PresetToolbar.GroupTooltip` (`{0} ({1} presets) — right-click or click to open`) and `PresetToolbar.ItemTooltip` (`Choose fields for {0} and apply it to the selected objects`). Button display label = `action.Preset?.DisplayName ?? action.Group?.DisplayName ?? action.Label`; icon hint uses `action.Label` (raw stored label). Setup window uses lazy tree nodes (children added on expand); pin buttons enabled by selected node type; pinned list display `"DisplayName  [group|item]"`; duplicate group/item pins ignored. `MainWindow.RefreshLocalizedText` rebuilds preset list and toolbar after language change.

### 2.9 Tag autocomplete (`Services/TagAutocompleteService.cs`)

Constructed with `IReadOnlyList<TagPreset>`; `TagEditorPanel` lazily builds it from `PresetService.Instance.Presets` (built-in + bundled XML). Index build:
- For each preset tag `(key,value)`: if value non-whitespace, add value under key.
- For each field: ensure key exists; add all `Choices` values; for `Checkbox`, add `"yes"` and `"no"` (labels ignored).
- Key list sorted ordinal; key set is every key seen in tags/fields.

`SuggestKeys(prefix, documentFeatures, limit=12)`:
- Scan every feature's `Attributes.Keys` into a set (per call; comment says selection changes less often than suggestions).
- `Rank(documentKeys, presetKeys, prefix, limit)`.

`SuggestValues(key, prefix, documentFeatures, limit=12)`:
- Empty key → `[]`. Scan features for `Attributes[key]` into a set; union preset values for key; same `Rank`.

Ranking:
- `limit <= 0` → `[]`; query = `prefix ?? ""`.
- Empty/whitespace candidates skipped. A candidate is included if it starts with query (case-insensitive, tier 0) or contains query (tier 1); otherwise excluded. Empty query means all candidates are tier 0.
- Sort: tier ascending → document candidates before preset-only → `StringComparer.OrdinalIgnoreCase` text → `Ordinal` tie-break; preset candidates already present in document are not duplicated. Take `limit`.
- Tests: keys `"w"` with document `width,maxweight` and presets produce `["width","maxweight","highway","oneway"]` (document prefix before document substring, then preset prefix); empty query with document keys `zzz,highway` and preset keys `building,name,oneway,surface` gives `["highway","zzz","building","name","oneway","surface"]`; `"HIGH"` finds `highway`; limit 2/0; values `"res"` for `highway` → `residential`; surface → `asphalt,gravel`; checkbox → `no,yes`; unknown/empty key → `[]`; duplicate document values dedupe; document value wins over preset; built-in catalog suggests `residential` for `highway`.

### 2.10 Tag editor panel + autocomplete field (`Controls/TagEditorPanel.xaml(.cs)`, `Controls/AutoCompleteTextBox.cs`)

Panel is a JOSM-style persistent tag editor; it **never mutates features**. Every edit produces an `IEditCommand` through `CommandRequested`; the host (`MainWindow`) executes it, refreshes data/UI, and refreshes the panel. `NavigateRequested` asks the host to select/center a relation feature. Public API: `SetSelection(IReadOnlyList<MapFeature> features, MapDocument? document)`, `Refresh()`, `FocusNewTagKey()`.

Layout/behavior:
- Summary line: 0 features → `TagEditor.NoSelection`; 1 feature → if OSM metadata: `TagEditor.Summary.OsmObject` (`"{0} {1}"` with localized primitive Node/Way/Relation and id) + `TagEditor.Summary.Version` (`"v{0}"`); else geometry label (`Point`/`Line`/`Polygon` keys); for non-point add `TagEditor.Summary.Vertices` (`"{0:N0} vertices"`); parts joined `" · "`. Multiple features → `TagEditor.Summary.Features` (`"{0:N0} features"`).
- Row rebuild when features changed or `RowsEqual` false; preserves selected key when not feature change (`_pendingSelectedKey` or current row key); cancels row edit; re-selects matching row. Selection change detection uses `SequenceEqual` on input list.
- DataGrid columns: Key (`2*`, template column; read-only display + AutoCompleteTextBox edit), Value (`3*`; displays `Value`, or italic muted `TagEditor.Different` `"<different>"` when `IsDifferent`), delete button (22×22, transparent, `PackIconLucide Trash2` 13×13, tooltip `TagEditor.RemoveTag`). Single click starts editing; non-editable/button clicks excluded.
- Add row: `NewKeyTextBox` (2*), `NewValueTextBox` (3*), `Common.Add` button; disabled while selection empty. Key autocomplete uses `SuggestKeys(prefix, document features)`; value autocomplete uses `SuggestValues(NewKeyTextBox.Text.Trim(), prefix, document features)`. Enter in key focuses/selects value; Enter in value calls AddTag. AddTag trims key/value; empty key → focus key, no command; empty value → focus value, no command; both non-empty → `CreateSetCommand`, clear both, focus key, raise command.
- Cell edit commit (`CellEditEnding`, Commit): locate AutoCompleteTextBox; trim text; key edit → rename command (`newKey` non-empty and differs), pending selected key = new key; value edit → if `row.IsDifferent`, blank text means “leave per-feature values” (no command), else unchanged means no command; raise command via `Dispatcher.BeginInvoke` at Input priority **after** DataGrid finishes its transaction, so the host refresh can rebuild rows safely. Rename uses each feature's own old value and overwrites target key (see §3).
- Delete key removes selected row only when focus is not in a TextBoxBase (so editing keys still work). Row remove button and Delete shortcut both call `CreateRemoveCommand`.
- Editing memberships: only when exactly one feature with `Osm` metadata and document OSM relations exist. Member type from `RelationEditService.ToMemberType(primitive)`; scan relations sorted by id; include every member matching type and id; item `(RelationId, Title, Role)`; title = `TagEditor.Summary.OsmObject` with localized `TagEditor.Primitive.Relation` + id, then `type=...` and `name=...` for non-empty keys (in that order). Expander header `TagEditor.MembershipsFormat` (`"Memberships ({0:N0})"`), visible when eligible even if count 0; double-click navigates if relation exists as a feature. Rows use `TagEditor.Key/Value/RemoveTag/NewKeyTooltip/NewValueTooltip`, `Common.Add`, `Osm.Relation.Role`.
- Localization change while loaded only refreshes summary and memberships (dynamic XAML resources update column headers/labels).

`AutoCompleteTextBox` (WPF TextBox + Popup):
- `SuggestionProvider: Func<string, IReadOnlyList<string>>?`; null disables completion. Popup under control, max height 220, min width = control width, non-focusable, uses theme brushes.
- Opens on user text input and on Backspace/Delete (not on programmatic binding updates); Down on closed list opens if suggestions exist; while open: Up/Down wrap highlighted item; Enter/Tab accept highlighted suggestion and mark event handled; if no highlighted suggestion, Enter/Tab close list and are **not** handled (let host commit cell / move focus); Escape closes/handled; mouse-down on item accepts and swallows click; LostKeyboardFocus/Unloaded close; if suggestions empty or exactly one suggestion equal to current text, do not open.
- Port with NSTextField + NSPopover or a custom popup window; preserve key handling and non-focus-stealing, especially Enter/Tab behavior inside NSTableView cell editing.

---

## 3. `TagEditorModel`, `FeatureFilterDefinition`

### 3.1 `TagEditorModel` (`Services/TagEditorModel.cs`)

- `TagEditorRow(Key, Value?, IsDifferent, FeatureCount)`; record value equality (tests compare rows directly).
- `BuildRows(features)`:
  - Iterate features in order; for each attribute insert key into an ordinal dictionary; track first value, count of features having key, and whether values differ.
  - Return rows sorted by key **ordinal** (case-sensitive; uppercase before lowercase), e.g. `Lit`, `highway`, `name`.
  - `IsDifferent` is true if values differed **or** `FeatureCount < features.Count` (some features missing the key). `Value` is `null` when `IsDifferent`, otherwise the common value. `FeatureCount` = number of features that contain key (even when different; tests: `lit` count 1, `name` count 3). No features → `[]`.
- `CreateSetCommand(features, key, value)`:
  - Returns `null` if `features.Count == 0` or `key` is blank/whitespace; key is not trimmed by this method.
  - Blank/whitespace value → patch `{key: null}` (removes key, JOSM-style); otherwise `{key: value}` (not trimmed; UI trims first).
  - Uses `PatchFeaturesAttributesCommand(features, patch)`; executes as one undoable command; returns false from `Execute` if no feature actually changes.
- `CreateRemoveCommand(features, key)`: `null` if no features or blank key; else patch `{key: null}`. Non-null even if no feature has key; `Execute` then returns false (test asserts this).
- `CreateRenameKeyCommand(features, oldKey, newKey)`:
  - `null` if either key blank, `oldKey == newKey` (exact), or no feature contains `oldKey`.
  - Per-feature patches `{oldKey: null, newKey: feature[oldKey]}` for features that have old key; features without old key untouched. Overwrites any existing `newKey` value. One command; undo restores each affected feature's complete previous tag map (including old and overwritten target), atomic (one history entry). Tested with three features and undo.
- `RowsEqual(left, right)`: reference equal or same count and all row records equal (includes `FeatureCount`).
- `PatchFeaturesAttributesCommand`: filters whitespace keys; distinct features; copies patch; uses shared patch for all targets (set/remove) or per-feature patches for rename; captures dirty state and previous tag maps; `Execute` only applies to features in dataset with actual changes; `Undo` restores exact maps and dirty state.

### 3.2 `FeatureFilterDefinition` + `FeatureFilterService`

Model:
- `FeatureFilterEffect`: `Hide=0`, `Dim=1`.
- `FeatureFilterDefinition` (record, init-only): `required Id`; `Query=""`; `IsEnabled=true`; `IsInverse=false`; `Effect=Hide`.
- `FeatureFilterResult(IsHidden, IsDimmed, MatchingFilterIds)` with shared static `Visible = (false, false, [])`.

`FeatureFilterService.Evaluate(feature, filters)` (not in task list but behavior pinned by tests):
- Iterate filters in order; skip `!IsEnabled`.
- Match via `FeatureSearchService.Matches(feature, filter.Query)`; if `IsInverse`, negate. Empty query matches everything (so an enabled empty-query filter matches all; inverse of it matches none).
- On match, add filter `Id`; any `Hide` sets `IsHidden`; any `Dim` sets `IsDimmed` (both can be true with different filters).
- If no filters match, return the shared `FeatureFilterResult.Visible` instance (test uses `Assert.Same`); otherwise result with `MatchingFilterIds` read-only.
- `EvaluateAll(features, filters)` snapshots filters and returns dictionary keyed by `feature.Id` (`ToDictionary`; duplicate IDs throw). Tests: cafe matches `amenity=cafe` (Dim) and `corner` (Hide) → hidden+dimmed, IDs in order; inverse `building` hides road and disabled filter ignored; `EvaluateAll` indexes by ID.

`FeatureSearchService.Matches` semantics used by filters: query split on whitespace, all terms must match; each term matches case-insensitive substring of feature ID, `GeometryType.ToString()`, `"hidden"`/`"visible"` exact `IsHidden` state, OSM metadata (`PrimitiveType.ToString()`, OSM id, `"{primitiveLower}/{id}"`, `"v{version}"`), or attributes: if term contains `=`, key substring **and** value substring; otherwise key substring or value substring. Empty/whitespace query matches all. Port this or share the feature-search implementation.

---

## 4. Localization

### 4.1 Files, languages, counts

Source files: `src/WPF-OpenStreetmap-Editor/Localization/Strings.<lang>.xaml` — specifically `Strings.en.xaml`, `Strings.zh-Hans.xaml`, `Strings.zh-Hant.xaml`, `Strings.ja.xaml`, `Strings.de.xaml`, `Strings.ru.xaml`, `Strings.uk.xaml`, `Strings.be.xaml`, `Strings.ce.xaml`, `Strings.sr.xaml` (no file for `system`). Root is WPF `ResourceDictionary`; each entry is `<sys:String x:Key="Key">Value</sys:String>` with `xmlns:sys="clr-namespace:System;assembly=mscorlib"`. Files are UTF-8 (BOM in some). Counts from the repo:

| Language id | Display name (`LocalizationService.Languages`) | Strings count | Status |
|---|---|---|---|
| `system` | `Use system setting` | — | resolves via OS culture |
| `en` | `English` | 807 | complete/fallback |
| `zh-Hans` | `简体中文` | 807 | complete |
| `zh-Hant` | `繁體中文` | 807 | complete |
| `ja` | `日本語` | 807 | complete |
| `de` | `Deutsch` | 807 | complete |
| `ru` | `Русский` | 806 | complete except missing `Language.Russian` (falls back to English) |
| `uk` | `Українська` | 125 | partial; core/theme UI + 4 extra `Language.*` keys |
| `be` | `Беларуская` | 125 | partial; same |
| `ce` | `Нохчийн мотт` | 75 | partial; core + 4 extra `Language.*` keys |
| `sr` | `Српски` | 125 | partial; same |

- `en` key prefixes (all 807 unique): `Main` 213, `Osm` 188, `Settings` 133, `DataValidator` 48, `Help` 47, `Startup` 40, `PresetFields` 23, `Plugins` 21, `TagEditor` 18, `Common` 17, `PresetToolbar` 11, `Layers` 9, `Update` 8, `Language` 7, `Welcome` 7, `Notification` 4, `Seasonal` 4, `FeatureTags` 4, `MapLayer` 4, `App` 1.
- `Language.*` in `en`: `Language.System`, `English`, `SimplifiedChinese`, `TraditionalChinese`, `Japanese`, `German`, `Russian` (7). Partial files contain `Language.Ukrainian`, `Belarusian`, `Chechen`, `Serbian` extra (not in `en`); only `Language.Russian` is missing from `ru`. The five 807-key files (`en`, `zh-Hans`, `zh-Hant`, `ja`, `de`) have identical key sets, no duplicate keys, and no blank values; `ru` has 806 keys (missing only `Language.Russian`) and is tested for localized time strings and `Settings.Back` but is excluded from the complete-set placeholder/key-equality assertion. Complete-set translations preserve format placeholders.
- Key naming convention: dot-separated scopes; first segment is an area (`Main`, `Osm`, `Settings`, `PresetFields`, `PresetToolbar`, `TagEditor`, `DataValidator`, `Plugins`, `Startup`, `Welcome`, `Update`, `Help`, `MapLayer`, `Notification`, `Seasonal`, `Language`, `Common`, `Layers`, `FeatureTags`, `App`). Suffixes can include dots (e.g. `Osm.Download.Progress.StandardApi`, `Main.AiTags.Confidence.High`, `PresetFields.Field.SpeedLimit`). No compile-time key registry; missing keys return the key literally.
- Placeholder syntax is .NET composite formatting: `{0}`, `{1}`, `{0:N0}`, `{0:0.#####}`, `{0:0.####}`, `{0:0.000000}`, `{0:yyyy-MM-dd HHmm}`, `{0:0}`. Tests extract `\{\d+(?::[^}]*)?\}` and require the same multiset in every complete language. Values can contain `&gt;`, `&lt;`, quotes, newlines (e.g. `Main.UpdateAvailableMessage`, `Osm.Upload.SettingsText`).
- Time-feature keys are required localized (non-English must differ from English in complete languages): `Notification.Rest.Title/Message`, `Notification.NewYear.Title/Message`, `Seasonal.Christmas.Title/Message`, `Seasonal.ChineseNewYear.Title/Message`, `Settings.DebugRestReminder`, `Settings.DebugNewYearNotification`, `Settings.PreviewChristmas`, `Settings.PreviewChineseNewYear`.
- Theme UI keys (Settings.Title/Appearance, Theme editor/metadata/color keys, PreviewPrimary/SecondaryAction, Settings.Back) must be present and non-English in all added languages; `Settings.Back` and `Main.Layers.AddImage` are asserted localized in all 10 languages (`zh-Hans` AddImage is `添加图片`).

### 4.2 Key references and live switching

- XAML: `{services:Loc Key}` using `LocExtension : DynamicResourceExtension` (12-line class). Because it is a dynamic resource, replacing the merged `ResourceDictionary` updates bound text/tooltip/header/automation labels live. About 409 `{services:Loc ...}` usages in XAML; 394 `L.GetString`/`L.Format` call sites in C# (`L` alias in MainWindow/views/controls).
- C# code: `LocalizationService.Instance.GetString(key)` and `Format(key, params object?[])` (uses `string.Format(CultureInfo.CurrentCulture, ...)`); `LocalizationService.Instance[key]` indexer. Code also switches on keys for computed labels: `TagEditor.Primitive.*`, `TagEditor.Geometry.*`, `Settings.SourceSafety*`, `Main.Presets.Geometry*`, etc.
- `ApplyLanguage(languageId)` flow: normalize → resolve → `CultureInfo.GetCultureInfo(resolved)`; set `DefaultThreadCurrentCulture/UICulture` and current thread `CurrentCulture/UICulture`; load dictionaries (`en` first, then resolved overlay if not `en`); lock and refresh string map; remove old `/Localization/Strings.` (or backslash) entries from `Application.Current.Resources.MergedDictionaries` and append new dictionaries; raise `PropertyChanged` for `Item[]`, `LanguageId`, `ResolvedLanguageId`. `Initialize(languageId)` is just `ApplyLanguage`. `GetString` lazily loads resolved dictionaries if map is empty; XAML load failure (`IOException`/`XamlParseException`) falls back to `HeadlessEnglishStrings` (a fixed English subset, not all 807 keys; WPF-only headless fallback; macOS should use `en.json` instead). `GetString` under lock returns key if absent. `Format` uses current culture.
- System resolution: startup UI culture is captured once (`_startupUiCulture = CultureInfo.CurrentUICulture`) when singleton is constructed; system language changes while running do not change resolution until restart. `CultureResourceNames` aliases: `en/en-US/en-GB→en`; `zh-CN/zh-SG→zh-Hans`; `zh-TW/zh-HK/zh-MO→zh-Hant`; `ja/ja-JP→ja`; `de/de-DE→de`; `ru/ru-RU→ru`; `uk/uk-UA→uk`; `be/be-BY→be`; `ce/ce-RU→ce`; `sr/sr-RS/sr-Cyrl/sr-Cyrl-RS/sr-Latn/sr-Latn-RS→sr`. `NormalizeLanguageId`: null/blank → `system`; `"system"` case-insensitive → `system`; exact alias key (dictionary is case-insensitive) → canonical; unknown (`fr-FR`) → `system`. `ResolveSystemLanguageId(culture)`: name starting `zh` → `zh-Hant` if contains `Hant` or ends `-TW`/`-HK`/`-MO`, else `zh-Hans`; starts `ja/de/ru/uk/be/ce/sr` → that code; otherwise `en` (test `fr-FR` → `en`).
- Preset names have their own fallback chain (§2.5); complete UI fallback chain is `requested language` → `en` (per key merge) → key string. Missing `Language.Russian` in `ru` therefore displays English "Russian".
- `SettingsWindow` language option display: localized `Language.*` for first seven options; hardcoded native names for `uk/be/ce/sr`; `LocalizationService.Languages` always hardcodes native names (system is English "Use system setting"). Preserve the IDs exactly.

### 4.3 Proposed JSON resource conversion (port time)

Convert each XAML file once at build/port time to a flat JSON object `{"key":"value"}`, one file per language, UTF-8, no nested objects, keys literal. This is already implemented in `/Users/wsm/work/WOSM-macOS/scripts/convert_localization.py` and generated files exist in `Sources/WOSMCore/Resources/Localization/<lang>.json` (`en.json` 807, `de/ja/zh-Hans/zh-Hant` 807, `ru` 806, `uk/be/sr` 125, `ce` 75). Script usage:

```bash
python3 scripts/convert_localization.py \
  ../WPF-OpenStreetmap-Editor/src/WPF-OpenStreetmap-Editor/Localization \
  Sources/WOSMCore/Resources/Localization
```

Output examples (actual format):

```json
{
 "App.Title": "WPF OpenStreetmap Editor",
 "TagEditor.Different": "<different>",
 "Main.AiTags.Applied": "Applied {0:N0} tag suggestions. Use Undo to restore the previous tags.",
 "Osm.Download.AreaSelected": "Area: {0:0.#####}, {1:0.#####} - {2:0.#####}, {3:0.#####} - {4:0.####} square degrees"
}
```

Converter rules: parse direct `<sys:String>` children of the root; read `x:Key`; value is element text (XML entities/line breaks resolved); skip missing keys; write `json.dump(..., ensure_ascii=False, indent=1, sort_keys=True)` + newline. It does not validate duplicates or placeholders; add a CI/test validator that (a) complete languages have exact key equality with `en`, (b) no duplicate keys in XAML (converter would silently overwrite), (c) placeholder multisets match, (d) no blank values, (e) partial-language shared keys preserve placeholders. Keep flat keys with dots; load with `JSONSerialization` or `JSONDecoder` (both available on 10.13) into `[String:String]`; merge `en` then selected language, then key fallback. If upstream changes, rerun the converter; do not hand-edit generated JSON. `PresetNames.*.xml` can stay XML (parser in §2.5) or optionally be converted to JSON keyed by `Name + "\u001F" + Context`; retaining XML minimizes divergence.

**Formatting note:** .NET `{0:N0}` / `{0:0.####}` are not `String(format:)` specs. Implement a small composite-format helper that scans `\{(\d+)(?::([^}]*))?\}`, resolves arguments, and formats `N0` with grouping, fixed decimals `0.#####`, `yyyy-MM-dd HHmm` with `DateFormatter`, and default `ToString` otherwise, using the selected language's locale (mimicking `CultureInfo.CurrentCulture`). Keep braces literal if unmatched. Do not rewrite placeholders during conversion because tests/translations depend on them.

---

## 5. Help, notifications, reminders, seasonal events, window startup

### 5.1 Help content (`Services/HelpContentService.cs`)

`HelpContentService.Create()` is internal, constructs every call:
- `ProgramName`: `"WPF OpenStreetmap Editor"` (port: product name `WOSM` or localized `App.Title`; tests/source expect old string; keep key/record shape).
- `Version`: `GetVersionText(assembly)` — if `AssemblyInformationalVersionAttribute` exists, take part before first `+`; else `Major.Minor.Build` (build at least 0); fallback `"0.1.0"`. `VersionText` = `Format("Help.VersionFormat", version)` (`"Version {0}"`). macOS: derive from `CFBundleShortVersionString` (strip build metadata after `+`), fallback `"0.1.0"`.
- `LicenseName`: `"GNU General Public License v3.0"`; `LicenseText`: read embedded `WPF_OpenStreetmap_Editor.LICENSE.txt` as UTF-8 (BOM detected); if absent return `"GPL v3 license text is not available in this build. See https://www.gnu.org/licenses/gpl-3.0.txt"`. macOS bundle the root `LICENSE.txt`.
- `Sections` in order (title key, item keys):
  1. `Help.Section.GetStarted`: `Help.GetStarted.Open`, `.Save`, `.Layers`.
  2. `Help.Section.MapEditing`: `Help.MapEditing.Tools`, `.Zoom`, `.Selection`.
  3. `Help.Section.SourcesThemes`: `Help.SourcesThemes.Settings`, `.Imagery`, `.Attribution`.
  4. `Help.Section.OsmPlugins`: `Help.OsmPlugins.Plugins`, `.Accounts`, `.DownloadUpload`.
  5. `Help.Section.Keyboard`: 18 items in order: `F1`, `Save`, `Edit`, `Search`, `Tags`, `Modes`, `JosmDrawing`, `Snapping`, `PenTool`, `BuildingTool`, `SelectionTools`, `Vertices`, `Transform`, `Topology`, `ImageryOrder`, `TypedCommands`, `Drag`, `Nodes` (`Help.Keyboard.*`).
- `ProgramInfo` items: `Help.Info.Program` → `"WPF OpenStreetmap Editor"`; `Help.Info.Version` → version; `Help.Info.License` → `"GPL v3"`; `Help.Info.Runtime` → `".NET " + Environment.Version`; `Help.Info.Features` → localized `Help.Info.FeaturesValue`. macOS: render runtime as `"macOS <version> (Swift 5.x)"` or similar; update Features text if product wants (key stays). Help UI is a tabbed window (`Help.Usage`, `Help.ProgramInfo`, `Help.License`, `Help.Title`, `Help.GplNotice`) bound to this content; recreate window on open.
- Tests: `ProgramName` old string; sections include `Keyboard shortcuts`; keyboard text contains `Ctrl+Shift+F` + `viewport following`, `Shift+R`, and an item starting with `` ` rotates ``; ProgramInfo License contains `GPL v3`; license text contains `GNU GENERAL PUBLIC LICENSE` and `Version 3, 29 June 2007`. **Port note:** many help strings/tooltips and shortcut docs are Windows-specific (`Ctrl`, `Shift`, `Alt`, `Ins`, `Del`, `F1`). On macOS either keep them verbatim (parity) or update English + all translations to macOS keys (`⌘`, `⌥`, etc.); that is a product/localization decision and should not be mixed into the resource converter.

### 5.2 Notifications (`Services/NotificationDispatcher.cs`)

`NotificationDispatcher(ISystemNotificationService, Action<Exception>? onError)`:
- `Notify(title, message, fallback = null)`: call `TryShow(title,message)`; if true return true; catch exception → invoke `onError`; then invoke `fallback` if non-null and return false. Disposes underlying service in `Dispose()` if `IDisposable`. Not thread-safe itself; call on main thread.
- App wrapper `ShowSystemNotification(title, message, mainWindow?)` uses dispatcher; fallback shows in-app notification (`MainWindow.ShowAppNotification`) for 12 seconds; null window → no fallback. `Startup`/other flows use system notification with fallback window.
- macOS: implement `SystemNotificationService` with `NSUserNotificationCenter` on 10.13 (or `UNUserNotificationCenter` only under `#available(macOS 10.14, *)`, with completion callbacks, no async/await). A denied/unavailable notification should return false so the fallback banner appears. Keep `NotificationDispatcher` behavior.

### 5.3 Rest reminder (`Services/RestReminderService.cs`)

- `DefaultReminderDelay = 1 hour`; constructor `(startedAt, delay = null)`; `TryConsumeReminder(now)` returns false if already shown or `now - startedAt < delay`; otherwise marks shown and returns true (one-shot).
- App wiring: `appStartedAt = DateTime.Now` captured at very start of `OnStartup` (before splash/diagnostics/plugins); after main window shown, create `RestReminderService(appStartedAt)` and a `DispatcherTimer` interval **30 seconds**; each tick calls `TryConsumeReminder(DateTime.Now)`; on first true, stop timer and call `ShowSystemNotification(Notification.Rest.Title, Notification.Rest.Message, mainWindow)`. Timer runs regardless of window focus/activity; no idle detection; no repeat; no settings persistence of shown state.
- Tests: no fire at 0/30/59 min; fires exactly at 1 hour and only once even with later `now`; custom delay (5 min) works at 4 vs 5 min. Debug button in settings sends the same notification immediately. macOS: `Timer` on main run loop (`.common` mode) 30s; keep start time from `applicationDidFinishLaunching` earliest point.

### 5.4 Seasonal events and animation (`SeasonalEventService.cs`, `SeasonalAnimationField.cs`, `SeasonalAnimationLayer`)

Event rules:
- `SeasonalEventKind`: `None`, `Christmas`, `ChineseNewYear`.
- Christmas: local date December **24, 25, or 26** inclusive (checked first; constants `ChristmasStartDay=24`, `ChristmasEndDay=26`).
- Chinese New Year: date within `[CNY(localYear) - 1 day, CNY(localYear) + 6 days]` inclusive (`ChineseNewYearStartOffsetDays=-1`, `EndOffsetDays=6`); uses `ChineseLunisolarCalendar.ToDateTime(year, 1, 1, ...)` `.Date`. Known dates: 2025 → Jan 29 (period Jan 28–Feb 4); 2026 → Feb 17 (period Feb 16–23; tests 2/16, 2/17, 2/23 active; 2/15, 2/24 none). `ArgumentOutOfRangeException` → not active. `localDateTime.Date` means local midnight; time of day ignored.
- `IsNewYearDay`: January 1 only. Tests 2025-01-01 true, 2025-01-02 false, 2024-12-31 false.
- Keys: Christmas → `Seasonal.Christmas.Title/Message`; CNY → `Seasonal.ChineseNewYear.Title/Message`; others `""`.
- Startup behavior (`App.OnStartup`): if `IsNewYearDay(now)` send system notification with `Notification.NewYear.Title/Message` (fallback main window); compute `GetActiveEvent(now)`; if first launch **or** active seasonal event, show `WelcomeWindow(settings, seasonalEvent)` modal (first launch always; seasonal shows even when settings exist). If user chooses Tutorial, open help after main window. Settings preview buttons pass explicit event with `persistSettings=false`.
- Welcome seasonal presentation: `Title = "{eventTitle} - {App.Title}"`; panel visible; window height 620 (default 500; clamped to work area minus 16, min height); icon `TreePine` for Christmas, `Sparkles` for CNY; panel colors: CNY uses `Theme.SeasonalChineseNewYearPanelBrush`/TextBrush, otherwise `Theme.SelectionBrush`/`Theme.SelectionTextBrush`; animation layer receives `EventKind`.

`SeasonalAnimationField` (pure model; injectable `Random`):
- Particles: `X,Y,Size,FallSpeed,Drift,Phase,Kind,Variant`; kinds `Star`, `Snowflake`, `Blessing`, `Lantern`.
- `Configure(width, height, eventKind)`: clamp width/height to `max(0, ...)`; if event changes, clear particles and reset `_nextBlessingVariant=0`; set `Width/Height`; if `None` or width/height ≤ 0 → clear and return; `targetCount = clamp((int)(width / 40), 8, 32)` (truncation); trim excess from end; respawn existing particles out of bounds with `startAboveTop=true`; add missing particles spawned anywhere (initial `Respawn(..., false)`).
- `Respawn(particle, aboveTop)`: `Size = 8 + rand*(15-8)`; `FallSpeed = 35 + rand*(70-35)`; `Drift = (rand-0.5)*2*8`; `Phase = rand*2π`; kind: 1-in-5 (`rand.Next(5)==0`) special (`Christmas→Snowflake`, else `Lantern`), otherwise base (`ChineseNewYear→Blessing`, else `Star`); if Blessing, `Variant = _nextBlessingVariant++`; `X = rand*Width`; `Y = aboveTop ? -Size : rand*Height`.
- `Advance(elapsedSeconds)`: no-op if event `None`, elapsed ≤ 0, or non-finite; `Y += FallSpeed*dt`, `X += Drift*dt`, `Phase += dt`; respawn above top if `Y > Height + 30` (`MaxParticleSize*2`), `X < -30`, or `X > Width + 30`.
- Tests: none/empty size → no particles; 800×600 Christmas → 8–32 particles, in bounds, size 8–15, speed 35–70, no Lantern; CNY → only Blessing/Lantern and includes Blessing; 800-wide CNY → ≥4 Blessing particles covering all 4 `Variant % 4` values (with deterministic seed 11); event change recreates particles; Advance with speed 50/drift 4 over 1s moves Y+50/X+4; past bottom respawns Y<0; zero/NaN elapsed no-op. Swift tests should use a deterministic RNG; exact .NET sequence need not match, but properties should. Keep variant cycling deterministic enough that ≥4 Blessings cover variants.

`SeasonalAnimationLayer` rendering (WPF control; port to custom `NSView`):
- Frame interval **50 ms** (20 fps); timer starts when loaded/view visible and event ≠ None, stops when unloaded/None; size change reconfigures; render reconfigures if event or size (beyond 0.5) drifted. `IsHitTestVisible=false`, clips bounds.
- Brush keys: CNY primary/secondary both `Theme.SeasonalChineseNewYearAccentBrush`; Christmas primary `Theme.AccentBrush`, secondary `Theme.SelectionBrush` (tests). Fallback brush `SystemColors.ControlTextBrush` if resource missing. CNY palette (theme-level): light panel/accent `#C42B1C`, dark panel `#8B1E1E`, dark accent `#FF8A80`, text `#FFFFFF` both.
- Opacity per particle: `clamp(min(Y, Height - Y)/40, 0, 1) * 0.55`; skip if ≤0.01.
- Shapes: Star = pulsing 4-point filled star (`pulse = 0.82 + 0.18*sin(Phase*2)`, radii derived from Size); Snowflake = 3 lines at `Phase + i*π/3`, radius `Size*0.8`, 1.4 px round pen + 1.6 px center dot; Lantern = ellipse radii `Size*0.55 × Size*0.7`, 1.4 px round pen, vertical stems 4 px up / 5 px down; Blessing = glyph `福`, size `Size*1.45`, centered, using `Variant % 4` style. WPF styles use Windows fonts (`Microsoft YaHei`, `KaiTi`, `PMingLiU`, `DFKai-SB`); macOS use available CJK fonts (e.g. PingFang SC, Kaiti SC, Songti SC, BiauKai/STKaiti fallbacks) and preserve 4 variants. WPF passes `PixelsPerDip` for CNY text; Retina-aware drawing on macOS.
- Tests verify brush keys, 4 fonts fixed glyphs, palette values. Treat fonts as platform adaptation; keep palette/brush mapping.

### 5.5 Window startup (`Services/WindowStartupService.cs`)

- State file `window_state.json` contains only `{"WasFullScreen": true|false}` (private nested DTO; PascalCase). Load resolves current vs legacy; missing/corrupt → `false`. `Save(lastWindowState)` writes current via AtomicFile with `WasFullScreen = (lastWindowState == WindowState.Maximized)`.
- Full-screen/maximize command-line arguments (case-insensitive, exact tokens): `--fullscreen`, `--full-screen`, `-fullscreen`, `-full-screen`, `/fullscreen`, `/full-screen`, `--maximized`, `-maximized`, `/maximized`. `ShouldStartFullScreen(args)` = saved `WasFullScreen` OR any arg is a full-screen arg (`ShouldStartMaximized`). Note “full screen” means WPF `WindowState.Maximized` (work-area fill), not native exclusive full screen.
- `ApplyStartupState(window, args)`:
  - If should maximize: `ClearNormalWindowLimits` (set `MaxWidth/MaxHeight=∞`), set `WindowState=Maximized`, return (no centering).
  - Else: `ApplyNormalWindowLimits` (normal max width/height = **80%** of work area; clear max limits first; if current Width/Height not NaN and exceeds max, clamp); then `CenterNormalWindow` (left = workArea.Left + (workArea.Width - window.Width)/2; top analogous; set `WindowStartupLocation=Manual`, `Left/Top`).
- `GetNormalWindowMaxSize(workArea)` = `(workArea.Width*0.8, workArea.Height*0.8)`; tests 1000×800 → 800×640. `GetCenteredWindowPosition(size, workArea)` tests 800×640 in `(100,50,1000,800)` → `(200,130)`.
- `GetStateToSave(current, lastNonMinimized)` returns `lastNonMinimized` if current is `Minimized`, else current; tests Normal/Maximized/Minimized. MainWindow attaches `StateChanged`: ignore minimized; update `_lastNonMinimizedWindowState`; if maximized clear limits; else apply limits. On closing after discard confirmation, saves `GetStateToSave(WindowState, _lastNonMinimizedWindowState)`; `_lastNonMinimizedWindowState` initialized from initial window state after startup.
- **No position or normal frame size is saved**, despite README claiming “window position and size”; source always centers at 80% work-area cap. If macOS adds frame persistence, either add new `window_state.json` fields (backward compatible) or keep parity; tests only cover pure helpers. Suggested AppKit mapping: maximize to `screen.visibleFrame` (or `zoom(_:)`), normal mode clamp window frame to 80% visible frame and center; store bool; ignore native full-screen state unless product changes behavior. Note command-line args in Swift: `CommandLine.arguments.dropFirst()`.

---

## 6. Concrete behaviors pinned by unit tests (port checklist)

| Test file (source repo) | Required behavior |
|---|---|
| `AppSettingsServiceTests` | Clone preserves theme, language, reference image paths/corners independently, ShowDownloadedArea, tile cache/perf, backup/debug, projection/alignment, GPS, tokens; `EnsureDefaults` normalizes projections/WKT/offsets, blank theme, GPS values, cache/autosave clamps, creates one visible primary layer from active source, clamps opacity, keeps one primary, chooses Data layer when no primary; `MoveImageLayer`/`RotateRasterLayerOrder` orders; known-source legacy `[zoom]` migration; user-edited URL by name not overwritten; defaults include OSM attribution without Bing; legacy Bing not rewritten; token not serialized/ignored/removed preserving unknown keys. `TileSourceSafetyService` warnings for Google, Amap, Baidu, Gcj02 (Tencent/Sogou/360), Proprietary (Apple/HERE/TomTom/Yandex), custom none. |
| `SettingsFieldParserTests` | zoom clamping/default 22; current-then-invariant doubles; range parser sets min on failure; signatures split/preserve order and duplicates. |
| `LocalizationServiceTests` | alias normalization (null/blank/system/case, en-US, zh-CN/TW, ja/de/uk/be/ce/sr aliases, fr→system); language list contains uk/be/ce/sr; system culture resolution including zh variants and fr→en; clone preserves `LanguageId`; invalid language defaults system; complete dictionaries key equality/no duplicates/no blanks; placeholders equal; time-feature/seasonal strings localized and differ from English in complete set; added languages core strings + theme UI keys localized with placeholder parity; startup step strings differ; Settings.Back/AddImage localized in all 10 (`添加图片`). |
| `PresetNameLocalizerTests` | de/ru/ja translations; context beats plain; missing→raw; en/empty→raw; null→""; parser exposes item/group context and explicit de lookup. |
| `TagPresetXmlParserTests` | group/item/tags/geometry/category/icon; combo custom delimiter + display_values + default `;` multiselect; chunk expansion + nested group keys + IDs; geometry mapping table; numeric maxspeed; duplicate name `#2`; list_entry choices; bundled: 12 root groups, >900 presets, `xml:Highways/Streets/Motorway` = `highway=motorway`, Line. |
| `TagPresetCatalogTests` | categories cover all except Custom; unique IDs; search by search terms/tag equality/field labels case-insensitive; all terms + geometry filter; address recommended field, road surface choice, bridge checkbox, fixed tag; search custom source; SupportsGeometry flag truth table. |
| `TagPresetApplicationServiceTests` | fixed tags + entered values merged, blank/null skipped, explicit `"no"` preserved. |
| `PresetToolbarServiceTests` | built-in single default label; group flattened items; unresolvable skipped; stale pruned; no-op false. |
| `PresetIconCatalogTests` | 12 specific icon+name → Lucide kind cases; result valid enum name. |
| `TagAutocompleteServiceTests` | prefix vs substring tier; document before preset; case-insensitive; limit; values from tags/choices/checkbox yes+no; document value dedupe/precedence; built-in `residential` suggestion. |
| `TagEditorModelTests` | rows sorted ordinal; differing/missing values null+true with FeatureCount; empty list; RowsEqual content; set every feature, blank key nil, blank value removes; remove works/no-op, blank nil; rename preserves per-feature value, overwrites target, atomic undo restoring target, nil for same/blank/absent. |
| `HelpContentServiceTests` | sections include keyboard shortcut facts; ProgramInfo License GPL v3; embedded GPL text markers. |
| `RestReminderServiceTests` | 0/30/59 min false; 1 h true then false; custom 5 min delay. |
| `SeasonalEventServiceTests` | Christmas Dec 24/25/26; none Dec 23/27/Jul 15; CNY 2026 Feb 16/17/23; none Feb 15/24; CNY dates 2025-01-29, 2026-02-17; New Year Jan 1 only; localization keys. |
| `SeasonalAnimationFieldTests` | configure/clear/count/ranges/kinds; CNY blessing variants cover 4; event change resets; movement; respawn; invalid elapsed no-op. |
| `WindowStartupServiceTests` | 80% work area; centered position; saved maximized state; `--maximized`; `GetStateToSave` ignores minimized. |
| `FeatureFilterServiceTests` (related) | search-based matching, hide+dim combine, inverse + disabled skip, shared Visible instance, `EvaluateAll` by ID. |
| `SeasonalAnimationLayerTests` (related) | CNY brush keys vs Christmas keys; 4 CJK font styles with glyph 福; light/dark CNY palette hex values. |

Add Swift XCTest equivalents under `Tests/WOSMCoreTests` (model/service logic) and UI tests only where practical; keep pure functions (`GetNormalWindowMaxSize`, `GetCenteredWindowPosition`, `TryConsumeReminder`, `ParseGeometries`, etc.) testable without AppKit where possible.

---

## 7. Port notes: Swift/ObjC, macOS 10.13, resources

### 7.1 Suggested Swift ownership (WOSMCore)

- `Paths/AppPaths.swift`, `Settings/AppSettings.swift` (Codable models + enums), `Settings/AppSettingsStore.swift` (`load`, `save`, `ensureDefaults`, `clone`, ordering helpers), `Settings/SettingsFieldParser.swift`, `Settings/SettingsSaveController.swift`, `Settings/AtomicFile.swift`, `Support/Logger.swift`.
- `Localization/LocalizationService.swift` (`[String:String]`, notification/delegate, composite formatter), `Localization/Loc.swift` or view helper for `@objc`/binding keys.
- `Presets/TagPreset.swift`, `TagPresetCatalog.swift`, `TagPresetXMLParser.swift`, `PresetService.swift` + sources, `PresetNameLocalizer.swift`, `PresetIconCatalog.swift`, `PresetToolbarService.swift`, `TagAutocompleteService.swift`, `TagEditorModel.swift`, `FeatureFilter.swift` (`FeatureFilterDefinition`/`Result`/service).
- `Support/HelpContentService.swift`, `NotificationDispatcher.swift`, `RestReminderService.swift`, `SeasonalEventService.swift`, `SeasonalAnimationField.swift`, `WindowStartupService.swift`.
- UI target (`WOSMApp`): `TagEditorPanelView` (`NSTableView` + `NSPopover`/popup autocomplete), `PresetApplyWindowController`, `PresetToolbarSetupWindowController`, `SettingsWindowController`, `HelpWindowController`, `WelcomeWindowController`, `SeasonalAnimationView`, `MainWindowController` toolbar integration. Keep model/service code AppKit-free where possible.
- Preserve enum raw integers and JSON PascalCase via explicit `CodingKeys` (do not rely on Swift lowerCamel property names). For data that may contain legacy/unknown keys, `JSONSerialization` dictionaries or `Codable` with custom `init(from:)` is fine; always write all expected fields (no `encodeIfPresent` for non-optional defaults). Avoid `Date` encoding issues by not adding date fields.

### 7.2 macOS 10.13 constraints (must)

- **No async/await, actors, `Task`, Combine, SwiftUI, `@Observable`, `Result`-based async APIs, or `URLSession.dataTask` async overloads** (runtime/toolchain constraints). Use delegation, closures, `NotificationCenter`, `DispatchQueue`, `Timer`, `RunLoop`, and completion-handler APIs. The package already targets `.macOS(.v10_13)` and `scripts/build-app.sh` embeds the Swift runtime for < 10.14.4; do not add a dependency that raises the deployment target.
- Foundation available: `JSONSerialization`, `JSONDecoder`/`JSONEncoder` (10.9+), `PropertyListSerialization`, `FileManager`, `Data.write(options:.atomic)`, `XMLParser` / `XMLDocument` (Foundation), `NSRegularExpression`, `NumberFormatter`, `DateFormatter`, `Calendar(identifier:.chinese)`. Avoid newer convenience APIs (`URL.appending(path:)`, `JSONSerialization.WritingOptions.withoutEscapingSlashes` (10.15), `String.split` newer overloads, `OperationQueue` async additions, etc.).
- AppKit: use `NSTableView` (view-based), `NSPopover` (10.7+), `Timer` with `RunLoop.main.add(..., forMode: .common)`, `NSUserNotificationCenter` for 10.13 notifications (or `UNUserNotificationCenter` only inside `#available(macOS 10.14, *)`, request authorization via completion handler); avoid SF Symbols (`NSImage(systemSymbolName:)` is 11+), `NSColor.controlAccentColor` (10.14+), `NSImageView.contentTintColor` (10.14+), `NSTableView.style` (11+), SwiftUI/Combine-backed views. Lucide names should map to bundled template PDF/PNG assets and be tinted with theme colors, or be drawn with CoreGraphics/`NSBezierPath`.
- No ObjC/C needs of significance: Foundation/AppKit cover XML, JSON, notifications, calendar, timers, drawing, and file I/O. Existing `WOSMNative` has only version/plugin headers; do not add C for this scope. Swift `@objc` selectors/actions may be needed for AppKit target-action; keep ObjC exposure minimal (`@objc` methods, `NSObject` subclasses for delegates).
- macOS 10.13 AppKit full-screen/maximize: WPF `Maximized` maps to filling `NSScreen.main?.visibleFrame` (or `zoom(_:)`), not `toggleFullScreen(_:)`; implement 80% visible-frame cap and centering with Cocoa screen coordinates (origin bottom-left; adjust for visibleFrame origin). If you persist window frames later, use `window.setFrameAutosaveName` or explicit JSON; do not change existing `WasFullScreen` semantics silently.
- `Calendar(identifier: .chinese)` vs .NET `ChineseLunisolarCalendar`: validate Chinese New Year dates 2025-01-29 and 2026-02-17 and the 2026 period Feb 16–23. If ICU year/era behavior differs, ship a precomputed table (e.g. 1901–2100) or use `DateComponents(calendar: chinese, year: year, month: 1, day: 1)` with tests; catch nil/out-of-range as `None`.
- .NET `StringComparer.Ordinal` sorting: Swift `<` on `String` uses Unicode canonical ordering, not UTF-16 code-unit order. For exact row/key/group sorting parity (especially non-ASCII tag keys), compare UTF-16 sequences (`a.utf16.lexicographicallyPrecedes(b.utf16)`) or define a helper `ordinalCompare`; for ASCII all examples match.
- Locale/format: mimic `LocalizationService.ApplyLanguage` setting current culture for formatting; implement `DotNetFormat` (§4.3). `Locale(identifier:)` and `NumberFormatter` for `N0`; tests should check placeholders rather than translated punctuation.
- File paths/sandbox: create directories before writes; use `FileManager.createDirectory(withIntermediateDirectories: true)`; atomic temp file in same directory; don't write to bundle. If App Sandbox is enabled, Application Support resolves to the container; Keychain for tokens if added.
- Resource bundle: existing `Sources/WOSMCore/Resources/Localization/*.json` and `Resources/Assets/{defaultpresets.xml,PresetNames.*.xml}` are copied by `Package.swift`; load via `Bundle.module`/`AppInfo.resources` (not `Bundle.main` unless bundled into app `Contents/Resources` by the build script). Handle missing resources gracefully (English fallback/key; bundled presets failure can log and present an empty XML source rather than crash).
- Concurrency: all settings/preset/localization state is main-thread in WPF. Keep UI mutations on main; if loading large XML or scanning document for autocomplete off-main, snapshot immutable inputs and hop back. Do not introduce `async/await`; use `DispatchQueue.global` + `DispatchQueue.main.async` only if needed. Preserve the one-shot rest timer and 50 ms seasonal timer on the main run loop.
- Localization UI refresh: replace `PropertyChanged`/`DynamicResource` with a `.localizationDidChange` notification; update labels, menu items, table headers (reload table), preset combo/toolbar, help window, and any formatted status strings. Do not reload cached preset-name tables on every keystroke; cache per resolved language.
- Porting the dialog/appearance rule: decide whether to keep WPF's “canceled settings dialog still commits previewed theme/language” (§1.9). It is a real source behavior; tests don't pin it, but product should know. Same for “no settings debounce”, “no window position restore”, and “relation geometry unmapped”.

### 7.3 Known deviations / open items to decide (flag before implementation)

1. **Data directory name**: new `WOSM` folder vs old `WPF-OpenStreetmap-Editor`; if migration from a macOS .NET build is desired, add a read-only legacy lookup and copy-on-first-save. Do not write legacy bundle paths on macOS.
2. **Auto-tagging**: none exists in preset application; only geometry compatibility filtering. Building tool's `building=yes` is separate. If product wants automatic tag inference from geometry, specify new rules/tests; don't silently change `TagPresetApplicationService`.
3. **Relation presets**: parser maps only node/way/closedway/area/multipolygon. Consider mapping `relation` to `Any`/Area as an improvement, but this changes behavior from source/tests (existing `type="relation"` presets currently never match). Keep source parity unless product approves a change.
4. **Icon assets**: need a macOS asset set for all 36 returned Lucide kinds (`Ship`, `Trophy`, `Wind`, `Lamp`, `TowerControl`, `Factory`, `Zap`, `Siren`, `HeartPulse`, `Recycle`, `Droplets`, `Info`, `Binoculars`, `TentTree`, `Armchair`, `Play`, `Route`, `Bike`, `Footprints`, `Building2`, `Mail`, `MapPin`, `Waves`, `TreePine`, `ShoppingBag`, `Utensils`, `GraduationCap`, `SquareParking`, `TrainFront`, `BusFront`, `Church`, `Building`, `Hammer`, `Sprout`, `CircleDot`, `Tags`), plus `Trash2`, `TreePine`, `Sparkles` used elsewhere. Decide licensing/bundling (Lucide ISC).
5. **Help/shortcut text**: Windows-specific `Ctrl`/`Ins`/`Del` strings are in all translations; decide whether macOS version edits English/all 10 languages or displays Windows keys for parity. Version/runtime strings need macOS equivalents.
6. **Notification choice**: 10.13 requires legacy `NSUserNotificationCenter`; decide whether to support `UNUserNotificationCenter` on 10.14+ behind availability or use only legacy for consistency. Test fallback path.
7. **Null-array hardening**: source discards settings if `TileSources`/`ImageLayers` is null; recommend treating as empty and saving repaired data (document as deviation).
8. **Window state**: README says position/size is saved; source saves only `WasFullScreen` and always centers at 80% work-area cap. Decide whether to implement only parity or add optional frame persistence (if added, keep `WasFullScreen` key and test).
9. **Toolbar stale entries / `RemoveUnresolvable`**: source never prunes automatically, and mixed `PresetId`+`GroupKey` has inconsistent resolution; decide whether to prune on load or align behavior.
10. **Ru missing `Language.Russian`**: falls back to English; fix upstream or accept fallback. Partial languages are intentionally partial; don't require full key equality for them.

---

## 8. Repository docs / examples cross-check

- `docs/development.md` and README list runtime files and legacy `layers.json`, `settings.json`, `window_state.json`; they are accurate about legacy read behavior, but README's “`window_state.json` for the saved window position and size” is **stale** relative to `WindowStartupService` (only `WasFullScreen`; normal window is clamped to 80% and centered). The runtime file list is a subset of `AppPaths` (plugins, themes, accounts, backups, logs are also defined).
- `docs/map-data.md` / README describe tag autocomplete from bundled JOSM presets + current document, matching `TagAutocompleteService` and `TagEditorPanel`; `docs/README.md`'s “five-language” note and the root README's shorter language list are stale — source supports 10 selectable languages (5 complete + ru near-complete + 4 partial).
- `docs/examples/clear-night/theme.json` (`schemaVersion`, `id`, `name`, `author`, `version`, `baseTheme`, `colors` with `#RRGGBB`) is a theme example, not consumed by settings/presets/localization; it is unrelated to this spec except as a style example for JSON resources.
- Source files in scope are under `/Users/wsm/work/WPF-OpenStreetmap-Editor/src/WPF-OpenStreetmap-Editor/{Services,Models,Controls,Localization,Assets}` and tests under `/Users/wsm/work/WPF-OpenStreetmap-Editor/tests/WPF-OpenStreetmap-Editor.Tests/{Services,Controls}`. Existing converted resources live in `/Users/wsm/work/WOSM-macOS/Sources/WOSMCore/Resources/{Localization,Assets}`; converter in `/Users/wsm/work/WOSM-macOS/scripts/convert_localization.py`.

---

*End of spec 06. Keep this document as the single source of truth for settings/presets/i18n behavior; update tests before changing any pinned behavior.*
