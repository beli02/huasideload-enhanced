# HuaSideload Universal Companion Platform

**Research, architecture, implementation and deployment plan**

- Date: 2026-12-16 (revision 2 — incorporates approved corrections)
- Target: Huawei Watch Fit 4 (Lite Wearable) + iPhone companion (HuaSideload fork)
- Status: **Approved with corrections; revised plan** — implementation starts with the Phase 1 iOS companion foundation. No application source, certificates or signing material have been changed by planning.
- Plan copy: this file lives in `/Users/kserdi/.opencode/plan/`. At Phase 1 it is copied to `docs/PLATFORM_PLAN.md` and kept updated there as the persistent project document.

---

## 0. Executive recommendation

Build the platform as a **thin extension of the existing HuaSideload core**, not as a rewrite, **starting with the iOS companion**:

1. **Start with the HuaSideload iOS companion platform, not the watch Hello World application.** The existing Huawei signing pipeline is assumed to work; physical watch installation is tested in Phase 3 when the companion infrastructure and watch communication test are ready. The first concrete milestone is an unsigned IPA containing the companion foundation.
2. **Keep the BLE stack, pairing, encryption, file upload, watch-face, music, speaker, notification, health and installation code untouched.** Preserve all existing functionality. The only extension point used is the existing `WatchFeatureProvider` (`HuaSideloadPrivateFeatures`) hook.
3. **Add one `PlatformFeature`** through that hook. It owns a small `ServiceRegistry`, a `ServiceRouter`, a lightweight per-app permission gate and service health state. It speaks one request/response protocol to watch apps and dispatches to independently registered services (Phase 1 `EchoService` only; later `SpotifyService`, `NotesService`, etc.).
4. **Make the platform safe by construction before adding features**: verified application identity and per-app service permissions, coordinated end-to-end deadlines with cancellation, bounded queues, duplicate-command protection, stale-session filtering, and exact UTF-8 byte-size enforcement at the 1000-byte limit on both sides.
5. **Add one tiny watch-side library, `common/companion.js`, in Phase 3** on top of the existing, working `bridge.js`. It adds request IDs, page-session IDs, deadlines, callbacks, bounded dispatch and status events using ES5-style code and no Promises. Watch work does not start until the companion IPA is built and physically verified.
6. **Make Spotify the first real service in Phase 4**, implemented on the iPhone with the Spotify Web API (OAuth 2.0 Authorization Code + PKCE, tokens in Keychain). The watch app is a **remote-control/state UI**: title, artist, play/pause, previous/next, seek, volume, like and later playlists/artwork. It is not a Spotify audio client. Polling is adaptive: immediate fetch on page entry and user commands, local progress interpolation, and reduced/no polling when appropriate.
7. **Defer** album artwork, playlist search, and the watch-speaker audio hack until the core path and adaptive polling are measured on the physical Fit 4. The watch speaker remains an optional “play iPhone audio (including Spotify) on the watch speaker” feature based on HuaSideload's existing CallKit/HFP trick, not Spotify playback on the watch.

### Approved implementation order (summary)

1. **Phase 1 — HuaSideload foundation (iOS only):** fork/clone upstream; determine the existing installed bundle ID and signing configuration before building; establish a clean baseline build; implement `PlatformFeature`, `ServiceRegistry`, `ServiceRouter`, `CompanionService`, `PlatformSettingsView`, `EchoService`, permission/identity gate, deadline/cancellation/queue/session protections and UTF-8 size enforcement; add unit tests for routing, permissions, serialization, deadlines and error handling; produce the unsigned IPA for Signulous.
2. **Phase 2 — Physical iPhone deployment:** provide the IPA and precise Signulous installation instructions; verify existing HuaSideload functionality, pairing, reconnection and background Bluetooth; resolve regressions before proceeding.
3. **Phase 3 — Watch communication:** implement `companion.js`; build and sign a minimal watch communication test using the existing WatchPlayer project and credentials; verify request/response routing, locked-phone communication, reconnection, service isolation and multiple independent watch apps sharing one companion.
4. **Phase 4 — Spotify integration:** verify current API availability, account eligibility and scopes; implement `SpotifyService` on the established platform; reuse compatible existing watch UI implementations only where licensing permits; add auth, playback state, controls, adaptive polling and error handling; add playlists, artwork and further functionality incrementally.
5. **Phase 5 — Platform expansion:** document how to add services and their watch apps; ensure future apps reuse the companion without separate iPhone backends.

### Execution rules

- Keep implementation practical and minimal: no dependency-injection framework, server, dynamic plug-in loader, cryptographic reverse engineering or premature abstraction.
- Preserve existing HuaSideload appearance and behavior. Integrate companion management naturally through existing `Feature.sections()` UI patterns; do not redesign the app or add a separate settings app/tab.
- Use the installed Huawei Lite Wearable agent skills and verified documentation when working on watch-side code (Phase 3 onward).
- Save the revised plan, architectural decisions, implementation progress and remaining tasks in persistent project documentation (`docs/PLATFORM_PLAN.md`, `docs/IMPLEMENTATION_NOTES.md`, and a short decision log) so context compression cannot cause information loss.
- Commit each working milestone separately; run relevant tests and builds before declaring a milestone complete.
- Do not spend excessive time investigating hypothetical problems; investigate actual blockers when they occur.

### Why this shape

| Alternative | Decision | Reason |
|---|---|---|
| Separate iPhone app/backend per watch app | Reject | Defeats the objective; one installed IPA must serve many watch apps. |
| Rewrite BLE/HiChain/P2P | Reject | Working, complex, already device-tested code. |
| One `WatchFeature` per watch app/service with direct message handling | Reject as the long-term shape | No shared correlation, errors, versioning or lifecycle; route order becomes fragile. |
| `PlatformFeature` + registry + router + watch SDK | **Adopt** | Smallest change that gives independent services a common contract while preserving the core and upstream mergeability. |
| Package-name-only access control | Reject | Source package is routing metadata, not an authenticated identity. Sensitive services require verified app identity plus an explicit per-app grant. |
| Fixed 3 s watch heartbeat / aggressive polling | Reject | Wastes Spotify quota and battery. Fetch immediately on page entry and commands, interpolate locally, and poll adaptively or not at all when paused/idle. |
| Binary serialization / protobuf / CBOR / server | Reject | JSON with compact keys fits the 1 KB message limit and needs no dependencies or watch CPU. Every encoded message is checked by UTF-8 byte count, not character count. |
| Spotify iOS App Remote SDK as MVP | Defer | Real-time and official, but adds a binary framework, `-ObjC`, bridging header, Spotify-app dependency and Signulous risk. Web API + PKCE is simpler and sufficient for a personal controller. |
| Native Spotify playback on watch | Reject | Lite Wearable has no Spotify SDK/DRM/streaming and no A2DP receiver; only local MP3 through `@system.audio`. |
| Watch speaker output | Optional later | Existing CallKit/HFP hack plays the phone's audio on the watch speaker at call quality; watch shows a call screen. Not part of the MVP. |

### Bottom-line constraints (confirmed)

- Fit 4 is Lite Wearable: JS FA (HML/CSS/JS only), `deviceType: liteWearable`, physical screen 408×480, adapted layout 336×396, API 10+ observed; JS heap tier is **not confirmed for Fit 4** (community says likely 512 KB; plan defensively for 64 KB).
- No independent watch network: `@ohos.net.http` is not supported on Lite Wearable; `@system.fetch` Bluetooth proxy is unreliable on Fit 4 (users report `-6`; not supported in at least some regions). **All Spotify HTTP runs on the iPhone.**
- Wear Engine P2P messages are limited to **1 KB** (official Huawei iOS/Lite Wearable guidance); HuaSideload empirically uses 1000 bytes. Each round trip is roughly **0.3 s**. The enforced ceiling is **1000 bytes of the actual serialized JSON encoded as UTF-8** on both watch and phone; JavaScript `string.length` is not a byte count. Larger payloads must be split, truncated by UTF-8 boundary, or paginated.
- Timeout values are not independent per layer. One end-to-end request budget covers watch wait, bridge transport, phone routing, HTTP and OAuth refresh; each inner phase uses only the time remaining and is cancelled at the deadline.
- `import ... from '@system.wearengine'` crashes/black-screens; use `requireModule('@system.wearengine')` inside `try/catch` (already done by `bridge.js`). Do **not** add `module.metaData.supportLists` to watch app `config.json` — it freezes the app at launch.
- A plain splash page must start first; bridge messaging starts on the real page after ~300–400 ms.
- Huawei's iOS app → wearable **file** transfer is not supported; only messages (1 KB) are available for phone→watch data.
- Spotify (as of Dec 2026): Personal tier, owner needs Premium, up to 5 users, 25 Client IDs per developer account with shared quota; playback-control endpoints still exist; user refresh tokens expire after **6 months**; access tokens after 1 hour; **`product` is no longer returned by `/me`**; endpoint renames/changes from Feb 2026 apply.

---

## 1. Current architecture analysis (source-level)

Inspected upstream `Burak4Arslan/huawei-watch-sideload-ios` at commit `1912ec2` (2026-12-07), branch `main`, AGPL-3.0.

### 1.1 Repository layout

```
HuaSideload/                    iPhone app (SwiftUI, iOS 17+)
  HuaweiProtocol.swift          frame: 0x5A, length, CRC16/XMODEM, TLV, slicing/reassembly
  HuaweiAuth.swift              HiChain pairing, AES-GCM/CBC, product info, notifications
  HuaweiFeatures.swift          service constants/builders: music 0x25, file upload 0x28,
                                apps 0x2A, P2P 0x34, phone info, heart-rate stream, watch faces 0x27
  HuaweiSession.swift           request/response waiters, encryption, pairing, upload state
                                machine, P2P send/receive, app install status handling
  WatchLink.swift               ObservableObject; CoreBluetooth central, scan/connect/reconnect,
                                pairing, installs/removals, music, health, faces, feature routing
  WatchFeature.swift            WatchFeature / WatchFeatureHost / WatchFeatureProvider protocols
  HelloFeature.swift            sample feature: answers {"t":"hello"} from any package
  WatchAppCatalog.swift         parses bundled/imported signed .bin; derives P2P fingerprint
  WatchAppBridge.swift          JSON messaging to one watch app over P2P; send queue + sendBatch
  WatchSpeaker.swift            CallKit incoming-call + AVAudioSession HFP speaker routing
  CredentialStore.swift         Keychain backend (pairing keys, account ID)
  ContentView.swift             5 tabs: Watch, Install, Health, Features, Log; injects feature sections
  InstallTab.swift              photo face, watch faces, bundled/imported apps, installed apps
  ...                           health, notifications, music UI, photo faces, watch faces
watch-apps/
  sample/                       minimal splash + main page; common/bridge.js reference client
  dino/ flappy/ snake/          games (round GT 3 SE target)
tools/
  build-watch-app.sh            legacy pipeline (API 9 SDK + Node 16); not needed with our CLI
  check-watch-bin.py            installer-rule checker for a signed .bin
  make-app-icon.py              icon generator
WatchFaces/  WatchApps/         bundled .hwt faces; built .bin apps (git-ignored)
signing/                        per-developer key, cert, profiles (git-ignored)
docs/DEVELOPMENT.md             watch app, signing, messaging, speaker, protocol notes
project.yml                     XcodeGen project: one target HuaSideload, resources *.bin/*.hwt
Package.swift                   parser-only unit tests (swift test) on macOS
generate.sh                     xcodegen wrapper reading Config/local.env
.github/workflows/build-ipa.yml unsigned IPA build on macOS runner
```

### 1.2 Runtime flows

**BLE connection and pairing (`WatchLink` + `HuaweiSession` + `HuaweiAuth`)**

- `WatchLink` creates one `CBCentralManager` on the main queue with restore identifier `HuaSideloadCentral`.
- BLE service `FE86`; write `FE01`; notify `FE02`. Packets: `0x5A`, big-endian length, flags/slice byte, service, command, body, CRC16/XMODEM. Body is TLV (VarInt lengths); encrypted payloads wrap ciphertext in tags `7C/7D/7E`.
- Pairing: LinkParams (`0x01/0x01`) → security negotiation (`0x01/0x33`, HiChain or HiChain Lite or legacy) → encrypted channel with AES-GCM (or CBC for legacy/lite) → automatic re-pair on reconnect using saved auth token in Keychain keyed by CoreBluetooth peripheral UUID.
- Watch UDID from security negotiation tag `0x05`; newer watches (GT 7, Fit 4) may require computed **developer UDID** = SHA-256(upper-case hex serial from product info + negotiation MAC without separators) for the installer/profile check (`ProductInfo.developerUDID`).
- Pairing keys and optional Huawei account ID live in Keychain (`CredentialStore`), UserDefaults holds `deviceId`, last watch UUID, flags.

**Feature plug-in and P2P messaging (`WatchFeature`, `WatchLink`, `WatchAppBridge`, `WatchAppCatalog`)**

- `WatchFeatures.load()` returns `[HelloFeature()]` plus any features from `@objc(HuaSideloadPrivateFeatures)` provider (`WatchFeatureProvider.makeFeatures()`). This is the supported no-core-change extension point.
- A feature can declare `watchPackages` (specific packages) or leave it empty to receive messages from all packages. `WatchLink.route` tries package-specific features first, then generic features, until one returns `true`. Then `inBackground("Watch app") { ... }` wraps handling in `UIApplication.beginBackgroundTask`.
- Incoming P2P data: `HuaweiSession.handleP2P` acknowledges ping/data (`CF` ok / `CD` ping reply), then calls `onAppMessage(source, data)`. `WatchLink` looks up `bridge(for: source)`; if the package is not a bundled or imported `.bin`, the message is logged and dropped. Otherwise `WatchAppBridge.receive` parses JSON requiring string `"t"`, updates `lastContact`, and calls `onMessage` → `route`.
- Watch app identity: `package + "_" + base64(EC public key)` from the developer certificate embedded in the profile inside the `.bin` (`WatchAppCatalog.developerKey`). Phone identity: iPhone bundle ID (`Bundle.main.bundleIdentifier`) plus a fixed fingerprint constant shared with `bridge.js`.
- Outgoing `WatchAppBridge.send` encodes JSON, warns if > `maxMessageBytes = 1000`, appends to a serial `Task` queue so each message waits for the previous P2P acknowledgement. `sendBatch(messages, parallel: 3)` sends first/last ordered and middle messages in parallel batches. P2P waits up to 5 s per message.
- Watch side (`watch-apps/sample/.../common/bridge.js`): loads `@system.wearengine` via `requireModule` in try/catch; calls `setPackageName` / `setFingerprint` for the **phone** package; uses `wearengine.subscribeMsg`/`sendMsg` when SDK version ≥ 401, otherwise `FeatureAbility`; queues messages until ready; no Promises/async; only one `bridge.listen` callback.

**File upload / app install (`HuaweiSession.uploadFile`, `WatchLink.installWatchApp`)**

- Phone sends file info `0x28/0x02` (`name`, size, type 6 = app, optional addressee for icons); watch drives hash request `0x28/0x03` → consult `0x28/0x04` (unit size, encryption flag) → chunk params `0x28/0x05` (offset, size) → phone sends encrypted/sliced chunks `0x28/0x06` → result `0x28/0x07`. Watch reports install progress/result over `0x2A/0x02`: 0–100, 101 started, 102 installed, 103 failed, 104–106 removal.
- Install failure semantics: 103 at ~10% = signature/profile/package/cert refusal; 103 at ~50% = package content (`config.json`, icons including `icon_small.bin`, `version.code`, certificate mismatch). `installWatchApp` waits up to 90 s and refreshes installed list.
- `WatchAppCatalog` reads bundled `WatchApps/*.bin` and imported copies under `Application Support/ImportedWatchApps`; imported apps persist in the list. Documents-folder `.bin` files are imported on `scanDocuments()`. Bundled `WatchApps/*.bin` are Xcode resources.

**Background and lifecycle (`WatchLink` init/delegates, `inBackground`)**

- `CBCentralManager(delegate: self, queue: .main, options: [RestoreIdentifierKey: "HuaSideloadCentral"])`; `UIBackgroundModes = [bluetooth-central, audio, voip]`.
- `centralManager(_:willRestoreState:)` adopts the restored peripheral, sets `wantsConnection = true`; `reconnectLastWatch()` sees a restored connected peripheral and deliberately cancels/reconnects to force a fresh encrypted link (avoids stale session timeout).
- `didDisconnectPeripheral` resets all connection state, bridges (`reset()` cancels queues), features (`connectionLost()`), and reconnects immediately if `wantsConnection`. `disconnect()` by the user clears last watch and does not auto-reconnect.
- `inBackground` starts a `UIApplication` background task and cancels the work when the task expires. iOS can relaunch the app in the background for BLE events only while it was terminated for memory, not after a user force-quit.

**Music, notifications, speaker**

- Built-in watch music player: upload music via `0x28` type 2; title/artist query `0x25/0x09`; watch music-screen buttons `0x25/0x03` forwarded to the feature with `ownsMusicScreen`.
- Notifications: app notification service `0x7F` with app ID; notification icon offers over P2P (`in.huawei.NotificationAppIcon`), type 7 file upload.
- Watch speaker: `WatchSpeaker.ring()` reports an incoming CallKit call; user answers on watch; `AVAudioSession.playAndRecord` with HFP (`allowBluetooth`) + `mixWithOthers`; plays silence so other apps' audio (Spotify etc.) routes to the watch speaker at call quality. Exposes `onVolumeGesture` (wiggle / double wiggle / bottom) and optional mic toggles. Requires `UIBackgroundModes` `voip` + `audio`.

**UI**

- `ContentView` owns `@StateObject WatchLink`; five tabs. `Features` tab shows `NotificationSection`, `MusicSection`, `WatchSpeakerSection`, then each `feature.sections()` as `AnyView`. No dedicated service settings tab; feature-provided SwiftUI sections are the natural place for “Spotify: sign in / status / enable”.
- `InstallTab` lists `WatchAppCatalog.all + link.importedApps`, install/update/remove rows, Files import (`.bin`), and watch faces.

### 1.3 Existing strengths to reuse

- Working BLE protocol, pairing variants, encryption, slicing, reconnect, state restoration and background wake.
- Working P2P bridge with phone/watch identity, queueing, `sendBatch`, and sample `bridge.js`.
- Existing `.bin` import/install flow and installer diagnostics/check tool.
- Existing Keychain pattern and read-after-first-unlock accessibility (important for locked-phone wakes).
- Existing `WatchFeature` / `WatchFeatureProvider` extension contract, `inBackground`, `speaker`, `notify`, `log`, `sections()`.
- XcodeGen project, `Package.swift` parsing tests, unsigned IPA CI workflow.

### 1.4 Architectural weaknesses / conflicts for this project

