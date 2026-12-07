# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

A personal fork of eqMac v1.9.2, a system-wide audio equalizer for macOS. Compared with upstream, it builds on current Xcode and macOS SDKs, adds a third equalizer (Parametric, with AutoEq headphone presets), and has the updater, OTA UI downloads, Sentry, analytics and the bug-report link removed. The only network access left is the AutoEq download from `raw.githubusercontent.com`. Keep it that way: don't add telemetry, update checks or remote UI loading.

`LOCAL-BUILD-NOTES.md` records every change from upstream and why it was made, the Parametric EQ design, known limitations and debugging tips. Update it when you make a change of the same kind.

## Commands

```sh
./build.sh                              # UI + app + driver, Release, ad-hoc signed -> build/Build/Products/Release/
./build.sh --skip-ui                    # native-only changes: reuse native/app/Embedded/ui.zip
./build.sh --skip-ui --install-driver   # also install the driver to /Library/Audio/Plug-Ins/HAL (sudo)

yarn install --ignore-engines --frozen-lockfile   # at the root: Yarn 1 workspaces (ui, modules/*)
yarn lint                                         # ESLint over ui/ and modules/ (root .eslintrc.js)
```

- **Logs:** `build.sh` writes them to `build/logs/` (`yarn.log`, `ui.log`, `xcodebuild-eqMac.log`, `xcodebuild-Driver---Release.log`). On failure it prints the unique `error:` lines.
- **Node:** Angular 12's webpack needs `NODE_OPTIONS=--openssl-legacy-provider` on Node 17+. `build.sh` sets it for `yarn build`; set it yourself for `yarn start` in `ui/`.
- **Tests:** there are none, and no test target. Check changes by building. For math or parsing changes, write a standalone harness outside the repo (see "Known limitations" in `LOCAL-BUILD-NOTES.md`). SwiftLint is installed as a pod, but there's no config and no build phase runs it.
- **Don't build only from Xcode.** The project files still have 10.12/10.13 deployment targets, which Xcode 27 rejects, and the Xcode project doesn't copy `ui.zip` into the app. Without `ui.zip` the app crashes at launch in `UI.unarchiveZip`. `build.sh` passes `MACOSX_DEPLOYMENT_TARGET=12.0`, ad-hoc signing and `EQMAC_SKIP_DRIVER_INSTALL=YES` to `xcodebuild`, then copies `ui.zip` in and re-signs both bundles.
- **Two `ui.zip` files:** the live one is the git-ignored `native/app/Embedded/ui.zip`. `native/app/Assets/Embedded/ui.zip` is a stale upstream file that nothing references.
- **Xcode:** the workspace is `native/eqMac.xcworkspace`. Schemes: `eqMac` for the app, `Driver - Debug` and `Driver - Release` for the driver. Pods are only reinstalled when `Pods/Manifest.lock` differs from `Podfile.lock`. AMCoreAudio is vendored in `native/vendor/AMCoreAudio` because its upstream repo is gone.

## Architecture

### Components

- **`native/driver/`:** a Core Audio server (HAL) plug-in written in Swift. It publishes a virtual output device (UID `EQMDevice`) whose output is looped through a ring buffer back to its input. It runs inside `Core-Audio-Driver-Service.helper`, not inside the app.
- **`native/shared/`:** the SwiftPM package `Shared`, used by both the app and the driver. It holds the custom device properties (version, shown, latency, name) in `SharedConstants.swift`, the supported sample rates, and `extension String: Error`, which lets code `throw "message"`.
- **`native/app/`:** the AppKit app. It accepts only driver versions from 1.3 up to, but not including, 2.0 (`Driver.isCompatible`). The driver built here is 1.3.x.
- **`ui/`:** Angular 12, rendered in a WKWebView.
- **`modules/components`:** the shared component library. The UI imports it as `@eqmac/components` through a path mapping in `ui/tsconfig.json`, with no separate build step.

### Audio pipeline (`Application.swift`, `Audio/`)

On start, the app makes the driver device the system's default output and builds two `AVAudioEngine`s:

1. **`Engine`:** the driver device as input → the active equalizer's `AVAudioUnitEQ` → a muted main mixer. A render-notify callback on the EQ copies the processed frames into a `CircularBuffer`.
2. **`Output`:** on the real output device. Player → `AVAudioUnitVarispeed` → `Volume` mixer. The varispeed's input render callback reads from the circular buffer. A timer adjusts its rate, within ±0.2%, to correct clock drift between the two devices.

The whole pipeline is torn down and rebuilt in `createAudioPipeline` when:
- the output device changes,
- the sample rate changes,
- a headphone jack is plugged in or out,
- the Mac wakes from sleep,
- the equalizer type changes.

Only one equalizer is in the graph at a time (`Equalizers.active`). On quit or disable, `switchBackToLastKnownDevice` restores the real device and lowers its volume to make up for a negative EQ preamp or global gain.

### State (ReSwift)

