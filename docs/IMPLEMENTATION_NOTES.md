# Implementation notes

Progress, baseline facts, commands and remaining work. Keep this current at the
end of every checkpoint; `PLATFORM_PLAN.md` is the plan, this file is what
actually happened.

## Status — 2026-12-16

- Plan revision 2 approved with corrections.
- **Checkpoint 1 (Phase 1A): baseline discovery and clean build — complete.**
- **Checkpoint 2 (Phase 1B): companion platform — complete** (see below).
- **Checkpoint 3 (Phase 1C): Signulous-compatible unsigned IPA — complete**
  (artifact delivered; user installation is Phase 2/C4).
- **Checkpoint 4 (Phase 2): physical iPhone deployment — PASSED on device**
  (see below; user-verified on iPhone + Huawei Watch Fit 4).
- **Checkpoint 5 (Phase 3A): physical watch communication test — PASSED on
  device** (see below; user-verified on Huawei Watch Fit 4 + iPhone).
- Next: **Checkpoint 6** — reliability/concurrency hardening of the iPhone
  platform and watch SDK, automated failure-scenario tests, watch bin rebuild.
- Then **Checkpoint 7 (C6)** — verified app identity, per-app permissions,
  service isolation and multi-app routing (physical multi-app test deferred
  until a second useful watch app exists).
- No Spotify work has started.

## Checkpoint 1 — discovery and baseline

### Repository

- Local fork checkout: `/Users/kserdi/Documents/HuaweiWatchSideloading/huawei-watch-sideload-ios`
- `origin`: `git@github.com:beli02/huawei-watch-sideload-ios.git`
- `upstream`: `git@github.com:Burak4Arslan/huawei-watch-sideload-ios.git`
- Branch: `platform`
- Base commit: `1912ec2a214d0985302c9600698b5af0108450df`
  (`README: credit all contributors and thank testers`)

### Existing iPhone app / signing discovery

Recorded before building, as required by §7.1 of the plan:

| Item | Finding |
|---|---|
| Device inspected | Dimitar's iPhone (iPhone 17, paired, iOS device; `xcrun devicectl`) |
| Installed bundle ID | **`com.example.huasideload`** |
| Installed version | **`1.5.3`**, build **`14`** (matches upstream project version and the existing IPA) |
| Existing IPA found | `~/Library/Mobile Documents/com~apple~CloudDocs/Downloads/HuaSideload-1.5.3.ipa` |
| Existing IPA signing | **Unsigned**: no `_CodeSignature`, no `embedded.mobileprovision`, `codesign` reports “code object is not signed at all” |
| Installed app signing | Installed through the user's **Signulous** workflow; Signulous certificate/team is outside the repo and was not inspectable via `devicectl`. Do not assume a particular team or entitlement set; verify the signed installed app in Phase 2. |
| Existing IPA Info.plist | `CFBundleIdentifier=com.example.huasideload`, `1.5.3 (14)`, `UIBackgroundModes=[bluetooth-central, audio, voip]`, `NSBluetoothAlwaysUsageDescription` present, no custom URL scheme yet |
| Pairing / imported apps | Present as the user's live app state, but exact contents are not readable through `devicectl`; verify preservation after the Phase 2 over-install. Do not delete the app. |

`Config/local.env` was created locally (ignored by git) with:

```
HUASIDELOAD_TEAM_ID=
HUASIDELOAD_BUNDLE_ID=com.example.huasideload
```

The empty development team is intentional for an unsigned archive; Signulous
supplies the signing identity at install time. Do not commit `Config/local.env`.

### Toolchain

- Xcode 27.2 (build 27B52), iPhoneOS 27.2 SDK
- Swift 6.4.2 / Xcode toolchain
- XcodeGen 2.46.0 at `/opt/homebrew/bin/xcodegen`
- DevEco Studio / HarmonyOS command-line tools and the WatchPlayer signing
  material exist for Phase 3; none were used or modified in Checkpoint 1.

### Baseline verification (upstream, unchanged)

Run from the `platform` branch at commit `1912ec2` before any platform code:

```bash
swift test
./generate.sh
xcodebuild -project HuaSideload.xcodeproj -scheme HuaSideload \
  -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -archivePath build/HuaSideload-baseline.xcarchive archive \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
```

Results:

