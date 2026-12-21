# HUA implementation matrix — handoff for planning

Date: 2026-12-18. Purpose: self-contained report of what can and cannot be
implemented, with the exact files each implementation touches, so an external
planner (DeepSeek) can decide the build order. Companion documents:
[`IOS_COMPANION_FEASIBILITY.md`](IOS_COMPANION_FEASIBILITY.md) (research +
roadmap, with sources), [`research/ios-limits.md`](research/ios-limits.md),
[`research/huawei-side.md`](research/huawei-side.md),
[`PLATFORM_PLAN.md`](PLATFORM_PLAN.md) (architecture rules),
[`DECISIONS.md`](DECISIONS.md) (decision log, D-039 is the north star).

## 0. System context (read first)

**Setup:** iPhone app **HuaSideload** (Swift/SwiftUI, bundle
`com.example.huasideload`, iOS 17+, sideloaded via Signulous, no jailbreak,
no App Store review) talks over BLE (service `FE86`, write `FE01`, notify
`FE02`) to a **Huawei Watch Fit 4** (model SYA-B19, HarmonyOS 6.1.0.117,
"lite wearable", JS apps). Custom watch apps message the phone via Huawei
"Wear Engine P2P" (service 0x34) carrying JSON frames ≤1000 UTF-8 bytes.
The watch is also a system Bluetooth device (HFP for calls). Notifications
and music control from the watch already work **natively over the Bluetooth
bond** (ANCS / AVRCP consumed by the watch itself) — no app code involved.

**Architecture rule D-039:** watch apps send capability requests and render
results; HUA owns the iPhone APIs, credentials and permissions. Two distinct
extension surfaces:

1. **Companion services** (watch-app ⇄ phone JSON, per-app permissioned):
   implement the `CompanionService` protocol (`HuaSideload/Platform/PlatformTypes.swift:87-96`:
   `id`, `access` (.open/.perApp), `mutatingOps`, `defaultEnabled`,
   `handle(_:context:) async -> ServicePayload`), register in
   `HuaSideload/Platform/PlatformFeature.swift:47`
   (`ServiceRegistry(services: [...])`). Existing examples: `echo`
   (`Services/Echo/EchoService.swift`), `sp`
   (`Services/Spotify/SpotifyService.swift` — network-backed pattern),
   `mv` (`Services/MediaVolume/` — system-API pattern with
   `SystemMediaVolume.swift` adapter deliberately outside the test target).
2. **Huawei-protocol features** (phone ⇄ watch native apps, no JSON layer):
   structs in `HuaSideload/HuaweiFeatures.swift` (services 0x01–0x37), wire
   handling in `HuaSideload/HuaweiSession.swift` (inbound dispatch) and
   `HuaSideload/WatchLink.swift` (feature hooks), UI as a `WatchFeature`
   conformer (`HuaSideload/WatchFeature.swift` protocol: `sections()`,
   `ownsMusicScreen`, `musicScreenOpened()`, `musicButton(_:volume:)`,
   `setMusicInfo`, `host.notify`). Existing conformers: `HelloFeature.swift`,
   `Platform/PlatformFeature.swift`.

**Hard transport constraints** (both sides enforce them; never fight them):
≤1000-byte UTF-8 JSON frames (page data ≤880 B); `dl` deadline clamped to
7000 ms phone-side, watch budgets 6–8 s; exactly 1 in-flight request per
watch page + max 3 queued (commands preempt reads); mutating ops need `cid`
(6–16 chars) and are never auto-retried; adaptive poll hint `nx`
(10→30 s playing, clamp 1–120 s, 0 when hidden/paused); per-page JS module
runtime (no cross-page memory — persist via the `@system.file` selection-file
pattern in `watch-apps/watchplayer/entry/src/main/js/default/common/selection.js`);
watch JS is ES5-only; fixed 408×480 px layout with 376 px safe content;
lists are 4 fixed `show`-toggled rows (`<list>` unproven on this watch);
`@system.storage` values <128 bytes (use `@system.file`); watch has no
internet (`@system.fetch` unreliable without Huawei Health).

**Build/deploy:** phone → `./generate.sh` then Xcode archive (unsigned IPA →
Signulous). Watch apps → `tools/build-watch-app.sh` + app
`scripts/sign.sh` (debug profile; **profile expires 2026-12-30 — renew in
AGC first**); `versionCode` must strictly increase; icons 114×114 + 41×41;
signed `.bin` contains the watch UDID (never commit). Watch SDK tests:
`node watch-apps/watchplayer/tests/watch/run.mjs` (25 passing). Pure-Swift
tests: `swift test` (228 passing; new pure files must be added to
`Package.swift` sources). User-facing strings go in
`HuaSideload/Translations.swift` (9 languages; check with
`tools/check-translations.py`). License is AGPL-3.0 (Gadgetbridge port).

