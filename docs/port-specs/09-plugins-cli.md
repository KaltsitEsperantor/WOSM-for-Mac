# 09 — Plug-ins, Plug-in Protocol, and CLI

Audience: Swift/Objective-C implementers of WOSM for macOS. The C# source is normative for externally visible behavior unless a section is marked **macOS port decision**. Deployment target is **10.13 High Sierra**: no `async`/`await`, Combine, SwiftUI, `os.Logger`, or APIs newer than 10.13.

Source scope: `src/WPF-OpenStreetmap-Editor/Plugins/*`; `Services/{CliApplication,CliCommandLine,AppCommandLine,ConsoleAttachment,DocumentExportPathService,AppPaths,AtomicFile,WindowStartupService,SpatialDataService,OsmApiClient,OsmChangeSerializer,OsmAccountStore,Logger}.cs`; `Program.cs`; plug-in call sites in `App.xaml.cs`/`MainWindow.xaml.cs`; `docs/plugins.md`, `docs/map-data.md`, `sdk/README.md`, `sdk/native/wosm_plugin.h`, `scripts/*.ps1`, `.github/workflows/release.yml`, and matching tests.

Conventions: **Source** = C# behavior on Windows; **macOS** = required adaptation. JSON field names, protocol strings, limits, and exit codes remain unchanged unless stated. Paths: source anchor is `AppPaths.DataDirectory`; use the shared application-support directory chosen by the AppPaths spec (assumed `~/Library/Application Support/WOSM`). Only relative names `Plugins/` and `plugins.state.json` are fixed here. Do not use an App Sandbox container: GUI and CLI must share plug-ins, state, and credentials.

## 1. Plug-in system

### 1.1 Storage and package layout

| Purpose | Source | macOS |
| --- | --- | --- |
| Installed plug-ins | `%LOCALAPPDATA%\WPF-OpenStreetmap-Editor\Plugins` | `<AppSupport>/Plugins` |
| Trust state | `<AppSupport>/plugins.state.json` | `<AppSupport>/plugins.state.json` |
| Extraction temp | `%TEMP%/WosmPluginInstall/<guid32>` | `NSTemporaryDirectory()/WosmPluginInstall/<uuid>`, mode `0700` |
| Process session | AppContainer `LocalState/WosmPluginSessions/<guid>` | `<AppSupport>/PluginSessions/<id-hash>/<uuid>`, mode `0700` |

A package is a directory directly under `Plugins/` containing `plugin.json5` at its root. Required metadata files: `plugin.json5` (JSON5, 1 B..256 KiB); `icon` target and `descriptionFile` target must exist inside the package. Layout: `plugin.json5`, `icon.png` (or ico/jpg/jpeg), `description.md` (or txt), `<runtime entry>` for native/process, plus support files (`josm-plugins/`, `java-support/`, libraries, data). Installed directories are named by manifest `id`; manually dropped directories may have any name. Directories without `plugin.json5` are skipped silently. One package per id. Empty directories do not affect the fingerprint.

### 1.2 Kinds

| Kind | Runtime | Hooks | Source consent | macOS entry |
| --- | --- | --- | --- | --- |
| `addon` | None; declarative host actions | Forbidden | None | Same |
| `process` | External executable speaking JSON-RPC 2.0 over stdio | Allowed | None | `.py`, or regular executable Mach-O (exec bit set); PE rejected |
| `native` | In-process library using the same JSON-RPC data model | Allowed | Warning + fingerprint trust | `.dylib` Mach-O (universal or host arch) |

`ParseKind`: trim + lowercase; only `native`, `process`, `addon`. Native runs with editor privileges; prefer process plug-ins.

### 1.3 Manifest `plugin.json5`

Parsed as JSON5 (comments, single quotes, unquoted keys, trailing commas; tests rely on all four). Convert the JSON5 tree to standard JSON and deserialize case-insensitively; unknown properties are ignored. Missing fields take the defaults below; explicit `null` for strings/arrays normalizes to `""`/`[]`, but null array elements are rejected. Missing `schemaVersion` is version 0 and fails.

| Top-level field | Type / default | Validation |
| --- | --- | --- |
| `schemaVersion` | int; 0 | Must equal `1` (`CurrentSchemaVersion`) |
| `id` | string; `""` | `^[a-z0-9]+(?:[.-][a-z0-9]+)+$` (needs a `.` or `-`); <=128 chars |
| `name` | string; `""` | Non-whitespace; <=256 chars |
| `version` | string; `""` | <=64 chars; semver `^(0\|[1-9][0-9]*)\.(0\|[1-9][0-9]*)\.(0\|[1-9][0-9]*)(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$` |
| `icon` | string; `""` | Relative path <=512 inside package; `.png/.ico/.jpg/.jpeg` (case-insensitive); exists, no symlink/reparse point on path; 1 B..2 MiB; decodable bitmap, 1..64 frames, each side <=4096 px and <=16,777,216 pixels |
| `descriptionFile` | string; `""` | Relative path <=512 inside package; `.md`/`.txt`; exists, no symlink/reparse point; 1 B..64 KiB; strict UTF-8; trimmed content non-empty |
| `kind` | string; `""` | `native`/`process`/`addon` |
| `runtime` | object/null; null | Required for native/process; add-ons must not set `entry` |
| `hooks` | string[]; `[]` | Each in `application.started`, `mainWindow.loaded`, `application.stopping` (exact case); add-ons must have none; duplicates allowed |
| `contributions` | object; empty arrays | See below |

| `runtime` field | Default | Validation |
| --- | --- | --- |
| `entry` | `""` | Non-whitespace; relative path <=512; target exists; source requires `.dll` (native) or `.exe`/`.py` (process); macOS `.dylib` or `.py`/executable Mach-O |
| `arguments` | `[]` | <=128 strings, each <=4096 chars, no null elements |
| `hostActions` | `[]` | <=512; each in supported action set; no duplicates |
| `timeoutMilliseconds` | 5000 | **Clamped** to 250..30000 |
| `memoryLimitMegabytes` | 1024 | **Clamped** to 128..4096 |

`contributions` arrays each allow <=512 entries and reject null elements:

| Contribution | Field | Default | Validation |
| --- | --- | --- | --- |
| `menus[]` | `location` | `"tools"` | Exactly `"tools"` (case-sensitive) |
| | `label` | `""` | Non-whitespace, <=256 |
| | `command` | `""` | Non-whitespace, <=128; add-ons must reference a declared command id |
| `toolbar[]` | `location` | `"main"` | Exactly `"main"` |
| | `icon` | `""` | Matches `^[A-Za-z][A-Za-z0-9]*$` **and** exact-case member of `MahApps.Metro.IconPacks.PackIconLucideKind` |
| | `label` | `""` | Optional, <=256 |
| | `toolTip` | `""` | Non-whitespace, <=256 |
| | `command` | `""` | Non-whitespace, <=128; add-ons must reference a declared command id |
| | `order` | 0 | -10000..10000 |
| `commands[]` | `id` | `""` | Non-whitespace, <=128, unique ordinal per plug-in |
| | `actions` | `[]` | <=512; no nulls; each `{type:string, arguments:object}`; null `type` -> `""` |

Supported action types: `showMessage`, `openUrl`, `addImagery`, `enableNonTextInputImeGuard`, `manageOsmAccounts`, `downloadOsm`, `uploadOsm`, `openPythonTerminal`.

- **Add-ons:** every command action is validated at manifest read: type supported; `arguments` is a JSON object; `showMessage` needs non-empty string `message`; `openUrl` and `addImagery` need non-empty string `url`; `openPythonTerminal` needs non-empty string `command`; `openUrl.url` must be an absolute `http`/`https` URI. `enableNonTextInputImeGuard`, `manageOsmAccounts`, `downloadOsm`, `uploadOsm` only require an object (`{}` valid; arbitrary extra arguments are **not** rejected).
- **Native/process:** manifest command actions are **not** validated at read time (only ids/count/null); actions arrive over RPC and are validated per response (1.9). Menus/toolbars need not reference a declared command for non-add-ons.
- Add-ons must have no `runtime.entry` and no hooks. Icon/description remain mandatory. `runtime.hostActions` authorizes RPC-returned actions only; add-ons do not declare it.

Source validation order: JSON5 decode -> collection normalization/null/count checks -> schema/id/name/version -> icon -> description -> kind rules -> hooks -> counts -> command ids and add-on actions -> menus -> toolbar. Failures are `PluginManifestException`; tests assert substrings `icon`, `description`, `escapes`, `location`, `tooltip`, `unknown command`, `order`.

macOS image handling: use ImageIO to get frame count/pixel sizes before decoding; accept only the listed extensions (no SVG/GIF); decode thumbnails only for display. Support ICO via ImageIO if it works on 10.13, else a small ICO parser or an explicit validation error.

### 1.4 Package limits and archive extraction

| Limit | Value |
| --- | --- |
| Manifest / icon / description | 1 B..256 KiB / 1 B..2 MiB / 1 B..64 KiB |
| Files / total uncompressed size | 10,000 regular files / 512 MiB |
| RPC stdout or stderr line | 1,048,576 bytes |
| Actions per RPC response | 512 |