- `swift test`: **90 tests, 0 failures** (parser, pairing setup, watch faces,
  credential store, HiChain Lite, localization).
- `xcodegen generate`: succeeded; bundle ID printed as
  `com.example.huasideload`.
- `xcodebuild archive`: **ARCHIVE SUCCEEDED**.
  - Note: Xcode logged “Supported platforms for the buildables in the current
    scheme is empty” and a missing placeholder OS version, but the archive
    completed. No action needed for an unsigned build.
- Packaged unsigned IPA: `build/HuaSideload-1.5.3-baseline-unsigned.ipa`
  - Size: approximately 2.3 MB
  - SHA-256:
    `6f7bc310684af697bccc4fda63866911c77c1da0a0452a35af02d229d9a209bd`
  - Layout: `Payload/HuaSideload.app/...`
  - `codesign`: not signed at all
  - No embedded provisioning profile or `_CodeSignature`
  - `Info.plist`: `CFBundleIdentifier=com.example.huasideload`,
    `CFBundleShortVersionString=1.5.3`, `CFBundleVersion=14`,
    `UIBackgroundModes=[bluetooth-central, audio, voip]`.
  - Built app copy used for inspection:
    `build/ipa-baseline/Payload/HuaSideload.app`

`build/` is ignored by git, so the IPA and archive are local artifacts, not
committed blobs. Keep them until Phase 2 sign-off as the rollback path. The
user's original iCloud IPA remains untouched.

### Files touched in Checkpoint 1

- `docs/PLATFORM_PLAN.md` — copied from the approved revised plan.
- `docs/DECISIONS.md` — new decision log.
- `docs/IMPLEMENTATION_NOTES.md` — this file.
- `Config/local.env` — local only, ignored, not committed.

**Upstream app source/build files modified: none.** The generated
`HuaSideload.xcodeproj`, `HuaSideload/Info.plist`, `build/` and local config are
ignored outputs.

### Rollback

1. Current working app and its unsigned IPA remain untouched.
2. Unsigned baseline IPA from this clean upstream build is retained at the path
   above with its checksum.
3. If a future platform IPA regresses, upload the baseline IPA to Signulous,
   sign and install over the same bundle ID. Record whether pairing and
   imported apps survive; do not delete the app first.
4. Watch apps are not involved in this checkpoint.

### Remaining tasks / carry-forward

- **C2:** implement the modular platform, verified identity/permission gate,
  coordinated deadlines, bounded queues, dedupe/stale protection, UTF-8 size
  enforcement, `EchoService`, settings UI and all Phase 1 unit tests. No core BLE
  rewrite; document any shared-file exception.
- **C3:** package and validate the platform unsigned IPA; deliver Signulous
  upload/sign/install instructions.
- **C4/Phase 2:** install over the existing app; verify pairing, imported apps,
  existing features and background behavior; fix regressions.
- **C5/C6/Phase 3:** watch test and verified identity; use the existing
  WatchPlayer project/profile. Profile currently valid to 2026-12-30 10:26 UTC.
- **C7/C8/Phase 4:** verify current Spotify API/account eligibility before
  coding; adaptive polling and measurement.
- **C9/Phase 5:** expansion docs and final consistency pass.

### Test log

| Date | Checkpoint | Check | Result |
|---|---|---|---|
| 2026-12-16 | C1 | `swift test` (upstream baseline) | Pass — 90 tests, 0 failures |
| 2026-12-16 | C1 | XcodeGen project generation | Pass — `com.example.huasideload` |
| 2026-12-16 | C1 | Unsigned Release archive | Pass — ARCHIVE SUCCEEDED |
| 2026-12-16 | C1 | IPA packaging/plist/signing inspection | Pass — unsigned, expected bundle ID/background modes, no profile |
| 2026-12-16 | C1 | Existing app discovery on iPhone | Pass — `com.example.huasideload` 1.5.3 (14) |

## Checkpoint 2 — companion platform and EchoService

### What was added

All architecture code is additive; the existing BLE, pairing, encryption, file
upload, notifications, health, music, speaker, installation and UI layout code
was not rewritten.

