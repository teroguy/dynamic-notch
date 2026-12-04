# AGENTS.md — Dynamic Notch (`boring.notch`)

Operational guide for AI coding agents working in `/Users/vlad/notch-workspace/boring.notch`.
For AI-agent IPC/hook protocol details, see [docs/AI_AGENTS_INTEGRATION.md](docs/AI_AGENTS_INTEGRATION.md).

---

## 1. Repository & Workspace Topology

- **Git & Xcode root**: `/Users/vlad/notch-workspace/boring.notch` (parent `/Users/vlad/notch-workspace` is a container folder, not a Git repo).
- **Knowledge graph**: `../graphify-out/` holds a Graphify knowledge graph of the workspace. Query it (`graphify query "..."`) first when tracing cross-file relationships or unfamiliar subsystems.
- **Targets** (`boringNotch.xcodeproj`, macOS 14.0+, `SWIFT_VERSION = 5.0`, `SWIFT_STRICT_CONCURRENCY = targeted`):
  - `boringNotch` (`theboringteam.boringnotch`) — `LSUIElement` menu-bar/notch app (`boringNotch/`).
  - `BoringNotchXPCHelper` (`theboringteam.boringnotch.BoringNotchXPCHelper`) — embedded XPC helper (`BoringNotchXPCHelper/`).
- **Vendored media binary**: `mediaremote-adapter/` (`MediaRemoteAdapter.framework`, `MediaRemoteAdapterTestClient`, `mediaremote-adapter.pl`).
- **Deep reference docs**:
  - [DEVELOPMENT_GUIDE.md](DEVELOPMENT_GUIDE.md) — Russian post-mortem log & established practices.
  - [ARCHITECTURE_ANALYSIS.md](ARCHITECTURE_ANALYSIS.md) & [BUGS_AND_ISSUES.md](BUGS_AND_ISSUES.md) — Nov 2026 baseline audit (note: many items were later fixed in `6081f6a` and subsequent patches; always verify against current source).
  - [TECHNICAL_SPEC_BUDS_V3.md](TECHNICAL_SPEC_BUDS_V3.md) — active Samsung Galaxy Buds & compact player issues.
  - [TECHNICAL_SPEC_AGENTS_FIX.md](TECHNICAL_SPEC_AGENTS_FIX.md) — Antigravity `ask_question`, `AgentServer`, and `WeatherService` fixes.

---

## 2. Build, Verification & Environment Safety

1. **`DEVELOPER_DIR` is mandatory** when `xcode-select -p` points to CommandLineTools:
   ```sh
   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
     -project boringNotch.xcodeproj -scheme boringNotch \
     -configuration Debug -derivedDataPath /tmp/bn-verify-dbg build
   ```
2. **Verify both Debug and Release** into `/tmp/...` before finishing, then remove temporary `/tmp/bn-*` derived-data directories:
   ```sh
   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
     -project boringNotch.xcodeproj -scheme boringNotch \
     -configuration Release -derivedDataPath /tmp/bn-verify-rel build
   rm -rf /tmp/bn-verify-dbg /tmp/bn-verify-rel
   ```
3. **Zero test targets exist** in `boringNotch.xcodeproj` — compile verification + careful static/runtime reasoning is required. Do not introduce new Swift compiler/concurrency warnings.
4. **Strict side-effect isolation (DO NOT run live unless explicitly asked)**:
   - **Never run `./install.sh`, `make install`, `open "/Applications/Boring Notch.app"`, or the built binary** without explicit user instruction.
   - Launching the app unlinks the live app's `~/.boring-notch/run/boring-notch.sock`, rewrites `~/.gemini/config/hooks.json` and `~/.boring-notch/bin/boring-notch-bridge`, may trigger `CLLocationManager`/TCC prompts, and `install.sh` kills & replaces `/Applications/Boring Notch.app`.
   - **Never run** Yandex Music ASAR patching (`patch-yandex-music.py`) against `/Applications/Яндекс Музыка.app` unless explicitly asked.
5. **Codesigning & Entitlements rules** (when modifying `install.sh`, `build_dmg.sh`, or entitlements):
   - Always sign with `--preserve-metadata=entitlements` (re-signing without it strips app entitlements) and keep `--requirements '=designated => identifier "theboringteam.boringnotch"'` so ad-hoc CDHash changes never invalidate macOS TCC Accessibility permissions.
   - Sign nested `MediaRemoteAdapter.framework` and `BoringNotchXPCHelper.xpc` before the outer `.app` without `--deep`.
   - Apply `--options runtime` (Hardened Runtime) **only** to `Release` builds (`Debug` keeps `get-task-allow` and `.debug.dylib`).
   - Keep `com.apple.security.cs.disable-library-validation = true` in `boringNotchRelease.entitlements`; otherwise Hardened Runtime aborts at launch loading the ad-hoc `MediaRemoteAdapter.framework`.

---

## 3. Subsystem Map