Accepted sources: path named `plugin.json5` (case-insensitive; its parent directory is the package), `.zip`, `.wosm-plugin`, `.jar`. All archives are ZIP. Source flow: create temp dir; open central directory; resolve each entry under root and reject `..`/rooted traversal; create directories; count files and declared `entry.Length` against limits; extract files (duplicates fail). If root `plugin.json5` is absent and the file is `.jar`, discard the temp dir and run the JOSM wrapper builder (1.14); otherwise missing manifest is an error. Directory packages are copied only after enumeration rejects symlinks/reparse points anywhere. The whole directory is copied, including files not declared in the manifest.

**macOS hardening (mandatory; source checks are Windows-shaped):**

- Use a pure Swift/C ZIP reader (5.3). Treat `\` as a separator, reject leading `/`, drive letters, NUL, `.`/`..` components after normalization, and duplicates after normalization including case-insensitive collisions. Never invoke `unzip`/shell.
- Reject ZIP entries whose Unix mode is a symlink or special file. Extract with `openat`/`O_NOFOLLOW` or equivalent component checks; reject symlinks on the package root as well as children when enumerating/reading.
- Zip bombs: source trusts central-directory sizes. Stream decompression and enforce declared **and actual** bytes (per entry and cumulative), a compression-ratio cap (for example 200:1; test it), path-length limits, and CRC-32. Reject encrypted entries and methods other than stored (0)/deflate (8). Support ZIP64 or reject cleanly.
- Directories `0700`, files `0600`; preserve only sanitized executable bits, never setuid/setgid/sticky.
- Quarantined downloads: do not silently propagate `com.apple.quarantine` into `Plugins/`. Clear it after explicit consent/trust or leave it for macOS policy; document. Skip Finder sidecars (`._*`, `.DS_Store`) when copying (see fingerprint caveat 1.5).
- No 7z/RAR/tar/dmg/nested archives. `.7z` fails with `Select plugin.json5, a .wosm-plugin package, a .zip package, or a .jar package.` A `.jar` is only ZIP. A `.jar` containing root `plugin.json5` is installed as a normal package (tested).

### 1.5 Package fingerprint

`PluginPackageFingerprint.Compute(dir)` hashes native packages and installed consent targets with SHA-256:

1. Enumerate all regular files recursively; reject symlinks/reparse points; enforce 10,000 files / 512 MiB by actual sizes.
2. Relative paths use `/`; sort by **UTF-16 code-unit ordinal** (not localized/filesystem order).
3. For each file feed: `int64-le(UTF-8 path byte length)`, UTF-8 path bytes, `int64-le(file content length)`, file bytes. Length prefixes matter: test requires `a="x\0b\0y"` != `a="x",b="y"`.
4. Emit 64 lowercase hex chars. Empty directories ignored; content length from the opened file. Re-check sizes to avoid TOCTOU.

Hash input must stay byte-identical to source if cross-platform comparison is ever needed. Source includes every file, including `.DS_Store`/`._*`; if the installer filters those when copying, the hash still covers all files present in the installed directory. Do not normalize Unicode paths unless both platforms change; APFS may return NFD.

### 1.6 Trust store (`plugins.state.json`)

Native plug-ins only. Canonical JSON (PascalCase written; case-insensitive read acceptable):

```json
{
  "Plugins": {
    "org.example.native": {
      "Enabled": true,
      "Fingerprint": "<64 lowercase hex>"
    }
  }
}
```

`IsTrusted` requires record exists, `Enabled == true`, fingerprint equal `OrdinalIgnoreCase`. Missing file -> empty state; read/parse error -> log and empty state (fail closed, all executable become untrusted). `Trust` overwrites record and saves atomically via `AtomicFile` semantics: temp `<dir>/.<filename>.<guid:N>.tmp`, rename over target, delete temp on failure (existing file preserved). Trust records are never pruned automatically: manually deleting and reinstalling an identical native package reuses trust without prompt; add explicit untrust on uninstall. `TrustAndReloadAsync(id)` only checks a descriptor with a manifest exists, trusts the current native fingerprint, and reloads; the UI enables it only for `Untrusted`.

### 1.7 Install, trust, reload, uninstall

1. UI picks/drops exactly one `.json5`, `.zip`, `.wosm-plugin`, or `.jar`.
2. `Installer.Inspect(source)` extracts (a second time for `Install`), validates the manifest, returns `RequiresCodeExecutionConsent = (kind == native)`.
3. Native: warning Yes/No default No (`NativeRiskMessage`). Other kinds: no prompt in source.
4. `Installer.Install(source, allowCodeExecution)`: re-extract/validate; native without consent throws `PluginConsentRequiredException("Plugin '<name>' contains executable code and requires explicit consent.")`; create `Plugins/`; target `<Plugins>/<manifest.id>`; if target exists throw `IOException("Plugin '<id>' is already installed.")` (no upgrade); reject target inside source; copy all files with limits/symlink checks; re-read installed manifest; trust `SHA-256(target)` for native with consent; return manifest + install dir. Any failure deletes the target directory and rethrows.
5. `Host.ReloadAsync()`, refresh UI. Changed/new native fingerprint -> `Untrusted` + Trust button. Reload button rescans. No enable toggle or uninstall UI exists in source.

**macOS consent (port decision):** without AppContainer, process plug-ins are not contained (1.15). Require the explicit warning/consent for **both** `process` and `native`, defaulting No; keep fingerprint trust for native. Document the difference.

**Uninstall (new; no C# reference):** add a confirmed action: verify the real directory is a direct non-symlink child of `Plugins/`; dispose/kill its runtime or reload without it; move to Trash or delete; remove trust record and sessions; reload. Never delete a path derived from manifest fields.

### 1.8 Host model, reload, lifecycle

`PluginHost` owns `Installer`, descriptors (`PackageDirectory`, `Manifest?`, `IconPath`, `Description`, `Status`, `Error`), and loaded runtimes. Status: `Loaded`, `Untrusted`, `Failed`. Before manifest parse, `Id`/`Name` are the directory basename, `Version=""`, `Kind="unknown"`, icon/description empty. `Id/Name/Version/Kind` otherwise come from the manifest.

`ReloadAsync` (serialized): dispose loaded runtimes in reverse (errors logged); clear lists; create plug-ins dir; enumerate direct subdirectories sorted ordinal; skip dirs without `plugin.json5`. For each: read manifest, resolve icon/description, add descriptor as `Failed`. If id was already seen, throw `Duplicate plugin id '<id>'.`; that second descriptor remains `Failed` with that error while the first stays. Native: fingerprint + trust check; untrusted sets `Untrusted` and skips (no error). Process/add-on: create runtime and `InitializeAsync`. Success -> `LoadStatus.Loaded`. Any exception -> dispose runtime (sends `shutdown` once the transport has started), set `Failed`, `Error=ex.Message`, log and continue. Cancellation propagates; already loaded stay until next reload/dispose.

`MenuContributions` = loaded only, manifest order. `ToolbarContributions` = loaded only, host-sorted by `Order` then plugin id ordinal; UI re-sorts by `Order`, plugin display name (current culture), command ordinal. `PublishAsync(hook, payload)` serializes `payload ?? {}` once, calls hook on a snapshot sequentially, wraps each action as `{PluginId, PluginName, Action}`; per-plugin errors are logged and skipped unless cancellation. `ExecuteCommandAsync(pluginId, commandId, payload)` throws `"Plugin '<id>' is not loaded."`; if descriptor failed with error, `"Plugin '<id>' failed to load: <error>"`; else runtime executes. Add-ons return declared actions or empty; RPC runtimes always send `command.execute`. UI shows command exceptions in an error dialog; optional-command helper requires `Status == Loaded` and swallows errors.

Lifecycle: startup -> `ReloadAsync` -> `PublishAsync("application.started")`, actions applied at main-window load. Window loaded -> refresh menus/toolbar -> apply startup actions -> publish `"mainWindow.loaded"` with `{"title": <window title>}` -> apply actions. Exit -> synchronously publish `"application.stopping"` then dispose host. macOS must terminate asynchronously with a bounded deadline (`NSApp.reply(...)`), never block the main thread on plug-in I/O. Host does not serialize commands against reload; stale senders get not-loaded/transport errors.

### 1.9 JSON-RPC protocol (process and native)

Protocol version `1`, JSON-RPC 2.0. Request ids are integers starting at 1, incremented for every call (`initialize`, each hook, each command, `shutdown`). Calls serialize; timeout is `runtime.timeoutMilliseconds`. Wire request: `{"jsonrpc":"2.0","id":N,"method":"...","params":{...}}`. Successful result shape: `{"jsonrpc":"2.0","id":2,"result":{"actions":[{"type":"showMessage","arguments":{"message":"Ready"}}]}}` (or `"result":null`, `"result":{}`).

| Method | `params` | Result |
| --- | --- | --- |
| `initialize` | `{"protocolVersion":1,"host":{"name":...,"version":...},"plugin":{"id":...,"version":...,"packageDirectory":...}}` | Actions ignored; response validated |
| `hook` | `{"name":"<hook>","payload":<JSON>}` | Actions applied |
| `command.execute` | `{"command":"<id>","payload":<JSON>}` | Actions applied |
| `shutdown` | `{}` | Ignored |

`host.name`/`version` are the entry assembly's name/version in source (`WPF-OpenStreetmap-Editor`); macOS sends `"WOSM"` and the app marketing version. `hook` is sent only if the manifest's `hooks` contains the exact name. `payload` defaults to `{}`. `initialize` runs after transport start; `shutdown` runs from `DisposeAsync` only if start succeeded, with `CancellationToken.None` but still the manifest timeout; failures are logged. `packageDirectory`: process -> session copy; native -> installed package directory (native transport reports no copy). Add-ons never use RPC.

Response validation (`PluginRpcRuntime.InvokeAsync`), all failures `InvalidDataException("Plugin '<id>' returned invalid JSON-RPC: <reason>.")`:

- JSON parse failure: reason `the response is not valid JSON (<msg>); first output: "<preview>"`; preview = first 160 chars + `...`, passed through `Logger.RedactSensitiveData` then JSON-quoted.
- Root must be object; `jsonrpc` must be string `"2.0"`; `id` must be an integer JSON number equal to request id; exactly one of `result` and non-null `error` must exist (`error:null` counts absent; missing result too -> reject).
- Valid error object requires int32 `code` and string `message`, else invalid; valid error throws `InvalidOperationException("Plugin '<id>' RPC error <code>: <message>")`.
- `result:null` -> empty actions. Otherwise result must be object; optional `actions` array (missing/null -> empty), <=512 entries; each entry non-null object with valid supported type and valid arguments; every returned type must be listed in `runtime.hostActions` else reject with `host action '<type>' was not declared in runtime.hostActions`. Invalid/null/undeclared actions reject the **entire** response. Extra fields are ignored.
- Test-asserted reasons: `the response id must be an integer`, `response id <got> does not match request id <expected>`, `the jsonrpc property must be "2.0"`, `the response must contain exactly one of result or error`, `the result must be an object or null`, `the result contains too many host actions`.
- No server-initiated RPC, notifications, batching, or callbacks. Diagnostics belong on stderr; unsolicited stdout lines can break matching.

`Logger.RedactSensitiveData` masks values in query params (`access_token`, `token`, `key`, `api_key`, `subscription-key`), JSON string fields (`accessToken`, `access_token`, `token`, `apiKey`, `api_key`, `subscription-key`), and `Authorization`/`X-API-Key` headers with `***`.

### 1.10 Process transport

**Source (Windows):** `.py` entries locate `python.exe`, stage a Python runtime in the session, and run `python.exe -E -s -u -X utf8 <session-entry> <args>`; other entries run directly. Package is copied to a per-session directory (cwd). AppContainer has no capabilities/network; Job object limits 1 process, enforces memory, blocks clipboard/desktop/global UI, kills on close. Environment is rebuilt: `APPDATA`, `COMSPEC`, `LOCALAPPDATA`, `PATH=<system>;<windows>`, `PATHEXT`, `PROCESSOR_ARCHITECTURE`, `SYSTEMROOT`, `TEMP`, `TMP`, `USERPROFILE`, `WINDIR`. Setup failure fails load; no fallback. Source throws `PlatformNotSupportedException` off Windows; macOS replaces this.

**Framing (both):** one compact JSON request + newline per call, UTF-8, no BOM, flushed (`\n` on macOS; source uses `StreamWriter.NewLine`). Read stdout as strict UTF-8 `\n` lines, stripping one trailing `\r`; max 1,048,576 bytes per line including `\r`; overlong line, invalid UTF-8, or bad framing fails and kills the process. A partial final line at EOF is accepted by the line reader.

- **Response search:** inspect at most 32 lines per request. Any JSON object with string `"jsonrpc":"2.0"` is treated as the response (id/method checked later); blank lines are skipped but count; non-blank non-protocol lines log `Plugin '<id>' stdout: <line>` and are skipped, first retained. Up to 31 noise lines are tolerated. EOF or 32 non-responses throw `InvalidDataException`/`EndOfStreamException` including `first non-protocol output: "<redacted 160-char preview>"` or `too many blank output lines`; earlier noise lines are omitted.
- **Process exit:** if already exited before a call, `EndOfStreamException("Plugin process '<id>' exited with code <n>.")`.
- **stderr:** drained in background with the same 1 MiB line limit; non-blank logs `Plugin '<id>' stderr: <line>`; oversized/invalid UTF-8 kills the process; draining stops when the process exits (tail may drop).
- **Failure/dispose:** timeout/cancel/any error kills the process tree; timeout -> `TimeoutException("Plugin process '<id>' did not respond in <ms> ms.")`; caller cancellation -> cancellation. Dispose closes stdin, waits 2 s, kills the tree if needed, joins stderr, disposes, deletes session (errors logged).

**macOS target (posix_spawn; no `sandbox-exec`):**

1. **Session copy:** per load create `0700` `<AppSupport>/PluginSessions/<sha256(id)[0..16]>/<uuid>/package`; copy installed package (preserve exec bits; same symlink/size limits); create `home/`, `tmp/`. Execute only from the copy; never write the installed package. Delete on dispose; clean stale sessions at startup. Failure to set up fails the load.
2. **Argv:** `.py` -> resolved Python 3 absolute path + `["-I","-u","-X","utf8",<session-script>,...manifest.arguments]` (`-I` implies `-E`/`-s` and strips cwd/script dir from `sys.path`; document for multi-file plugins). Mach-O -> verify regular, exec bit, Mach-O magic and compatible arch; exec with `[<session-entry>,...manifest.arguments]`. Never shell, never PATH-search entry, no arbitrary shebangs.
3. **Spawn:** use `posix_spawn` (never `fork` in a multithreaded GUI). Ship signed helper `WOSM.app/Contents/Helpers/wosm-plugin-launcher` (C/ObjC) and spawn it: parent creates 3 pipes and closes others (`POSIX_SPAWN_CLOEXEC_DEFAULT` if present on 10.13; otherwise close in helper), sets `POSIX_SPAWN_SETPGROUP` pgroup 0 (child becomes group leader), dup2 pipe fds to 0/1/2 via file actions. Helper takes `--cwd <package>`, rlimit options, env, target argv; calls `setrlimit`, `chdir`, `execve(target, argv, envp)`. Do not assume `posix_spawn_file_actions_addchdir_np` exists on 10.13. Helper control args are not passed to the plug-in; helper setup failure exits 127 with stderr and becomes a load error.
4. **Environment allowlist** (built from scratch; host `PATH` is used only to locate Python before spawn):

   | Variable | Value |
   | --- | --- |
   | `PATH` | `/usr/bin:/bin:/usr/sbin:/sbin` |
   | `HOME` | `<session>/home` |
   | `TMPDIR`, `TEMP`, `TMP` | `<session>/tmp` |
   | `LANG`, `LC_ALL` | `en_US.UTF-8` |

   Never pass tokens, Keychain helpers, SSH agent, `DYLD_*`, `PYTHON*`, `JAVA_*`, Xcode/proxy vars. Add any runtime-required variable to this table explicitly.
5. **rlimits/memory:** helper sets `RLIMIT_CORE=0`, `RLIMIT_NOFILE=1024`, `RLIMIT_AS=memoryLimitMegabytes*1MiB`. Because Windows' limit is commit memory and JVMs reserve multi-GiB virtual space, exempt the Java bridge from `RLIMIT_AS` (or grant virtual headroom) and enforce via parent-side physical-footprint sampling (`proc_pid_rusage`/`ri_phys_footprint` every 100-250 ms); kill the process group on sustained excess. Sampling failure is advisory, not permission to skip limits.
6. **Termination:** timeout/framing error -> `SIGKILL` to `-pgid`; reap with `waitpid`. Disposal: close stdin, wait 2 s, `SIGTERM` group, 250 ms grace, `SIGKILL`, reap, delete session. `setsid` children escape the group; there is no ActiveProcessLimit=1 equivalent (1.15).
7. **No containment claim:** this yields a private copy, cleared env, rlimits, cwd/temp, and group cleanup—not filesystem, network, UI, or child-process containment. Reflect in consent/docs.

### 1.11 Python interpreter locator and runtime staging

Source searches `PATH` in order for `python.exe` (expands `%VAR%`, trims whitespace/quotes, `File.Exists`), returns first hit, else throws `"Python process plugins require python.exe on PATH. Install Python 3.11+ or make python.exe discoverable."`; no version check. Windows staging copies into `<session>/PythonRuntime`: `python*.dll`, `python*.zip`, `python*._pth`, `vcruntime*.dll`, the interpreter, recursive `DLLs/` and `Lib/`; excludes `.pyc` and directories `__pycache__`, `site-packages`, `test`, `tests`; rejects symlinks; limit 5000 files / 256 MiB; runs the staged interpreter.

macOS: search host `PATH` for executable `python3`, then `python`; Finder-launched PATH is minimal, so also check `/usr/local/bin/python3`, `/opt/homebrew/bin/python3`, `/Library/Frameworks/Python.framework/Versions/Current/bin/python3`. Reject `/usr/bin/python3` if it is the Xcode CLT stub. Verify once per process by running the candidate with a sanitized env: `-c "import sys; raise SystemExit(0 if sys.version_info >= (3,11) else 1)"`; reject Python 2. Do not stage stdlib/interpreter; invoke the absolute path with `-I -u -X utf8` and the session script. Host-selected interpreter symlinks (framework/Homebrew) are trusted infrastructure, not package content. Error text names `python3` and 3.11+.

### 1.12 Native plug-in transport

macOS native entries are Mach-O `.dylib`; use Objective-C/C (`WOSMNative`) for `dlopen`/`dlsym`/`dlclose`. `Sources/WOSMNative/include/wosm_plugin.h` matches `sdk/native/wosm_plugin.h`:

```c
#define WOSM_PLUGIN_ABI_VERSION 1
int   wosm_plugin_abi_version(void);
char* wosm_plugin_invoke(const uint8_t* request_utf8, int32_t request_length);
void  wosm_plugin_free(char* response_utf8);
```

- Export is visibility-default; C calling convention; JSON UTF-8; same JSON-RPC methods/validation as process (1.9). No host callbacks.
- Start: `dlopen(entry, RTLD_NOW | RTLD_LOCAL)` (never `RTLD_GLOBAL`); `dlsym` all three; call `wosm_plugin_abi_version()` and require `1`, else unload and fail. Missing symbol/load error fails load; unload on failure. Serialize calls.
- Invoke: encode request to UTF-8 bytes (exact length, not NUL-terminated); pass pointer valid for the call (plug-in must not retain it). Null response -> error `Native plugin '<id>' returned a null response.` Response must be NUL-terminated valid UTF-8; copy/validate before freeing; invalid -> `InvalidDataException`. Call `wosm_plugin_free` exactly once for every non-null response **even if copy/UTF-8 validation fails**; free request copy in all paths. Never pass plug-in memory to host `free`; contract is plug-in heap allocation, though the plug-in owns `free` and may choose a no-op for static storage if documented.
- Timeout/cancel: run invoke on a worker queue and wait the runtime timeout. In-process calls cannot be cancelled safely. If deadline/cancellation fires while still running, set `canUnload=false`, fail later calls with `Native plugin '<id>' is unavailable after a timed-out in-process call.`, and **never** `dlclose`, even on dispose; thread/mapping remain until process exit. If cancellation arrives after completion, unloading is allowed. `shutdown` is an ordinary RPC invoke; if it times out, the library leaks. A hung/crashing native call can hang/crash WOSM.
- Dispose: clear pointers; `dlclose` only if unloadable; keep mapping otherwise. Send `shutdown` first.
- Signing/packaging: verify Mach-O type/arch; Gatekeeper/hardened runtime library validation blocks third-party dylibs unless the app has `com.apple.security.cs.disable-library-validation` or the dylib is same-Team-ID signed (and notarized where required). Arbitrary native plug-ins realistically require disabling library validation; downloaded quarantined dylibs may need quarantine cleared after consent. Coordinate with release spec.

### 1.13 Add-ons, host actions, UI contributions

Add-on runtime: initialize no-op; hooks empty; command lookup by ordinal id returns declared actions, unknown id empty. Host applies returned actions sequentially after hooks/commands/startup.

| Action | Manifest arguments | Source host behavior | macOS |
| --- | --- | --- | --- |
| `showMessage` | object; non-empty string `message`; optional string `title` | Info dialog; title = `title` or plug-in name; missing message renders `""` | `NSAlert` |
| `openUrl` | object; non-empty `url`, absolute `http`/`https` | Revalidated; open browser | `NSWorkspace.open` |
| `addImagery` | object; non-empty `url`; optional `type` (default `xyz`) | `LoadLayer(type ?? "xyz", url)`; source does **not** enforce URL scheme in manifest validation — port should require `http`/`https` and tile-source safety checks | imagery loader |
| `enableNonTextInputImeGuard` | any object | Attach IME guard idempotently | implement via InputSource APIs or no-op success |
| `manageOsmAccounts` | any object | Show accounts dialog | accounts window |
| `downloadOsm` | any object | Run download workflow | download workflow |
| `uploadOsm` | any object | Run upload workflow | upload workflow |
| `openPythonTerminal` | object; non-empty `command`; optional `title`, `intro` | Open terminal (title = `title` or name, intro default empty); each entered line calls `ExecuteCommandAsync(pluginId, command, {code})`; only returned `showMessage.message` values append to output | terminal window over RPC |

Missing/non-string args read as null; no coercion. Undeclared/invalid RPC actions fail the response; add-on actions were validated earlier. Menus (`tools`): appended before separator in loaded order; header = label, tooltip = plug-in name; click executes command with `{}` payload. Toolbars (`main`; UI compares case-insensitively): button height 34, min width 34/96 (without/with label); tooltip fallback name; accessible name = tooltip; 18 px Lucide icon (puzzle fallback defensive only); optional label. Refresh at window load and after closing Plugins window. macOS: bundle a Lucide-name-to-image/codepoint table from the same icon-pack version; validation and rendering use that table, not SF Symbols names.

### 1.14 Java/JOSM compatibility packaging

`JavaSupportRuntimeLocator` (Windows): override `WOSM_JAVA_BRIDGE_DIR` if `<dir>/wosm-java-plugin-bridge.exe` exists; else `WOSM_JAVA_BRIDGE_EXE` parent if that file exists; else candidates under app base: `JavaSupport`, `JavaSupport/wosm-java-plugin-bridge`, base; else `FileNotFoundException` mentioning `scripts/build-java-plugin-support.ps1` and `WOSM_JAVA_BRIDGE_DIR`. Constants: dir `java-support`, exe `wosm-java-plugin-bridge.exe`, relative `java-support/wosm-java-plugin-bridge.exe`.

When a `.jar` has no root `plugin.json5`, `JavaPluginPackageBuilder.CreatePackage(jar, tempPackage)`:

1. Open JAR as ZIP; read `META-INF/MANIFEST.MF` or root `MANIFEST.MF` (case-sensitive lookup). Parse `Name: value` with line continuations starting with one space, CRLF/LF normalized, keys case-insensitive, values trimmed. Missing manifest errors; missing/blank `Plugin-Class` -> `"The .jar package is neither a WOSM plugin archive nor a JOSM plugin with Plugin-Class metadata."`
2. Copy located bridge runtime recursively into `java-support/`; copy JAR into `josm-plugins/<sanitized filename>` (replace Windows-invalid filename chars with `-`; fallback `plugin.jar`).
3. Optional local JOSM core from `%LOCALAPPDATA%/JOSM/app/{josm-custom.jar,josm.jar}` (first hit) into `josm-core/`; absence okay.
4. Icon: if `Plugin-Icon` has a supported extension and names a JAR entry sized 1 B..2 MiB, extract as `icon.<ext>`; else built-in 1x1 PNG `icon.png`.
5. `description.md` (UTF-8 no BOM): `# <display name>`, optional `Plugin-Description`, bridge note, bullets for class, required main version (`Plugin-Mainversion`), author, link.
6. Generated `plugin.json5` (JSON5, generated):
   - `id` = `org.wosm.josm.` + lowercased `Plugin-Class` (or jar stem) with runs outside `[a-z0-9.-]` replaced by `-`, trimmed `-.`, `..` collapsed, fallback `plugin`. If prefix+part exceeds 128, take at most `128 - len(prefix) - 13` chars, trim `-.`, append `-` + first 12 hex of `SHA-256(original source)`. `name` = simple class name minus a trailing `Plugin`, else jar stem; escape `'`/`\`.
   - `version`: `Plugin-Version` if semver; non-negative integer `N` -> `N.0.0`; else `0.1.0+josm.<first 12 hex SHA-256(jarPath)>`.
   - Fields: `icon`, `descriptionFile: 'description.md'`, `kind: 'process'`, `hooks: ['application.started','application.stopping']`, `runtime: { entry: 'java-support/wosm-java-plugin-bridge.exe', arguments: ['--plugins','josm-plugins','--josm-core','josm-core'], hostActions: ['showMessage'], timeoutMilliseconds: 10000, memoryLimitMegabytes: 1536 }`, menu `{location:'tools', label:'JOSM: <name>', command:'josm.inspect'}`.
   - No `commands[]`; `josm.inspect` is the only command the bridge source recognizes. The bridge owns JVM startup, JOSM core/API selection, Swing dispatch, JAR discovery, and translation.
7. A JAR with root `plugin.json5` is installed as a normal package, not wrapped (tested with an add-on zip named `.jar`).

**macOS Java adaptation:**

- Ship a macOS `jpackage` app-image or equivalent signed launcher named `wosm-java-plugin-bridge` under `JavaSupport/`; update locator constants/env docs (`WOSM_JAVA_BRIDGE_DIR`/`_EXE`); also search `Contents/Resources/JavaSupport`.
- macOS app-images are `.app` bundles with symlinks and nested signatures, while packages/session copies reject symlinks. Either materialize internal symlinks (reject escaping links, re-sign after materialization, preserve exec bits) before copying into `java-support/`, or define a separate trusted-runtime staging path preserving the sealed bundle; do not silently relax package checks. `runtime.entry` becomes the bundle launcher (e.g. `java-support/wosm-java-plugin-bridge.app/Contents/MacOS/wosm-java-plugin-bridge`).
- JOSM autodetection path becomes `~/Library/Application Support/JOSM/app/...` (verify; optional).
- **10.13 risk:** `jpackage` needs JDK 14+, and modern JDK builds commonly require macOS 10.14/10.15+. Verify the JVM on 10.13; if it cannot start there, disable `.jar` installation and bridge commands on 10.13 with a clear "requires newer macOS" error, never crash the host. Use a universal JDK for a universal app (or per-arch Java support).
- JVM virtual reservations interact with `RLIMIT_AS` (1.10). Ensure the bridge keeps stdout to exactly one JSON-RPC line and all JOSM logging on stderr.

### 1.15 Sandboxing and security: Windows vs macOS 10.13

| Control | Windows source | macOS 10.13 target | Residual risk |
| --- | --- | --- | --- |
| Filesystem | AppContainer, no capabilities, profile copy | Fresh `0700` session copy, cwd/temp/HOME redirected | **No read/write containment**; same-user files readable |
| Network | No capability | None | Full network |
| Processes | Job ActiveProcess=1, kill on close | Process group kill | Child can `setsid`/escape |
| Memory | Job commit limit | `RLIMIT_AS` + footprint sampler | JVM exception/headroom; sampler best-effort |
| UI/clipboard | Job UI restrictions | None | Can open windows/touch clipboard/TCC APIs as WOSM |
| Environment/fds | Allowlist + explicit 3 handles | Allowlist + CLOEXEC/close; 3 pipes | Low if tested |
| Trust | Native fingerprint | Native fingerprint + **recommended process consent** | No kernel containment for process plug-ins |
| Fail closed | Yes | Yes | Low; re-check hash after copy |

Do not describe process plug-ins as sandboxed on macOS. `sandbox-exec` is deprecated and unsuitable as a guarantee; App Sandbox would constrain the whole editor or grant the plug-in the editor's broad access and complicates CLI sharing. Real containment needs a newer-OS mechanism (Endpoint Security, sandboxed helper, VM/container). Keep package limits, read-only installed package, session copy, cleared env, rlimits, process-group cleanup, and `hostActions` allow-list for all process plug-ins. Never run Python/Java as native to dodge process handling.

## 2. Command-line interface

### 2.1 Mode selection (`Program.Main` -> `AppCommandLine.Parse`)

| Input | Mode | Arguments |
| --- | --- | --- |
| No arguments | GUI | `[]` |
| First token `gui` or `launch` (case-insensitive) | GUI | all remaining tokens, unvalidated |
| **Every** token is a full-screen flag below | GUI | tokens unchanged |
| Anything else (`help`, `--help`, `-h`, `/?`, etc.) | CLI | all tokens |

Full-screen flags (case-insensitive): `--fullscreen`, `--full-screen`, `-fullscreen`, `-full-screen`, `/fullscreen`, `/full-screen`, `--maximized`, `-maximized`, `/maximized`. Thus `WOSM --maximized` opens GUI; `WOSM --fullscreen help` is CLI and fails; `WOSM gui --help` opens GUI. `launch` is undocumented in help. CLI mode calls `CliApplication.RunAsync(args)`, returns its exit code synchronously. GUI mode on Windows calls `FreeConsole` first.

macOS: parse argv before touching AppKit; CLI must work headless (no WindowServer/Dock) using Foundation only. Do not call `FreeConsole`; preserve terminal stdio. Strip Finder/AppKit-only args (`-psn_*`, and ignore `-NS*`/`-Apple*` user-default args for mode selection) before dispatch; keep the table for user args. GUI startup flags feed `WindowStartupService`: start maximized if saved state or flag; normal size capped to 80% of work area and centered.

### 2.2 Commands and grammar

`WOSM [command] [options] [positionals...]`. First token lowercased: `help`, `import`, `convert`, `download`, `changeset`, `upload`; unknown command -> usage error. No tokens, or first token `-h`/`/?`, returns Help before option parsing. First token `help` creates Help but **still parses trailing tokens as options** (positionals ignored; an unknown or ill-formed trailing option still fails). `--help`/`-h`/`/?` in the option list immediately switches to Help and skips remaining parsing and validation (errors in earlier options still win).

| Command | Required | Positional fallbacks | Network |
| --- | --- | --- | --- |
| `help` | none | n/a | no |
| `import` | `--input` | `input[0]` | no |
| `convert` | `--input`, `--output` | `input[0]`, `output[1]` | no |
| `download` | `--bbox`, `--output` | no `--bbox`: `bounds[0]`; `output[1]` | yes |
| `changeset` | `--input`, `--output` | `input[0]`, `output[1]` | no |
| `upload` | `--input`; real upload also `--yes`, `--comment`, credential | `input[0]` only (others ignored) | only non-dry-run |

Option tokens match case-insensitively (aliases too); values are the next token verbatim even if it starts with `-`; `--name=value` unsupported; `/` tokens other than `/?` are positionals. Last occurrence wins for single-value options.

| Option / aliases | Value | Commands | Rules/default |
| --- | --- | --- | --- |
| `--input`, `-i` | path | import, convert, changeset, upload | |
| `--output`, `-o` | path | convert, download, changeset, upload dry-run | |
| `--bbox` | `minLon,minLat,maxLon,maxLat` | download | four comma-separated invariant floats, empty pieces dropped; exactly 4; no range/order check here |
| `--api-base-url`, `--api` | URL | download, upload | sets `ApiBaseUrlSpecified=true` |
| `--comment`, `-m` | text | upload | non-whitespace required for real upload; no local length check |
| `--token` | token | upload | trimmed; highest precedence |
| `--token-env` | env var name | upload | defaults to `OSM_ACCESS_TOKEN` |
| `--changeset-id` | int64 >= 0 | changeset, upload preview/dry-run | default 0; real upload overrides |
| `--feature-id` | `id[,id...]` | document commands | repeatable, comma-split/trimmed, empties dropped, accumulated |
| `--tag` | `key=value` | document commands | repeatable; first `=` splits; both sides non-empty; value may contain `=` |
| `--max-features` | positive int32 | document commands | default `1,000,000`; invariant; <=0/overflow rejected |
| `--max-coordinates` | positive int32 | document commands | default `8,000,000` |
| `--force`, `-f` | flag | convert, download, changeset, upload dry-run+output | overwrite allowed |
| `--yes`, `-y` | flag | upload | sets `ConfirmWrite`; no prompt |
| `--dry-run` | flag | upload | no network; output optional |
| `--treat-input-as-new` | flag | document commands | clear imported OSM ids/history |
| `--help`, `-h`, `/?` | flag | all | Help immediately |

Quirks: options parse in order, positionals assign after; extras silently ignored except mappings above. `download --bbox ... data.osm` fails (positionals[0] is only bounds when `--bbox` absent; output must be `--output` or `positionals[1]`). `--feature-id ""` adds nothing; no ids+no tags means **no filtering**. Missing/whitespace `--input`/`--output` fails validation. Required messages: `import requires --input.`, `convert requires --input.`, `convert requires --output.`, `download requires --bbox minLon,minLat,maxLon,maxLat.`, `download requires --output.`, `changeset requires --input.`, `changeset requires --output.`, `upload requires --input.` `--bbox` uses `double.TryParse(Float, InvariantCulture)` so exponents pass and `NaN`/`Infinity` parse then fail download validation. Empty argv values (`--comment ""`) are accepted by parsing and rejected by later checks.

### 2.3 Document loading, selection, `--treat-input-as-new`

Document commands call the spatial import pipeline with `MaxFeatures`/`MaxCoordinates` (defaults 1,000,000 / 8,000,000; GUI defaults differ: 250,000 / 2,000,000). Input format by case-insensitive extension: `.osm`, `.pbf`, `.shp/.dbf/.shx` (DBF/SHX require same-named `.shp`), `.geojson/.json`, `.gml`, `.kml`, `.kmz`, `.gpx`; else fail. Limit violations throw `SpatialDataLimitException` (exit 1). Document name = input filename; source format set.

Selection: ordinal id set + exact tag filter list. Both empty -> document untouched. Otherwise keep cloned features where (ids empty OR id in set) AND every filter matches `Attributes[key] == value` ordinal. Zero matches -> `InvalidDataException("No features matched the requested CLI selection.")` (exit 1). Filtered document keeps name/source path/source format/skipped count, copies features, marks clean. `--treat-input-as-new`: after selection clear each feature's `Osm`, document `Osm`, OSM history; set dirty. Produces creates for changeset/upload; also applied to import/convert without changing their output.

### 2.4 Command behavior and exact output

Stdout via `Console.Out`, errors via `Console.Error`; plain text, no color/progress bars. Features/coordinates/skipped/bytes use invariant `"N0"` grouping; change counts plain; bounds use round-trip `"R"`; printed paths are full paths.

**help** — stdout, exit 0. Keep source wording/sections, replacing the executable name in usage/error hint with `WOSM` (or `argv[0]`). Source text has title `WOSM Command Line`; usage lines for no args, `gui --fullscreen`, `import --input map.geojson`, `convert --input map.geojson --output map.gpx [--force]`, `download --bbox minLon,minLat,maxLon,maxLat --output data.osm [--api-base-url url]`, `changeset --input map.geojson --output preview.osc [--feature-id id] [--tag key=value]`, upload dry-run `--dry-run [--output preview.osc]`, and upload real `--comment "Add surveyed paths" --token-env OSM_ACCESS_TOKEN --yes`.

- Common options listed: `--feature-id`, `--tag`, `--max-features` (default 1000000), `--max-coordinates` (default 8000000), `--treat-input-as-new`, `--force`.
- Final warning: OSM upload is a real write and requires `--yes`, `--comment`, and a credential from `--token`, `--token-env`, `OSM_ACCESS_TOKEN`, or the active WOSM account.
- Help omits `--help`, `--api`, `--changeset-id`, `--token`, `--bbox` details, and `launch`, though all are accepted by the parser.

**import** — load and print, exit 0: `Name: <name>`, `Format: <enum>` (`OsmXml/OsmPbf/Shapefile/GeoJson/Gml/Kml/Kmz/Gpx`), `Features: <N:N0>`, `Coordinates: <N:N0>`, `Skipped: <N:N0>` (only >0), `Bounds: <minLon:R>,<minLat:R>,<maxLon:R>,<maxLat:R>` (only if valid). `--output` ignored.

**convert** — (1) `PrepareOutputPath(output, force)` before loading: full path; existing file and `!force` -> `IOException("Output file already exists: <path>. Use --force to overwrite it.")`; create parent dirs; (2) load; (3) `SpatialDataService.SaveAsync` chooses format from output extension and writes atomically (temp in same dir, replace); writable `.geojson/.json`, `.osm`, `.gpx`, `.kml`, `.gml`; `.pbf`, Shapefile, `.kmz`, unknown fail (`NotSupportedException`, exit 1); (4) print `Converted <N:N0> features to <full output path>.` Exit 0.

**changeset** — (1) `PrepareOutputPath`; (2) load; (3) `OsmChangeSerializer.Build(document, changesetId)` synchronizes OSM ids and emits `<osmChange version="0.6" generator="WPF-OpenStreetmap-Editor">` with only non-empty `<create>`, `<modify>`, `<delete if-unused="true">`; every primitive has `changeset="<id>"` (0 by default); zero total -> `InvalidDataException("No OSM changes were found in the selected input.")`; (4) UTF-8 no BOM, create-new unless force; (5) print `Wrote OSM change preview to <full output path>.` then `Changes: create=<n>, modify=<n>, delete=<n>, total=<n>`. No network/credentials/account store. Extension not checked (`.osc` conventional only).

**download** — (1) `PrepareOutputPath` (existing fails before network); (2) load active account only if no `--api-base-url`; base = explicit URL, else active account URL, else `https://api.openstreetmap.org/`; (3) `OsmApiClient.DownloadMapAsync` with injected `HttpClient` (default 3-minute timeout) and progress; (4) write raw bytes create-new unless force; (5) print `Downloaded <N:N0> bytes to <full output path>.`; exit 0.