| File | Role |
|---|---|
| `HuaSideload/Platform/PlatformTypes.swift` | `ServiceAccess`, `ServiceErrorCode`, `ServicePayload`, `ServiceRequest`, `ServiceContext`, `CompanionService`, `CompanionServiceHost`, monotonic millisecond `PlatformClock` / `ServiceDeadline`. Pure Foundation. |
| `HuaSideload/Platform/PlatformIdentity.swift` | `VerifiedAppIdentity` (`package` + `certificateFingerprint`), `AppIdentityStatus`, injectable `AppIdentityVerifier`, and the Phase 1 `InstalledAppIdentityVerifier` that reports every package as unverified/unknown (fail closed). |
| `HuaSideload/Platform/PermissionStore.swift` | Persistent per-app grants keyed by `package|certificateFingerprint|service`; default deny for `perApp`; open services always allowed; revoke-all per identity. |
| `HuaSideload/Platform/ServiceRegistry.swift` | Registered services, persisted global enable/disable, status listing, connection-lost fan-out. |
| `HuaSideload/Platform/ProtocolCodec.swift` | Sorted compact JSON encoding, exact UTF-8 byte checks at 1000, response/error envelopes, `too_big` fallback, UTF-8 scalar-safe truncation, ID/deadline validation helpers. |
| `HuaSideload/Platform/ServiceRouter.swift` | Envelope validation, access control, session retirement/stale rejection, connection epoch cancellation, bounded inbox (8), single-flight reads, command superseding reads, per-identity `(package, fingerprint, service, cid)` dedupe with completed/in-flight/unknown states, deadline watchdog with task cancellation, late-response suppression, bounded outbound send. |
| `HuaSideload/Platform/AdaptivePollPolicy.swift` | Pure `nx` policy: paused/quota → 0; playing 10 s → 15 s → 22.5 s → 30 s cap; track-end clamp; reset on user/track change; transient 5/10/20/60 s backoff; Retry-After clamp. No phone timer. |
| `HuaSideload/Platform/PlatformFeature.swift` | One `WatchFeature` plugged in through the existing `@objc(HuaSideloadPrivateFeatures)` `WatchFeatureProvider` hook; owns registry/router, forwards logs and bounded platform sends, provides settings section. |
| `HuaSideload/Platform/PlatformSettingsView.swift` | Additive section inside the existing Features list using existing Section/Toggle style: service enable/status and per-app permissions (explicitly shows that no app is verified yet; sensitive services stay blocked). |
| `HuaSideload/Services/Echo/EchoService.swift` | Open diagnostic service (`ping`, `fail`, `slow` ≤ 3000 ms, `batch`) used for protocol tests; no network/tokens/files. |
| `Tests/HuaSideloadParsingTests/PlatformTests.swift` | 34 router/permission/protocol/deadline/queue/dedupe tests. |
| `Tests/HuaSideloadParsingTests/AdaptivePollPolicyTests.swift` | 7 pure adaptive-policy tests. |

### Shared upstream files touched (kept minimal)

- `Package.swift` — added the new pure Swift files to the parser/test target.
- `HuaSideload/WatchAppBridge.swift` — two additive platform-only changes:
  1. Inbound messages that carry `"svc"` are rejected when raw P2P bytes exceed
     1000; legacy feature messages keep their previous behaviour.
  2. New `sendPlatformData(_:timeout:)` sends an already-serialized, size-checked
     platform response directly with the remaining request budget as the P2P
     wait; private `deliver` gained a defaulted `timeout: Double = 5` so legacy
     callers are unchanged. Platform responses are serialized by the router;
     this path intentionally does not sit behind the legacy `send` queue. The
     legacy queue/batch behaviour is unchanged. Recorded as a trade-off: if a
     legacy feature is mid-send, a platform response may interleave on P2P (each
     JSON frame is independent and P2P sequence numbers are managed by
     `HuaweiSession`).
- All other additions are new files under `HuaSideload/Platform/` and
  `HuaSideload/Services/Echo/`. No changes to `WatchLink.swift`, `WatchFeature.swift`,
  `HelloFeature.swift`, `HuaweiSession.swift`, `ContentView.swift`, `project.yml`,
  or existing feature files.

### Behaviour and invariants implemented

- **Extension point:** `WatchFeatures.load()` still returns `HelloFeature` first;
  `PlatformFeature` is appended via the existing runtime class lookup. Legacy
  `{"t":"hello"}` has no `svc` and is left untouched (tested).