| Subsystem | Key Files |
|---|---|
| Notch Window & Sizing | `boringNotch/ContentView.swift`, `boringNotch/models/BoringViewModel.swift`, `boringNotch/sizing/matters.swift`, `boringNotch/components/Notch/BoringNotchSkyLightWindow.swift`, `boringNotch/components/Notch/BoringHeader.swift` |
| AI Agents IPC & UI | `boringNotch/Agents/{AgentServer,AgentManager,AgentModels,AgentHookInstaller,AgentViews,AgentLiveActivityView,AgentSettingsView}.swift` |
| Media & Yandex Music | `boringNotch/managers/MusicManager.swift`, `boringNotch/managers/YandexMusicService.swift`, `boringNotch/MediaControllers/*`, `boringNotch/components/Notch/NotchHomeView.swift` |
| Audio Mixer & Devices | `boringNotch/managers/{AppVolumeMixerManager,AudioOutputDeviceManager,VolumeManager,CoreAudioHelpers}.swift`, `boringNotch/managers/CoreAudioTap/ProcessVolumeTapEngine.swift` |
| Galaxy Buds (RFCOMM/SPP) | `boringNotch/Buds/BudsManager.swift`, `boringNotch/Buds/Protocol/*`, `boringNotch/Buds/Models/*`, `boringNotch/Buds/Views/*` |
| Weather | `boringNotch/Weather/{WeatherService,WeatherNotchView,WeatherModels}.swift` |
| Mouse Enhancements | `boringNotch/Mouse/{MouseScrollService,MouseAccelerationService,ScrollWheelMath,MouseSettingsView}.swift` |
| XPC & System HUD | `boringNotch/XPCHelperClient/*`, `BoringNotchXPCHelper/*`, `boringNotch/observers/MediaKeyInterceptor.swift`, `boringNotch/components/Live activities/*` |
| Settings & Defaults | `boringNotch/models/Constants.swift`, `boringNotch/components/Settings/SettingsView.swift`, `boringNotch/Localizable.xcstrings` |

---

## 4. Anti-Patterns to Avoid (Learned from Regressions & Audits)

### Notch Geometry, Hover & SwiftUI Layout
- **NEVER hardcode `.frame(height:)` on the open notch container** or leave flexible `Spacer()` / `maxHeight: .infinity` / bare width-only `Rectangle()` views inside notch tabs. Fixed heights clip controls or create empty black gaps; bare flexible views stretch the notch to full window height.
- **NEVER split `.onHover` across the 8pt gap** between the notch body and `TabSelectionView`, or omit upper `Y` bounds (`maxY`) / exit-polling in hover logic. Splitting `.onHover` or aborting close with `guard !isMouseHovering()` traps the notch permanently open.
- **NEVER skip `contentShape(Circle())` / `contentShape(Rectangle())`** on small transparent icon buttons (e.g., player controls, header actions) — SwiftUI will ignore clicks outside thin SF Symbol strokes.

### SwiftUI Observation & Localization
- **NEVER read properties of a nested `ObservableObject` (such as `AgentSession`) from a view that only observes `AgentManager.shared`**. Transitions like `.idle -> .completed`/`.error` do not mutate `AgentManager` counts, freezing the UI. Extract a child view holding `@ObservedObject var session: AgentSession` (as done in `AgentLiveActivityWings`).
- **NEVER pass static `Date()` to progress sliders** — wrap live playback timers in `TimelineView`.
- **NEVER pass raw enum strings directly to `Text(option.rawValue)`** — SwiftUI treats `String` as literal and bypasses `Localizable.xcstrings`. Always use `Text(LocalizedStringKey(option.rawValue))` or `String(localized: ...)`.
- **ALWAYS bind settings-driven views with `@Default(.someKey)`** so toggling preferences updates the UI immediately.

### AI Agents IPC & Hooks
- **NEVER block Antigravity `PreToolUse` by default**. Unlike Claude's `PermissionRequest`, Antigravity fires `PreToolUse` on every tool call (including `--auto` / `--dangerously-skip-permissions`). Gate approvals behind `Defaults[.antigravityRequireToolApproval]` (default `false`), and keep `--auto`/`--dangerously-skip-permissions` bypasses in `AgentHookInstaller`'s generated bridge.
- **NEVER send Claude's `updatedInput` field to Antigravity**. Antigravity uses `protojson` and rejects unknown fields; `ask_question` answers must return `{"decision": "deny", "reason": "User answered in Boring Notch:\n..."}` via `AgentManager.answerQuestion`.
- **NEVER overwrite `session.status = .running` from telemetry hooks (`PreToolUse`/`PostToolUse`) while `session.pendingPermission != nil`** — concurrent non-blocking tools would wipe pending approval/question UI.
- **NEVER duplicate permission teardown** across `approve`, `deny`, and `answerQuestion` — always route through `finalizePendingDecision(for:nextTool:)` and keep `pendingRequestQueue` intact.
- **ALWAYS clear `O_NONBLOCK` on `accept()`ed client FDs in `AgentServer.handleClient`** before reading with `SO_RCVTIMEO` (on macOS, accepted sockets inherit `O_NONBLOCK` from the non-blocking listener and fail immediately with `EAGAIN`).