- Bounds must satisfy `IsValid`, lon [-180,180], lat [-90,90], both spans non-zero (`OSM 下载范围无效。`). Area = lon span * lat span; >25 fails before network.
- Area <=0.25: GET `<apiBaseUrl>/api/0.6/map?bbox=minLon,minLat,maxLon,maxLat` (round-trip invariant, no spaces; base gets `/` appended if needed; base must be HTTPS or loopback HTTP). Area >0.25: direct GET `https://overpass-api.de/api/map?bbox=...` (public Overpass even for a custom API base).
- Standard API HTTP 400/413/414 -> retry Overpass once; both fail -> `OsmDownloadFallbackException` (message says both failed; fallback inner). Response capped at 128 MiB (`SpatialDataLimitException`; enforce while streaming on macOS).
- Progress enum `StandardApi`/`OverpassFallback`; print `Stage: <enum>` per report. Source `Progress<T>` can race with the final line on consoles; **macOS decision:** write stage lines synchronously before each request. No Authorization header/credentials for download. Account API URLs use the same HTTPS/loopback validation.

**upload** — (1) load; (2) build preview with `command.ChangesetId` (0 default), fail if zero — before `--yes`/`--comment` guards.

3. **Dry-run:** if `--output`, `PrepareOutputPath` + write XML + `Wrote dry-run OSM change preview to <path>.`; else `Dry run completed without contacting OSM.`; then always `Changes: create=<n>, modify=<n>, delete=<n>, total=<n>`; exit 0. Needs no `--yes`/comment/token/account and no network.
4. **Guards:** require `--yes` else usage error `Real OSM upload requires --yes. Use --dry-run or the changeset command to preview first.`; require non-blank `--comment` else `Real OSM upload requires --comment.`.
5. **Account/credential:** load account store unless (`--api-base-url` given AND at least one of `--token`, `--token-env` name, env `OSM_ACCESS_TOKEN` is non-blank); if loaded get active account. Base = explicit, else active URL, else default. Credential precedence: `--token` -> OAuth2 empty username + trimmed token; else env named by `--token-env` if non-blank else `OSM_ACCESS_TOKEN` -> OAuth2 empty username + trimmed token if non-blank; else active account credential from store (OAuth2 or BasicPassword). None -> usage error `Real OSM upload requires --token, --token-env, OSM_ACCESS_TOKEN, or an active WOSM account credential.` **Quirk:** explicit base + `--token-env EMPTY_VAR` (unset) skips store loading even with an active account, so fallback cannot run; resolve the env value before deciding in the port, with a test.
6. **Create changeset:** PUT `api/0.6/changeset/create` with XML tags `created_by=WPF-OpenStreetmap-Editor-<version>` (consider `WOSM-<version>` only if approved; keeping preserves tooling) and `comment`; server returns id. Rebuild changes with the real id.
7. **Upload:** `OsmChangeUploadCoordinator.UploadAsync` with strategy `SingleRequest` and chunk size 1000: POST `.osc` (supports compressed body); ensure `diffResult` covers every submitted primitive; HTTP 413 -> retry in chunks of <=1000 objects; `"Changeset bounding box size limit exceeded"` -> create a new changeset via callback and retry there (track all ids).
8. **Finish:** apply diff result in memory only; print `Uploaded OSM changes to changeset(s) <id>[, <id>...].` + summary; `finally` close every created changeset (PUT `api/0.6/changeset/<id>/close`, `CancellationToken.None`). Source close failure can mask the upload error — macOS logs close failures and rethrows the original. No prompts; `--output` is ignored for real uploads (not written or checked). `--changeset-id` affects only preview/dry-run; real upload creates its own changeset(s).