- **Fail-closed identity:** package names are routing metadata only. In Phase 1
  the installed-app verifier returns `.unverified`/`.unknown` for every package,
  so a per-app service returns `unverified` even if someone manually created a
  grant. Unit tests use a synthetic verified identity to exercise the positive
  path. The real device-verified identity source is the Phase 3 task.
- **Permissions:** default deny; grants bind to the certificate fingerprint;
  a changed certificate is a different identity; revoking clears all services
  for that identity; open Echo needs no grant.
- **UTF-8 size:** the final request/response is encoded with sorted compact JSON
  and checked with `Data.count` (the encoded UTF-8 bytes), not character count.
  A 1000-byte request is accepted, 1001-byte and multibyte-over-limit requests
  are rejected as `too_big`; oversized service results are replaced by a small
  `too_big` error. Inbound raw platform bytes are also checked in the bridge.
  Trade-off: the router's dictionary re-encoding fallback cannot see extra raw
  whitespace that a hand-crafted sender added before parsing; the bridge check
  covers real P2P traffic.
- **Deadlines:** every request gets `deadline = monotonic now + min(dl, 7000)`;
  `dl <= 0` returns `timeout`; the watchdog cancels the service task; no
  response is sent after the phone deadline. `slow`/cancellation tests use
  cooperative `Task.sleep`; a non-cooperative service is still cut off from the
  caller at the deadline (its detached task may finish later but cannot send).
- **Sessions/reconnect:** a new `sid` retires the previous one, cancels its
  tasks and rejects delayed old requests as `stale`; `connectionLost()` bumps
  the epoch, cancels tasks, clears page/session/read state, and refuses old-epoch
  results. Manual grants, service enable flags and completed-command dedupe
  records survive reconnect.
- **Commands:** mutating ops require `cid`; commands are serialized and a
  conflicting command returns `busy`; duplicate same `cid` returns the cached
  completed result, joins an in-flight command in the same session, or returns
  `busy` for unknown/other-epoch outcomes; timed-out/cancelled mutations are
  recorded as `unknown` and never re-executed. Completed dedupe is bounded
  (TTL 10 min, max 128 records, pruned on command traffic).
- **Reads:** identical concurrent reads join a single-flight task; a command
  supersedes and cancels in-flight reads; superseded reads send nothing.
- **Inbox:** capacity 8 concurrent requests per package; the ninth returns
  `busy` without dispatch.
- **Settings UI:** one extra section appears under the existing Features list;
  existing screens/tabs/appearance are otherwise unchanged.

### Validation

- `swift test`: **131 tests, 0 failures** — 90 pre-existing upstream tests plus
  34 new `PlatformTests` and 7 `AdaptivePollPolicyTests`.
- Regenerated Xcode project with `./generate.sh`; app Release archive for
  `generic/platform=iOS` with signing disabled: **ARCHIVE SUCCEEDED** (only the
  pre-existing `WatchLink.swift:1263` capture warning plus the AppIntents
  metadata-skipped notice).
- No phone or watch was modified in Checkpoint 2; physical verification remains
  Phase 2/3.

### Open items

- Real device identity verification (fingerprint TLVs / authenticated source)
  is not wired yet; sensitive services remain unavailable by design until C6.
- Platform outbound path bypasses legacy send queue (see trade-off above).
- C3 packages the IPA and validates Info.plist/signing/layout; C4 installs it
  over the existing app and checks preservation.

## Checkpoint 3 — Signulous-compatible unsigned platform IPA

### Build and packaging

```bash
./generate.sh
xcodebuild -project HuaSideload.xcodeproj -scheme HuaSideload \
  -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -archivePath build/HuaSideload-platform.xcarchive archive \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
# copy build/HuaSideload-platform.xcarchive/Products/Applications/HuaSideload.app
# into build/ipa-platform/Payload/HuaSideload.app and zip Payload/ as the IPA
```

- Archive: `build/HuaSideload-platform.xcarchive` — **ARCHIVE SUCCEEDED**
  (only the pre-existing `WatchLink.swift:1263` warning and the AppIntents
  metadata-skipped notice).
- Generated project includes all new platform files; XcodeGen still reports
  bundle ID `com.example.huasideload`.
- Delivered IPA:
  `build/HuaSideload-1.5.3-platform-unsigned.ipa` (~2.4 MB)
- SHA-256:
  `91a53a16eedfa29c422db14d5b3663b7562757d1d25639333122921affdd5a1c`