### Audio, Media & Bluetooth Hardware
- **NEVER use `NSWorkspace.runningApplications` for the audio mixer** (pulls in terminals, Finder, helpers) and **never mutate global system volume as a fallback** for per-app sliders. Query CoreAudio process objects + `ProcessVolumeTapEngine`.
- **NEVER display the full `entityList` in Yandex Music "Моя волна"** (`isVibeContext` / `isGenerativeContext`) — later entries are speculative prefetch candidates; cap preview to current + 1 next track.
- **NEVER rely solely on private `MRMediaRemoteSendCommandFunction`** for Next/Previous/Play-Pause — third-party players (Yandex Music, web players) require system `NSSystemDefined` media-key fallback.
- **NEVER instantiate `CBCentralManager` unconditionally at launch** in `BudsManager` — it triggers a system Bluetooth TCC prompt even for users without Galaxy Buds. Keep lazy priming via `startIfAuthorizedOrSaved()`.

### Weather, Concurrency & Crash Safety
- **NEVER populate `WeatherService.currentLocation` or advance `lastFetchDate` from `~/Library/Containers/com.apple.weather/.../Cache.db`** — doing so shows another city and blocks real `CLLocationManager` updates behind the 15-minute throttle.
- **NEVER use iOS-only `CLAuthorizationStatus.authorizedWhenInUse` on macOS**; check `.authorizedAlways` / `.authorized` (and activate `NSApp` if needed when requesting `.notDetermined` from an `LSUIElement` app).
- **NEVER subscript parallel Open-Meteo arrays without `min(...)` / bounds checks**.
- **NEVER block `@MainActor`** with `Thread.sleep`, `.ldb`/Snappy scanning, `.git/HEAD` reads, or `NSAppleScript` execution; avoid force unwraps (`NSScreen.screens.first!`, unvalidated `URL(string:)!`).

---

## 5. Proven Good Patterns (Reuse These)

- **Content-driven notch height**: measure open content with `NotchContentHeightKey` (`PreferenceKey`) + background `GeometryReader`, keep `VStack(spacing: 8)` with unified `.onHover` + `.contentShape(Rectangle())`, and attach global/local `NSEvent` click-outside monitors while open.
- **Unified header & player controls**: keep `BoringHeader` wings consistent across tabs (`26x26` circular buttons), extract native app icons via `AppIcon(for: bundleID)`, and style secondary player controls uniformly (`30x30`, SF Symbols `13pt semibold`).
- **Hybrid zero-config Weather**: primary Apple WeatherKit REST using system `wdsAuthToken` with transparent fallback to Open-Meteo.
- **Event tap resilience**: `MediaKeyInterceptor` uses `CGEvent.tapCreate` directly (never pre-gating on fragile checks or auto-resetting `Defaults[.hudReplacement] = false`), `takeUnretainedValue()`, and re-enables on `.tapDisabledByTimeout`.
- **Game auto-exclusion**: `MouseScrollService` checks `excludedBundleIDs` so smooth scrolling never breaks camera zoom in 3D games (e.g., War Thunder).

---

## 6. Active Pitfalls & Known Tech Debt

- **Galaxy Buds & Compact Split Home (`TECHNICAL_SPEC_BUDS_V3.md`)**:
  - `BudsSettingsView` checks `connectedModel != nil` instead of `isConnected && connectedModel != nil`; `handOffToPhone()`, `prepareForSleep()`, and `rfcommChannelClosed` leave `connectedModel` non-nil.
  - `BudsManager.extractMessage()` can stall on a corrupt `size == 0` (`frameLength < 5`) SPP frame without advancing `receiveBuffer`; `SppMessage` decoders do not yet verify `CRC16`.
  - Split-home `576pt` notch leaves tight width (`~221–231pt`) for the 8-button Yandex Music compact player row.
- **Project & Toolchain Hygiene**:
  - Legacy Swift 6 concurrency warnings exist under `SWIFT_STRICT_CONCURRENCY = targeted` (especially in `XPCHelperClient` and `ShelfItemViewModel`); do not add new `@Sendable` / actor-isolation warnings.
  - `MediaRemoteAdapter.framework` targets macOS 15.0, producing a benign linker version warning against `MACOSX_DEPLOYMENT_TARGET = 14.0`.

---

## 7. Repository Workflow Rules

1. **Xcode project registration**: `boringNotch` uses an explicit `PBXSourcesBuildPhase` for most files (only `boringNotch/private/` and `BoringNotchXPCHelper/` use `PBXFileSystemSynchronizedRootGroup`). Any new `.swift` file outside those two folders **must** be added to `boringNotch.xcodeproj/project.pbxproj` or it will silently be excluded from compilation.
2. **Localization**: Every user-visible string must have both English and Russian entries in `boringNotch/Localizable.xcstrings`.
3. **Git safety**:
   - Check `git status` before editing and do not revert or overwrite unrelated uncommitted changes.
   - Never run `git push`, `git reset --hard`, or attempt to merge `upstream/main` (`git merge-base HEAD upstream/main` fails because root commit `e2b15d7` created a disconnected history).