### 2.5 Exit codes, errors, cancellation

| Exit | Meaning | Stream |
| --- | --- | --- |
| 0 | Success, help, dry-run | stdout |
| 1 | Runtime error: I/O, limits, invalid data, network/API, unsupported format, empty selection, invalid output | stderr: message only, no stack |
| 2 | `CliArgumentException`: unknown command/option, missing/invalid option, missing required, missing `--yes`/comment/credential | stderr: message then `Run 'WOSM help' for usage.` (source `WPF-OpenStreetmap-Editor.exe help`) |
| 130 | `OperationCanceledException` from `RunAsync` | stderr: `Operation canceled.` |

`RunAsync` catches in order `CliArgumentException`, `OperationCanceledException`, `Exception`. Parse errors precede execution. Source `Program` installs no SIGINT handler; port should catch SIGINT/SIGTERM into the token so exit 130 and cleanup happen (second signal default), and handle `EPIPE`/ignore SIGPIPE for closed stdout. Never write errors to stdout; earlier stdout lines stay. Lower-layer error text is sometimes Chinese (spatial/API), while CLI-layer messages are English; preserve exit codes and key substrings tested (`--yes`).

### 2.6 Environment variables and credentials

| Variable | Used by | Behavior |
| --- | --- | --- |
| `OSM_ACCESS_TOKEN` | CLI upload | default token env; trimmed; whitespace ignored |
| name from `--token-env` | CLI upload | any env name; defaults to `OSM_ACCESS_TOKEN` |
| `WOSM_JAVA_BRIDGE_DIR` | Java locator | bridge dir; must contain executable |
| `WOSM_JAVA_BRIDGE_EXE` | Java locator | executable; parent used if exists |
| `PATH` | Python locator (host), sanitized child PATH | source `python.exe`; macOS `python3`/`python` |
| `TMPDIR`, `TEMP` | extraction temp | source `Path.GetTempPath()`, macOS temp dir |