- Baseline rollback IPA remains unchanged:
  `build/HuaSideload-1.5.3-baseline-unsigned.ipa`
  (`6f7bc310684af697bccc4fda63866911c77c1da0a0452a35af02d229d9a209bd`).
- Installation instructions: [`INSTALL_PLATFORM_IPA.md`](INSTALL_PLATFORM_IPA.md).

### IPA validation (on Mac)

| Check | Result |
|---|---|
| Zip layout | `Payload/HuaSideload.app` with exactly 10 entries (app binary, Info.plist, PkgInfo, assets, icons, two bundled `.hwt` faces) |
| Bundle ID | `com.example.huasideload` — matches installed app and `Config/local.env` |
| Version | `CFBundleShortVersionString 1.5.3`, `CFBundleVersion 14` — matches installed app / upstream |
| Background modes | `UIBackgroundModes = [bluetooth-central, audio, voip]` preserved |
| Usage string | `NSBluetoothAlwaysUsageDescription` present |
| URL schemes | `CFBundleURLTypes` absent — correct: no URL scheme is added until Spotify/Phase 4 |
| Minimum OS | 17.0, arm64 iPhone only |
| Signing | `codesign`: “code object is not signed at all”; no `embedded.mobileprovision`, `_CodeSignature`, `SC_Info` |
| Secrets/config | No `.env`, `.p12`, `.p7b`, `.cer`, `.csr`, password/secret/provisioning files; binary strings contain none of `HUASIDELOAD_TEAM_ID`, `HUASIDELOAD_BUNDLE_ID`, `SpotifyClientID`, `client_secret`, keystore password or `Config/local` |
| Extension hook present | Built binary contains Objective-C class metadata `HuaSideloadPrivateFeatures` plus `PlatformFeature` / `Echo (diagnostics)` strings; `otool -ov` shows the class |
| Tests | `swift test`: **131 tests, 0 failures** (re-run after final archive generation) |

### Delivery / hand-off

- Artifact path and SHA-256 delivered to the user with
  [`INSTALL_PLATFORM_IPA.md`](INSTALL_PLATFORM_IPA.md); user performs Signulous
  upload/sign/install in C4/Phase 2.
- Do **not** uninstall the existing app or reset the watch; install over the
  same bundle ID to preserve pairing and imported apps. If Signulous refuses the
  same version, capture the error and stop (possible build-number bump in C4).
- Rollback: upload the baseline IPA to Signulous and install over the same
  bundle ID; record pairing/import/UI state afterward.
- Post-Signulous signature, entitlements, URL scheme (Phase 4) and physical
  behavior remain Phase 2/4 work.

### Phase 1 status

All three Phase 1 checkpoints (C1 baseline, C2 platform, C3 IPA) are complete.
Stop here as instructed: **no `companion.js`, no watch app changes, no Spotify
integration** have started.

## Checkpoint 4 — physical iPhone deployment (PASSED)

Date: 2026-12-16. User-verified on the physical iPhone (`Dimitar's iPhone`,
iPhone 17) + Huawei Watch Fit 4; test report supplied by the user.

- **Install:** the unsigned Phase 1 platform IPA was signed via Signulous and
  installed **over the existing HuaSideload** (`com.example.huasideload` 1.5.3
  build 14) without deleting the app. Installation succeeded.
- **Force-close / reopen:** force-closing and reopening HuaSideload results in
  instant reconnection.
- **Background Bluetooth:** Bluetooth remains connected while the app is
  backgrounded.
- **Notifications:** continue working.
- **Health data:** previous health data is preserved.
- **Companion UI:** **Companion services** and **App permissions** sections are
  visible in the Features tab.
- **Echo diagnostics:** **Echo (diagnostics)** is enabled.

Result: **C4 passed.** No deployment regressions were reported. The original
working app data/health data survived the over-install and the additive
platform section did not redesign the existing screens. Physical watch
communication was not part of C4 and had not yet been tested at this point.
Rollback baseline remains available at
`build/HuaSideload-1.5.3-baseline-unsigned.ipa`.

### C4 test log

