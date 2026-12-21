# iOS companion feasibility — HUA as the main companion for Watch Fit 4

Date: 2026-12-18. Scope: make HuaSideload ("HUA") the bridge that makes the
Huawei Watch Fit 4 ("Watch Fit 4-30F", model **SYA-B19**, HarmonyOS 6.1.0.117,
Lite Wearable API 23) feel as close to an Apple-Watch-paired-with-iPhone as
physically possible.

Three inputs:

1. **Full code inventory** of the iPhone app and the watch SDK (this document
   summarises it; every claim has a file:line in the conversation record and in
   the code).
2. **iOS limits research** — [`research/ios-limits.md`](research/ios-limits.md)
   (16 questions, verdict + confidence + sources; verdicts below are corrected
   where noted).
3. **Huawei-side research** —
   [`research/huawei-side.md`](research/huawei-side.md) (official Huawei
   compatibility table, Gadgetbridge source at `708e60d`, Wear Engine docs,
   signing rules).

Confidence labels: **VERIFIED** (source read), **LIKELY** (strong indirect),
**UNKNOWN** (untested).

---

## 1. What HUA supports today (code inventory)

### Fully working on hardware

| Area | Detail |
|---|---|
| Pairing | HiChain (+ experimental Lite/legacy); auto-reconnect (500 ms→×2→30 s cap, 12 s watchdog); BLE state restoration; battery/model/firmware/UDID + developer-UDID |
| Installs | Watch apps (.bin, debug profile, status 102/103 with hints), watch faces (.hwt, 5 upload methods — blocked on HarmonyOS 6.1 by design), photo watch face, music upload (mp3/wav/aac/m4a/flac/opus) |
| Health (read) | Live heart rate (RR per beat), 24 h HR + SpO2 history, resting HR, today's steps/calories/distance |
| Notifications | **Manual, typed text only**; always sent as HuaSideload's own bundle id, tag 0x7F generic; no icons per notification, no actions/replies, never sliced |
| Watch speaker | CallKit fake call → HFP route → phone audio on watch speaker; mic hooks (`onMicAudio`, volume gestures) exist with **no consumers**; no `NSMicrophoneUsageDescription` |
| Platform | Verified-identity (TLV 0x05) + per-app grants fail-closed; router: ≤1000 B JSON frames, 7 s deadline clamp, 8/package + 4/service inbox, mutation dedupe (128 entries, 10 min TTL); adaptive `nx` polling (~7.7× fewer polls) |
| Services | `echo` (diagnostics), `sp` (Spotify: full remote + library + devices + volume, PKCE/Keychain), `mv` (iPhone media volume via MPVolumeView + audio-session lease) |
| Watch SDK | bridge/companion: 1000-byte UTF-8 guard, 1 in-flight + 3 queued, command preemption, session rotation, selection-file persistence |

### Implemented but with zero callers (ready to switch on)

| Hook | File | Use case |
|---|---|---|
| `musicScreenOpened` + `musicButton` (0x25/0x01, 0x25/0x03 in) | `WatchLink.swift:158-166` | Watch's **native Music card** buttons arrive already |
| `setMusicInfo` / `MusicControl.info` (0x25/0x02 out) | `WatchFeature.swift:57` | Push track title/artist/state/volume to that Music card |
| `ownsMusicScreen` | `WatchFeature.swift:36` | Claim the music screen |
| `host.notify(title:text:)` | `WatchFeature.swift:59` | Send notifications from services |
| `sendBatch` / `onMessage` | `WatchAppBridge.swift` | Bulk transfer |
| Speaker mic tap + volume gestures | `WatchSpeaker.swift:196-271` | Watch-button → phone actions |

### Protocol coverage vs Gadgetbridge

8 of 43 known services are used: 0x02 (notifications), 0x07 (fitness),
0x19 (RR), 0x1A (account), 0x25 (music), 0x27 (watch face), 0x2A (apps),
0x34 (P2P). Gadgetbridge additionally implements (all capability-negotiated,
so gated on what this firmware reports — dumpable via `HUASIDELOAD_DIAG=1`):

- **0x0F weather** (current/forecast/hourly/UV/moon/tides)
- **0x08 alarms** (5 event + 1 smart)
- **0x0B find phone** (watch pings phone)
- **0x03 contacts**
- **0x04 call control** (watch accept/reject — 0x02/0x01)
- **0x18 GPS feed** + ephemeris
- **0x17 workouts**, sleep/stress/SpO2 DataSync (0x37) parsing
- **0x01/0x2A camera remote** (watch: 1 open, 2 shoot, 3 close)
- P2P modules: calendar (`hw.unitedevice.calendarapp`), canned replies
  (`hw.unitedevice.smsquick`, 10 slots), notification icons/pictures, battery
  events, screenshot, offline maps, turn-by-turn (`com.huawei.maps.app`)

### Known bugs found during inventory

1. `resetConnectionState` doesn't reset `heartStreaming` — live HR stream dies
   after reconnect while the button still shows "Stop" (`WatchLink.swift:467-496`).