1. **`WatchLink` is a 1,600-line monolith** mixing BLE, pairing, uploads, faces, music, health, logging and feature routing. Editing it for each new service would create regression risk and merge conflicts. → Keep feature logic outside it; use the provider hook.
2. **No request/response contract at the feature boundary.** `WatchFeature.handle` returns only `Bool`; `WatchAppBridge.send` is fire-and-forget; only P2P-level acknowledgement is awaited. There are no request IDs, application-level timeouts, structured errors, or retry rules. → Router + watch SDK protocol.
3. **Generic features receive every unmatched message.** `HelloFeature` catches `t == "hello"` from any package; adding more generic features makes route order behavior-sensitive. → Namespace platform messages with `"svc"`; keep `t:"hello"` behavior intact.
4. **Unknown watch packages are dropped.** `bridge(for:)` requires the package to be a bundled/imported `.bin`; a watch app not registered on the phone gets no reply. → Document that every first-class watch app must be bundled or imported; optionally future core change to parse incoming P2P source fingerprint (not assumed).
5. **1 KB warning is not enforcement, and JS string length is not byte length.** `WatchAppBridge.send` only logs oversized messages and still sends them; the serial queue can block behind a slow 5 s P2P timeout. → Enforce the exact serialized UTF-8 byte limit (≤1000 bytes) on watch and phone, truncate/paginate by bytes, and bound transport queues by the request deadline.
6. **`isAppActive` is a coarse 300 s `lastContact`.** Not sufficient for knowing a watch page is open, and a fixed heartbeat creates unnecessary polling. → Explicit page-session IDs, immediate fetch on page entry and user commands, local progress interpolation, and adaptive phone-provided poll delays; no phone background polling timer.
7. **Feature lifecycle is minimal** (`attach`, `watchPaired`, `connectionLost`, `musicScreenOpened`, `musicButton`). No enable/disable, permission or service health state. → Registry with per-service enable flag, per-app permission checks and status; services clear in-flight work and caches on `connectionLost`; router cancels tasks, bounds queues and rejects stale sessions.
8. **Background work is time-boxed.** `route` wraps `handle` in a background task; iOS may give roughly 10–30 s for BLE wake-ups. Individual timeouts at watch, P2P, URLSession and OAuth layers currently do not share a common budget. → One end-to-end request deadline (max 8 s) propagated as remaining budget; every inner phase uses only remaining time; no work starts after the deadline; watch-initiated work only.
9. **Incoming P2P fingerprint tags are not parsed/verified and source package is only routing metadata.** `P2P.parse` reads kind, sequence, source, destination, data, code only; `WatchAppCatalog` already derives a developer-certificate fingerprint from each installed `.bin`, and research says data messages may carry fingerprint TLVs `0x05`/`0x06`. Device pairing/encryption is the current transport trust boundary. → Investigate how to verify the sending app's identity (package + certificate fingerprint, not package alone) before exposing sensitive services; if verification cannot be established, sensitive services fail closed. Never send tokens to watch; keep credentials on phone.
10. **Legacy watch build script is pinned to old SDK/Node.** `tools/build-watch-app.sh` expects OpenHarmony API 9 + Node 16, while this Mac has working hvigor 6.24.2 / SDK API 24 and an unsigned `entry-default-unsigned.bin`. → Use our hvigor build + direct `hap-sign-tool`; reuse only `check-watch-bin.py`/icon script concepts.
11. **No Spotify URL scheme/auth state or service UI yet.** `project.yml` contains only Bluetooth/voip/audio background modes and file sharing. → Add URL scheme/optional `LSApplicationQueriesSchemes` only when Spotify OAuth is implemented; keep changes minimal.
12. **`HelloFeature` is always loaded.** It answers any `"hello"` message. → Compatible with sample/echo; platform uses distinct `svc` values and, for echo test, use e.g. `svc:"echo"`.

### 1.5 Files not to rewrite

`HuaweiProtocol.swift`, `HuaweiAuth.swift`, `HuaweiFeatures.swift`, `HuaweiSession.swift` core protocol/pairing/upload logic, `WatchLink.swift` BLE/pairing/install/health/music/notification sections, `WatchAppCatalog.swift` parser, `WatchAppBridge.swift` existing queue semantics, `WatchSpeaker.swift`, `ContentView.swift` tab structure and styling, `InstallTab.swift`, `HuaweiSession` upload state machine. Preserve all working functionality and the existing visual appearance.

Additions live in new `HuaSideload/Platform/` and `HuaSideload/Services/` files and are reached through the existing provider and `feature.sections()` hooks. Shared-file edits are the exception: keep them minimal, isolated and documented (e.g. `project.yml` Info.plist keys/URL scheme and, only if identity investigation proves it necessary, a minimal additive hook exposing verified incoming app identity or a deadline-aware send timeout). No core Bluetooth/transport change may be required merely to add a new service.

---

## 2. Research findings with sources

### 2.1 Watch Fit 4 / Lite Wearable constraints

| Topic | Finding | Evidence / status |
|---|---|---|
| Platform | Lite Wearable, JS FA only (`.hml/.css/.js`); `config.json` with `deviceType: ["liteWearable"]`; no ArkTS/TS/ArkUI | Skill repo; official samples; HuaSideload developer guide |
| Screen | Physical 408×480 square; adapted resolution 336×396; design for adapted size and verify on 408×480 physical | Skill `device-compatibility.md` (community matrix, FIT3/FIT4) |
| JS heap | FIT3/FIT2 listed 512 KB; FIT4/D2 newer unconfirmed; **treat as 64 KB minimum target** and verify actual limit | Skill `device-compatibility.md`: unknown => 64 KB baseline |
| Syntax | `.js` ES6 subset: let/const, arrow, class, default params, destructuring, enhanced object literal, for…of, rest, template strings, static import/export. **No async/await, generators, spread, dynamic import, optional chaining, nullish coalescing, BigInt, unproven Promise/Map/Set.** HML `{{...}}` must be ES5. Prefer `var`/`function`/loops in new watch code | Skill `jerryscript-syntax.md` |
| HML | Whitelist tags only: `div canvas stack qrcode list list-item swiper tabs tab-bar tab-content image-animator image img progress text marquee analog-clock clock-hand chart input slider switch picker-view`; no `<button>`, `<span>` etc.; `input type=button` for buttons; no dynamic `class`; `if`/`for` rules | Skill `hml-lite-syntax.md`, SDK `lite_component_map.js` |
| CSS | Lite constraints (e.g. avoid `flex-grow`, `position: fixed`, `font-weight` per starter notes; verify in project SDK); use Flex layout and fixed px/fp sizes; test 336×396 vs 408×480 | Skill, starter README |
| Resources | Fixed page images in `entry/src/main/js/<Ability>/common/` referenced as `/common/...`; ASCII lowercase filenames; rawfile read-only via `internal://app/rawfile/...`; `@system.file` behavior must be tested on device, not simulator | Skill `resource-layout-and-paths.md`; audio ref |
| Audio | `@system.audio` plays local MP3 only, single active source, volume 0.0–1.0, permission `ohos.permission.MODIFY_AUDIO_SETTINGS`; rawfile audio must be copied to `internal://app/music` first; stop/cleanup in `onDestroy`. Not Spotify | Skill `audio-on-lite-wearable.md` |
| Network | No independent Wi-Fi; `@ohos.net.http` unsupported on liteWearable; `@system.fetch` only via Bluetooth proxy, GT4-only per forum; Fit 4 users report `-6`; not a reliable transport. Phone must proxy | Skill; Huawei forum/docs; HuaSideload README |
| Icons | Installer expects `resources/base/media/icon.png` (114×114) and `icon_small.png` (41×41); missing `icon_small.bin` causes 103 at 50%. Our current WatchPlayer icons are 192×192 and 128×128 → must fix before sign/install | HuaSideload `docs/DEVELOPMENT.md`; our project `entry/src/main/resources/base/media/` |
| Install identity | Profile bundle must equal `config.json` `bundleName`; device UDID must be listed; newer HarmonyOS watches may check **developer UDID**, not the UDID shown first | HuaSideload README troubleshooting #7/#10; `ProductInfo.developerUDID` |
| Toolchain | This Mac: DevEco Studio 6.1.1.280; CLI 6.1.1.280 (hvigor 6.24.2, SDK API 24); `hvigorw assembleHap` produces `entry-default-unsigned.bin` and `.hap`; `hap-sign-tool.jar` / `app_packing_tool.jar` available | Local verification (Dec 16) |

### 2.2 HuaSideload on Fit 4, signing, and watch side

- Upstream README lists Fit 4/4 Pro firmware 6.1.0.117: pairing, watch info, file upload work; **app install failed with 103 at 10%**; issue #7/#10 led to developer UDID support. HuaSideload shows both UDIDs on the Watch tab (`Show identity`).
- `docs/DEVELOPMENT.md`: AGC flow = create app/package → debug cert from CSR → Devices (sports watch) → Profiles (Debug, cert + watch) → one profile per new watch app bundle; key, cert, device reused. Profile file parent uses package name in upstream guide; our local file is `signing/WatchPlayerProfileDebug.p7b` for `com.vesstra.watchplayer`.
- Debug profile currently extracted locally: validity 2026-12-16 10:36 UTC → **2026-12-30 10:26 UTC** (14-day trial profile), debug, bundle `com.vesstra.watchplayer`, one UDID, embedded development certificate matching `signing/watchplayer.p12`. Embedded certificate is present inside the `.p7b` (a `.cer` can be extracted or downloaded from AGC). Profile renewal is therefore a hard operational requirement.
- Watch signing can be done **without DevEco GUI** using official `hap-sign-tool.jar` (CLI 6.1.1.280) on the inner `entry-default-unsigned.bin` with `-inForm bin`, then verify with `verify-app` and `tools/check-watch-bin.py`. hvigor’s own signing-config path expects DevEco-generated encrypted passwords (error `00303116` on plaintext), so use `hap-sign-tool` directly for CLI builds; DevEco GUI Signing Configs remains the official alternative for HAP builds.
- `tools/check-watch-bin.py` validates first byte `0xBE`, signed block, bundle match, device type, label/icon rules, `/assets/<module>/resources/base/media/icon.bin` + `icon_small.bin`, `/assets/js/default`, and profile bundle/UDID list.
- Watch apps added from Files are copied to `Application Support/ImportedWatchApps`; bundled apps live in `WatchApps/*.bin`. A watch app can only message the phone if its `.bin` is known to the app (bundled or imported); `WatchAppBridge.phonePackage` is the iPhone bundle ID, baked into the watch app at build time.
- Watch app build realities from upstream sample/games:
  - `bridge.js` must replace `__HUASIDELOAD_PHONE_PACKAGE__` with the iPhone bundle ID and use fingerprint `CA612C488CBB19EE1601EAFFFE084ED6AC674AF264A861D9101CF1A3A191693E` unless both sides are changed together.
  - Never import `@system.wearengine` statically; `requireModule` in try/catch.
  - Never set `module.metaData.supportLists` (freezes app at launch); official Explore-In-HMOS samples use it for their Android companions, but HuaSideload explicitly found it freezes the watch app and its bridge works without it.
  - Start phone connection on a real page after a plain splash page; `router.replace` after ~400 ms.
  - Restart/cleanup: clear timers/listeners in `onDestroy`; keep screen on only while useful (`@system.brightness.setKeepScreenOn`).

### 2.3 Wear Engine P2P, multiple apps, background, limits