| Date | Checkpoint | Check | Result |
|---|---|---|---|
| 2026-12-16 | C4 | Signulous unsigned platform IPA over-install on physical iPhone | Pass — installed over existing app |
| 2026-12-16 | C4 | Force-close + reopen → instant reconnection | Pass |
| 2026-12-16 | C4 | Bluetooth stays connected while backgrounded | Pass |
| 2026-12-16 | C4 | Notifications continue | Pass |
| 2026-12-16 | C4 | Previous health data preserved | Pass |
| 2026-12-16 | C4 | Companion services + App permissions sections visible; Echo enabled | Pass |

## Checkpoint 5 — watch communication test (artifact signed; physical test pending)

Started 2026-12-16. Watch project: `/Users/kserdi/Documents/HuaweiWatchSideloading`
(separate from this iPhone repo, not in git), Lite Wearable JS FA, package
`com.vesstra.watchplayer`.

Implemented (on the existing Hello World WatchPlayer):

- `entry/src/main/js/default/common/bridge.js` — verified upstream
  HuaSideload watch bridge (runtime `requireModule('@system.wearengine')`,
  splash-first startup) with `PHONE_PACKAGE = com.example.huasideload` and the
  phone fingerprint baked in.
- `entry/src/main/js/default/common/companion.js` — C5 SDK: `sid`, request
  ids, one coordinated budget (`dl = budget - 1000`), one in-flight request,
  command supersedes read, exact UTF-8 1000-byte guard, `sid`/`id` response
  correlation, `pollAfter(nx, cb)` adaptive helper, `onShow`/`onHide`/`end`
  cleanup.
- `pages/index/index` — splash page; `pages/main/main` — diagnostic UI
  (link/sid/rtt/reply/bytes/err + Ping, Slow 2s, Batch, Fail, Big, Clear).
- `entry/src/main/config.json` — converted to the legacy Lite Wearable FA
  schema (ability `default`, API compatible/target 6, version `1.0.2` /
  `1000002`, pages `pages/index/index` + `pages/main/main`); icons regenerated
  as 114×114 `icon.png` and 41×41 `icon_small.png`.
- `scripts/build.sh` — uses the verified upstream legacy-Lite builder
  (`../huawei-watch-sideload-ios/tools/build-watch-app.sh`) with the installed
  OpenHarmony SDK (API 24) and bundled Node, then calls `scripts/sign.sh`;
  outputs `build/out/unsigned.bin` and signed `WatchPlayer.bin`.
- `scripts/sign.sh` — signs with `hap-sign-tool sign-app -inForm bin` using the
  existing p12/profile and `signing/watchplayer.cer`, then validates with
  `tools/check-watch-bin.py`.
- `docs/WATCH_COMMUNICATION_TEST.md` — C5 build/sign/install/test matrix.

**Signing resolved.** The user downloaded the AGC debug certificate
(`~/Downloads/WatchPlayerDebugCert.cer`, PEM with 3 certs delivered
root→intermediate→leaf) and the matching profile. Chain verified with openssl:
leaf `CN=Dimitar Blagoevski(2106760257865873409)\\,Development` (valid
2026-12-16 10:36:33 → 2026-12-30 10:26:33 UTC) → `Huawei CBG Developer Relations
CA G2 DRE` → `Huawei CBG Root CA G2`. p12 public key matches the leaf
(SHA-256 `34914fd3…b0785`); downloaded profile SHA-256 equals the repo profile.
Saved `signing/watchplayer.cer` in leaf→intermediate→root order. `sign-app`
succeeds and embeds the profile/signature block. `hap-sign-tool verify-app
-inForm bin` fails in this tool version with `elf magic verify failed` even on
the valid signed bin; `check-watch-bin.py` validates the artifact instead.

**Installer layout resolved.** Hvigor 6.1 output was rejected by
`check-watch-bin.py` for this install path: it emits `/assets/js/MainAbility`
plus only `*.png.bin` and no `icon.bin`/`icon_small.bin`. Source was converted
to the legacy Lite layout (`js/default`, legacy config, 114/41 icons); the
upstream legacy builder produces `/assets/js/default/...`, `icon.bin`,
`icon_small.bin`, etc.