---

## 1. IMPLEMENTATION MATRIX — what can be built

Priorities: **P0** foundation, **P1** native watch-app parity (highest
Apple-Watch feel per line of code), **P2** health/HealthKit, **P3**
companion-app platform, **P4** uncertain bets.

| # | Feature | Verdict | What to build | Phone files (new ● / touch ○) | Watch files | Protocol / API | Depends on |
|---|---|---|---|---|---|---|---|
| 1 | Fix: heart-rate stream dies after reconnect | BUG | Reset `heartStreaming` + re-open stream in `resetConnectionState` | ○ `HuaSideload/WatchLink.swift:467-496` | — | 0x19/0x01 open(3) | none |
| 2 | Fix: watch speaker survives BLE loss badly | BUG | Tear down call/session on disconnect + route loss; restore category | ○ `HuaSideload/WatchSpeaker.swift`, ○ `WatchLink.swift` disconnect path | — | — | none |
| 3 | Fix: notification packets never sliced | BUG | Slice long notification payloads like other requests | ○ `HuaSideload/HuaweiSession.swift:343,1137-1149` | — | 0x02/0x01 | none |
| 4 | Capability dump for planning | P0 | Log full supported-commands table + expand-capability (0x37) bits in Log tab | ○ `HuaSideload/WatchLink.swift:675-729` (DIAG), ○ `Log` UI | — | 0x01/0x03, 0x01/0x37 | none — **run first, gates rows 7/12/13/15** |
| 5 | Native Music card bridge (Spotify) | **HIGH VALUE — all hooks already exist, zero callers** | Feature that sets `ownsMusicScreen=true`; on `musicButton` map 1→play, 2→pause, 3→prev, 4→next, 5/6→volume → issue `sp` commands; adaptively poll `sp/state` (reuse `AdaptivePollPolicy`) → push artist/title/play-state/volume via `setMusicInfo` | ● `HuaSideload/MusicBridgeFeature.swift` (WatchFeature conformer), ○ `Platform/PlatformFeature.swift` (registration), ○ `Services/Spotify/SpotifyService.swift` (internal command access) | none — uses the **built-in** Music card | 0x25/0x01 (in, answered), 0x25/0x03 (in), 0x25/0x02 (out, `HuaweiFeatures.swift:33-40` + `WatchLink.swift:1554` ready), 0x25/0x04 storage | Spotify authorized (done); row 4 for button/0x25 confirmation |
| 6 | Native weather app | **DONE — Phase 2** | Fetch Open-Meteo (free, keyless) on connect/refresh → build weather TLVs → push | ● `HuaSideload/WeatherFeature.swift`, ● `HuaSideload/HuaweiPhoneServices.swift` (0x0F structs) (settings: location, units), ○ `HuaweiFeatures.swift` (0x0F structs), ○ `WatchLink.swift` (send on connect), ○ `project.yml` (nothing new — plain URLSession) | none — built-in weather app | 0x0F (current/forecast/unit), Gadgetbridge `SendWeather*Request` is the reference | row 4 (0x0F supported?); location permission (add usage description to `project.yml`) |
| 7 | Native alarm sync/editor | **DONE — Phase 2** | Read 5 event + 1 smart alarms on connect; edit UI; write back | ● `HuaSideload/AlarmsFeature.swift`, ● `HuaSideload/HuaweiPhoneServices.swift` (0x08 structs + list parse), ○ `WatchLink.swift` (fetch on connect) | none — built-in alarm app | 0x08 (`AlarmsRequest` in Gadgetbridge) | row 4 |
| 8 | Find-my-phone responder | **DONE — Phase 2** | Watch pings (0x0B start/stop) → play loud looping sound until stop; works backgrounded (audio bg mode exists) | ● `HuaSideload/FindMyPhoneFeature.swift`, ● `HuaSideload/HuaweiPhoneServices.swift` (0x0B structs), ○ `HuaweiSession.swift` inbound dispatch (currently `logUnhandled`), ○ `WatchLink.swift` wiring | none — built-in | 0x0B | none |
| 9 | HR alerts (high/low, zones) | MEDIUM | Threshold watch on the live RR stream → local notification (HUA's own — reachable from watch via ANCS too) | ● `HuaSideload/HeartRateAlerts.swift`, ○ `WatchLink.swift:1396-1419`, ○ `HealthTab.swift` settings | none | existing 0x19 stream | UNUserNotificationCenter permission prompt |
| 10 | HealthKit write-back | **BIG WIN, entitlement-gated** | Sync watch health into Apple Health (fills Activity rings): extend parsing to sleep/stress/SpO2/workouts, map + save via HKHealthStore | ● `HuaSideload/Services/HealthKit/HealthKitWriter.swift`, ● `Services/HealthKit/HealthSyncService.swift`, ○ `HuaweiFeatures.swift` (sleep 0x07/DataSync 0x37, workouts 0x17 — port from Gadgetbridge `HuaweiTruSleepParser`/`HuaweiWorkoutSyncManager`), ○ `HealthTab.swift` (sync UI), ○ `project.yml` (healthkit entitlement + usage descriptions), ○ `Package.swift` (pure parsers for tests) | none | 0x07, 0x17, DataSync 0x37 | **Signulous HealthKit entitlement test must pass first** |
| 11 | Phone→watch event channel (`evt`) | P3 foundation — designed in PLAN:580, never built | Phone-initiated push to watch apps: watch `companion.on(svc,event)` + queue; phone `WatchAppBridge.sendPlatformEvent()` (outbound queue 8 exists) + router support for granted-service pushes | ○ `HuaSideload/WatchAppBridge.swift` (send path exists), ○ `HuaSideload/Platform/ServiceRouter.swift`, ● `HuaSideload/Platform/PlatformEvent.swift` | ○ `watch-apps/watchplayer/entry/src/main/js/default/common/companion.js` (add `on()`), ○ `common/bridge.js` | P2P JSON `t:'evt'` (frame format identical) | none; needed by rows 12/13 |
| 12 | Calendar to watch | **DONE — Phase 2** | EventKit read (background-capable) → either P2P module `hw.unitedevice.calendarapp` (native calendar) or `evt` cards to a watch app | ● `HuaSideload/CalendarFeature.swift`, ● `HuaSideload/HuaweiPhoneServices.swift` (calendar JSON + frames), ● `HuaweiSession.swift` (P2P route), ○ `project.yml` (NSFullCalendarUsageDescription added) | native app OR ● new watch app | P2P module (expand bits 171/184) or 0x34 evt | row 4 (bits); row 11 for the watch-app route |
| 13 | "Today" companion watch app (cards: weather detail, calendar, HUA notifications) | MEDIUM | New lite app showing pushed cards | same phone services as 6/12 + row 11 push | ● `watch-apps/today/` (copy `watch-apps/sample/`, new AGC App ID + debug profile) | 0x34 evt | row 11; new AGC profile (UDID same watch) |
| 14 | Contacts sync | **DONE — Phase 2** | Read Contacts framework → push to watch (native contacts in call screen) | ● `HuaSideload/ContactsFeature.swift`, ● `HuaSideload/HuaweiPhoneServices.swift` (0x03 structs), ○ `project.yml` (NSContactsUsageDescription added) | none | 0x03 + P2P `hw.unitedevice.contactsapp` (bit 271) | row 4; privacy-sensitive → per-app grant if via companion service |
| 15 | Camera page + watch shutter | LOW/NICHE | Foreground-only own AVCaptureSession page; watch button (0x01/0x29: 1 open/2 shoot/3 close) triggers capture; still → watch via 0x28 upload (type-7 icon-style file) | ● `HuaSideload/CameraTab.swift`, ○ `HuaweiFeatures.swift` (0x29 events), ○ `WatchLink.swift` (file upload path `:1343-1371` reusable), ○ `project.yml` (NSCameraUsageDescription) | none | 0x01/0x2A + 0x29; 0x28 upload | stock-Camera control impossible — this is the own-camera substitute |
| 16 | HomeKit control service | P4 | `hk` companion service (list/switch) behind per-app grant | ● `HuaSideload/Services/HomeKit/HomeService.swift`, ○ `PlatformFeature.swift` register, ○ `project.yml` (homekit entitlement) | ● watch UI in any app | companion `hk` | **Signulous HomeKit entitlement test** |
| 17 | Universal Now Playing (any app) | P4 BET | dlopen MediaRemote + injected entitlements; if it works, becomes the metadata source for row 5's Music card (Spotify becomes fallback) | ● `HuaSideload/Services/NowPlaying/MediaRemoteProbe.swift` (keep outside Package.swift like `SystemMediaVolume.swift`) | none | private `MRMediaRemoteGetNowPlayingInfo`/`SendCommand` | **iOS 26/27 behaviour UNKNOWN; Signulous must inject `com.apple.mediaremote.*`** — test IPA first |
| 18 | GPS feed / connected GPS | P4 | Stream CoreLocation during workout to watch | ○ `HuaweiFeatures.swift` (0x18), ● `Services/Location/LocationFeed.swift`, ○ `project.yml` (location bg mode + usage) | none | 0x18 | Fit 4 has own dual-band GPS — low value |
| 19 | Turn-by-turn to watch | P4 | Own nav (bg location) → P2P `com.huawei.maps.app` JSON every 3 s | ● `HuaSideload/Services/Navigation/NavigationService.swift` | none | P2P module | battery-heavy; row 4 |
| 20 | AlarmKit bridge / iOS 27 Shortcuts reply crumbs | P4 | AlarmKit alarms (entitlement UNKNOWN); App Intent exposing text → watch for Shortcuts automations | ● `Services/Alarms/AlarmKitBridge.swift`, ● `HuaSideload/ReplyIntent.swift` | — | AlarmKit / App Intents | iOS-version entitlement UNKNOWN |

Registration checklist for any new **companion service** (rows 12/16/17):
add file → register in `PlatformFeature.swift:47` → it automatically gets
per-app grants in Features → App permissions (`PlatformSettingsView.swift`).
Registration checklist for any new **protocol feature** (rows 5–8, 14, 15,
18, 19): structs in `HuaweiFeatures.swift`, inbound dispatch in
`HuaweiSession.swift`, UI as `*Section.swift`/`WatchFeature` at
`HuaSideload/` root, strings in `Translations.swift`, pure logic in
`Package.swift` + tests in `Tests/HuaSideloadParsingTests/`.

## 2. What CANNOT be implemented (hard walls — do not plan these)

| Feature | Why it is impossible (iOS 17–27, stock, Signulous, no jailbreak) |
|---|---|
| App-side reading of other apps' notifications | No API exists. (Watch-side ANCS already covers the user experience natively — confirmed working per user.) iOS 27 Shortcuts "notification arrived" automation is the only crumb, payload UNKNOWN |
| Watch replies to messages (canned/typed SMS/iMessage/WhatsApp) | No silent-send API; `MFMessageComposeViewController` needs foreground + user tap; matches Huawei's own iOS table ("quick reply: not supported") |
| Cellular call answer/decline/observe (app-side) | `CXCallObserver` sees only own-app CallKit calls; no answer/end API. (HFP already gives the wrist call UX natively; watch 0x04 accept/reject only matters for Android telecom) |
| Siri invocation | Impossible on all versions; only expose App Intents *for* Siri |
| Focus/DND mirroring | `com.apple.developer.focus-status` requires Apple approval per App ID |
| Apple Pay / wallet / NFC card emulation / Find My network / auto-unlock / Handoff | Closed systems (MFi hardware or Apple-private continuity) |
| Stock Camera shutter control | HID injection needs `com.apple.private.*` entitlements unavailable to developer/enterprise signing |
| Live Activities / Smart Stack widgets on the watch | No widget surface on HarmonyOS lite |
| A2DP-quality audio on watch speaker | Watch hardware is not an A2DP sink; CallKit call-channel quality is the ceiling |
| Watch-app internet access | `@system.fetch` routes through Huawei Health's bridge; unreliable (`-6`) without it — phone must proxy all data |
| Watch faces on HarmonyOS 6.1 | Huawei-server RSA signature per install (`contentSign`), unsigned path removed from firmware (Gadgetbridge #6005). Workaround that works: the photo watch face (`PhotoWatchFace.swift`) |
| Streaming arbitrary-app audio metadata without entitlements | `MPNowPlayingSession` is own-app only; MediaRemote needs injected entitlements (row 17) |

## 3. Recommended sequencing for the planner

1. **Rows 1–4** (fixes + capability dump) — cheap, unblock everything; renew the AGC debug profile (expires **2026-12-30**) before any watch-side work.
2. **Row 5** (native Music card via Spotify) — the single highest-visibility item; every hook already exists in code; verify 0x25 button mapping against the row-4 dump.
3. **Rows 6–8** (weather, alarms, find-phone) — native Huawei apps come alive; all are protocol structs + one fetch/UI layer each.
4. **Row 10** only after a Signulous HealthKit test IPA proves the entitlement; **row 11** before any push-based watch app (12/13).
5. Rows 16/17 are bets gated on entitlement tests; schedule them as separate throwaway IPAs, not as dependencies of anything else.

## 4. Open unknowns that change the plan (test, don't assume)

- Expand-capability bits and supported-commands table on 6.1.0.117 (row 4 dump decides rows 6, 7, 12, 13, 14, 19).
- Signulous entitlement matrix: HealthKit, HomeKit, MediaRemote injection, AlarmKit.
- MediaRemote behaviour on iOS 26/27 (evidence stops at iOS 18).
- Watch-app behaviour with screen off / backgrounded (Huawei docs guarantee foreground delivery only, error 206).
- Whether installed debug apps stop launching when the certificate/profile expires.
- Realistic P2P throughput (measured ~0.3 s RTT; no official number).