- **Identity/routing**: each watch app has its own package and developer-certificate fingerprint; phone app is addressed by iPhone bundle ID + fixed fingerprint. Messages carry source/destination and (for data) research reports fingerprint TLVs (`0x05`/`0x06`), but HuaSideload's current `P2P.parse` does not expose them. The phone can host multiple watch apps under the same companion because each `.bin` yields a distinct `WatchAppBridge` and each incoming message carries its source package; each watch app is a separate Wear Engine client. Package is used for routing to a bridge, **not** as proof of identity: sensitive services require a verified package + certificate fingerprint and an explicit per-app grant (see §3.8). Whether the incoming fingerprint TLVs are reliably populated and authenticated is an investigation task in Phase 1/3, not an assumption.
- **Max message**: 1 KB (Huawei Wear Engine iOS / Lite Wearable docs); HuaSideload uses a 1000-byte guard. The real limit is **1000 bytes of the serialized JSON encoded as UTF-8**, including keys, punctuation and multi-byte characters. JavaScript string length (UTF-16 code units) must never be used as the check. File transfer phone→watch (iOS) is not supported. Messages exceeding the limit are split, truncated on UTF-8 boundaries or paginated by the application.
- **Latency/throughput**: HuaSideload developer notes ~0.3 s round trip per message; batch/parallel only helps with multiple messages; serial queue needed to preserve order. Design UI around immediate entry/command fetches, local progress interpolation and adaptive polling (see §5.2/§5.3), not fixed high-frequency polling or streaming. A request deadline budget covers the whole round trip; transport waits are not given an independent longer timeout.
- **iOS CoreBluetooth background** (Apple CoreBluetooth Programming Guide):
  - `bluetooth-central` background mode wakes app from suspended state for connection/characteristic events and allows background connect; scans are coalesced/slower.
  - App is not allowed to run forever; system may terminate it for memory; state preservation/restoration with restore identifier relaunches it for pending BLE work.
  - On wake, Apple advises completing work quickly (around 10 seconds; `beginBackgroundTask` can buy a short extension, but not unlimited). Extra unrelated work risks throttling/termination.
  - **Force-quit in app switcher stops BLE event delivery/relaunch** until user opens app again. After device restart, open app once to re-establish connection.
  - Locked phone: BLE events can wake the app; Keychain items must be readable after first unlock (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` — existing backend already uses this). Network calls may be possible during the background task but are not guaranteed to finish if iOS suspends; keep the end-to-end request budget within the wake window (hard maximum 8 s), use the remaining deadline for every inner request and fall back to a cached snapshot marked stale on failure.
  - No reliable periodic network polling while suspended; watch-initiated messages are the reliable trigger.
- **Bluetooth state restoration in HuaSideload**: implemented with restore ID and `willRestoreState`; expected to work under Signulous if bundle ID and Info.plist background modes survive re-signing (verify).

### 2.4 Signulous, entitlements, licensing

- Signulous (signulous.com, Dec 2026): cloud signing using Apple code-signing tools, advertises development + distribution certificates “with all possible entitlements, including push notifications and JIT”, and custom IPA upload/signing. Powered by iOS App Signer. It is a signing service, not a development environment.
- For this app, the capabilities that matter are:
  - `UIBackgroundModes`: `bluetooth-central`, `audio`, `voip` — these live in **Info.plist**, not entitlements; iOS App Signer-style re-signing should preserve them, but must be verified from the signed IPA/device.
  - CoreBluetooth and CallKit used this way need **no special entitlement** beyond the Info.plist background modes; no push/associated domains/app groups/HealthKit are added by our plan.
  - Keychain default access group is derived from the signing team/application identifier. If the existing HuaSideload install was signed by one certificate/team and our fork is signed under another, existing Keychain pairing keys may become unreadable → needs one re-pair. Keep the **same bundle ID** and use the same Signulous signing identity when installing over the existing app to maximize continuity; test before deleting anything. Do not add keychain sharing/App Groups unless a real need is proven (extra profile/entitlement risk).
  - Signulous temporary certificate revocations/re-sign events are outside our control; renewals may require reinstall and re-pair if Keychain/team changes. Treat user data preservation as best-effort unless using same signing identity.
- **Existing bundle/signing discovery before building**: determine the currently installed HuaSideload bundle ID and signing configuration first (device/app inspection or the user's Signulous dashboard); use that existing bundle ID for the fork build where possible. Preserve pairing information and imported watch applications where possible by installing over the existing app without deleting it and keeping the same signing identity. This is best-effort under Signulous re-signing; record the exact findings and fallback in `docs/IMPLEMENTATION_NOTES.md` before the first fork build.
- **AGPL-3.0**: upstream core is AGPL-3.0 (SWIFT port of Gadgetbridge Huawei protocol). Personal use/signing for your own device is one thing; **distributing a modified IPA to other people** requires providing corresponding source under AGPL-3.0, keeping license/notices, and stating changes. If the IPA is shared via Signulous/public link, publish the fork source and notices. This plan adds new source under the same repo license; reused MIT assets (if any) keep their MIT notices.

### 2.5 Spotify as of December 2026

**API/tier changes (official Spotify docs):**

| Change | Detail | Impact |
|---|---|---|
| Access tiers (Dec 8, 2026) | **Personal** (hobby/personal, owner needs Premium, up to 5 users, immediate), Business (registered business + KYB), Partner | Personal tier is sufficient for one iPhone; no public distribution |
| Personal app limits | Up to 25 Client IDs per developer account (July 23, 2026); quota counted per developer account across apps | Keep one app + one user; don't create many Client IDs |
| Feb 6, 2026 security update | Development Mode reduced endpoints; `product` removed from `/me`; some endpoints removed/renamed; Search limit max 10/default 5 | Player endpoints remain; playlist item endpoint is `/playlists/{id}/items`, library is `/me/library`; detect Premium from command errors, not `/me` |
| Refresh tokens (Jun 18, 2026) | Expire **6 months (180 days)** from original user authorization for apps registered in Developer Dashboard; refreshing access token does not extend; expired → `400 invalid_grant` → re-auth | Store `authorizedAt`, re-auth proactively around 170 days and on invalid_grant |
| Access tokens | Expire in **1 hour** (`expires_in` 3600); refresh via PKCE token endpoint with `client_id` + `refresh_token` (no secret); store rotated refresh token if returned | Single-flight refresh; retry once only on 401 after refresh |
| PKCE (since Feb 2025) | Confidential clients must use PKCE; mobile apps use **Authorization Code with PKCE** | No client secret embedded; use `code_challenge_method=S256` |
| Redirect URIs | Mobile apps may use custom scheme (e.g. `huasideload-spotify://callback`); must exactly match Dashboard; loopback HTTP allowed for loopback; mobile custom scheme is intended | Register custom scheme in Spotify Dashboard + Info.plist `CFBundleURLTypes`; use `ASWebAuthenticationSession` |
| Quotas/rate limits | Personal apps share an unpublished quota per developer account; 429 + `Retry-After`; `reason:"QUOTA_EXCEEDED"` means stop/retry later, otherwise rate limit; cache and reduce requests | Do not poll continuously while watch is closed; cache state 2–5 s; backoff; don't auto-retry quota |
| Available Player endpoints | `GET /me/player`, `GET /me/player/currently-playing`, `GET /me/player/devices`, `PUT /me/player/play|pause|seek|volume|repeat|shuffle`, `POST /me/player/next|previous|queue`, `PUT /me/player` (transfer) | Sufficient for remote controller |
| Playlists | `GET /me/playlists`; `GET /playlists/{id}/items`; item fields renamed `tracks`→`items`; only user's own playlist returns `items` in `/playlists/{id}` | MVP playlist browsing limited to user's own/followed playlists; use `/me/playlists` + `/playlists/{id}/items`; page sizes small for watch |
| Library | `PUT /me/library?uris=...`, `DELETE /me/library?uris=...`, `GET /me/library/contains?uris=...`; old `/me/tracks` save/removed removed | Like/unlike current track via `/me/library`; scopes `user-library-read`, `user-library-modify` |
| Premium/active device | Playback control requires Premium for the authenticated user and an active Spotify Connect device; no active device → `404`/`NO_ACTIVE_DEVICE`; restricted device (`is_restricted`) rejects commands; `actions.disallows` flags unavailable actions | Watch shows “Open Spotify on iPhone/device” and disables buttons using `actions.disallows`; handle 403 `PREMIUM_REQUIRED` |

**OAuth flow recommendation (MVP):**

- Phone-only `ASWebAuthenticationSession` with PKCE S256; client ID public; redirect `huasideload-spotify://callback` (must match dashboard exactly).
- Scopes: begin with `user-read-playback-state`, `user-modify-playback-state`, `user-read-currently-playing`. Add `playlist-read-private`, `playlist-read-collaborative`, `user-library-read`, `user-library-modify` for playlists/like.
- Token exchange/refresh via `https://accounts.spotify.com/api/token` with `URLSession`; access token in memory, access + refresh tokens + expiry + authorization timestamp in a dedicated Keychain store (no UserDefaults fallback). Refresh on expiry/401; `invalid_grant` clears tokens and marks reauth; `invalid_client` is config error. Never transmit tokens or client secret to watch; no token logging.
- Read state from `GET /me/player`: `is_playing`, `progress_ms`, `item.name`, `item.artists[].name`, `item.duration_ms`, `item.uri`, `device.name`, `device.volume_percent`, `device.supports_volume`, `actions.disallows`, `currently_playing_type`. If 204 or `item == null`: nothing playing / ad / no active device (distinguish via `currently_playing_type` and device).
- Commands: `play`, `pause`, `next`, `previous`, `seek`, `volume`, `shuffle`, `repeat`, `like/unlike`; later transfer/playlist start. After a command, fetch state to confirm; avoid duplicate mutating retries.
- Polling strategy: **adaptive, never fixed 3 s polling, and no background polling**. Fetch immediately on page entry (`enter`) and after every user command; the watch interpolates progress locally from the returned `po` anchor and never fetches just to advance the clock. The phone returns a next-poll hint (`nx`) with each snapshot: while playing, poll slowly (starting ~10 s, backing off ×1.5 up to 30 s) and schedule a refresh around predicted track end; while paused/idle/no active device, stop automatic polling (`nx=0`). Page hide stops the watch timer; a new page entry fetches immediately. On 429/quota honor `Retry-After` and suppress polling; on network/5xx use bounded exponential backoff and return the last snapshot marked stale. The phone holds no polling timer. Measure request counts and battery later (§9.4) before tuning intervals.

**Official Spotify iOS SDK (App Remote) comparison:**

- Pros: real-time player state via `SPTAppRemotePlayerStateDelegate`, official SDK, can control Spotify app directly, offline auth support for 24 h, less polling. Requires Spotify app installed/logged in, physical device, `SpotifyiOS.framework`, `-ObjC`, bridging header, custom URL scheme, `LSApplicationQueriesSchemes: ["spotify"]`; client ID + redirect URI in dashboard; App Remote connects to Spotify app.
- Cons: binary framework and extra signing/link risk; Spotify app must be running for state updates; can disconnect when app backgrounds/terminates; volume is not exposed in the overview (use Web API for volume); Personal tier Premium still applies; more build complexity under Signulous.
- **Decision**: Web API first for MVP. If measured polling latency/quotas or background reliability are poor, prototype App Remote behind the same `SpotifyService` interface as an alternate state/control backend. Do not mix both in first implementation.

**Feasibility of “play Spotify over watch”**:

- Watch cannot stream Spotify; no Spotify SDK/DRM/audio stack on Lite Wearable; `@system.audio` local MP3 only; watch is not A2DP receiver.
- Achievable watch product: full remote UI/control of Spotify playing on iPhone/Connect device; optionally reuse HuaSideload `WatchSpeaker` so the iPhone's current audio (including Spotify) plays through the watch speaker during a fake answered call, at call quality. That mode shows the watch call screen and can't be left; it is separate from the in-app remote UI and requires the iPhone's Bluetooth HFP link to the watch.

**Existing open-source watch Spotify/music projects:**

| Repo | What it is | Reuse | License |
|---|---|---|---|
| `Explore-In-HMOS/sportwatch-music-controller` | Official-style Lite Wearable music remote (player/playlist/phone-not-connected pages, play/pause/prev/next, album art, progress) + Android companion over Wear Engine; supports Fit 3/4 | UI layout/interaction ideas and icons (re-check against Lite constraints); **do not** copy `supportLists` config or its bundled Wear Engine SDK | MIT |
| `Explore-In-HMOS/sportwatch-wear-engine-lite-wearable-to-mobile` | P2P message/file sample + Android phone | Reference for message/file semantics | Check repo license |
| `madalindk/Huawei-GT2-Spotify` | GT2 Pro UI/assets only, no real Spotify integration | No functional reuse | Check repo |
| `Explore-In-HMOS/hmos-index` | Index of 89 SportWatch/JS projects (media, connectivity, storage, UI) | Reference only | Per repo |
| `HaxSif/Spotty` | Wear OS/Android Spotify remote | Irrelevant (not Lite Wearable) | — |
| `lantianhcgp/lite-watch-starter` | Fit3 schedule/calendar apps, CI build/sign pipeline, notes on config sanitization, screenshots | Build/CI ideas and Fit 3/4 layout patterns; not core dependency | Check repo |

### 2.6 Confirmations vs. assumptions

**Confirmed by source/docs:**

- Fit 4 uses Lite Wearable JS FA; sizing 408×480 / 336×396; no independent network; `@system.audio` local only.
- HuaSideload supports private `WatchFeatureProvider`; P2P bridge exists; 1 KB message limit; 0.3 s round trip; force-quit stops background BLE relaunch; background wake time is short.
- Spotify Personal tier, Premium requirement, 6-month refresh tokens, PKCE, player endpoints and library/playlist endpoint renames as of Dec 2026.
- Current WatchPlayer project builds unsigned `.bin`/`.hap`; profile exists for `com.vesstra.watchplayer`, valid to Dec 30, 2026, and contains matching dev cert.

**Requires physical/device verification (see §11):** whether incoming P2P fingerprint TLVs provide a verifiable app identity (and if not, what minimal additive hook is needed); Fit 4 JS heap; actual Fit 4 developer UDID acceptance with this profile; two watch apps messaging the same phone concurrently; availability of background network during BLE wake on iOS 26/locked phone; Signulous preserving Info.plist/Keychain identity and imported apps; adaptive Spotify quota/request behavior; Spotify OAuth custom scheme after Signulous re-sign; profile-expired app behavior; battery rate.

---

## 3. Proposed architecture and diagrams

### 3.1 Principles

- **One IPA, many services, one BLE session.** Existing `WatchLink` owns the only `CBCentralManager` and `HuaweiSession`. Services never touch BLE and adding a service never requires changing the core Bluetooth stack.
- **Watch apps are independent packages**, each with its own `.bin`, signing profile, bundle name and AGC app ID. They all talk to the same iPhone bundle ID and are routed on the phone by `(source package, service id)`. Routing by package is **not** authorization; see §3.8.
- **Phone does all network/secret work.** Watch holds no tokens and makes no HTTP requests.
- **Watch-initiated, short-lived work only.** No phone timers/polling when the watch app isn't visible. Page entry and user commands fetch immediately; progress is interpolated locally; further polls are adaptive and stop when paused/idle or page hidden.
- **One request deadline, cancellable work, bounded queues, session isolation.** Every request has an end-to-end budget; phone work is cancelled at the deadline, on disconnect, or when a page session is superseded. No unbounded queue. Non-idempotent commands are deduplicated by command ID. Late/stale responses from old connections or page sessions are dropped.
- **Exact byte limit.** Every encoded platform message is checked as actual serialized UTF-8 bytes ≤1000 on both watch and phone.
- **Small and additive.** New Swift files only under `HuaSideload/Platform` and `HuaSideload/Services`; no edits to BLE/session/core files beyond the minimal, isolated hooks proved necessary by the identity/timeout investigation. New watch library is one small file plus page code. Companion management uses existing `Feature.sections()` patterns, preserving HuaSideload's look and behavior.

### 3.2 Component diagram

```
┌──────────────────────────── iPhone (one IPA) ────────────────────────────┐
│ HuaSideload core (unchanged functionality)                               │
│  WatchLink ── HuaweiSession ── BLE FE86/FE01/FE02 ── Pairing/Encryption  │
│     │  features[]                                                         │
│     ├─ HelloFeature (existing, t=="hello")                               │
│     └─ PlatformFeature  (via HuaSideloadPrivateFeatures)                 │
│           └─ ServiceRouter (deadline, sessions, bounded queues, dedupe)  │
│                 ├─ AppIdentityVerifier / PermissionStore  (per-app gate) │
│                 └─ ServiceRegistry                                       │
│                      ├─ EchoService        (phase 1 test, open)          │
│                      ├─ SpotifyService     (phase 4; requires per-app grant)
│                      │    ├─ SpotifyAuthManager (ASWebAuthenticationSession)
│                      │    ├─ SpotifyTokenStore  (Keychain, no UserDefaults)
│                      │    └─ SpotifyAPIClient   (URLSession; remaining deadline)
│                      └─ Future: Health/Notes/Calendar/Reminders (sensitive)
│  PlatformSettingsView (feature.sections()) on existing Features tab      │
│    = service enable/status + per-app permissions in existing UI style    │
│  WatchAppBridge per watch package (existing, queue/sendBatch)            │
└───────────────────────────────────┬──────────────────────────────────────┘
                                    │ Wear Engine P2P (0x34), JSON ≤1000 UTF-8 bytes
                                    │ encrypted BLE, source package + fingerprints
┌───────────────────────────────────┴──────────────────────────────────────┐
│ Watch Fit 4 (per watch app package)                                      │
│ pages/index (splash) → pages/player (state + controls) → pages/playlists  │
│ common/bridge.js (existing Wear Engine wrapper)                           │
│ common/companion.js (phase 3: session/id/deadline, byte guard, scheduler) │
│ common/icons/*.png, page HML/CSS/JS                                      │
└───────────────────────────────────────────────────────────────────────────┘
```

### 3.3 Request/response sequence

```
Watch page           companion.js          bridge.js        iPhone WatchLink     Router + PermissionGate   SpotifyService
   |                      |                     |                  |                      |                     |
   |-- page enter ------->| new page session sid, immediate fetch   |                      |                     |
   |                      |-- req(sid,id,dl)-->|                  |                      |                     |
   |                      |                     |-- P2P data ----->|                      |                     |
   |                      |                     |                  |-- route(svc,..) ---->| identity verified?  |
   |                      |                     |                  |                      | per-app grant?      |
   |                      |                     |                  |                      |-- handle(deadline)->|
   |                      |                     |                  |                      |                     |-- GET /me/player (remaining time only)
   |                      |                     |                  |                      |<-- snapshot+nx -----|
   |                      |                     |<-- send(res,sid,id,≤1000 bytes) -------|                     |
   |                      |<-- P2P res ---------|                  |                      |                     |
   |<-- callback(res) ----| response only if sid matches current page session and not timed out
   |-- UI update + local 1 s progress interpolation (no network) -->|
   |-- schedule next poll only if nx>0 and page visible ----------->|
```

- The watch page sends one immediate state request on entry (`enter`). User commands cancel any in-flight idempotent read, are sent with a unique `cid`, and return a fresh snapshot on success. A single in-flight request is allowed per page; a command may supersede a read. There is no fixed heartbeat: the phone returns an `nx` next-poll hint (0 = stop automatic polling) and the watch schedules it only while visible and idle.
- Every request carries a relative deadline `dl` (phone processing budget); the watch separates a shorter or longer budget per operation class (see §5.5). The phone turns `dl` into a monotonic deadline, checks identity/permissions, runs the service with only the remaining time, and sends a response only if that request is still current and its deadline has not passed.

### 3.4 Background/reconnect sequence

```
Watch page entered ── immediate enter request ──► iPhone wakes (if suspended, BLE event) ──► route() wraps in beginBackgroundTask
                                                   │
                                                   ├─ verify app identity + permission
                                                   ├─ compute monotonic deadline from dl
                                                   └─ fetch /me/player within remaining deadline (hard max 8 s total)
Watch page visible, playing ── watch schedules next poll from phone hint nx (starts ~10 s, backs off to 30 s, aligned to track end)
Watch page paused/idle ── nx=0 → no automatic requests; manual refresh/command/entry fetches immediately
Watch page hidden/closed ── timers stopped, new page instance uses new sid → no requests; phone may suspend (no phone timers)
Bluetooth drop ── WatchLink.resetConnectionState() ──► router.connectionLost(): increment connection epoch, cancel all tasks,
                  drop old-sid requests, clear volatile caches; late results from previous epoch are never written or sent
New page session ── new sid ──► cancel prior page tasks for that app, supersede session; old responses/requests are stale
Reconnect ── watchPaired() ──► next immediate page request re-fetches state under new connection epoch
Force-quit phone app ──► watch requests time out ──► show "Open HuaSideload"; no auto-relaunch by iOS
```

### 3.5 Spotify auth/data flow

```
Phone Settings (Features tab → Platform → Spotify)
  [Sign in] → SpotifyAuthManager.signIn()
      PKCE verifier/challenge/state → ASWebAuthenticationSession
      → accounts.spotify.com/authorize (scopes)
      → huasideload-spotify://callback?code=...&state=...
      → POST accounts.spotify.com/api/token (grant_type=authorization_code, client_id, code, redirect_uri, code_verifier)
      → access_token (1h), refresh_token (6 months), expires_in, scope
      → SpotifyTokenStore (Keychain: access/refresh/expiresAt/authorizedAt/scope) ; never logged ; never sent to watch
Watch request → SpotifyService (single monotonic request deadline)
  ensureAccessToken(): if expired/401 → POST token (grant_type=refresh_token, client_id, refresh_token)
      single-flight shared refresh; each waiter only waits up to its remaining deadline
  → GET https://api.spotify.com/v1/me/player with Bearer access_token, timeout = remaining deadline
  → compact snapshot + nx (next poll hint) to watch
Command (with cid) → duplicate check/serialize → ensure token → PUT/POST /v1/me/player/... → refresh snapshot → res
  all token/API calls share the command's remaining deadline; no independent 8 s/10 s constants
```

### 3.6 Data ownership / state

| Data | Owner | Storage | Lifetime |
|---|---|---|---|
| BLE pairing key, device UUID | `HuaweiSession`/`WatchStore`/`CredentialStore` | Keychain (`AfterFirstUnlockThisDeviceOnly`) + UserDefaults UUID | Existing; survives relaunch |
| Spotify Client ID, redirect URI | Build config (Info.plist / `SpotifyConfig`) | Not secret | Build time |
| Spotify access/refresh tokens, expiry, `authorizedAt`, scope | `SpotifyTokenStore` | Dedicated Keychain service, **no** UserDefaults fallback | Access 1h; refresh 6 months; cleared on sign-out/invalid_grant |
| Per-app service grants | `PermissionStore` (owned by `PlatformFeature`) | UserDefaults, keyed by verified app identity (package + certificate fingerprint) + service id; not secret | Persistent until revoked, app removed, or identity changes |
| Page session / connection epoch / current tasks | `ServiceRouter` | Memory only | In-flight tasks cancelled and dropped on disconnect, deadline, or superseding `sid`; no cross-session response writes |
| Duplicate-command table | `ServiceRouter` | Bounded in-memory table (e.g. ≤64 entries, TTL 10 min per verified app) | Survives page/session changes within TTL; cleared on app removal/sign-out where applicable |
| Spotify playback snapshot | `SpotifyService` | Memory only; in-flight single-flight coalescing (no multi-second stale cache on `enter`), page-scoped writes | Cleared on `connectionLost`, new page session/sign-out; last snapshot only returned marked stale on error |
| Spotify `nx` next-poll hint | `SpotifyService` computes; watch schedules | In response snapshot, not persisted on phone | Watch stops timer on page hide/paused/idle; phone owns no timer |
| Playlist/device pages | `SpotifyService` | Small bounded cache (e.g. 1 page, tied to page session) | Evicted/cleared on new session/connection loss |
| Service enable flags | `ServiceRegistry` | UserDefaults | Persistent |
| Watch-side state | Page `data` + `companion.js` session/pending/next-timer | Only scalars/short strings + one bounded page list (≤8 items); no persistent secrets | One in-flight request max; cleared on hide/destroy; new page session on re-entry |
| Logs / Phase 4 usage counters | `WatchLink.append` / `host.log` | In-memory bounded log; counters for state fetches, refreshes, commands, errors, poll reasons | Must redact tokens; never log authorization codes/verifiers/URLs with code; counters used for measurement, bounded |

### 3.7 Decision log

- **Chosen**: start with the iOS companion platform and `EchoService`, not the watch Hello World app. **Why**: the signing pipeline is assumed workable; companion foundation and an installable IPA are the first required deliverables; watch installation is tested in Phase 3 when the companion is ready.
- **Chosen**: additive `PlatformFeature` via existing provider; preserve core BLE/pairing/feature code and existing UI style. **Why**: zero behavioral rewrite, upstream merges trivial, existing features and appearance intact.
- **Chosen**: JSON compact keys, not binary. **Why**: 1 KB is enough with byte-safe truncation/paging; watch parser is simple; no alignment/codec risk.
- **Chosen**: adaptive watch-driven fetching with local progress interpolation instead of fixed 3 s heartbeat/phone polling timer. **Why**: immediate page-entry/command freshness, far fewer API calls and radio wakeups; stops automatically when hidden/paused/idle; phone background timers are unreliable anyway; tune after measurement.
- **Chosen**: one end-to-end deadline budget (max 8 s) with relative `dl`, cancellation and bounded queues, not per-layer timeout constants. **Why**: layers cannot outlive the watch's patience; cancels wasted work and bounds memory/queues; fits the iOS background wake window.
- **Chosen**: page-session ID (`sid`), phone connection epoch and command IDs (`cid`) to filter stale responses and deduplicate non-idempotent commands. **Why**: old page/connection work must never overwrite current state or replay `next`/`play`.
- **Chosen**: exact serialized UTF-8 byte limit (≤1000) on both sides. **Why**: JavaScript string length undercounts multi-byte characters; transport limit is bytes.
- **Chosen**: per-app service permissions gated by verified app identity (package + certificate fingerprint), failing closed for sensitive services. **Why**: package name is routing metadata, not authentication; Health/Notes/Calendar/Reminders and personal data must not be exposed on package name alone.
- **Chosen**: Web API + PKCE. **Why**: no framework/signing complexity; controls/state sufficient; documented constraints manageable.
- **Rejected**: phone-to-watch file transfer for album art in MVP (Huawei iOS file transfer unsupported; base64 chunks + watch file write unverified and expensive). Use static placeholder; revisit with measured chunking.
- **Rejected**: generic plugin reflection/registry overengineering. A dictionary of 2–5 services and string switch on `op` is enough; adding a service = new Swift class + watch app op mapping + tests.
- **Rejected**: per-app new signing keys/App IDs. Reuse key/cert/device; create only a new App ID + profile per new watch app bundle name.

### 3.8 Per-application service permissions and verified identity

**Goal.** A watch app can use only the services the user has enabled for that app, and sensitive services (Health, Notes, Calendar, Reminders and any future personal-data service) are never exposed on a package name alone. This is a lightweight permission check, not a security platform or cryptographic reverse-engineering project.

**Identity model.**
- `AppIdentityStatus` is one of:
  - **verified**: source package matches a known bundled/imported `.bin` **and** the sending app's identity fingerprint is verified against that installed app's developer-certificate fingerprint (already derivable from `WatchAppCatalog.developerKey`) using a transport-provided/authenticated value, not a package string alone.
  - **unverified**: package is known but the incoming identity cannot be verified (tag absent, mismatch, unknown format).
  - **unknown**: no matching bundled/imported app.
- A verified identity is the pair `(package, certificateFingerprint)`. Grants keyed only by package are invalid; a different signing certificate, reinstalled/updated app with a different identity, or removed app gets no inherited sensitive grants.
- **Verification investigation (Phase 1, validated with two apps in Phase 3):** inspect `HuaweiSession.handleP2P` / `P2P.parse` and available Wear Engine metadata for fingerprint TLVs `0x05`/`0x06` or equivalent authenticated source identity; determine whether they are present on every data message and their exact encoding. Prefer an existing authenticated value. If a minimal additive extraction hook in the P2P path is required, isolate it and leave existing feature routing unchanged. Do not perform cryptographic reverse engineering. Until verification is proven on device, sensitive services remain unavailable; package names alone never unlock them.
- **Fail-closed rule:** while status is `unverified` or `unknown`, requests to sensitive services return `unverified`/`denied` and are not dispatched. `EchoService` is diagnostic/open by default (Phase 1); Spotify and all future personal services are per-app-grant services. Even if identity verification is still under investigation in Phase 1, the router/permission gate and unit tests are implemented and tested with a synthetic identity provider; Phase 3 plugs in the device-verified source.

**Permission model.**
- Each `CompanionService` declares its access class: `open` (diagnostic Echo only) or `perApp`.
- `PermissionStore` persists grants: `(verifiedIdentity, serviceID) -> Bool`. Sensitive services default to **denied**; granting is explicit user action in `PlatformSettingsView`. Service global enable/disable remains separate: both global service enabled and per-app grant must allow a request.
- The phone is authoritative. The watch SDK sends no permission token and cannot grant itself access. On denial the watch shows a short message (e.g. "Approve in HuaSideload"); the phone log records package, identity status and service, never payload data/tokens.
- **UI:** `PlatformSettingsView` lists companion services and, for per-app services, each known watch app with identity state (`Verified`, `Unverified`) and a grant toggle default off. It uses the same section/list/toggle style as existing Features sections; no new tab, no redesign. Unverified apps can be listed with a warning but cannot be granted sensitive access until verification succeeds.
- **Lifecycle:** removing an imported/bundled app removes its grants (for bundled defaults, grants are cleared if identity changes or app absent); app update/reinstall with same package + same certificate retains grants; changed certificate/package resets them. `connectionLost` does not clear grants; it clears in-flight work/caches only.
- **Future services:** Health, Notes, Calendar, Reminders must be added as `perApp` services. No service may read sensitive data before `PermissionStore` authorizes the verified identity; router enforces this centrally so a new service cannot forget the check. Tests cover unknown/unverified/denied/granted/revoked/identity-change cases.

---

## 4. Proposed directory tree

### 4.1 iPhone fork (additive to upstream)

```
HuaSideload/                          (existing root app name retained)
  Platform/                           NEW — Phase 1; no BLE rewrite
    CompanionService.swift            protocol + request/payload/error types + access class (open/perApp)
    ServiceRouter.swift               envelope validation, identity+permission gate, deadline/context,
                                      per-app sessions/epochs, bounded queues, command dedupe, UTF-8 byte guard
    ServiceRegistry.swift             ordered services, enable flags, permission metadata, lifecycle fan-out
    AppIdentity.swift                 AppIdentityStatus + verification lookup contract + installed-app match
    PermissionStore.swift             per-app service grants keyed by verified identity (UserDefaults)
    PlatformFeature.swift             WatchFeature implementation + provider registration
    PlatformSettingsView.swift        existing-style service sections + per-app permissions UI
    ServiceLog.swift                  redacted logging/counters helper (bounded; uses host.log)
  Services/
    Echo/
      EchoService.swift               Phase 1 test service: echo/error/timeout/ordering (open, diagnostics only)
    Spotify/                          Phase 4
      SpotifyConfig.swift             client ID, redirect URI, scopes, endpoint constants
      SpotifyTokenStore.swift         Keychain-only token persistence
      SpotifyAuthManager.swift        PKCE + ASWebAuthenticationSession + deadline-bounded single-flight refresh
      SpotifyAPIClient.swift          URLSession using remaining deadline; status/Retry-After handling
      SpotifyModels.swift             compact snapshot mapper + nx adaptive poll hint computation
      SpotifyService.swift            CompanionService: enter/poll/state/control/playlist ops
      SpotifySettingsView.swift       sign in/out, status, last error, enable toggle (existing style)
  (existing source files unchanged; shared-file edits are minimal, documented exceptions)

project.yml                            KEEP UIBackgroundModes [bluetooth-central, audio, voip] and existing
                                       scheme/signing config; Phase 4 ADD only CFBundleURLTypes for Spotify callback.
                                       Do not add LSApplicationQueriesSchemes unless App Remote is later adopted.
Config/local.env.example               document discovered existing HUASIDELOAD_BUNDLE_ID (not a new default),
                                       existing signing/team configuration, optional SPOTIFY_CLIENT_ID (public)
docs/PLATFORM_PLAN.md                  this revised plan copied into the fork (persistent source of truth)
docs/DECISIONS.md                      architectural decisions and rationale (append-only concise log)
docs/IMPLEMENTATION_NOTES.md           phase progress, remaining tasks, test log, gotchas, exact upstream-touch list
Tests/ or Package.swift                Phase 1 unit tests: routing, permissions, UTF-8 serialization,
                                       deadlines/cancel/queues, dedupe, stale sessions, error handling
```

Watch app (Phase 3 onward; reuse our existing `com.vesstra.watchplayer` project):

```
entry/
  src/main/
    config.json                        bundleName com.vesstra.watchplayer, deviceType liteWearable,
                                       API compatible/target 5.0.0(12), pages index/player/playlists,
                                       no supportLists, no unnecessary permissions
    js/MainAbility/
      app.js                           minimal lifecycle; no timers/heavy objects
      common/
        bridge.js                      existing Wear Engine wrapper (keep close to upstream)
        companion.js                   Phase 3 request/response/event SDK: sid/id/cid/dl, UTF-8 byte guard,
                                       one in-flight, adaptive poll timer, status (ES5-style callbacks)
        utf8.js (or helper)             small UTF-8 byte-length helper used by companion.js (if needed)
        icons/                         ASCII lowercase PNG icons, pre-scaled
      pages/
        index/  index.{hml,css,js}     plain splash; router.replace after ~400 ms
        player/ player.{hml,css,js}    main state + controls + immediate enter + local progress + adaptive poll
        playlists/ playlists.{...}     Phase 4 incremental paged list (bounded)
    resources/base/media/
      icon.png  (114×114)
      icon_small.png (41×41)
```

Second test watch app for isolation (Phase 3):

```
watch-apps/notes-mini/                 new bundle e.g. com.vesstra.watchplayer.notes
  entry/src/main/config.json           own AGC App ID + debug profile; same signing key/cert
  ... minimal page sending {"svc":"echo","op":"ping"} and {"svc":"note",...} (for permission tests)
```

Scripts/tools (new, simple; avoid overengineering):

```
tools/build-watch-bin.sh               Phase 3: hvigorw assembleHap → locate unsigned .bin
tools/sign-watch-bin.sh                Phase 3: hap-sign-tool sign-app -inForm bin with signing/<profile>.p7b
tools/check-watch-bin.sh               Phase 3: wrapper to Python checker (or call directly)
tools/build-unsigned-ipa.sh            Phase 1: xcodegen + xcodebuild archive + package unsigned IPA
```

(Upstream uses `generate.sh` + `tools/`; keep helpers there to follow convention. Add tools only when their phase starts; Phase 1 needs only the IPA packaging script if not already covered by upstream CI logic.)

---

## 5. Communication protocol specification

### 5.1 Transport and envelope

Transport: existing Wear Engine P2P via `WatchAppBridge` / `bridge.js`, encrypted BLE, JSON UTF-8. **Hard ceiling: ≤1000 bytes of the actual serialized JSON encoded as UTF-8 per message** (Wear Engine limit 1 KB), measured on both watch and phone with exact UTF-8 byte counting—not JavaScript string length. All keys short ASCII. Messages are single P2P payloads; no chunking in Phase 1.

Request (watch → phone), immediate page entry:

```json
{"v":1,"svc":"sp","t":"req","sid":"k3f9a1","id":42,"dl":5000,"op":"enter","a":{}}
```

Mutating command (adds `cid`; same `cid` reused only for retrying the same user intent):

```json
{"v":1,"svc":"sp","t":"req","sid":"k3f9a1","id":43,"dl":7000,"cid":"c7q2m1","op":"pause","a":{}}
```

Response (phone → watch) repeats `sid` and `id`:

```json
{"v":1,"svc":"sp","t":"res","sid":"k3f9a1","id":42,"ok":1,"d":{...}}
{"v":1,"svc":"sp","t":"res","sid":"k3f9a1","id":42,"ok":0,"e":"auth"}
```

Event (phone → watch, unsolicited notification, optional later):
`{"v":1,"svc":"sp","t":"evt","sid":"k3f9a1","op":"state","d":{...}}`

| Field | Type | Required | Meaning |
|---|---|---|---|
| `v` | int | yes on req/res/evt | protocol version; start `1`; phone rejects unsupported version with `e:"ver"` |
| `svc` | string | yes | service id: `"sp"` Spotify, `"echo"` test, `"note"` future; lowercase alnum, ≤8 chars |
| `t` | string | yes | `"req"` / `"res"` / `"evt"`; existing sample `"hello"` remains handled by `HelloFeature` and is not a platform message (no `svc`) |
| `sid` | string | yes on platform req/res/evt | page-session id, 1–12 lowercase alnum, generated fresh for each watch page instance. Phone accepts it as the app's current session, cancelling older session tasks; old-sid requests are `stale`. Watch ignores any response whose `sid` is not its current page session. Not a secret, not an auth token; reconnect without a new page keeps `sid` and uses the phone's new connection epoch. |
| `id` | int | req/res | per-`sid` monotonically increasing 1..32767 (wrap, skip in-flight); response repeats `id`; each watch package has its own id space |
| `dl` | int | req | remaining phone-processing budget in milliseconds, already excluding the watch's transport/return reserve (see §5.5). Phone computes `deadline = receiptMonotonic + min(dl, hardMax)`; it is not an absolute wall-clock timestamp. |
| `cid` | string | mutating commands | client command-intent id, 6–16 lowercase alnum, unique per user intent; reused when retrying the same intent and never reused for a new tap. Phone deduplicates `(verified identity, cid)` and serializes conflicts. Read/poll ops omit it. |
| `op` | string | req | operation name; ≤12 chars |
| `a` | object | no | arguments; omit or `{}` if none |
| `ok` | int | res | `1` success, `0` error |
| `d` | object | no | response data / event data; list paging uses `mr`/`off` inside `d` |
| `e` | string | error res | short error code table below |

Compatibility and envelope rules:
- Unknown `svc` → `ok:0, e:"nosvc"` (log once). Unknown `op` → `e:"noop"`. A malformed envelope gets `e:"bad"` only when `svc`, `sid` and `id` are usable; otherwise drop and log without routing to `HelloFeature`.
- Require `v:1` on platform requests; missing/unsupported version → `e:"ver"`.
- Existing `HelloFeature` (`{"t":"hello"}`) stays compatible; `PlatformFeature` ignores non-`svc` messages. No legacy feature behavior changes.
- Identity/permission checks happen before service dispatch (§3.8). Package is used to find the bridge and identity candidate; it is never accepted alone as authorization for per-app services.
- Requests whose deadline has already passed, or whose `sid` was superseded, are rejected/dropped (`timeout`/`stale`) and never dispatched. Responses for cancelled/superseded work are never sent.

### 5.2 Service operations

**EchoService (Phase 1, test only; access class `open`):**

| op | args `a` | data `d` | Purpose |
|---|---|---|---|
| `ping` | `{"m":"text"}` | `{"m":"text","n":<phone epoch ms>}` | round trip; bounded text |
| `fail` | `{"e":"net"}` | — | verify error propagation |
| `slow` | `{"ms":n}` | `{"done":1}` | deadline/cancellation test (`n` ≤ 3000 ms; tests may use a shorter deadline) |
| `batch` | `{"n":k}` | `{"n":k,"ok":1}` | verify ordering/id matching (`k` ≤ 20) |

**SpotifyService (`svc:"sp"`, access class `perApp`, Phase 4):**

| op | args `a` | Behavior / data `d` |
|---|---|---|
| `enter` | none | Immediate fetch when the player page becomes visible (coalesce only simultaneous in-flight fetch; do not return a multi-second stale cache). Returns compact snapshot with fresh `nx`. |
| `poll` | none | Adaptive scheduled poll while page visible; one single-flight state fetch; returns snapshot + `nx`. The watch schedules this only from the previous `nx`. |
| `state` (manual refresh) | none | Immediate user-requested refresh; returns snapshot + `nx` (single-flight/last-moment coalescing only). |
| `play` (mutating, `cid`) | optional `{"u":"spotify:track:..."}` or `{"c":"spotify:playlist:..."}` | PUT `/me/player/play`; with no args resumes. After success, fetch state within the same deadline and return snapshot + `nx`. |
| `pause` (mutating, `cid`) | none | PUT `/me/player/pause`; return fresh snapshot + `nx`. |
| `next` / `prev` (mutating, `cid`) | none | POST `/me/player/next` or `/previous`; return snapshot + `nx`. Never auto-retried. |
| `seek` (mutating, `cid`) | `{"p":ms}` | PUT `/me/player/seek`; clamp `0..duration`; return snapshot. |
| `vol` (mutating, `cid`) | `{"v":0..100}` | PUT `/me/player/volume`; if `supports_volume` false → `novol`. |
| `shuffle` (mutating, `cid`) | `{"on":0|1}` | PUT `/me/player/shuffle`; return snapshot. |
| `repeat` (mutating, `cid`) | `{"m":"off"|"track"|"context"}` | PUT `/me/player/repeat`; return snapshot. |
| `like` (mutating, `cid`) | `{"on":0|1}` optional `{"u":uri}` | PUT/DELETE `/me/library` for current track or supplied validated URI; return snapshot with updated `lk`. |
| `devices` | none | GET `/me/player/devices`; `{"ds":[{"i":"...","n":"...","t":"...","a":1}],"mr":0|1}` (cap 5 devices, byte-safe short names). |
| `pls` | `{"off":0}` | GET `/me/playlists?limit=8&offset=off`; `{"it":[...],"mr":0|1,"off":n}` (≤8 items; byte-safe names). |
| `pli` | `{"id":"playlistId","off":0}` | GET `/playlists/{id}/items?limit=8&offset=off`; compact items, `mr`, `off`; errors mapped clearly. |
| `playpl` (mutating, `cid`) | `{"u":"spotify:playlist:ID","off":0}` | PUT `/me/player/play` with context URI/offset; return snapshot + `nx`. |
| `auth` | none | `{"in":0|1,"reauth":0|1}` only; no token material. |

Unknown op → `noop`. Operations are **not** a generic HTTP proxy: whitelisted endpoints only, strict arg validation, `spotify:` URIs from validated responses/user selection only. There is no fixed `hb` heartbeat; adaptive scheduling replaces it.

### 5.3 Compact Spotify state snapshot `d`

Keep the snapshot target ≤ ~500 bytes so the full frame with headers, `sid`, `id`, `nx` remains ≤1000 UTF-8 bytes. Title/artist/device names are truncated by **UTF-8 byte budget** without splitting code points/surrogate pairs before serialization; the router's final serialized byte check is authoritative.

```json
{
  "p": 1,              // is_playing 0/1
  "ti": "Track title", // item.name, byte-budget capped (e.g. ≤180 UTF-8 bytes)
  "ar": "Artist",      // artists[0].name joined or first, ≤120 UTF-8 bytes
  "du": 213000,        // duration_ms
  "po": 42000,         // progress_ms at phone send time
  "vo": 55,            // device.volume_percent or -1
  "dv": "iPhone",      // device.name, ≤60 UTF-8 bytes
  "xp": 1,             // device supports_volume 0/1
  "av": 1,             // active device present 0/1
  "no": 0,             // nothing playing / no item 0/1
  "ad": 0,             // 1 if currently_playing_type is ad/unknown (podcast has item)
  "lk": 0,             // liked: 0 no, 1 yes, -1 unknown
  "x": 0,              // disallow bitmask: 1 pause, 2 resume, 4 next, 8 prev, 16 seek, 32 shuffle, 64 repeat
  "st": 0,             // 1 = stale/last cached snapshot after error
  "nx": 10000          // adaptive next-poll delay in ms from receipt; 0 = do not auto-poll
}
```

- `x` is derived from `actions.disallows`: set bit when an action is disallowed; if `actions` is missing, default 0 and let Spotify reject.
- If `no:1`: `ti`/`ar` empty, `du:0`, `po:0`, `p:0`, `nx:0`; watch shows “Nothing playing” or “Open Spotify”.
- Error responses: `ok:0, e:"<code>"`, no `d`. For transient fetches, the phone may return the last snapshot as success with `st:1` and an `nx` backoff, except for commands (commands return an error and the watch refreshes state before allowing another mutating attempt).
- Progress interpolation: phone computes `po` at send time from `progress_ms + (now - fetchedAt)` when playing. Watch stores an anchor at response receipt and advances displayed progress locally once per second while `p==1`, clamped to `du`; resync on every snapshot. No network request is made just to advance progress. Drift target ≤2 s.
- Adaptive `nx` policy (initial defaults; tune after measurement):
  - playing: first scheduled poll ~10 s, back off ×1.5 per unchanged poll up to 30 s; clamp to predicted track end (`remaining = du - po`, schedule near `remaining + 1 s` when sooner); reset backoff on track change or user action.
  - paused / nothing playing / no active device / advertisement: `nx=0` (no automatic polling); page entry, manual refresh or a command fetches immediately.
  - 429 rate limit: honor `Retry-After` (bounded to hint/handling); quota: `nx=0` until user action or later retry time; network/5xx: stale snapshot with exponential backoff 5→10→20→60 s.
  - watch accepts finite `nx` only in [1000, 120000] ms and schedules at most one timer while visible and idle; `0` clears it.

### 5.4 Error codes

| `e` | Meaning | Watch display (short) | Phone behavior |
|---|---|---|---|
| `bad` | malformed envelope/JSON or invalid args | "Error" | log; no service call |
| `ver` | unsupported protocol version | "Update phone" | reject |
| `nosvc` | service unknown | "Service off" | check registry |
| `noop` | unknown op | "Not supported" | log once |
| `disabled` | service globally disabled in settings | "Off" | registry; no dispatch |
| `unverified` | app identity could not be verified for a per-app service | "Verify app on phone" | fail closed; no sensitive data; log identity status only |
| `denied` | verified app has no grant for this service | "Approve in HuaSideload" | fail closed; user may grant in PlatformSettingsView |
| `stale` | request `sid` was superseded by a newer page session | "Refresh" | reject without dispatch; cancel old session work |
| `timeout` | end-to-end deadline exceeded (watch local or phone deadline) | "Timed out" | watch clears pending; phone stops/cancels work at deadline and sends no late response |
| `canceled` | superseded by command, page hide/change, disconnect, or shutdown | "Canceled" (usually silent) | Task cancelled; no cache write or response from cancelled work |
| `busy` | bounded queue full, or conflicting/duplicate command still running or outcome unknown | "Busy" | reject/coalesce; do not enqueue unbounded; never re-execute an unknown mutation |
| `auth` | no token / needs sign-in | "Sign in on phone" | clear invalid tokens only if invalid_grant |
| `reauth` | refresh token expired/revoked | "Open HuaSideload" | mark reauth; no retry; `nx=0` |
| `premium` | Spotify Premium required (403 `PREMIUM_REQUIRED`) | "Premium needed" | no retry |
| `nodevice` | no active Spotify device / 404 `NO_ACTIVE_DEVICE` | "Open Spotify" | return error; `nx=0` |
| `novol` | device doesn't support volume or arg invalid | "No volume" | validate |
| `rate` | 429 rate limit | "Busy, retry" | honor `Retry-After` within deadline; idempotent GET max 1 retry |
| `quota` | 429 `reason:"QUOTA_EXCEEDED"` | "Spotify limit" | stop automatic polling/retries until `Retry-After` or user action |
| `net` | offline/non-JSON/connection failure | "Phone offline" | use remaining deadline; bounded backoff; no busy retry loop |
| `api` | other Spotify non-2xx | "Spotify error" | map status; log status only (no tokens) |
| `too_big` | serialized request/response exceeds 1000 UTF-8 bytes | "Too much data" | sender must not transmit; service pages/truncates; router enforces final byte count |

### 5.5 Deadlines, cancellation, bounded queues, duplicate commands and stale sessions

**A. One coordinated end-to-end deadline.**
There are no independent 5 s/6 s/8 s/10 s timeouts on the request path. The watch owns the total budget **B** from the moment `request()` is called; the phone receives only the remaining processing budget `dl` and every inner phase spends from that same remaining time.

| Budget class | Watch total `B` | Envelope `dl = B - 1000 ms` transport reserve | Ops |
|---|---:|---:|---|
| Local/diagnostic | 4000 ms | 3000 ms | Echo `ping`/`fail`/`slow`/`batch`, auth status if local |
| State/read/list | 6000 ms | 5000 ms | Spotify `enter`/`poll`/`state`/`devices`/`pls`/`pli` |
| Mutating command | 8000 ms | 7000 ms | Spotify `play`/`pause`/`next`/`prev`/`seek`/`vol`/`shuffle`/`repeat`/`like`/`playpl` |
| **Hard maximum** | **8000 ms** | **7000 ms** | No platform request path exceeds this |

- The 1000 ms reserve covers outbound P2P delivery plus response delivery/ack and is deducted before send, not added to the budget. The single watch timer covers `B` from the moment `request()` is called (send/serialization consumes part of it). At receipt the phone sets a monotonic `deadline = now + dl` (clamped to class/hard maximum). If actual transport delay exceeds the reserve, the watch may time out first; any late phone response is ignored by the watch and cancelled/not sent by the phone.
- Every layer checks the same remaining time: bridge/P2P wait, bounded queue wait, router work, URLSession request timeout, OAuth refresh wait, retry delay and response send. `URLSession` async calls are created with only remaining time (and task cancellation propagates to the URL session task). OAuth refresh shares the remaining time as well; an interactive `ASWebAuthenticationSession` sign-in is foreground-only and outside the request path.
- If less than ~250 ms remains, do not start a new network operation; return `timeout` (`net` only for a transport/offline failure). Do not send a response after the phone deadline. `PlatformFeature.handle` remains awaited inside the existing `beginBackgroundTask` wrapper so the wake-up covers the work, which finishes or cancels by the deadline.
- Transport rule: the existing bridge's fixed 5 s P2P wait must not outlive the request budget. The platform send path waits at most the remaining time; if the current `WatchAppBridge` API cannot accept a timeout/cancel, add the smallest opt-in additive parameter or adapter for platform sends while leaving legacy feature sends unchanged. List any such shared-file edit in `docs/IMPLEMENTATION_NOTES.md`.

**B. Watch queue and cancellation (`companion.js`, Phase 3).**
- At most **one** in-flight platform request per page instance (pending map max 1). There is no unbounded pending map or request queue.
- A user command may supersede/cancel an in-flight idempotent read (`enter`/`poll`/`state`): the read is locally completed/ignored and the command is sent immediately. If another command/request is already in flight, a new call returns local `{ok:0,e:"busy"}`; commands disable their controls while in flight.
- `onHide`/`onDestroy`/navigation clears timers, cancels the in-flight request locally and drops its callback/late response, unregisters listeners, and invalidates the page session; the next page instance generates a new `sid`. Poll timer only exists while visible and idle.
- On local timeout/error the pending entry is cleared and callback fires once. No automatic retry of the same request. After a command timeout, mark the outcome uncertain; the page issues a fresh state read and waits for it before re-enabling destructive controls. Retrying the same user intent before resolution reuses the same `cid`.

**C. Phone router: bounded queues, cancellation, stale-session protection.**
- Router state is per app package/bridge: current page `sid`, connection `epoch`, bounded inbox (capacity e.g. 8 requests), per-service command serialization, single-flight reads, and a bounded command-dedupe table. Inbox full → immediate `busy`; expired entries are dropped before dispatch; no unbounded task creation.
- Commands for an app/service are serialized in arrival order; idempotent reads may be single-flighted/coalesced. Nothing starts after its deadline.
- `connectionLost()` increments the connection `epoch`, cancels every in-flight task for that app/service, clears page/session caches and refuses to send results from the old epoch. A newer `sid` from an app becomes its current page session: cancel tasks from the prior `sid`, and reject any later request from the old `sid` with `stale`. Cache/snapshot writes occur only if the task is still current (same epoch, same current `sid`, not cancelled, deadline not passed).
- Service work runs as a cancellable child task owned by the request; cancellation flows to `URLSession` calls. Shared OAuth refresh is single-flight and deadline-bounded per waiter; it is cancelled when all waiters cancel or on `connectionLost`, and its result commits only to the token store, never directly to a stale session's state.
- Watch also enforces `sid`: any response whose `sid` differs from the current page session or whose request id is no longer pending is ignored.

**D. Duplicate-command protection.**
- Every mutating op requires `cid`; `companion.js` generates a random id per user intent and keeps it for retries of that same intent. The phone table is keyed by `(verified identity, cid)` (not by `sid`/connection, so reconnect or page re-entry cannot replay a completed or in-flight mutation), bounded to e.g. 64 entries per app with a 10-minute TTL.
- Duplicate states: **completed** → return the original completed result (re-enveloped with the current response `sid`/`id`) without calling Spotify again; **in-flight same session** → join/await the existing task subject to the caller's deadline; **in-flight other session or outcome unknown** → `busy`, never re-execute. A conflicting new mutating command for the same service while one is in flight → `busy`.
- Non-idempotent ops (`next`, `previous`, mutating play/playlist, and all mutations by policy) are never auto-retried by watch or phone. If the deadline expires before a mutation is sent, it can be cancelled safely; if it may already have reached Spotify, mark the dedupe record `unknown`, do not send it again, return an error, and let the fresh state fetch resolve the UI.
- Token refresh is single-flight; a 401 triggers at most one refresh and one request retry, still inside the same original deadline; otherwise `auth`/`reauth`.

**E. Exact 1000-byte UTF-8 size enforcement (both sides).**
- **Watch:** `companion.js` serializes the exact final JSON string with `JSON.stringify`, then computes its UTF-8 byte length with a small ES5 helper (no `TextEncoder` assumption): ASCII 1 byte, U+0080–U+07FF 2, U+0800–U+FFFF 3, surrogate pairs 4; reject lone surrogates as `bad`. If byte length >1000, do not call `bridge.send`; callback `{ok:0,e:"too_big"}`. Incoming responses are also rejected as `too_big` if their raw serialized byte length exceeds 1000 when available. No 950-char/950-byte shortcut; the hard limit is exactly 1000 bytes.
- **Phone:** serialize the final response with `JSONSerialization`/`JSONEncoder`; check the actual UTF-8 `Data.count <= 1000` before `bridge.send`. Inbound raw P2P JSON is checked for ≤1000 UTF-8 bytes before envelope parsing. If a service response exceeds 1000 bytes, it must truncate by UTF-8 boundary/paginate and re-encode; if still over, replace it with a `too_big` error that itself fits. Never send oversized data. The existing `WatchAppBridge.send` warning remains a backstop only.
- **Truncation/paging:** truncate text by code points/UTF-8 byte budget, never by JS `.length` or Swift `.count` alone; encode/decode round-trip tests cover multibyte characters (2-, 3- and 4-byte, CJK, emoji). Playlist/device pages use `off` + `limit` and `mr` (more), ≤8 items and ≤1000 bytes total; watch requests the next page only on user action, no prefetch.
- Tests must cover exact 1000 bytes accepted and 1001 rejected in both directions, and a payload with few characters but >1000 UTF-8 bytes.

**F. Ordering, retries, versioning, security.**
- Ordering: one in-flight per page; commands serialized per app/service; ids correlate responses; no cross-package queues or cross-talk.
- Retries: watch does not auto-retry; adaptive polling only. Phone retries an idempotent GET once on 429 rate limit (not quota) after `Retry-After` only if it fits remaining deadline; never retries mutations automatically; single-flight reads prevent request multiplication.
- Versioning: protocol `v` major only; additive fields ignored by old clients; unknown svc/op returns `nosvc`/`noop`; service id/ops stable.
- Security: tokens never in protocol; whitelisted ops/validated args; validate URI format `spotify:(track|playlist|album|artist|episode|show):[A-Za-z0-9]+`; no arbitrary URLs; log metadata not payloads/tokens; Keychain after first unlock; no HTTP cleartext; per-app permissions enforced centrally before dispatch.

---

## 6. Module interface design

### 6.1 Swift protocols (new files, additive)

```swift
// CompanionService.swift
enum ServiceAccess { case open, perApp }   // open = Echo diagnostics only; perApp = all real services

@MainActor
protocol CompanionService: AnyObject {
    var id: String { get }                 // "sp", "echo"
    var displayName: String { get }
    var access: ServiceAccess { get }
    var statusText: String { get }         // phone UI status
    func attach(host: WatchFeatureHost, registry: ServiceRegistry)
    func connectionLost()
    func handle(_ request: ServiceRequest, context: ServiceContext) async -> ServicePayload
    func settingsSection() -> AnyView      // default EmptyView
}

struct ServiceRequest {                    // envelope, validated by router
    let version: Int
    let id: Int
    let sid: String
    let cid: String?                       // required for mutating ops
    let op: String
    let args: [String: Any]
}

struct ServiceContext {                    // router-owned; task cancellation enforced by Swift
    let identity: VerifiedAppIdentity?     // non-nil only when identity verified
    let sessionID: String
    let deadline: ContinuousClock.Instant  // same monotonic deadline used by every inner call
}

enum ServicePayload {
    case ok([String: Any])
    case failure(code: ServiceErrorCode, message: String? = nil)
}

enum ServiceErrorCode: String {
    case bad, ver, nosvc, noop, auth, reauth, premium, nodevice, novol,
         rate, quota, net, api, tooBig = "too_big", busy, disabled,
         unverified, denied, stale, timeout, canceled
}
```

```swift
// AppIdentity.swift + PermissionStore.swift
struct VerifiedAppIdentity: Hashable {
    let package: String
    let certificateFingerprint: String     // matched to installed .bin developer key
}
enum AppIdentityStatus {
    case verified(VerifiedAppIdentity)
    case unverified(package: String)       // known package, identity not proven
    case unknown(package: String)
}
// AppIdentityVerifier: resolves incoming identity from transport metadata +
// WatchAppCatalog; package alone never yields .verified. Device-verified source
// is wired in Phase 3 after the fingerprint investigation.

// PermissionStore (UserDefaults): grants keyed by verified identity + service id.
// Default deny for perApp services; revoke on app removal/identity change.
func isGranted(_ identity: VerifiedAppIdentity, _ access: ServiceAccess, serviceID: String) -> Bool
func setGrant(_ granted: Bool, identity: VerifiedAppIdentity, serviceID: String)
func revokeAll(identity: VerifiedAppIdentity)
```

```swift
// ServiceRegistry.swift
@MainActor
final class ServiceRegistry: ObservableObject {
    private(set) var services: [CompanionService]
    func service(id: String) -> CompanionService?
    func setEnabled(_ enabled: Bool, serviceID: String)     // persisted in UserDefaults
    func allStatus() -> [(id: String, name: String, access: ServiceAccess, enabled: Bool, status: String)]
    func connectionLost()
}
```

```swift
// ServiceRouter.swift (one instance owned by PlatformFeature)
@MainActor
final class ServiceRouter {
    let registry: ServiceRegistry
    let permissions: PermissionStore
    weak var host: WatchFeatureHost?
    // Per app package: current sid, connection epoch, bounded inbox (e.g. 8),
    // cancellable task handles, single-flight reads, bounded dedupe table.
    func handle(_ message: [String: Any], from package: String) async -> Bool
    // 1. require svc:String; else return false (legacy hello untouched)
    // 2. validate v==1, t=="req", sid, id, dl, op, args, optional cid; reject malformed
    // 3. check UTF-8 serialized byte size <=1000; reject/track deadlines
    // 4. resolve identity; for perApp require .verified and PermissionStore grant
    //    (fail closed: unverified/denied; never dispatch sensitive work on package alone)
    // 5. session/epoch: newer sid cancels prior page tasks; old sid -> stale;
    //    connectionLost cancels all + increments epoch; deadline -> timeout
    // 6. bounded queue, serialize commands, dedupe (identity,cid), single-flight reads
    // 7. call service with cancellable task + deadline context; only current-epoch,
    //    current-session, live results may update cache or be sent
    // 8. serialize final envelope; enforce Data.count <=1000 UTF-8 bytes;
    //    send via bridge with deadline-bounded wait; never send after deadline
    func connectionLost()      // epoch += 1; cancel tasks; clear sessions/caches
    static func utf8ByteCount(_ data: Data) -> Int  // Data already UTF-8
}
```

```swift
// PlatformFeature.swift
@MainActor
final class PlatformFeature: WatchFeature {
    private weak var host: WatchFeatureHost?
    private let registry: ServiceRegistry
    private let router: ServiceRouter
    var watchPackages: [String] { [] }        // generic; routes only messages with "svc"
    func attach(to host: WatchFeatureHost) { ... }
    func watchPaired() { ... }                // nothing to start; next page enter fetches
    func connectionLost() { router.connectionLost() }
    func handle(_ message: [String: Any], from package: String) async -> Bool { await router.handle(message, from: package) }
    func sections() -> AnyView { AnyView(PlatformSettingsView(router: router, registry: registry)) }
}

@objc(HuaSideloadPrivateFeatures)
final class PlatformPrivateFeatures: NSObject, WatchFeatureProvider {
    @MainActor func makeFeatures() -> [WatchFeature] { [PlatformFeature()] }
}
```

- Upstream `WatchFeatures.load()` constructs only one `HuaSideloadPrivateFeatures` instance; if another private provider is ever needed, combine there. Existing `HelloFeature` and all other built-in features stay untouched.
- `PlatformFeature` is generic and constructed once per process launch/restore. Phase 1 registers only `EchoService`; Spotify and future services plug into the same registry/router and declare `access: .perApp`. Adding a service means a new `CompanionService` type + registry entry + watch app op mapping + tests, with no BLE changes.
- **Inbound byte validation on phone:** router validates the exact serialized byte count of its own outbound responses. For inbound raw P2P bytes, if the existing bridge hands only a parsed dictionary, add the minimal additive raw-byte validation/exposure point in the platform receive path (or validate canonical re-serialization as a fallback) and record the trade-off; legacy messages keep their behavior.
- `PlatformSettingsView` integrates through existing `Feature.sections()` in the Features tab and matches surrounding section/row/toggle styling. It shows global service enable/status, sign-in/out and last error for Spotify (Phase 4), and per-app permissions with verified identity status and default-off toggles. It never exposes tokens; sign-out clears Keychain.
- Background wiring: `WatchLink.route` calls `feature.handle` inside `inBackground("Watch app")`; `PlatformFeature.handle` awaits the router/service work so the background task covers the bounded turnaround. The router enforces the same deadline (hard max 8 s); no detached long tasks, no independent URLSession/OAuth long timeouts. The watch's adaptive scheduling issues the next fetch; no phone timer exists.

### 6.2 SpotifyService internals

- `SpotifyConfig`: `clientID` (read from Info.plist key `SpotifyClientID` or a Swift constant generated from local config), `redirectURI = "huasideload-spotify://callback"`, `scopes` array, base URLs. No secret.
- `SpotifyTokenStore`: Keychain service `"HuaSideloadSpotify"`; keys `accessToken`, `refreshToken`, `expiresAt` (epoch), `authorizedAt`, `scope`; `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`; atomic read/write; `clear()`; must **not** use `CredentialStore` because that falls back to UserDefaults. All calls on main actor (or a small lock); Keychain operations are fast.
- `SpotifyAuthManager` (@MainActor `ObservableObject`): properties `state: signedOut | authorizing | signedIn | needsReauth | error(String)`, `lastError`; `signIn()` (foreground user action only) builds PKCE verifier (43–128 chars, unreserved charset) and S256 challenge using CryptoKit, random `state`, starts `ASWebAuthenticationSession(url:callbackURLScheme:"huasideload-spotify")` with a presentation context provider (find key window); parse callback, compare state, exchange code via `SpotifyAPIClient.exchangeCode` (short bounded timeout, not tied to a watch request), persist tokens (`authorizedAt = now`), update state. `signOut()` clears store and state. `refreshIfNeeded(deadline:)` is single-flight and deadline-bounded per caller: waiters stop waiting at their deadline; the shared refresh task is cancelled only when no waiter still needs it or on `connectionLost`. If `expiresAt` past or 401, POST refresh within remaining deadline; if response includes a new `refresh_token`, replace; `invalid_grant` → clear + `.needsReauth`; `invalid_client` → `.error("Configuration")` keep tokens. `authorizedAt` older than ~170 days surfaces “Sign in again soon” while token remains valid.
- `SpotifyAPIClient`: `send(method:path/url, query, body, accessToken, deadline) async throws -> HTTPResult`; ephemeral `URLSession`; every request timeout is `max(0, deadline - now)` (no independent 8 s timeout), and task cancellation cancels the URLSession task. Parses 200/201/202/204, handles 401/403/404/429/5xx into typed `SpotifyAPIError(status, reason, retryAfter)`. Single-flight state fetch (`stateTask`) coalesces truly concurrent reads so simultaneous requests don't multiply calls; there is **no multi-second stale cache returned to a page entry**. `enter` always triggers an immediate fetch (or joins a fetch already in flight); `poll` uses single-flight; `state` forces a fetch. The last snapshot is retained only for stale fallback on transient failure.
- `SpotifyService` implements `CompanionService` (`access: .perApp`); maps each op to an API call using the router's remaining deadline and returns compact snapshot + `nx`. For commands: router serializes commands and dedupes by `cid`; service checks that time remains before starting, executes the mutation, then attempts a fresh state fetch only with the remaining deadline; if the state fetch lacks time or lags, return the freshest snapshot available (or error/unknown as appropriate) and the watch refreshes on its next adaptive poll or immediately on unresolved outcome. Do not wait past the deadline and do not auto-retry mutations. `like`: uses current track URI (`item.uri`) or validated `a.u`; uses `GET /me/library/contains?uris=` for snapshot `lk` (short per-session cache invalidated on mutation, not used to bypass deadline); `PUT`/`DELETE /me/library?uris=`. Playlist ops use paging `limit=8`, UTF-8 byte-safe truncation, map `items` -> compact.
- `SpotifyService.nextPollDelay(snapshot, outcome) -> Int`: computes `nx` per §5.3: 0 for paused/idle/no-device/auth/quota; while playing start ~10 s, ×1.5 backoff up to 30 s, capped near predicted track end; reset on track change/user action; bounded backoff 5→10→20→60 s for transient network/5xx with stale snapshot; honor `Retry-After` on 429. This function is pure and unit-tested with synthetic snapshots/clock values; it is not a timer and runs only when answering a watch request.
- Parsing `actions.disallows`: keys; build bitmask `x`. If `actions` nil, x=0. If `is_restricted` device true, add pause/resume/next/prev/seek bits (all disallowed) so watch disables controls and shows restricted.
- Podcasts/ads: `currently_playing_type == "episode"` has `item.name` and `item.show.name`? For MVP, map `item.name` to title and `item.show.publisher/name` if present else "Podcast"; ads/unknown `item == nil` -> `no:1`, `ad:1` when `currently_playing_type` is `ad`/`unknown`; watch shows "Advertisement"/"Nothing playing". No like on non-track.

### 6.3 Watch-side `common/companion.js`

Public API (callback-based, ES5-compatible code; import via relative path from pages):

```js
import companion from '../../common/companion.js';

companion.start(function (problem) { /* bridge start status; '' or text */ });
companion.onStatus(function (linked) { ... });

var s = companion.openSession();       // new random sid; cancels any prior session state
s.request('sp', 'enter', {}, null, function (res) { // read budget default 6000 total
  // res: { ok:1, d:{..., nx:10000} } or { ok:0, e:'timeout'|'send'|'too_big'|'denied'|... }
  // UI anchors progress locally; then s.pollAfter(res.d ? res.d.nx : 0, ...)
});
s.command('sp', 'pause', {}, function (res) {      // generates cid; one command in flight
  // retrySame(cb) reuses cid only for the same user intent; no automatic retry
});                                                  // command budget 8000 total
s.on('sp', function (event) { ... });               // optional unsolicited evt
s.end();                                            // cancel pending, clear timers, unlisten page scope
```

- Internals: wraps `bridge.start`/`bridge.listen`/`bridge.send`; owns the single `bridge.listen` callback. `openSession()` creates a random `sid` (1–12 lowercase alnum), cancels previous pending/timers, sets `seq` 1..32767 (wrap, skip pending). `request` builds `{v:1,svc,t:'req',sid,id,dl,op,a}` where `dl = totalBudget - 1000` (budgets: 3000/5000/7000 remaining → totals 4000/6000/8000); `command` adds `cid` and requires no command in flight. Serialize with `JSON.stringify`, compute **UTF-8 byte length** with a small ES5 helper, reject >1000 bytes locally with `too_big` and do not send. Start one local timer for total `B`; `bridge.send` ack wait is bounded by the same remaining budget (`!ack` → `send` error); one pending entry max. A command cancels/supersedes an in-flight idempotent read (`enter`/`poll`/`state`); otherwise request while busy returns local `busy`. Response accepted only if `t=='res'`, `sid` matches the current session, `id` matches the single pending entry, and the deadline has not fired; then clear timer and callback once; unknown/wrong-session/late ids ignored. Events dispatched by svc only when `sid` matches. `bridge.start(report)` maps problem text to status; `isLinked` false after send failure/timeout, true after any valid response.
- Adaptive polling helper: no `startHeartbeat`. The phone's snapshot `nx` drives a single `setTimeout`: `pollAfter(nx, cb)` schedules one `poll` only when page is visible, linked and no request is in flight; `nx=0` clears timer; values are clamped to [1000, 120000] ms; `onHide`/`session.end()` clears it. Local progress interpolation uses a separate 1 s UI timer (not network) cleared with the session. Timers tracked and cleared in `onDestroy`; no Promises/async; ES5-style functions (arrow functions optional per skill, prefer plain functions to stay tiny).
- Memory budget: one pending request, small listeners map, no message history; source file ≤~6 KB; `bridge.js` unchanged (~4 KB). Watch page keeps scalar state; no arrays except one bounded playlist page (≤8 items, cleared on destroy).

### 6.4 Lifecycle & resource management checklist

- Phone: `PlatformFeature` created per process launch/restore; registers `EchoService` in Phase 1 (Spotify in Phase 4); `connectionLost` cancels all tasks, increments epoch, clears sessions/caches (grants persist); newer `sid` cancels prior page session; no phone timers owned by services; `SpotifyAuthManager` runs `ASWebAuthenticationSession` only in foreground on user tap; network work runs as cancellable child tasks bounded by the request deadline; dedupe table bounded/TTL; sign-out clears Keychain tokens/caches.
- Watch: splash `index` no bridge; `player.onShow` opens a fresh session, registers listener, requests `enter` immediately, starts local 1 s progress interpolation, and schedules next poll only from response `nx`; `onHide` stops timers/cancels current session (or end on destroy) and keeps only the last scalar state if useful; `onDestroy` ends session, clears timers, unlistens, nulls references. `playlists` uses its own new page session for list reads (no polling); returning to player creates a new session and immediate `enter`. `app.js` `onDestroy` calls module cleanup. Guard flags prevent duplicate timers/listeners on repeated `onShow`; clear via `clearInterval`/`clearTimeout`.
- Watch UI: `setKeepScreenOn` only while player visible if used at all; reset on destroy; battery test.
- Logging/counters: `host.log(.info/...)` for connect/disconnect, service ops metadata (op/id/sid, no payload secrets), permission denials (identity status only), errors; never log tokens/codes/verifier; existing `WatchLink.display` masks registered secrets; `ServiceLog` redacts and can expose bounded counters (state fetches, token refreshes, commands, errors, poll reason) for Phase 4 measurement.

---

## 7. iOS and watch deployment instructions

### 7.1 IDs and bundle names

**Before building anything in Phase 1**, determine and record in `docs/IMPLEMENTATION_NOTES.md`:

1. the **currently installed HuaSideload bundle ID** (from the iPhone via `xcrun devicectl device info apps` / Console, from the user's Signulous dashboard, or from the existing installed IPA's `Info.plist`); and
2. its **existing signing configuration** (who signs it, Signulous certificate/team, version/build, and any entitlements/Info.plist values visible from the installed IPA), plus whether imported watch apps/pairing are present.

Use the discovered existing bundle ID for the fork (`HUASIDELOAD_BUNDLE_ID` in `Config/local.env`), not a new invented ID, unless the user explicitly chooses a side-by-side install. Same bundle ID + same signing identity is the best chance to preserve pairing Keychain entries, UserDefaults and `Application Support/ImportedWatchApps` when installing over the existing app. Never commit signing material.

| Item | Value | Notes |
|---|---|---|
| iPhone companion bundle ID | **Existing installed HuaSideload bundle ID — discover before Phase 1 build**; store in `Config/local.env` `HUASIDELOAD_BUNDLE_ID` | Do not assume `com.vesstra.huasideload` or `com.example.huasideload`. It **must match `PHONE_PACKAGE` in every watch app** (Phase 3 onward) and `WatchAppBridge.phonePackage` at runtime. Changing it requires rebuilding watch apps and loses in-place update continuity. |
| Existing upstream fallback | upstream default `com.example.huasideload`; installed app may differ | Only a fallback for a fresh side-by-side install. Installing over the existing app with the same bundle ID is the preferred preservation path; verify before deciding. |
| WatchPlayer (communication test, Phase 3) | `com.vesstra.watchplayer` | Already has AGC profile `WatchPlayerProfileDebug.p7b` (valid to Dec 30, 2026) and signing p12. Reuse in Phase 3 for the minimal communication test; bump `version.code` for updates. Not needed for Phase 1. |
| Second isolation test app (Phase 3) | `com.vesstra.watchplayer.notes` (example) | Requires new AGC App ID + debug profile; same key/cert/device. |
| Spotify redirect (Phase 4) | `huasideload-spotify://callback` | Add only when SpotifyService/auth is implemented: register exactly in Spotify Developer Dashboard and `CFBundleURLTypes`; verify after Signulous signing. |

### 7.2 Prerequisites (already present on this Mac)

- Xcode 27.2, XcodeGen 2.46.0, Java 21, Node 26, DevEco 6.1.1.280, CLI 6.1.1.280 (`hvigorw`, `ohpm`, `hdc`), `hap-sign-tool.jar`.
- Signing: `signing/watchplayer.p12`, `signing/keystore-password.txt`, `signing/WatchPlayerProfileDebug.p7b` (extract `.cer` from p7b or download from AGC). Watch app icon fix needed.
- Apple device registered with Signulous; existing HuaSideload working.

### 7.3 Fork, baseline and branch workflow (Phase 1 first steps)

1. Fork/clone `Burak4Arslan/huawei-watch-sideload-ios`; keep `upstream` remote. `git checkout -b platform` from upstream `main` commit `1912ec2`. Never commit `Config/local.env`, `signing/`, `WatchApps/*.bin`, `build/`, or Signulous/Apple credentials.
2. **Discovery first:** record the existing installed bundle ID, signing configuration and current pairing/imported-app state as described in §7.1. Set `Config/local.env` to the existing bundle ID. Copy this plan to `docs/PLATFORM_PLAN.md`; create `docs/DECISIONS.md` and `docs/IMPLEMENTATION_NOTES.md` with the discovered baseline, progress and remaining tasks.
3. **Clean baseline build:** before adding platform code, confirm upstream `swift test`, xcodegen, and unsigned Release archive succeed. Package the untouched upstream app as a baseline unsigned IPA and keep it as the rollback artifact (also keep the user's current working signed IPA untouched). Record exact commands/results in notes. Commit the baseline/docs milestone separately.
4. Add Phase 1 code only under `HuaSideload/Platform/` and `HuaSideload/Services/Echo/`, plus additive tests. Shared-file edits are exceptions to isolate and document: `project.yml` only when Info.plist keys/URL scheme/required build settings demand it, plus `Config/local.env.example` and tests/manifest. Do **not** touch core BLE/pairing/feature/UI source files for Phase 1; preserve existing visuals by using `Feature.sections()` and existing styling. Record every upstream source file touched in `docs/IMPLEMENTATION_NOTES.md` (target: zero in Phase 1 except minimal `project.yml`/manifest).
5. Upstream updates: `git fetch upstream && git rebase upstream/main`; pre-existing files should merge cleanly; resolve only documented exception points, then run tests + xcodegen + build. Keep new code in separate dirs.
6. License: retain AGPL-3.0 `LICENSE`, notices, and state modifications if distributing.

### 7.4 Phase 1 unsigned IPA and Signulous installation

**Order:** baseline IPA first, then the platform IPA containing `PlatformFeature`/`ServiceRegistry`/`ServiceRouter`/`CompanionService`/`PlatformSettingsView`/`EchoService`, permissions, deadlines/queues/sessions/UTF-8 limits and unit tests. Deliver the first installable IPA before any watch-side work.

Phone build (after `Config/local.env` uses the discovered existing bundle ID; `SpotifyClientID`/redirect are added only in Phase 4):

```bash
cp Config/local.env.example Config/local.env   # set discovered bundle ID / existing signing config
./generate.sh                                   # xcodegen generates HuaSideload.xcodeproj
swift test                                      # upstream + new platform unit tests
xcodebuild -project HuaSideload.xcodeproj -scheme HuaSideload -configuration Release \
  -sdk iphoneos -archivePath build/HuaSideload.xcarchive archive \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
# package .xcarchive/Products/Applications/HuaSideload.app into Payload/ → HuaSideload-unsigned.ipa
```

Use upstream's GitHub workflow pattern (`-target HuaSideload`, `SYMROOT="$PWD/build"`, `CODE_SIGNING_ALLOWED=NO`) or add `tools/build-unsigned-ipa.sh` to standardize; do not alter existing build behavior unnecessarily.

Before upload verify:
- `plutil -p build/.../HuaSideload.app/Info.plist`: `CFBundleIdentifier` equals the discovered existing bundle ID; `UIBackgroundModes` still contains `bluetooth-central`, `audio`, `voip`; required usage strings present; `CFBundleURLTypes` present only once a phase adds a URL scheme (Spotify callback in Phase 4), and any present scheme is correct.
- Signing requirements: unsigned IPA with no embedded provisioning profile/certificate; `Payload/HuaSideload.app` zip layout; bundle ID stable; no unexpected entitlements/new capabilities; no embedded secret (Spotify client ID is public; no client secret).
- Baseline and platform IPAs archived with checksums and notes; previous working signed IPA retained.

Signulous flow (precise user instructions delivered with the Phase 2 IPA):
1. Signulous dashboard → upload custom IPA (`HuaSideload-unsigned.ipa`) → select registered device → Sign App → Install App. Use the same Signulous signing identity as the existing installed HuaSideload when offered.
2. Install the update **over** the existing app (do not delete it first) when bundle ID matches, to preserve pairing Keychain entries/UserDefaults and imported watch apps in `Application Support/ImportedWatchApps` where Signulous signing allows. If bundle ID differs, it installs side-by-side; watch apps must later use the new phone bundle ID as `PHONE_PACKAGE`. If installation over the existing app is rejected, stop and capture the error before deleting anything; fall back to documented reinstall/re-pair only with user approval.
3. After installation inspect signed IPA/Info.plist if available (`codesign -d --entitlements :-`, `plutil -p`) and verify on device in Phase 2: app opens with **existing look and layout** (only new companion service section in Features), pairing/connection state, imported apps still listed, existing Watch/Install/Health/Features/Log behavior, reconnection, background Bluetooth, notifications, music, health, speaker/installation unchanged. Spotify sign-in URL scheme is verified in Phase 4.
4. Signulous may re-sign with a different team; if Keychain pairing keys become unreadable this is a deployment regression to investigate: same bundle ID should retain container data/imported apps; re-pair only as last resort (watch keeps Huawei Health pairing; no watch reset normally). Record outcome.
5. **Rollback:** keep the untouched-upstream baseline IPA built in step 3 and the previously working signed IPA. If the platform IPA regresses pairing/background/existing features, upload the baseline IPA via Signulous and install over the same bundle ID; document exact state after rollback (data, pairing, imported apps) in notes. No watch reset unless pairing key was removed.

### 7.5 Build, sign and install watch apps (Phase 3 onward; not a Phase 1/2 prerequisite)

Current `com.vesstra.watchplayer` project (reused for the minimal communication test in Phase 3):
1. Fix icons: `entry/src/main/resources/base/media/icon.png` 114×114 and `icon_small.png` 41×41 (resize/generate; run `tools/check-watch-bin.py` later).
2. Ensure `config.json` has no `metaData.supportLists`, no unneeded permissions; bundle `com.vesstra.watchplayer`; `version.code` increment for each update.
3. Ensure `common/bridge.js` + `common/companion.js` have `PHONE_PACKAGE` set to the **discovered existing companion bundle ID** matching `Config/local.env`; fingerprint constant matches `WatchAppBridge.phoneFingerprint`.
4. Build: `./scripts/build.sh` or `hvigorw assembleHap --mode module -p product=default -p buildMode=debug --no-daemon` → `entry/build/default/outputs/default/bin/entry-default-unsigned.bin`.
5. Extract/obtain debug cert `.cer` (from AGC download or decode embedded PEM in profile); save `signing/watchplayer.cer` (or extractor script; note embedded PEM end marker quirk in current p7b; robust extraction: parse `development-certificate` JSON string, sanitize base64, re-encode DER, verify public key matches p12).
6. Sign inner bin with official `hap-sign-tool`:

```bash
PASS=$(cat signing/keystore-password.txt)
JAR=~/.local/opt/harmonyos/command-line-tools/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar
java -jar "$JAR" sign-app -mode localSign -keyAlias watchplayer -keyPwd "$PASS" \
  -appCertFile signing/watchplayer.cer -profileFile signing/WatchPlayerProfileDebug.p7b -profileSigned 1 \
  -inFile entry/build/default/outputs/default/bin/entry-default-unsigned.bin -inForm bin \
  -signAlg SHA256withECDSA -keystoreFile signing/watchplayer.p12 -keystorePwd "$PASS" \
  -outFile WatchApps/WatchPlayer.bin
```

7. Verify: `java -jar "$JAR" verify-app -inFile WatchApps/WatchPlayer.bin -inForm bin -outCertChain /tmp/chain.cer -outProfile /tmp/profile.json` (check bundle, device ID); `python3 tools/check-watch-bin.py WatchApps/WatchPlayer.bin` (or copied checker) ensures installer rules (icons, assets, profile). Optionally test `.hap` packaging only if using App Transfer Assistant fallback (`app_packing_tool.jar --mode hap --bin-path signed.bin --out-path entry-default-signed.hap --force true`); for HuaSideload install, `.bin` is the artifact.
8. Install through HuaSideload:
   - Bundled: put `.bin` in `WatchApps/` before generating/building the IPA → app appears under Install → Watch apps.
   - Without rebuilding IPA: AirDrop/iCloud/Files the `.bin` to iPhone → Install tab → Install from Files (.bin) → installed/copied to ImportedWatchApps. For multiple watch apps, each imported/bundled `.bin` yields its own bridge.
9. On Fit 4: tap Install; watch must be paired/connected. If 103 at 10%: profile/UDID mismatch → get **Developer UDID (newer watches)** from HuaSideload Watch tab / DevEco Assistant, add/replace device UDID in AGC if needed, regenerate debug profile (same App ID/cert/device), re-sign. If 103 at 50%: check `icon_small.png`/`icon.bin`, `version.code` > installed, same signing cert as installed build, package name match; use `check-watch-bin.py`.
10. Updates: bump `version.code`; build/sign with same key/profile; install again (Update). Removing: Install tab trash or Remove by package name. Keep profile current (14-day trial profile): regenerate in AGC before expiry; re-sign and reinstall; assume install stops launching after expiry until renewed (verify).
11. Second watch app: create AGC project app/App ID for package, add same debug cert + device, create debug profile, save as `signing/profiles/<package>.p7b`, set bundle in config, build/sign/install. Since same p12/cert is used, app identity fingerprint differs only by package; both apps may coexist on watch and message same phone app.

### 7.6 Certificate/profile renewal and rollback

- **AGC debug profile**: current WatchPlayer profile valid 2026-12-16 → 2026-12-30 10:26 UTC. Trial profile seems 14 days; renew in AGC Profiles → Add (or regenerate) for each watch app before expiry; device UDID unchanged; download `.p7b`; replace local; re-sign/reinstall `.bin`s. Keep old profiles until new verified. No new key/cert needed unless cert expired/revoked.
- **Signing cert/key**: key/cert embedded in profile valid same short window in current trial profile (dev cert Dec 16–Dec 30). When debug certificate expires, issue new debug certificate in AGC from same CSR (if allowed) or new CSR if key not accepted; re-download profile. Keep `.p12` and password backed up; losing them means new app identity (watch app data cannot be updated in place with different cert; remove/reinstall).
- **Apple/Signulous**: certificate revocations/re-signs may require re-download/reinstall IPA; pairing keys survive if same team/keychain access; if not, re-pair. Long-term Signulous cert migration is outside our control.
- **Spotify**: re-auth before 180-day refresh-token expiry or on `invalid_grant`; tokens stored Keychain; sign out clears.
- **Rollback**: keep the untouched-upstream baseline unsigned IPA (built in Checkpoint 1), previous working signed iOS IPA, and previous `WatchApps/*.bin`; install previous iOS versions over the same bundle ID via Signulous. Watch rejects downgrade `version.code` (must be higher); rollback watch app requires uninstall then install older signed build (loses app data), or rebuild rollback with a higher `version.code` using same cert. Plan: keep rollback builds with bumped version; for iOS, reinstall previous IPA over same bundle ID and record whether pairing/imported apps survived.

### 7.7 CI / reproducibility (optional, after manual path works)

- Upstream GitHub Actions builds unsigned IPA; our fork can add steps: `swift test`, xcodegen, unsigned IPA artifact. Do not put signing keys/profiles or Spotify tokens in CI. Watch `.bin` signing can be local or CI secrets cached; keep release artifacts private (`.bin` contains UDID/profile). Not needed for first working app.

---

## 8. Implementation phases and dependencies

The approved phase order is fixed: **iOS companion foundation → physical iPhone deployment → watch communication → Spotify → platform expansion.** Each phase has an approval/stop point; no watch app work starts before the first installable IPA is delivered, and no Spotify work starts before Phase 3 communication and identity verification pass on device.

| Phase | Goal / deliverables | Depends on | Exit criteria |
|---|---|---|---|
| **Phase 1 — HuaSideload foundation (iOS companion)** | Fork/clone upstream; discover existing bundle ID/signing configuration before building; clean baseline build + baseline rollback IPA; docs copied/created. Implement `PlatformFeature`, `ServiceRegistry`, `ServiceRouter`, `CompanionService`, `PlatformSettingsView`, `EchoService`, `AppIdentity`/`PermissionStore` gate, coordinated deadlines/cancellation, bounded queues, duplicate-command protection, stale-session filtering, exact UTF-8 byte limit on both sides, adaptive-poll protocol fields (`nx`) ready for Phase 4. Add unit tests for routing, permissions, serialization, deadlines, dedupe, stale sessions and error handling. Build and validate the **unsigned IPA for Signulous**. | — | Clean baseline and platform builds pass; all Phase 1 unit tests pass; unsigned IPA contains `Payload/HuaSideload.app`, correct existing bundle ID, preserved `UIBackgroundModes`, no secrets; baseline rollback IPA and docs committed. No watch app required. |
| **Phase 2 — Physical iPhone deployment** | Deliver IPA + precise Signulous upload/sign/install instructions; install over existing app with same bundle ID where possible; verify existing functionality, pairing, imported apps, reconnection, background Bluetooth, notifications/health/music/speaker/install behavior and unchanged UI appearance; fix any deployment regressions; confirm rollback works. | Phase 1 | Existing features that worked before still work on device (or documented unchanged limitation); pairing/imported apps preserved or a documented re-pair performed; no regressions; rollback IPA available. Gate to Phase 3. |
| **Phase 3 — Watch communication** | Implement reusable `companion.js` (sid/id/cid/dl, exact UTF-8 guard, one in-flight, adaptive timer, callbacks). Build and sign a minimal watch-side communication test using the existing WatchPlayer project/credentials. Verify request/response routing, locked-phone communication, reconnection, per-app identity verification and service isolation, and multiple independent watch apps using the same companion. | Phase 2 | On physical Fit 4: ping/response works with matching ids; locked/background/reconnect behavior documented; two independent watch packages route correctly and share the companion; verified identity + per-app permission enforcement proven (or sensitive services remain fail-closed and Phase 4 is blocked pending resolution). |
| **Phase 4 — Spotify integration** | Verify current Spotify API availability, account eligibility/Premium and required scopes. Implement `SpotifyService` on the established platform with Keychain tokens/PKCE auth, compact state snapshot, adaptive polling (`enter`/`poll`/`state` + local interpolation + `nx`), controls with `cid` dedupe and error handling. Reuse compatible existing watch UI implementations only where licensing permits. Add playlists, album artwork (only if measured feasible) and extras incrementally. Measure API usage and battery. | Phase 3 (and identity gate) | OAuth and refresh work on device; no tokens on watch/logs; state accurate at entry/command and interpolated locally; adaptive polling reduces calls and stops when hidden/paused; each control works once under rapid taps; errors handled; usage/battery measurements recorded; tests pass. |
| **Phase 5 — Platform expansion** | Document how to add a new `CompanionService` and corresponding watch app, including permission class, tests, protocol ops, packaging docs. Ensure future apps reuse the existing companion infrastructure without separate iPhone backends. | Phase 4 (or doc spike after Phase 3) | A developer can add a service/watch app by following docs without touching core BLE; templates/checklist and decision/progress docs current. |

**Hard rule:** deliver the first installable IPA at the end of Phase 1 before proceeding into watch application development. Physical watch signing/install is tested in Phase 3 using existing WatchPlayer credentials, not as a Phase 1 prerequisite. No sensitive service, including Spotify, is exposed without the verified-identity + per-app permission gate working; if identity verification fails, fail closed and stop for a decision before Phase 4.

---

## 9. Testing and regression strategy

### 9.1 Phase 1 unit tests (no physical device required)

Run in `swift test` before producing the IPA and on every change. Use a fake monotonic clock, injectable HTTP transport and synthetic app identity/installed-app catalog so all cases are deterministic.

- **Routing/envelope:** valid platform request dispatches once; unknown `svc` → `nosvc`; unknown `op` → `noop`; disabled service → `disabled`; malformed/missing `v`/bad args → `bad`/`ver`; legacy `{"t":"hello"}` is not consumed by `PlatformFeature` and still reaches `HelloFeature`; per-package isolation.
- **Permissions/identity:** `open` Echo allowed; `perApp` service denied for unknown/unverified identities even with correct package (fail closed); verified + no grant → `denied`; verified + grant → dispatched; revoked/changed certificate/removed app loses grant; same package+cert update keeps grant; disabled service still denied when grant exists; router checks before service call; `PlatformSettingsView` state reflects grants/default-off (view-model test).
- **Serialization/size:** final request and response byte counts; ASCII exact 1000 accepted, 1001 rejected; multi-byte `é` (2 bytes), `€`/CJK (3 bytes), emoji (4 bytes) where JS string length <1000 but UTF-8 bytes >1000 → rejected; truncation never splits surrogate pairs/code points; service-paged responses fit; oversized service result becomes `too_big` and itself fits; `nx`/snapshot compact size target; UTF-8 helper cross-checked with Swift `Data(utf8).count`.
- **Deadlines/cancellation:** total budget classes 4/6/8 s produce `dl = B - 1000`; phone deadline uses remaining time only; slow service canceled at deadline and never calls the next phase/HTTP after expiry; URLSession task cancellation invoked; no response sent after deadline; OAuth single-flight refresh shared by two requests, one waiter timing out does not cancel the other, all waiters canceling/connectionLost cancels refresh; transport send wait never outlives remaining budget.
- **Queues/dedupe/stale sessions:** inbox full → `busy` without growth; expired queued work dropped; duplicate `cid` completed returns cached result without second service call; duplicate in-flight same session joins; different session/unknown outcome → `busy` and no re-execution; conflicting mutation → `busy`; `next` never auto-retried; newer `sid` cancels old tasks and old-sid request → `stale`; late result cannot write cache/send; `connectionLost` increments epoch/cancels/clears; response sid/id mismatch ignored on watch logic; read superseded by command; one in-flight rule/busy behavior.
- **Error handling:** every `ServiceErrorCode` mapping; stale snapshot + backoff hint; 429 `Retry-After` vs quota; 401 refresh-once then auth/reauth; `invalid_grant` clears tokens; missing Premium/no-device/invalid args; service throwing/cancel does not crash or leak tasks; logs redact tokens/codes/payload secrets.
- **Adaptive hint:** pure `nextPollDelay` policy tests: playing backoff 10→15→22.5→30 s cap, track-end alignment, reset on track change/command; paused/idle/no-device → 0; transient backoff 5→10→20→60 s; invalid `nx` clamped/ignored by SDK logic.

Acceptance: build succeeds, all unit tests above pass, no skipped critical test.

### 9.2 Baseline regression (Phase 1 baseline build then Phase 2 on-device signed install)

Run upstream checks on the clean baseline before changes, then on the signed platform IPA on the physical iPhone/Fit 4:

- `swift test` (upstream + platform tests).
- Pair/reconnect: close Huawei Health, find watch, pair, auto-pair on launch; background reconnect after app background; Bluetooth off/on; locked phone; relaunch after iOS background termination; force-quit → expected no reconnect until reopen.
- Existing features on Fit 4: battery/product info; watch face install (if supported; HarmonyOS 6.1 watch faces may be signature-gated per upstream README); install/remove existing Hello World `.bin`; music upload; notification; live heart rate; watch speaker CallKit routing.
- Existing `HelloFeature`: sample watch app `{"t":"hello"}` still gets reply.
- Preserved data/UI: app opens with existing look and layout; only additive companion section in Features; pairing status and imported watch apps still present when installed over same bundle ID; logs no crash; state restoration works.

Acceptance: all features that worked before the fork still work (or a documented Fit 4 limitation unchanged), UI is visually unchanged except the natural companion section, and existing pairing/imported apps are preserved (or a documented re-pair is recorded with cause).

### 9.3 Communication test matrix (Phase 3, after `companion.js` and signed watch test exist)

| Test | Method | Acceptance |
|---|---|---|
| Basic request/response | Echo `ping` from the minimal watch test page | Response `ok:1`, matching `sid`/`id`, payload exact, roundtrip ≤2 s on wake |
| 20 sequential requests | loop in page/SDK, one in flight | All 20 callbacks with correct ids; no freeze; UI responsive; no pending entries left |
| Ordering/batch | `echo.batch` with ordered ids; command while read in flight | Responses match ids; read superseded by command; commands never reordered; only one in-flight request |
| Deadline/cancel | `echo.slow {ms:3000}` with a test total budget 2000 ms (`dl=1000`) | Watch callback `timeout` around 2 s; phone cancels `slow` at its 1 s deadline and sends no late response; next request works without page restart |
| Error propagation | `echo.fail {e:'net'}` / unknown op / unknown svc / disabled service | Correct `e` code; no crash; logs redacted |
| UTF-8 size — watch | Send payloads with 2-, 3- and 4-byte characters (e.g. `é`, `€`/CJK, emoji) sized so JS `.length` < 1000 but UTF-8 bytes > 1000; also exact 1000-byte payload | >1000 bytes rejected locally `too_big` and never transmitted; exactly 1000 accepted; no truncated/corrupt JSON; link still usable |
| UTF-8 size — phone | Receive oversized raw/canonical payload; request oversized Echo response; snapshot with multibyte names | Phone rejects >1000 bytes before dispatch; response truncated/paginated by UTF-8 boundary; final emitted message never >1000 bytes; `too_big` fallback fits |
| Two packages | Install second `.bin` (isolation app), send from both interleaved | Responses routed to correct package; each bridge independent; no cross-talk; one package's service error does not block the other |
| Identity/permissions | Second app requests a `perApp` service (e.g. test/Spotify op) with/without grant; tamper/absent verification data | Unknown/unverified → `denied`/`unverified` (fail closed); verified + grant works; revoke → denied; package name alone never grants; settings UI reflects state |
| Service isolation | Disable a service in settings or force an error while another works | Other service continues; disabled returns `disabled`; no blocked queue or leaked task |
| Stale page session | Start `slow`, leave page / re-enter (new `sid`), let old reply arrive | Old reply ignored by watch; phone cancels prior-session task and rejects old-sid request as `stale`; new page state unaffected |
| Reconnect | Bluetooth toggle / walk out of range + return; new page entry | Old pending requests time out once; phone epoch/cancel prevents stale writes; after reconnect immediate `enter` succeeds without app restart |
| Watch lifecycle | 20× enter/exit page; leave page open paused/idle | No duplicate timers/listeners; no frozen UI; no requests after hide; no fixed heartbeat traffic; timer count returns to baseline |
| Heap/watch stability | 15–30 min page open with commands; later adaptive playback session | No black screen/freeze; no memory-related termination; request rate bounded by adaptive policy |
| Locked iPhone | Lock phone, watch page open, send ping/command | Responses continue or fail with `timeout`; watch shows accurate status; no crash |
| Background phone app | App backgrounded not force-quit, watch page open | Same as locked; work completes within background task/deadline; stale indicator on failure |
| Force-quit phone app | Swipe HuaSideload away, use watch | Requests fail within deadline; watch shows “Open HuaSideload”/offline; reopening app and next `enter`/command recovers |
| Phone restart | Restart iPhone, open app once (after first unlock) | Pairing auto-restores; watch requests work after app opened; document if unlock required |

### 9.4 Spotify acceptance and measurement (Phase 4)

- **Gate:** Spotify ops are refused with `denied`/`unverified` until the app identity + per-app grant gate works on device. Grant Spotify in `PlatformSettingsView`; test toggle/revoke.
- **OAuth:** from phone settings sign-in opens Spotify login; returns via custom scheme after Signulous signing; token exchange succeeds; Keychain has tokens; no token/code in logs or watch messages. Test cancel/deny, bad `state`, network error, `invalid_grant` (injected store/clock or revoke access), expired access token refresh. Refresh is single-flight and bounded by the request deadline; a timed-out waiter does not kill another waiter's refresh.
- **Entry/command freshness:** opening player page (`enter`) triggers an immediate fetch; pressing a control returns a snapshot from the command (or a fresh read) without waiting for a timer; state shown within the command's deadline or an error/unknown state is shown.
- **Local interpolation:** playing progress advances once per second locally with no network; drift ≤2 s over 3 min; paused/no-item progress does not advance; snapshots resync; UI never sends a request merely to update the clock.
- **Adaptive polling:** while playing, poll ~10 s backing off to 30 s and scheduled near predicted track end (verify next-track change appears without a fixed 3 s cadence); paused/idle/no active device → no automatic polls (`nx=0`); page hidden → zero platform/Spotify requests after hide; manual refresh works; app resume/new entry fetches immediately. Verify no phone timer causes requests.
- **Limits/errors:** 429 rate limit honors `Retry-After`; quota (`QUOTA_EXCEEDED`) stops polling/loops until user action/later retry; network/5xx returns stale snapshot with bounded backoff; auth/premium/no-device handled; controls never hang.
- **Controls and duplicates:** play/pause, next/previous, seek ±5 s, volume, shuffle/repeat, like/unlike each change real Spotify state. Button disabled while its command is in flight; rapid/double taps do not send two `next`/`prev` (same intent disabled/rejected, conflicting new cid `busy`, phone dedupe `(identity,cid)`); no automatic retry of mutations. After timeout, watch refreshes state before re-enabling.
- **Playlists/library:** `pls`/`pli` ≤8 items/page, UTF-8 byte-safe truncation and paging, total message ≤1000 bytes; `playpl` plays and is dedup-protected; non-user/restricted playlist friendly error; back from playlist ends session/clears timers.
- **Measurement plan (before tuning):** instrument bounded counters for state fetches (`enter`/`poll`/`state`/track-end), token refreshes, commands, errors, and poll reason; expose a readable summary in debug log/notes without tokens/payloads. Run controlled 30-min sessions: (a) watch page hidden/idle, (b) player visible paused, (c) player visible playing with adaptive polling and one command every 2 min, (d) optional manual-refresh-heavy. Record request counts, refresh counts, error counts, watch battery start/end and phone battery/CPU impressions; compare fixed-cadence estimate vs adaptive measured. Adjust intervals/backoff in `nextPollDelay` and record results. Acceptance: no crash/freeze, request volume proportional to visible activity, no continuous traffic when hidden/paused; battery targets are calibrated from these measurements, not pre-committed.
- **Memory:** Fit 4 JS page state kept scalar with at most one bounded list (≤8 items); no arrays/message history; 15–30 min stress plus 20 enter/exit cycles show no leak/throttling; record heap observations if available (tier unconfirmed).
- **Optional artwork:** only after measurement; implement as chunked/paged/cached transfer or not at all; must respect 1000-byte frames and watch memory; record explicit go/no-go.

### 9.5 Test tooling

- Phase 1 platform tests: fake monotonic clock (deadline/queue expiry), synthetic `AppIdentityStatus`/catalog for permissions, injectable transport and service doubles; direct unit tests for router, registry, permission store, UTF-8 byte validator, duplicate/stale logic, error mapping, snapshot mapper and `nx` policy. No device required.
- `EchoService` for protocol deadline/ordering/size tests without Spotify; test-only shorter client budgets allowed.
- Injectable `HTTPClient` + `Clock`/token store protocol for Spotify unit tests (swift test/macOS): snapshot mapping, disallow mask, UTF-8-safe truncation, 401 refresh retry once within deadline, 429 quota/rate distinction, `invalid_grant` clear, playlist mapping, single-flight refresh waiters.
- Redacted log capture; optional live device console via `xcrun devicectl device process launch --console ...` (unlock iPhone first).
- Capture watch install logs/status; `tools/check-watch-bin.py` for every `.bin`.
- Keep a test log table (date, phase, pass/fail, firmware, iOS version, notes) in `docs/IMPLEMENTATION_NOTES.md` during build phases.

---

## 10. Technical risks and mitigations

| Risk | Likelihood / impact | Mitigation | Verification |
|---|---|---|---|
| Incoming app identity cannot be verified (missing/unreliable fingerprint TLVs, connection only proves watch not app) | Medium–High / blocks sensitive services | Phase 1 investigates existing metadata/TLVs; fail closed in router; package alone never authorizes; minimal additive identity exposure hook only if proven necessary and documented; never crypto reverse-engineer; if unresolved, sensitive services/Phase 4 remain disabled pending user decision | Unit tests + Phase 3 two-app identity test |
| Fit 4 rejects signed `.bin` (103 at 10%) due to UDID mismatch | Medium (signing pipeline assumed working) / blocks watch phases | Verify in Phase 3 with existing Developer UDID; use HuaSideload "Developer UDID (newer watches)" or DevEco value in AGC; regenerate profile; verify with check tool; not a Phase 1 gate | Phase 3 install |
| 103 at 50% due to missing/wrong icon_small or version | Medium / blocks watch | Fix icons to 114/41, bump `version.code`, same cert; check-watch-bin | Phase 3 |
| Watch debug profile expires in 14 days (current profile Dec 30) | Certain / outage | Track expiry; renew in AGC before date; re-sign/reinstall; keep old profiles until verified | Calendar/checklist |
| iOS background time too short for network/refresh; app suspended | High / stale or timeout | Single end-to-end budget max 8 s; `dl` remaining budget for all HTTP/OAuth phases; cancel at deadline; stale snapshot indicator; no phone timers; test locked/background | Phase 2/3/4 tests |
| Independent layer timeouts outlive each other or request queue blocks | Medium / slow leaks | One monotonic deadline; bounded inbox (8) and one watch in-flight; command supersedes read; transport wait bounded by remaining budget; cancellation propagates to URLSession | Phase 1 unit tests + Phase 3 device |
| Force-quit/reboot breaks BLE reconnect | Certain (iOS policy) / user-visible | Detect deadlines, show "Open HuaSideload"; document reopen behavior; no attempt to bypass iOS | Phase 2/3/4 tests |
| Two watch apps can't both message / route conflict | Medium / high | Distinct `svc`, per-package router state/queues; bridge lookup per package; request/response correlation; test interleaved and simultaneous | Phase 3 gate |
| Message >1000 UTF-8 bytes (multibyte text underestimated by JS length) or serial queue head-of-line | Medium / high | Exact UTF-8 byte count on watch and phone; byte-safe truncation/pagination ≤8; bounded queue/deadlines; no auto-retry flood; tests for 2/3/4-byte chars and exact boundary | Phase 1 unit tests + Phase 3 device |
| Duplicate non-idempotent command or stale old-session/old-connection response | Medium / wrong action or stale UI | `cid` dedupe keyed by verified identity (bounded TTL), command serialization, no mutation retries; `sid` filtering + connection epoch + cancel; tests | Phase 1 unit tests + Phase 3/4 device |
| Permission UI confusing or grants leak across apps/identities | Medium / privacy | Per-app default-off grants keyed by verified package+cert fingerprint; settings uses existing style; identity change/removal clears grants; audit denials without payload | Unit tests + Phase 2/3 manual |
| Spotify Personal tier/API changes or quota | Medium / high | Personal use only; handle 429/quota/invalid_grant; adaptive polling; stop when paused/idle/hidden; count and measure requests; avoid removed endpoints; endpoints in one file; App Remote fallback only if needed | Phase 4 measurement + dashboard check |
| Spotify Premium requirement / no active device | High if not Premium / UX | Confirm user Premium before Phase 4; show clear states; use `actions.disallows`; no promises of free playback | Before Phase 4 |
| Refresh tokens expire at 6 months / access token 1 h | Certain / auth loss | Store `authorizedAt`; proactive warning; `invalid_grant` → reauth flow; Keychain persistence; single-flight refresh | Unit + manual reauth test |
| Signulous strips/changes entitlements, URL scheme, or Keychain team | Medium / high | Determine existing signing config first; same bundle ID + signing identity; verify signed IPA Info.plist (`UIBackgroundModes`, URL scheme) and CallKit after signing; rollback IPA | Phase 1 package / Phase 2 device / Phase 4 scheme |
| Existing pairing/imported apps lost when installing fork or bundle ID chosen wrong | Medium / annoying | Discover installed bundle ID before building; use same bundle ID/signing; install over without deleting; baseline rollback IPA; keep Huawei Health setup; document re-pair PIN only if unavoidable | Phase 1 discovery + Phase 2 migration test |
| `voip` background mode or CallKit blocked under Signulous | Low–Medium / feature loss | Speaker is existing optional; remote control works without it; verify CallKit on device; do not change existing features | Phase 2 baseline |
| UI redesign or behavioral regression in existing app | Medium / user-visible | Additive feature sections using existing styles; no tab/layout redesign; baseline regression checklist; visual check on device | Phase 2 |
| Watch heap 64 KB / unknown Fit 4 limit | Medium / crash | Code for 64 KB: scalar state, one list ≤8, compact frames, ES5 callbacks, no Promises/heavy libs, cleanup timers/listeners; measure | Phase 3/4 stress |
| HML/CSS unsupported feature / square layout | Medium / visual | Use skill-verified whitelist tags/attributes, fixed safe areas, test 336×396 and 408×480; no SVG/canvas text tricks | Phase 3/4 |
| Watch token/secret leak via logs or protocol | Low / security | Tokens Keychain-only, never sent to watch; redact logs; no auth codes; HTTPS only; validate args | Code review + log check |
| Adaptive polling mis-tuned (too slow to notice remote changes or still wasteful) | Medium / UX or quota | Immediate entry/command fetch, local interpolation, track-end scheduling, measured 30-min sessions, tune `nextPollDelay`; manual refresh; paused/hidden no polling | Phase 4 measurement |
| Album art transfer breaks limits/memory | High if attempted early | Deferred; placeholder icon; if ever, small chunked JPEG + bounded cache, verified; not initial MVP | Optional Phase 4 increment |
| Watch speaker call-mode blocks app UI | Certain for that mode / UX | Separate optional toggle from player; explain call screen; default off | Optional later |
| AGPL violation when sharing IPA | Medium / legal | Publish fork source/notices; personal use first; retain MIT notices for reused assets | Before distribution |
| Upstream merge conflicts from shared-file edits | Low–Medium / maintenance | New dirs only; minimal documented `project.yml`/identity/send-timeout exceptions if proved necessary; no core BLE rewrite; rebase regularly; run tests | Each upstream update |

---

## 11. Unverified assumptions requiring physical-device testing

1. **Incoming application identity**: whether data P2P messages reliably carry verifiable fingerprint TLVs (`0x05`/`0x06`) or another authenticated source identity from Wear Engine/HuaweiSession, and their exact encoding. Investigate in Phase 1 against upstream code; validate with two apps on Fit 4 in Phase 3. Until proven, per-app sensitive services fail closed; never treat package alone as authenticated. No cryptographic reverse engineering.
2. **Existing installed bundle ID/signing configuration and data preservation**: discovered in Phase 1 (not assumed). Whether Signulous re-signing keeps the same team/Keychain access and installs over the existing app without losing pairing or imported apps is tested in Phase 2 with baseline rollback.
3. **Fit 4 developer UDID / watch signing**: signed minimal watch app via existing WatchPlayer project/credentials must install and launch; if 103 at 10%, update AGC with Developer UDID (newer watches), regenerate profile, re-sign. Tested in Phase 3, not a Phase 1 gate.
4. **Fit 4 JS heap tier**: 512 KB is community/unconfirmed; design for 64 KB and measure via long-run/heap stress (no direct heap API assumed).
5. **Both/all watch apps messaging same iPhone concurrently**: Wear Engine routing should support it; real interleaved delivery and per-app identity on Fit 4 must be tested (Phase 3).
6. **Background wake duration and network**: exact time iOS gives HuaSideload for a BLE-triggered `beginBackgroundTask`, and whether URLSession/token refresh completes while locked/backgrounded on iOS 26, must be measured; budgets assume a hard max 8 s with stale fallback.
7. **Signulous Info.plist/entitlements/URL scheme preservation**: verify `UIBackgroundModes` (bluetooth-central, audio, voip), CallKit, and (Phase 4) Spotify custom-scheme return on the signed installed app; verify Keychain pairing survival (same team vs different team).
8. **Spotify OAuth custom-scheme redirect after Signulous signing**: `ASWebAuthenticationSession` return and token exchange must work on device; if blocked, try alternative unique scheme or loopback (more complex; decision needed).
9. **Adaptive polling usage and battery**: Personal-tier quota and wake/battery cost are unknown; measured 30-min sessions with request counters and battery readings in Phase 4; tune `nextPollDelay` based on data. No fixed 3 s heartbeat assumption.
10. **Spotify API availability after 2026 changes**: current endpoints/scopes (including `/me/library`, `/me/playlists`, `/playlists/{id}/items`), account eligibility/Premium and response shapes must be re-verified at start of Phase 4 against official docs and a real account.
11. **Profile expiry behavior on installed watch apps**: whether app stops launching exactly at profile expiry; verify via drill, renew ahead regardless.
12. **HuaSideload install of our signed `.bin`**: 103 modes beyond profile/icon (manifest schema injected by newer hvigor) may appear; validate with `check-watch-bin.py`/installer logs in Phase 3.
13. **Watch speaker under Signulous/Fit 4**: existing hack tested on GT 3 SE; Fit 4 routing/entitlement unverified; optional later.
14. **Huawei iOS file transfer absence**: assumed from official guidance; if a working P2P file path is found, album art could be revisited.
15. **App Remote viability under Signulous**: untested; only pursue if adaptive Web API approach still hits limits/quotas.
16. **Battery baseline**: no baseline yet; measurement plan in §9.4 defines what to record; targets are calibrated after first measurements.

---

## 12. Implementation checkpoints (concrete minimal path)

Work proceeds **checkpoint by checkpoint**; the user prompts each checkpoint start. Every checkpoint ends with a short report, relevant tests/build run, persistent docs updated (`docs/PLATFORM_PLAN.md`, `docs/DECISIONS.md`, `docs/IMPLEMENTATION_NOTES.md` progress/remaining-tasks/test log), and a separate commit for the working milestone. Checkpoints map to the five approved phases; no reordering.

1. **Checkpoint 1 — Phase 1A: fork, discovery, clean baseline.**
   Fork/clone upstream and create `platform` branch. Copy this plan and create docs. **Discover existing installed HuaSideload bundle ID, signing configuration, pairing/imported-app state** before building; record in notes. Run upstream tests/build and package the untouched-upstream **baseline unsigned IPA** as rollback. Do not add platform code yet. Report: discovered IDs/config, baseline commands/results, IPA/checksum, rollback path, docs/commit state.
2. **Checkpoint 2 — Phase 1B: companion platform, permissions, reliability, EchoService, unit tests.**
   Implement additive `PlatformFeature`, `ServiceRegistry`, `ServiceRouter`, `CompanionService`, `PlatformSettingsView` (existing UI style), `AppIdentity`/`PermissionStore` gate, `EchoService`, deadline/cancel/bounded queue/dedupe/stale-session/UTF-8 byte enforcement and adaptive-protocol fields. Add all Phase 1 unit tests (§9.1): routing, permissions/identity fail-closed, UTF-8 1000-byte boundary both ways, deadlines/cancellation, queues, duplicate commands, stale sessions, errors, `nx` policy. Build + run tests. Report: files/upstream-touch list (target minimal), test results, any blockers/open decisions. No watch code.
3. **Checkpoint 3 — Phase 1C: Signulous-compatible unsigned IPA.**
   Package the platform IPA; verify `Payload/HuaSideload.app`, discovered bundle ID, preserved `UIBackgroundModes`/usage strings, no unexpected URL scheme until Phase 4, no embedded provisioning/secrets, zip checksum. Commit milestone. Report: IPA location/checksum, validation output, **precise Signulous upload/sign/install instructions** preserving existing app, rollback IPA. **Stop point:** first installable IPA delivered before any watch work; await Phase 2 prompt.
4. **Checkpoint 4 — Phase 2: physical iPhone deployment and regression verification.**
   User uploads/signs/installs IPA via Signulous over existing app (no delete). Run §9.2 baseline regression on device: existing functionality/pairing/imported apps/reconnection/background Bluetooth/notifications/health/music/install/speaker; UI appearance. Fix deployment regressions only; document result; rollback IPA if needed. Report: pass/fail checklist, preserved/re-paired state, fixes/commits, rollback status. Gate to Phase 3.
5. **Checkpoint 5 — Phase 3A: `companion.js` + minimal signed watch communication test.**
   Implement `companion.js` (sid/id/cid/dl, exact UTF-8 guard, one in-flight, adaptive poll helper, cancellation/cleanup, ES5 callbacks) and minimal test page using existing WatchPlayer project/credentials; build/sign with existing pipeline (fix icons etc. if needed); install via HuaSideload. Verify §9.3: routing/ping, deadline/cancel, UTF-8 bytes, locked phone, background, reconnect, watch lifecycle/request stop. Report: watch build/sign evidence, on-device matrix results, fixes, docs/commit. No Spotify yet.
6. **Checkpoint 6 — Phase 3B: verified identity, per-app permissions, multiple apps.**
   Establish device-verified sending app identity (from Phase 1 investigation/TLVs or minimal documented hook); wire `AppIdentityVerifier` + permissions UI. Add second independent watch package/app (new AGC App ID/profile, same cert); verify both share companion, routing isolation, per-app grants/default-deny, package-alone denial, service isolation. Report: identity verification evidence, two-app matrix, permission behavior, remaining limitations. **Gate:** if identity cannot be verified, sensitive services/Phase 4 stay disabled and report a decision request instead of proceeding.
7. **Checkpoint 7 — Phase 4A: Spotify authentication and read-only adaptive player.**
   Re-verify current Spotify API/account eligibility/Premium/scopes. Add Spotify Developer app details/redirect scheme minimally to `project.yml`; implement `SpotifyConfig`/`SpotifyTokenStore`/`SpotifyAuthManager`/`SpotifyAPIClient`/`SpotifyService` (`auth`, `enter`, `poll`, `state`), `PlatformSettingsView` sign-in/status, permission gate (perApp). Watch player shows title/artist/progress/status with immediate entry fetch, local 1 s interpolation and `nx` adaptive polling. Verify OAuth/refresh, no tokens on watch/logs, state freshness, locked/background, adaptive stop when paused/idle/hidden, 429/quota, no >1000-byte frames. Report results + measurements so far.
8. **Checkpoint 8 — Phase 4B: controls, duplicate protection, playlists/library and measurement.**
   Implement mutating ops with `cid` dedupe/serialization (`play/pause/next/prev/seek/vol/shuffle/repeat/like/playpl`), disallow/restricted states, error UX, timeout-unknown refresh; paged playlists ≤8 items with UTF-8 truncation; optional artwork only if explicitly chosen after data. Run control/rapid-tap/duplicate/stale tests and the §9.4 adaptive measurement sessions (request counters + battery). Tune `nx`, document API/battery findings. Report: control matrix, duplicate tests, measurement table, decision on optional items, docs/commit. Stop point: Spotify controller complete; decide Phase 5/optional work.
9. **Checkpoint 9 — Phase 5: platform expansion documentation and final consistency pass.**
   Write "adding a service" and "adding a watch app" guide (files, `CompanionService` conformance, access class/permission, protocol ops, tests, packaging, reuse of companion without new backend); validate against current code; update plan/decisions/notes and remaining tasks; final cross-document consistency check. Report: docs delivered, validation/checklist, remaining optional backlog.

**Stop points for user approval:** after Checkpoint 3 (IPA ready; before watch development), after Checkpoint 4 (iPhone deployment verified; before watch code/install), after Checkpoint 6 (identity/multi-app gate; before Spotify), after Checkpoint 8 (Spotify + measurements; decide optional/Phase 5). If a checkpoint reveals a real blocker (e.g., identity unverifiable, Signulous data loss, profile/UDID rejection), stop and report instead of widening scope or inventing workarounds.

---

## 13. Manual actions required from you

Only the items relevant to the current checkpoint are needed; later-phase items are listed so nothing is a surprise. Never paste signing passwords, Apple/Signulous credentials, tokens or client secrets into chat; the Spotify Client ID is public.

1. **Checkpoint 1 — discovery help (now, when prompted):** help confirm the currently installed HuaSideload **bundle ID** and how it is signed (Signulous dashboard app info, existing IPA/Info.plist, or permission to inspect the connected iPhone with `xcrun devicectl`). Confirm you want the new IPA installed **over** the existing app (same bundle ID) so pairing/imported apps have the best chance to survive; if inspection is impossible, tell me the displayed app/version/Signulous details you can see. No need to uninstall or re-pair. Keep your current working app/IPA untouched as rollback.
2. **Checkpoint 3/4 — Signulous upload and physical iPhone test:** when the unsigned IPA is delivered, upload it to Signulous, sign with your usual identity, and install over the existing app without deleting it. Keep the baseline rollback IPA. Report any install/signing error and the results of the regression checks I list (app appearance, pairing, imported apps, reconnect/background Bluetooth, existing features).
3. **Checkpoint 5/6 — watch signing materials:** we reuse existing `com.vesstra.watchplayer` WatchPlayer profile/credentials for the minimal communication test. Current debug profile expires **2026-12-30 10:26 UTC**; if expired or rejected, regenerate/download it in AGC (Profiles → Add/New → Debug → app `com.vesstra.watchplayer` → debug cert → Watch Fit 4) and save as `signing/WatchPlayerProfileDebug.p7b`. For the second independent app in Checkpoint 6, create an AGC app/App ID for its package (e.g. `com.vesstra.watchplayer.notes`), same debug cert and watch device, download its `.p7b`. If installation fails with **103 at 10%**, use HuaSideload Watch tab → Show identity → **Developer UDID (newer watches)** (or DevEco Assistant UDID), add it in AGC Devices, regenerate profiles; send the error percentage/log (and `check-watch-bin.py` output for 103 at 50%).
4. **Checkpoint 7/8 — Spotify (not before Phase 4):** confirm Spotify account eligibility/Premium and the playback device you intend to control (iPhone/Connect speaker); Spotify iPhone app installed/logged in. Create a Spotify Developer app (Personal/Development tier) → note **Client ID** (no secret needed) → add redirect URI exactly **`huasideload-spotify://callback`** → authorize your user if needed. Then sign in from HuaSideload Features → Companion services → Spotify when prompted; re-auth on expiry/revocation. Keep the redirect URI unchanged once set.
5. **Physical test reports (Phases 2–4):** report locked-phone/background/force-quit behavior, two-app routing, permission/denial behavior, Spotify controls/adaptive refresh and battery observations when those checkpoints are tested. If watch install shows 103, send the percentage/log and checker output.
6. **Optional watch speaker:** decide much later whether you want the fake-call speaker mode (answer watch call; phone audio plays through watch speaker at call quality; watch shows call screen).
7. **Starting work:** the plan is revised and ready. Prompt **"checkpoint 1 start"** (in build mode, not Plan mode) when you want me to begin with the fork/discovery/baseline. I will not modify files or start implementation before that prompt.

---

## Appendix A — Spotify endpoints & scopes for implementation

**Scopes (request as needed; adding scopes later requires re-authorization):**

- `user-read-playback-state` — `GET /me/player`, `/me/player/devices`, `/me/player/currently-playing`
- `user-modify-playback-state` — play/pause/next/previous/seek/volume/repeat/shuffle/queue/transfer
- `user-read-currently-playing` — alternative read scope for currently playing
- `playlist-read-private`, `playlist-read-collaborative` — user's playlists/items
- `user-library-read`, `user-library-modify` — `GET /me/library/contains`, `PUT/DELETE /me/library`

**Base URLs:** authorize `https://accounts.spotify.com/authorize`; token `https://accounts.spotify.com/api/token`; API `https://api.spotify.com/v1`.

**Endpoints used:**

| Purpose | Request | Success | Notes/errors |
|---|---|---|---|
| State | `GET /me/player` | 200 JSON; 204 no active playback | 401 refresh; 403 maybe restricted; 429 |
| Devices | `GET /me/player/devices` | 200 `{devices:[...]}` | cap output; 401/429 |
| Play/resume | `PUT /me/player/play` body optional `{context_uri|uris|offset}` | 204/202 | Premium + active device; 404 NO_ACTIVE_DEVICE |
| Pause | `PUT /me/player/pause` | 204 | Premium |
| Next / prev | `POST /me/player/next` / `/previous` | 204 | disallow mask; don't auto-retry |
| Seek | `PUT /me/player/seek?position_ms=...` | 204 | clamp 0..duration |
| Volume | `PUT /me/player/volume?volume_percent=...` | 204 | device `supports_volume`; 0–100 |
| Shuffle/repeat | `PUT /me/player/shuffle?state=true|false`; `PUT /me/player/repeat?state=track|context|off` | 204 | reflect in snapshot |
| Like | `PUT/DELETE /me/library?uris=spotify:track:ID`; check `GET /me/library/contains?uris=...` | 200/204 | Feb 2026 endpoint; old `/me/tracks` removed |
| User playlists | `GET /me/playlists?limit=8&offset=N` | 200 `{items:[...], next, total}` | Response shape may differ; validate; only user's data |
| Playlist items | `GET /playlists/{id}/items?limit=8&offset=N` | 200 | Renamed from `/tracks`; items fields `items`; own playlists only return full items |
| Play playlist | `PUT /me/player/play` body `{"context_uri":"spotify:playlist:ID"}` | 204 | Premium; active device |
| Token exchange | `POST /api/token` form: `grant_type=authorization_code`, `code`, `redirect_uri`, `client_id`, `code_verifier` | 200 tokens | No secret; PKCE |
| Refresh | `POST /api/token` form: `grant_type=refresh_token`, `refresh_token`, `client_id` | 200 tokens | Refresh token 6 months; `invalid_grant` → reauth |

**Token/refresh handling:** store `expires_at = now + expires_in - 60`; on API 401 refresh once and retry once **within the same request deadline**; single-flight refresh task shared by concurrent waiters (one waiter timing out does not cancel others; cancel only when all waiters are gone or connection is lost, bounded by the earliest remaining deadline); if refresh response has a new `refresh_token`, replace stored one; `authorizedAt` never extended by refresh; warn/re-auth before 180 days. Re-verify endpoint paths/scopes and account eligibility against current official docs at the start of Phase 4 before coding against this table.

---

## Appendix B — Sources consulted

**HuaSideload upstream (commit 1912ec2, 2026-12-07):** <https://github.com/Burak4Arslan/huawei-watch-sideload-ios>
- `README.md` (features, requirements, pairing, background, speaker, Fit 4 103/UDID notes, licensing)
- `docs/DEVELOPMENT.md` (watch app signing/build, messaging, pitfalls, protocol, project layout, private-provider pattern)
- `HuaSideload/WatchFeature.swift`, `HelloFeature.swift`, `WatchAppBridge.swift`, `WatchAppCatalog.swift`, `WatchLink.swift`, `HuaweiSession.swift`, `HuaweiFeatures.swift`, `HuaweiProtocol.swift`, `WatchSpeaker.swift`, `CredentialStore.swift`, `ContentView.swift`, `InstallTab.swift`
- `project.yml`, `Package.swift`, `generate.sh`, `.github/workflows/build-ipa.yml`, `Config/local.env.example`
- `tools/build-watch-app.sh`, `tools/check-watch-bin.py`, `tools/make-app-icon.py`, `watch-apps/sample/.../common/bridge.js`

**Lite Wearable skill:** <https://github.com/AlanLinYu/huawei-lite-watch-development>
- `SKILL.md`, `references/device-compatibility.md`, `jerryscript-syntax.md`, `hml-lite-syntax.md`, `memory-and-runtime.md`, `audio-on-lite-wearable.md`, `resource-layout-and-paths.md`, `file-and-storage-on-lite-wearable.md`

**Samples / indexes:**
- <https://github.com/Explore-In-HMOS/hmos-index> — `skill/hmos-wearable-samples/references/lite-wearable.md`
- <https://github.com/Explore-In-HMOS/sportwatch-music-controller> (MIT; player/playlist UI, Wear Engine messaging; uses `supportLists` — do not copy that field)
- <https://github.com/Explore-In-HMOS/sportwatch-wear-engine-lite-wearable-to-mobile>
- <https://github.com/lantianhcgp/lite-watch-starter> (Fit3 build/sign/CI notes, config gotchas)
- <https://github.com/madalindk/Huawei-GT2-Spotify> (UI/assets only)
- <https://github.com/HaxSif/Spotty> (Wear OS/Android, not applicable)

**Apple iOS background / CoreBluetooth:**
- Apple, *Core Bluetooth Programming Guide — Core Bluetooth Background Processing for iOS Apps*: <https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html> (background modes, restoration, ~10 s wake guidance, scanning behavior)
- Apple, *Configuring background execution modes*: <https://developer.apple.com/documentation/xcode/configuring-background-execution-modes> (`voip`, `audio`, `bluetooth-central` are Info.plist `UIBackgroundModes`)

**Signulous:**
- <https://www.signulous.com/> (cloud signing, “all possible entitlements” claim, custom IPA upload, iOS App Signer)
- <https://www.signulous.com/sign-apps>, <https://www.signulous.com/support> (install steps, temporary certificate/revocation notes)

**Huawei Wear Engine:**
- App-to-App Message Communications (iOS phone): <https://developer.huawei.com/consumer/en/doc/connectivity-Guides/phone-send-message-ios-0000001875158886> — message max 1 KB
- Wearable JS Lite docs: <https://developer.huawei.com/consumer/en/doc/connectivity-guides/send-message-0000001052460491> — message max 1 KB; file limits for official Android path
- Forum table (iOS phone → Lite Wearable: message 1 KB, file not supported): <https://forums.developer.huawei.com/forumPortal/en/topic/0201227796853681075>

**Spotify for Developers (all accessed 2026-12-16):**
- Access tiers: <https://developer.spotify.com/documentation/web-api/concepts/access-tiers>
- Updates to Spotify for Developers (Dec 8, 2026): <https://developer.spotify.com/blog/2026-12-08-updates-to-spotify-for-developers>
- Feb 2026 changelog: <https://developer.spotify.com/documentation/web-api/references/changes/february-2026>
- Feb 6, 2026 security update: <https://developer.spotify.com/blog/2026-02-06-update-on-developer-access-and-platform-security>
- Refresh token expiration (Jun 18, 2026): <https://developer.spotify.com/blog/2026-06-18-refresh-token-expiration>
- Refresh tokens concept: <https://developer.spotify.com/documentation/web-api/concepts/refresh-tokens>
- Web API quota updates (Jul 23, 2026): <https://developer.spotify.com/blog/2026-07-23-web-api-quota-updates>
- Personal quotas & rate limits: <https://developer.spotify.com/documentation/web-api/concepts/rate-limits-personal>
- Authorization Code with PKCE: <https://developer.spotify.com/documentation/web-api/concepts/authorization-code-pkce-flow>
- Redirect URIs: <https://developer.spotify.com/documentation/web-api/concepts/redirect_uri>
- Get Playback State: <https://developer.spotify.com/documentation/web-api/reference/get-information-about-the-users-current-playback>
- Get Currently Playing Track: <https://developer.spotify.com/documentation/web-api/reference/get-the-users-currently-playing-track>
- Spotify iOS SDK overview: <https://developer.spotify.com/documentation/ios>
- Spotify iOS SDK getting started (App Remote, `-ObjC`, bridging header, URL schemes): <https://developer.spotify.com/documentation/ios/getting-started>

**Local environment checks (2026-12-16):**
- `/Users/kserdi/Documents/HuaweiWatchSideloading` — project `com.vesstra.watchplayer`, `entry/build/default/outputs/default/bin/entry-default-unsigned.bin` and `.hap` built with CLI 6.1.1.280
- `signing/WatchPlayerProfileDebug.p7b` (4176 B), `watchplayer.p12`, `watchplayer.csr`, `keystore-password.txt`; profile validity Dec 16–30, 2026; matching embedded dev cert
- DevEco Studio 6.1.1.280, Xcode 27.2, XcodeGen 2.46.0, Java 21, Node 26.5.0, `hap-sign-tool.jar` / `app_packing_tool.jar` present