- **Store:** `Application.store` holds `ApplicationState` (settings, ui, effects, volume, enabled). It's built from per-feature `*State.swift` structs, whose reducers are chained from `ApplicationStateReducer`.
- **Persistence:** every dispatch saves the whole state to UserDefaults under `state`.
- **Dispatching:** use `Application.dispatchAction(...)`, which dispatches asynchronously on the main queue.
- **Observing:** classes subscribe to a slice with `Application.store.subscribe(self) { $0.select { ... } }` and react in `newState`.
- **EQ presets aren't in the state.** They're stored under their own UserDefaults keys (`Helpers/Storage.swift`). The state only holds `selectedPresetId`.

**Persisted state must stay decodable.** `ApplicationState.load()` decodes with `try?`. If any field fails to decode, it silently falls back to defaults for *everything*. Give every new field in a persisted state struct a BetterCodable default wrapper (`@DefaultCodable<…>`, `@DefaultTrue`, …), as `EqualizersState.parametric` does. Otherwise existing users lose all their settings.

### Native ↔ UI bridge (DataBus)

The app and the UI talk through WebViewJavascriptBridge, using HTTP-like handler names of the form `"<METHOD> <route>"`, for example `"POST /effects/equalizers/parametric/presets"`.

**Native side:**
- **Handlers:** `DataBus` subclasses register with `self.on(.GET, "/path") { data, res in ... }`. Return a JSON value to answer right away, or `throw "message"` to send an error.
- **Async handlers:** return `nil`, then call `res.send(...)` or `res.error(...)` later on the main queue, as the AutoEq handlers do.
- **Routes:** child buses are mounted with `self.add("/prefix", ChildBus.self)`. The tree starts at `ApplicationDataBus`:
  - `EngineDataBus` → `/volume`, `/effects/equalizers/{basic,advanced,parametric}` and `/outputs`
  - `/ui`, `/settings` and `/transition`
- **Pushes:** `self.send(to: "/path", data:)` sends an event to the UI.

**UI side:**
- **Services** extend `DataService` and set ``route = `${this.route}/segment` ``. The class hierarchy mirrors the route nesting: `ParametricEqualizerService` → `EqualizersService` → `EffectService` → `DataService`.
- **Calls:** use `this.request({ method, endpoint, data })`. `DataService.request` already shows a toast when a request fails.
- **Events from native:** subscribe with `this.on('/path', cb)`.

A new endpoint needs changes on both sides. Validate inputs on the native side (see `ParametricEqualizerDataBus.getBands`).

### UI loading and window size

- **Bundled UI only:** at launch the app always unzips its bundled `Contents/Resources/Embedded/ui.zip` into `~/Library/Application Support/com.bitgapp.eqmac/ui/` and loads `index.html` from there (`UI.swift`). A UI change only appears after you rebuild `ui.zip` and the app with `./build.sh`.
- **Dev server:** `yarn start` in `ui/` (`ng serve` on :8080) only works in a browser. Define a mock `window.WebViewJavascriptBridge` whose `callHandler(handler, data, cb)` answers `"<METHOD> <route>"` requests.
- **Window size:** the native window size follows the UI. `app.component.ts` computes the minimum and maximum height, counting open `.cdk-overlay-pane` dialogs, and sends them through `UIService`.
- **Dropdowns:** `eqm-dropdown` opens its list inside the web view, so short windows cut it off. In dialogs, use a search field and fixed-height scrolling lists instead.

## Adding things

- **New Swift files:** add them to `native/app/eqMac.xcodeproj/project.pbxproj`, or to the driver's project. Both projects list every file; there are no synchronized folders.
- **New Angular components:** declare them in `ui/src/app/app.module.ts`.
- **A new equalizer type:** the Parametric EQ is the reference. It touches:
  - `EqualizerType`, `AllEqualizerTypes` and `setCorrectActiveEqualizer` (`Equalizers.swift`)
  - `EqualizersState` and its reducer chain, with a default wrapper
  - the route mounted in `EqualizersDataBus`
  - the gain compensation switch in `Application.switchBackToLastKnownDevice`
  - `EqualizersTypes` (`equalizers.service.ts`) and `equalizers.component.{ts,html}` in the UI
- **Sample rate:** `Equalizer` subclasses get the engine's sample rate through `sampleRateDidSet()`. The Parametric EQ needs it to convert Q to `AVAudioUnitEQ` bandwidth with bilinear frequency warping, and its shelves must use `.resonantLowShelf`/`.resonantHighShelf`. Don't replace the conversion with the naive Q→octaves formula: that one is off by up to 1.35 dB in the treble.

## Code style

- **TypeScript:** ESLint `standard-with-typescript`. No semicolons, single quotes, spaces inside array brackets (`[ a, b ]`) and a space before function parentheses.
- **Swift:** 2-space indentation and a space before the parameter list in declarations (`func name (arg: T)`), matching the existing code.

## Driver install and debugging

- **Installing:** use `./build.sh --skip-ui --install-driver`. It restarts the audio system with `killall coreaudiod`, because `launchctl kickstart` is blocked while SIP is on.
- **Signing:** the driver must be signed, and ad hoc is enough. macOS silently refuses to load unsigned arm64 code. The plugin then appears without its device, and the app reports the driver as missing or incompatible.
- **Is the device there?** `system_profiler SPAudioDataType` should list eqMac.
- **Crash reports:**
  - driver: `Core-Audio-Driver-Service.helper` reports in `/Library/Logs/DiagnosticReports/`
  - app: `~/Library/Logs/DiagnosticReports/eqMac-*.ips`