No other env vars or `.env` files. Account metadata is `<AppSupport>/osm.accounts.json` (JSON array; `Id`, `DisplayName`, `ApiBaseUrl`, `AuthenticationMethod` `OAuth2`/`BasicPassword`, `UserName`, `IsActive`, OAuth fields; exactly one active, first if none marked). Secrets never go in that file: Windows Credential Manager target `WPF-OpenStreetmap-Editor/OSM/<accountId>`; macOS implements the store with Keychain generic passwords (service/target `WPF-OpenStreetmap-Editor/OSM/<accountId>` or documented equivalent, account = display name or username). CLI token/env paths must not touch Keychain. Keychain denied/missing -> nil credential; unexpected errors -> clear message; never plaintext fallback. Tests use an in-memory fake store; GUI and CLI share the backend. API base URLs for accounts and explicit flags must be HTTPS (HTTP only for loopback).

### 2.7 `DocumentExportPathService`

No I/O, no overwrite checks; extension includes leading dot:

- `CreateDefaultFileName(doc, ext)`: base = basename without extension of `doc.SourcePath ?? doc.Name`; blank -> `"map"`; return `base + ext`. Empty-string `SourcePath` does not fall back to `Name` (null-coalescing), yielding `map<ext>`.
- `CreateSiblingPath(doc, ext)`: null if `SourcePath` null/whitespace; `dir = dirname(fullpath(SourcePath))` (null -> null); base = source filename without extension, else `Name` stem if blank, else `"map"`; `dir/base+ext`.
- `CreateParentPath(doc)`: null if no source/dir; parent of source directory joined with original filename; null when directory has no parent (file directly in `/`).

