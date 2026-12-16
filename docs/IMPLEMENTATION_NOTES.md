# Implementation notes

Progress, baseline facts, commands and remaining work. Keep this current at the
end of every checkpoint; `PLATFORM_PLAN.md` is the plan, this file is what
actually happened.

## Status — 2026-12-16

- Plan revision 2 approved with corrections.
- **Checkpoint 1 (Phase 1A): baseline discovery and clean build — complete.**
- Next: **Checkpoint 2 (Phase 1B)** — companion platform, permissions,
  protocol safety, `EchoService`, unit tests. Do not start until prompted.
- No watch-side work and no Spotify work has started.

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