**Profile UDID corrected and bin re-signed.** The first profile contained the
watch's *debug* UDID (`5D1754C3BB1574FC9C4F5ED4AC239AF3CD49D981B94D4C93FCFD761C27912019`,
backed up as `signing/WatchPlayerProfileDebug.wrong-udid.bak`), which is wrong
for the installer. The user registered the **Developer UDID**
`8C1E3912A8DD627667C5600ED4E70F9026935C47603FBD3C2D33EBC27BB54E5E` in AGC and
downloaded a reissued profile (`WatchPlayerProfileDebug-2.p7b`, SHA-256
`9fc3b98797f5ee4fad4aeb652a715e196a29a6623af234d70a615ff20fe9f545`), now
installed as `signing/WatchPlayerProfileDebug.p7b`. Verification:
`hap-sign-tool verify-profile` → `verifiedPassed=true`; profile bundle
`com.vesstra.watchplayer`, debug, validity 2026-12-16 10:36:33 → 2026-12-30
10:26:33 UTC, only device ID is the developer UDID above; leaf certificate is
identical to before; existing p12/cert were reused. `scripts/sign.sh` now runs
`verify-profile` before signing and prints the authorized device UDID(s).
**1.0.1 launched on the physical Fit 4 but the diagnostic UI was blank**
(only blue background and the title rendered; no status rows/buttons).
Root cause: the HML/CSS used layout features not supported by Lite Wearable
(`width/height: 100%`, percentage button widths, containers/text without
explicit pixel dimensions, `padding`/`margin` shorthands, `flex-wrap`,
`justify-content: space-between`), so child blocks collapsed to zero size. The
page was rewritten in 1.0.2 to the verified upstream sample shape: fixed
466×466 canvas, explicit pixel width/height on every `div`/`text`, fixed
two-column rows with a spacer, only verified CSS properties, static classes,
and no pseudo-classes. UI is isolated from communication: all rows and six
buttons are static, default binding values are ASCII, and `companion` init/
actions are wrapped in `try/catch` with an always-visible `init` row plus an
`err` line displaying failures on screen. No iPhone companion change, no
signing change.

Latest signed artifact (1.0.2): `WatchPlayer.bin` (157,307 bytes, SHA-256
`cf6ab1bcb4dfafc3432239a9fb09bf80ddd4bd1329ec39aeeb430d0a55bbbd78`);
`check-watch-bin.py` → **RESULT: OK**, bundle `com.vesstra.watchplayer`,
version `1.0.2` / `1000002`; embedded profile contains only the developer UDID
above. Physical install/UI/communication test is still pending; this is the
artifact to test.

No iPhone-side or repo source change was needed for C5; the installed C4 IPA
already contains the platform/Echo.

### Checkpoint 5 physical result — PASSED (2026-12-16)

User-verified on the physical **Huawei Watch Fit 4** and paired **iPhone** with
the C4 HuaSideload platform IPA and signed WatchPlayer 1.0.2 bin
(`cf6ab1bc…`):

- WatchPlayer 1.0.2 installed and launched; corrected UI renders properly.
- `init=companion ok`, `link=linked`.
- Ping → `hello watch`; Batch → `n=5`; Fail → `net`; Big → `too_big`;
  Clear clears RTT/reply.
- Slow 2s → timeout as designed.
- Communication with HuaSideload backgrounded and the iPhone locked works.
- Measured round-trip latency with the iPhone locked: **360 ms**.

This is a **physical device result only** for the listed checks. It is recorded
separately from automated tests and from unverified hardware scenarios
(Bluetooth off/on recovery, force-quit recovery, repeated page lifecycle,
two-app physical routing, real incoming fingerprint TLV population, long-run
heap stability). The core one-in-flight architecture is physically validated;
C6 multi-app physical testing remains deferred until a second useful watch app
exists.

### C5 test log

| Date | Checkpoint | Check | Result |
|---|---|---|---|
| 2026-12-16 | C5 | WatchPlayer 1.0.2 install/launch + corrected UI on Fit 4 | Pass (physical) |
| 2026-12-16 | C5 | Init companion ok; link linked | Pass (physical) |
| 2026-12-16 | C5 | Ping `hello watch`; Batch `n=5`; Fail `net`; Big `too_big`; Clear | Pass (physical) |
| 2026-12-16 | C5 | Slow 2s timeout | Pass (physical) |
| 2026-12-16 | C5 | Backgrounded HuaSideload + locked iPhone communication | Pass (physical) |
| 2026-12-16 | C5 | Locked-iPhone round-trip latency | Pass (physical) — 360 ms |
| — | C5 | Bluetooth off/on recovery, force-quit recovery, 20x lifecycle, multi-app physical, fingerprint TLVs on device, heap stress | Unverified on hardware |