`AtomicFile`: temp `<dir>/.<filename>.<guid:N>.tmp`; create dirs; move-overwrite on success; delete temp on failure, leaving existing file. Used by spatial saves, trust state, account metadata, settings, window state. macOS: rename(2) same volume; fsync file (and ideally directory) for durable state.

### 2.8 Single binary CLI/GUI on macOS

`WOSM.app/Contents/MacOS/WOSM` serves both. Change `main.swift` (currently unconditionally NSApplication) to parse argv first: CLI runs Foundation-only (never instantiate AppKit; works headless), returns code and exits; GUI sets activation policy `.regular`, builds delegate/application, passes args, runs. Finder no-args -> GUI; from terminal with CLI args -> CLI returns to shell preserving stdio; `gui`/`launch` from terminal brings app to front. CLI does not load plug-ins, create sessions, or read trust state.

## 3. Build, test, release

### 3.1 Source scripts (Windows)

- `scripts/build.ps1 [-Configuration Release] [-PluginSourceRoot <dir>]`: plugin root defaults to `<repo>/external-plugins`; restore; run `build-java-plugin-support.ps1` if `jpackage` is on PATH; build solution; if plugin root absent stop successfully; else per plugin directory pick first `.slnx`/`.sln` (sorted) or all `.csproj` excluding `bin|obj|artifacts`, build with `-p:OutDir=artifacts/plugins/<dir>/`. Failures fail the script. Plug-ins live outside the main tree.
- `scripts/test.ps1 [-Configuration Release]`: solution `dotnet test`, TRX logger, results in `TestResults/`.
- `scripts/build-java-plugin-support.ps1 [-Configuration Release] [-OutputDirectory <dir>]`: compile `src/WosmJavaPluginBridge/src/main/java/**/*.java` with `javac -encoding UTF-8`; JAR main class `org.wosm.javabridge.WosmJavaPluginBridge`; delete prior app image; `jpackage --type app-image --name wosm-java-plugin-bridge --input <out> --main-jar ... --main-class ... --java-options -Dfile.encoding=UTF-8 --win-console` -> `artifacts/java-support/wosm-java-plugin-bridge/`.
- `release.yml`: on `v*` tag/manual tag, Windows runner, .NET 10; restore/test; self-contained `win-x64` publish to `artifacts/release/WOSM-<tag>-win-x64`; zip; Inno Setup `WOSM-Setup-<tag>-win-x64.exe`; `SHA256SUMS-<tag>.txt` with lowercase `<hash>  <filename>` lines for zip+setup; `gh release delete` existing tag then create title `WOSM <tag>` with zip/setup/sums, `--prerelease` if tag contains `-`, notes from `.github/release-notes/<tag>.md` (append Full Changelog vs previous stable tag, or nearest reachable tag for prerelease) else generated notes. Tags must start `v`. `ci.yml` does Release build/test on Windows.