2. Watch speaker has no teardown on BLE disconnect or route loss; category
   left as `.playAndRecord` (`WatchSpeaker.swift`).
3. Notification packets are never sliced — long texts risk oversized frames
   (`HuaweiSession.swift:343`).

---

## 2. What already works **natively**, no HUA code needed

This is the corrected core finding. The iOS research's initial claim that
ANCS requires an MFi chip is **wrong**: Apple's Accessory Design Guidelines
state ANCS (and AMS) are plain BLE GATT services available to **any bonded
accessory** since iOS 7; MFi authentication is only for the iAP2 path
([source](https://developer.apple.com/accessories/Accessory-Design-Guidelines.pdf),
[AMS spec](https://developer.apple.com/library/archive/documentation/CoreBluetooth/Reference/AppleMediaService_Reference/Specification/Specification.html)).

| Feature | Mechanism | Confidence |
|---|---|---|
| **Notifications on watch** | The watch consumes **ANCS** itself over BLE (iOS can't let apps read notifications — and Huawei Health on iOS can't even enumerate apps, so notifications can't flow through Health). Requires the watch bonded at system level with notification sharing enabled | LIKELY — **top on-device test** |
| **Media control from watch Music card** | **AVRCP** over Bluetooth Classic ("BR + BLE") lands on the iPhone's current Now Playing app. Huawei's own article: the "Control phone music" toggle "is not required if you're using an iPhone" | LIKELY — on-device test |
| **Now-playing metadata on watch** | Possibly **AMS** (BLE GATT: track/artist/album/duration + play/pause/next/prev) consumed by the watch directly | UNKNOWN — test |
| **Bluetooth calls** | HFP: calls ring on the watch and answer/reject works at the profile level, independently of any companion app | VERIFIED (user's daily experience) |

Consequence: **pairing via HuaSideload instead of Huawei Health may already
deliver notifications and music control.** If ANCS breaks after HuaSideload
pairing, the fix is at the Bluetooth bonding level (Settings → Bluetooth →
watch → share notifications), not app code.

---

## 3. Apple Watch benchmark → feasibility map

| Apple Watch feature | Fit 4 + HUA verdict | Path |
|---|---|---|
| Notification mirroring | **Likely yes, natively** | ANCS bonding test (§2). HUA adds nothing except its own notifications |
| Notification **replies** (canned/typed) | **IMPOSSIBLE** | No API sends into another app's conversation silently. Huawei's own iOS table: quick replies "not supported". iOS 27 Shortcuts notification-trigger automations are the only crumb (payload UNKNOWN) |
| Calls on wrist | **Yes, natively** (HFP) | Already working |
| Now Playing remote screen | **Spotify: yes now** (sp service, WatchPlayer); **all apps: uncertain** | Private MediaRemote needs injected entitlements (`com.apple.mediaremote.*`); works iOS 17–18 per community evidence, UNKNOWN on iOS 26/27, **Signulous entitlement support UNKNOWN**. Spotify-only is guaranteed via its Web API |
| Native Music card with real titles | **Yes for Spotify** | Wire `ownsMusicScreen` + push 0x25/0x02 from `sp/state` (adaptive poll); forward 0x25/0x03 buttons to `sp` commands (play/pause/next/prev/volume ops already exist) |
| Siri / voice assistant | **IMPOSSIBLE** | No invocation API on any iOS; Fit 4 has no assistant on iOS anyway. (Watch mic → on-device SFSpeechRecognizer during the CallKit call is *possible* for custom voice commands — quality-constrained HFP 8–16 kHz) |
| Weather | **YES — implementable** | Gadgetbridge service **0x0F** port + free Open-Meteo fetch → the watch's **native weather app** works |
| Alarms | **YES — implementable** | Service **0x08** (5 event + 1 smart); read/write UI in HUA. AlarmKit (iOS 26+) entitlement availability for sideload: UNKNOWN |
| Calendar | **Likely yes** | EventKit read + P2P module `hw.unitedevice.calendarapp` — gated on expand bits 171/184 (UNKNOWN on 6.1.0.117 — dump them) |
| Find my phone | **YES — implementable** | Watch pings 0x0B → HUA plays a loud sound (audio background mode, public API) |
| Find watch | Partial | Watch rings itself natively; phone→watch ring via DataSync bit 79 (UNKNOWN) |
| Activity/Health into Apple Health | **YES — implementable, big win** | HealthKit entitlement (test Signulous) + extend parsing to sleep/stress/SpO2/workouts (Gadgetbridge parsers are the reference). Huawei Health iOS only syncs **weight + workouts** into HealthKit — HUA can beat that |
| Heart-rate zone/high-HR alerts on phone | Possible | Existing live RR stream + local notification (HUA's own) |
| Camera remote | **Partial** | Stock Camera shutter: IMPOSSIBLE. Own AVCaptureSession page in HUA (foreground-only) + watch button events (0x01/0x29): stills only. Viewfinder to watch: ~2.7 KB/s channel → no |
| Wallet/Apple Pay/NFC | **IMPOSSIBLE** | Closed; NFC is hardware-gated anyway |
| Auto-unlock / Handoff / Find My network | **IMPOSSIBLE** | Apple-private continuity |
| Focus mirroring | **IMPOSSIBLE** | `com.apple.developer.focus-status` needs Apple approval |
| Live Activities / Smart Stack | **IMPOSSIBLE** | No widget surface on HarmonyOS lite |
| Offline music to watch | **Yes already** | Music upload works; DRM tracks excluded (iOS limitation) |
| Ping iPhone / flash | Partial | Sound yes (public); flashlight impossible; flash via screen brightness hack (LIKELY possible: `UIScreen.brightness` max + white screen) |
| Home control | **YES — if HomeKit entitlement obtainable** | Standard capability; Signulous support UNKNOWN — test |
| Turn-by-turn on watch | Possible, niche | Own background location + `com.huawei.maps.app` P2P JSON every 3 s; battery cost significant |
| DND sync | Partial, inverted | Phone can **push** DND schedules to watch (0x0C) but can't **read** Focus → no mirroring |
| Watch speaker as audio output | **Done** (call-quality) | Existing CallKit trick; A2DP impossible (watch isn't a sink) |
| Watch-app ecosystem | **Unique to HUA** | Debug-profile app installs — something neither Apple nor Huawei Health iOS offers |

---

## 4. Hard walls (iOS 17–27, stock, Signulous, no jailbreak)

1. Read other apps' notifications (app-side) — IMPOSSIBLE. (Watch-side ANCS is the answer, and it needs no MFi.)
2. Read other apps' Now Playing metadata — private MediaRemote + injected entitlements; iOS 26/27 status UNKNOWN; Signulous support UNKNOWN.
3. Observe/answer cellular calls — IMPOSSIBLE (HFP handles the wrist experience natively).
4. Siri invocation — IMPOSSIBLE.
5. Silent messaging (SMS/iMessage/WhatsApp/Telegram) — IMPOSSIBLE from apps; Shortcuts automations only (iOS 27 notification trigger payload UNKNOWN).
6. Stock Camera shutter — IMPOSSIBLE.
7. Focus status entitlement, Apple Pay/NFC HCE, Find My certification, auto-unlock, Handoff — all closed.
8. TrollStore (arbitrary entitlements) capped at iOS 17.0 — not an option.

Transport walls (watch side): ≤1000 B frames, 1 in-flight, ~360 ms RTT,
watch-initiated short-lived requests only, page destroy-on-push lifecycle,
no watch network without Huawei Health, crown-monitor API needs firmware
API 24 (watch reports API 23 — LIKELY unavailable).

## 5. Unknowns that decide the roadmap (cheap on-device tests)

1. **ANCS test**: pair via HuaSideload → Settings → Bluetooth → watch → enable "Share System Notifications" → does the watch show iPhone notifications? (Decides the biggest feature. If yes: notifications are DONE natively.)
2. **AVRCP/AMS test**: play Spotify → Music card on watch → do buttons skip tracks? Does the card show titles?
3. **`HUASIDELOAD_DIAG=1` dump**: supported services/commands + expand-capability bits → decides weather (0x0F), alarms (0x08), calendar (171/184), canned replies (73/82), contacts (271), icons (77), pictures (256), find-device (79) availability on 6.1.0.117.
4. **Signulous entitlement matrix**: request a test IPA with HealthKit (+ later HomeKit, MediaRemote entitlements) → decides the Health and universal-Now-Playing tracks.
5. **MediaRemote on iOS 26/27** with injected entitlements (after #4).
6. **Watch-app background behaviour**: timers/listener with screen off (Huawei docs only guarantee foreground delivery, error 206).
7. **Profile expiry behaviour** (debug profile for installed apps expires 2026-12-30 — renew before testing anything).

## 6. Recommended order

- **P0 — verify foundations (zero/minimal code)**: run tests 1–5 above; fix the three bugs in §1; renew the watch profile (expires 2026-12-30).
- **P1 — native watch apps via Huawei protocol (highest Apple-Watch feel per line of code)**: weather push (0x0F + Open-Meteo); alarm sync (0x08); find-phone responder (0x0B + audio); native Music-card bridge for Spotify (`ownsMusicScreen` + 0x25/0x02 from `sp` + 0x25/0x03 → `sp` commands — all hooks already exist).
- **P2 — health into Apple Health**: HealthKit entitlement test; extend fitness parsing (sleep/workouts/stress/SpO2) using Gadgetbridge as the reference; write into HealthKit → Activity rings fill.
- **P3 — companion watch app platform**: build the planned phone→watch `evt` channel (designed, never built — PLAN:580) → push-driven cards (HUA's own notification relay, calendar preview, weather detail); HUA camera page with watch shutter.
- **P4 — uncertain bets**: MediaRemote universal Now Playing (if #4/#5 pass); HomeKit; AlarmKit; iOS 27 Shortcuts reply automations.