### 3.2 Required macOS scripts and artifacts

- **`scripts/build.sh [debug|release]`**:
  - Verify `MACOSX_DEPLOYMENT_TARGET=10.13` (x86_64 slice; arm64 naturally has min OS 11 in a universal binary). Build `WOSMNative` (C/ObjC incl. launcher and low-level helpers), `WOSMCore`, and `WOSMApp` via SwiftPM 5.9. `swift build` alone is insufficient for 10.13: embed Swift stdlib dylibs (`swift-stdlib-tool --copy --scan-executable ...` from the active toolchain into `Contents/Frameworks`, rpath `@executable_path/../Frameworks`) or guarantee no `/usr/lib/swift` dependency (10.13 lacks it). Do not embed concurrency/Combine/SwiftUI.
  - Assemble `WOSM.app`: `Contents/MacOS/WOSM`; `Contents/Helpers/wosm-plugin-launcher`; `Contents/Frameworks/`; `Contents/Resources/` (localization, themes, assets, presets, help, Lucide map, optional `JavaSupport/`); `Info.plist` (`CFBundleExecutable=WOSM`, identifier, name, version, `LSMinimumSystemVersion=10.13.0`, `NSHighResolutionCapable`, document types per app spec). Use `lipo` for a universal binary when both slices exist.
  - Optional Java bridge: build into `artifacts/java-support/` and copy to `Contents/Resources/JavaSupport/` only when a compatible JDK/jpackage exists. Never fail the app build on JDK absence, but record whether Java support was included. Optional `external-plugins/*` build to `artifacts/plugins/<name>/` (`.dylib`, Mach-O/`.py`, manifest/assets); absence is OK; Swift/C plug-in build commands must be documented or packages prebuilt.
  - Sign inside-out: helper, embedded dylibs/bridge, then app bundle (Developer ID; ad-hoc for local). Reconcile hardened runtime + native `dlopen` (disable-library-validation or same-team signing). Provide `--no-sign` for CI.
- **`scripts/test.sh [debug|release]`**: `swift test` (WOSMCoreTests, 10.13 target) covering manifest/fingerprint/trust/installer/ZIP/CLI parser/output/AppCommandLine/path/atomic/process/native fixtures; CLI integration against built binary (help, convert, changeset, dry-run with rejecting network, exits, stdio); 10.13 smoke job/VM where available (Finder launch, help, import/convert, native+process load, Java if shipped). GitHub-hosted runners cannot run 10.13; use a self-hosted runner/VM for that job.
- **`scripts/release.sh <vX.Y.Z[-pre]>` + macOS workflow**: validate `v*`; test; build; zip signed `WOSM.app` to `artifacts/release/WOSM-<tag>-macos-universal.zip` (`ditto -c -k --sequesterRsrc --keepParent` or `/usr/bin/zip -ry` after verifying signature); optional `.dmg`; if Java support is arch-specific, either ship universal JDK support or per-arch zips (`WOSM-<tag>-macos-x86_64.zip`, `-arm64.zip`) and state the limitation. `SHA256SUMS-<tag>-macos.txt` lowercase hashes; release title/notes/prerelease rules match Windows; attach SDK header or link SDK repo. Notarization/hardened runtime must be validated on 10.13 separately; if impossible for 10.13, ship Developer ID signatures and document Gatekeeper. CI asserts `otool -l` minimum OS, `lipo -info`, and no unresolved `/usr/lib/swift` references.

```text
artifacts/release/WOSM-<tag>-macos-universal.zip   # contains WOSM.app/
artifacts/release/WOSM-<tag>-macos-universal.dmg   # optional
artifacts/release/SHA256SUMS-<tag>-macos.txt
artifacts/java-support/                            # optional bridge
artifacts/plugins/<plugin-name>/                   # optional external packages
```

## 4. Unit-test behaviors to port

**PluginSystemTests**

- JSON5 add-on parses all JSON5 features and fields (`org.example.addon`, menu `Hello`, toolbar `main/Download/Download now/Download data/hello/20`, `showMessage{message:"world"}`, description `# Example plugin`). Invalid toolbar parameter cases throw `PluginManifestException` containing: `location` for `secondary`; `icon` for `NotAnIcon`/`123`; `tooltip` for empty; `unknown command` for missing add-on command; `order` for 10001. Missing icon/description fails with those substrings; entry `../bridge.exe` fails with `escapes`.
- Native `Inspect` requires consent; `Install(..., false)` throws `PluginConsentRequiredException` and creates no `Plugins/<id>`. Process and Python install with `allowCodeExecution=false`; Python transport reports `UsesPythonInterpreter=true`. `BoundedUtf8LineReader(max=16)` rejects 17 `x` bytes with `cannot exceed`. Add-on install copies manifest/icon/description. `.jar` holding an add-on zip installs as that add-on.
- JOSM JAR (CRLF manifest; `WOSM_JAVA_BRIDGE_DIR` points to fake bridge with exe + `runtime/release`) installs id `org.wosm.josm.org.openstreetmap.josm.plugins.betterime.betterimeplugin`, kind `process`, entry `java-support/wosm-java-plugin-bridge.exe`, args contain `--plugins`, hostActions contain `showMessage`, files exist (`java-support/wosm-java-plugin-bridge.exe`, `java-support/runtime/release`, `josm-plugins/BetterIME.jar`, `icon.png`), description contains the class, env restored.
- Archive `../outside.txt` rejected by `Inspect`; nothing written outside. Fingerprint changes on file edit; `a="x\0b\0y"` differs from `a="x", b="y"`.
- Host reports an invalid process package `Failed` with no menu contribution. Host loads the add-on and command `hello` -> one `showMessage`, one menu, one toolbar (`Download`/`hello`), description. Empty Plugins dir stays empty (no first-party auto-install; host creates only the directory). Better IME add-on command `enable` -> `enableNonTextInputImeGuard`; name `Better IME For WOSM`.
- Process JSON-RPC via Windows `cmd.exe`: initialize id 1 empty; `mainWindow.loaded` id 2 -> hook action; command id 3 -> bridge action; shutdown id 4; hook action includes plugin id/name. AppContainer tests prove process and Python plug-ins cannot read an outside file (`isolated`).
- Invalid response id `"invalid"` -> `Failed` with `response id must be an integer`; executing any command throws containing stored error. Not directly tested but required by this spec: RPC error object, timeout kill, 32-line/blank-line rules, 1 MiB line/stderr, undeclared action rejection, duplicate id, native untrusted/trust, fingerprint invalidation, stale session cleanup.

**CliApplicationTests** — parse download bbox/output; repeated `--feature-id "a,b"`, `"c"` -> `a,b,c` and `--tag highway=service`; `convert` GeoJSON->GPX exits 0, file contains `<gpx`, stdout contains `Converted 1 features`; `changeset --feature-id keep` on two points writes one node with `Keep me` only, not `Skip me`; `upload` valid one-feature input with `--comment` but no `--yes` exits 2, stderr contains `--yes`, and rejecting HTTP handler is never called.

**AppCommandLineTests** — `[]` GUI/empty; `gui --fullscreen` GUI/`["--fullscreen"]`; `launch --maximized` GUI/`["--maximized"]`; `--fullscreen` GUI unchanged; each of `help/import/convert/download/changeset/upload` alone -> CLI with same token.

**DocumentExportPathServiceTests** — default filename from source (`data/city.osm` + `.geojson` -> `city.geojson`), ignoring Name; empty -> `map.gpx`; sibling path uses source dir+stem+ext, null source -> null; parent path `temp/exports/nested/city.geojson` -> `temp/exports/city.geojson`. Add port tests for empty-string SourcePath -> `map<ext>`, root source parent null, extension without leading dot.

**Related** — WindowStartupService: 80% work-area normal size (1000x800 -> 800x640), centered (800x640 in (100,50,1000,800) -> (200,130)), maximized from saved state or `--maximized`, keep last non-minimized state. AppPaths: data paths under app-data dir; legacy path read until current exists. AtomicFile: failed write preserves existing file and removes temp.

## 5. Port notes

### 5.1 Swift/ObjC/C split and 10.13 constraints

- **WOSMNative (ObjC/C):** `wosm_plugin.h` ABI, `dlopen`/`dlsym`/`dlclose` wrapper, `wosm-plugin-launcher`, `posix_spawn`/pipes/wait/kill, `setrlimit`, `proc_pid_rusage`, symlink-safe FS (`lstat`, `openat`/`O_NOFOLLOW`, `rename`), optional low-level zlib/CRC hooks, Keychain (`SecItem`) wrapper if cleaner in ObjC. Keep header C-compatible and canonical.
- **Swift (`WOSMCore`/`WOSMApp`):** JSON5 parser/model/validation, paths/fingerprint/trust/installer/ZIP, JSON-RPC runtime/validation, process session/argv/env/line reader, host/actions, CLI parser/application, AppCommandLine, AtomicFile, path service. Use GCD serial queues, `DispatchSemaphore`/`NSCondition`, `URLSession` completion handlers/sync wrappers; no structured concurrency. AppKit only in GUI mode. No third-party dependencies unless vendored with 10.13 deployment target; zlib is already linked (`-lz`).
- **10.13:** embed Swift stdlib; verify with `otool -L` and real 10.13 run. Avoid `async`/`await`, Combine, SwiftUI, `os.Logger`, UniformTypeIdentifiers (11+); guard anything newer with availability. `URLSession` exists (10.9+); stream downloads with 128 MiB cap. Use `NSAlert.runModal`, `NSWorkspace`, ImageIO APIs available on 10.13. For C from Swift use `@convention(c)` or ObjC wrappers; never pass Swift closures into C ABI. Keep each native call on a dedicated worker thread/queue with autorelease pool.

### 5.2 ZIP, 7z, images

Pure Swift/C ZIP reader over zlib raw inflate (`inflateInit2(-MAX_WBITS)`): parse EOCD (and ZIP64 when present), central/local headers, data descriptors; support store/deflate; verify CRC/sizes; enforce streaming limits from 1.4. Do not shell out to `unzip`, `ditto`, or Archive Utility (`ditto` preserves symlinks/xattrs and lacks our policy). If considering libarchive, configure it to forbid symlink/hardlink/device extraction and still enforce limits; pure parser is default. `.jar` uses same reader (limit manifest entry, e.g. 1 MiB). **7z is unsupported** in source and port; reject `.7z`, do not add a 7z dependency. `.wosm-plugin` is just a preferred `.zip` extension. ImageIO validates PNG/JPEG; ICO per 1.3; never render SVG/HTML; cap frames/pixels before full decode; UI decodes thumbnails only.

### 5.3 Concurrency, lifecycle, shutdown

Serialize reloads; expose sync wrappers to UI; run hooks/commands on background queues and marshal action application to main thread. Never block main thread during normal RPC. At termination, allow a bounded grace period: send `application.stopping` (each plug-in timeout), `shutdown`, kill processes, then `NSApp.reply(toApplicationShouldTerminate: true)`; on deadline kill all and terminate. Hook errors logged, non-fatal. Process/native transports serialize calls; publish hooks sequentially in loaded order. Add a documented total shutdown budget so a misbehaving plug-in cannot hold exit indefinitely. Line reader/writer runs on background queue with a deadline timer (DispatchSourceTimer or semaphore wait) that kills on timeout; always drain stderr concurrently to avoid pipe deadlock. Cross-process locking for `plugins.state.json` is absent in source; atomic rename avoids partial reads and CLI never touches it.

### 5.4 Paths and Unicode

Never compare path strings by prefix; standardize URLs; use `realpath`/`lstat` per component for containment. Reject symlinks inside packages (including root) and at extraction targets. APFS is case-insensitive by default: plugin ids are lowercase, but detect case-only ZIP/file collisions; command ids remain ordinal/case-sensitive. Preserve UTF-16 ordinal sort for fingerprint; no Unicode normalization for hash (APFS may return NFD; a package hashes consistently with itself). Hidden dotfiles are regular files (subject to limits/symlinks). Resolve trailing slashes and `.`/`..` components for paths; CLI bbox/feature strings are not paths.

### 5.5 CLI/account port details

- Keychain backend: generic-password items, target service `WPF-OpenStreetmap-Editor/OSM/<accountId>` (or documented `WOSM/...`), accessible `kSecAttrAccessibleAfterFirstUnlock` (decide migration semantics), account display name/username, UTF-8 secret. Locked/missing item -> nil; unexpected `SecItem` errors -> clear error; never log/write secret to metadata. GUI/CLI share; tests fake.
- Enforce area/128 MiB/fallback statuses exactly; inject HTTP transport so CLI tests use a rejecting handler. Emit progress synchronously. Bridge SIGINT/SIGTERM to cancellation; ensure hash cleanup and child kill; exit 130. Use invariant locale formatting for all numbers/bounds; write UTF-8 stdout/stderr. Keep labels from 2.4 and test substrings (`--yes`). No AppKit/dialogs in CLI.
- Output safety: full path, create parents, refuse overwrite unless `--force`; timing exactly as 2.4 (convert/download/changeset check before load/network; upload dry-run only when `--output` present, after load/build). Convert uses atomic save; download/changeset/dry-run use create-new (partial file can remain on write failure); port may use atomic temp+rename for all (safer, success semantics unchanged). `upload --output` ignored for real uploads. Parser is global/permissive: e.g. `import --force` or `download --token x` is accepted and ignored; preserve unless stricter CLI is specified.
- Help/usage must show `WOSM`; error hint `Run 'WOSM help' for usage.` Keep `--help`/`-h`/`/?` behavior and `gui`/`launch` dispatch. Because no args means GUI, `WOSM` alone does not print help.

### 5.6 Open decisions (record in ADR)

1. App-support directory name (`WOSM` vs `WPF-OpenStreetmap-Editor`) and Windows-layout migration (probably none).
2. Process plug-in consent on macOS (recommended: same/stricter warning as native; no sandbox claims).
3. Native loading policy under signing/hardened runtime/notarization (disable library validation vs same-team signing).
4. Java/JOSM availability on 10.13 after verifying bundled JVM minimum OS; disable cleanly if unsupported.
5. Fingerprint handling of macOS metadata sidecars (exact source hash vs filtering at copy) and whether cross-platform fingerprint compatibility matters.
6. Whether to filter `.DS_Store`/AppleDouble from enumeration; test archives containing them either way.
7. Enforce `http(s)` + tile-source safety for `addImagery` (recommended tightening; source manifest validator only checks non-empty URL).
8. Whether CLI should expose plugin management commands (none in source; not required).
9. Keychain service prefix (legacy target vs `WOSM/`); GUI and CLI must agree.
