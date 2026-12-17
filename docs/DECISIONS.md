# Decisions

Short, dated architectural/product decisions. The full reasoning lives in
[`PLATFORM_PLAN.md`](PLATFORM_PLAN.md); this file is the durable decision log.

## 2026-12-16 — C1 baseline decisions

- **D-001 — Fork under the user's account, keep upstream remote.**
  Fork: `beli02/huawei-watch-sideload-ios`; `origin` is the fork, `upstream` is
  `Burak4Arslan/huawei-watch-sideload-ios`. Work branch: `platform`, started from
  upstream `main` commit `1912ec2a214d0985302c9600698b5af0108450df`.

- **D-002 — Keep the existing installed iPhone bundle ID.**
  The installed app on the paired iPhone is `com.example.huasideload` version
  `1.5.3` build `14`. We use the same bundle ID (`Config/local.env`, ignored by
  git) instead of inventing a new one. This is the best chance to preserve
  pairing Keychain items, UserDefaults and imported watch apps when installing
  over the existing app, and it avoids changing the phone address that future
  watch apps send to.

- **D-003 — Baseline before platform code.**
  Build and archive the untouched upstream commit first, package it as an
  unsigned baseline IPA, and retain it as the rollback artifact. Do not delete
  the user's existing app or current working IPA. Platform work starts only
  after this baseline is recorded.

- **D-004 — No source changes for C1.**
  Checkpoint 1 adds documentation and a local ignored config only. No upstream
  app file, project setting or signing file is modified. The generated Xcode
  project and build outputs stay ignored.

- **D-005 — Documentation is part of the artifact.**
  `docs/PLATFORM_PLAN.md`, this decision log and `docs/IMPLEMENTATION_NOTES.md`
  are committed so checkpoint context survives DCP compression and is available
  to future sessions.

## 2026-12-16 — C2 platform decisions

- **D-006 — Phase 1 identity verification fails closed.**
  `InstalledAppIdentityVerifier` knows installed packages but never treats that
  as proof of the sender: every package is `.unverified` or `.unknown`, so all
  `perApp` services return `unverified` until the device-verified identity source
  is implemented and validated in Phase 3 (C6). Tests use an injected verifier
  with synthetic verified identities. A package name alone never grants access.

- **D-007 — Grants bind to package + certificate fingerprint, default deny.**
  `PermissionStore` keys grants by `package|certificateFingerprint|service` in
  UserDefaults. A changed certificate is a different identity; revoke-all clears
  every service for that identity. Only Echo diagnostics is `open`; every real
  service must declare `perApp`.

- **D-008 — One monotonic millisecond clock abstraction.**
  `PlatformClock` (live `DispatchTime` uptime + cancellable sleep) and
  `ServiceDeadline` keep deadlines testable without sleeps where possible. The
  router clamps `dl` to 7000 ms, cancels the service task at the deadline, and
  suppresses any response after it. Tests use short live sleeps only for real
  in-flight timeout/cancellation behaviour.

- **D-009 — Platform sends are additive and bounded in `WatchAppBridge`.**
  The existing legacy `send`/`sendBatch` queue and default 5 s P2P waits are
  untouched. Platform responses use a new `sendPlatformData(_:timeout:)` path
  with the remaining budget; inbound platform messages with `svc` are rejected
  at >1000 raw bytes before parsing. This is the only shared messaging-file
  change in C2 and is documented in `IMPLEMENTATION_NOTES.md`; platform
  responses may interleave with an in-flight legacy P2P send because each JSON
  frame is independent and P2P sequence correlation is handled by HuaweiSession.

- **D-010 — Adaptive poll policy is pure and owned by the phone response, not a timer.**
  `AdaptivePollPolicy.nextDelayMillis` is implemented and tested in C2 for
  reuse by Phase 4. The phone holds no polling timer; the watch schedules the
  next request from `nx`. Paused/quota yield 0; playing backs off 10→15→22.5→30 s
  with track-end clamping; transient failures back off 5/10/20/60 s.

- **D-011 — Router dedupe is scoped by verified identity and service.**
  Key is `(verified package, certificate fingerprint, service, cid)` with a
  10-minute TTL and 128-entry bound. Completed commands return the cached result;
  in-flight duplicates join only in the same session/epoch; conflicting or
  unknown outcomes return `busy`; mutations are never auto-retried.

## 2026-12-16 — C3 IPA delivery decisions

- **D-012 — Keep the upstream version/build for the Phase 1 platform IPA.**
  The delivered IPA keeps bundle ID `com.example.huasideload` and version
  `1.5.3` build `14`, identical to the installed app and upstream, so Signulous
  can install it over the existing app and retain container data/pairing where
  signing permits. If Signulous/iOS refuses a same-version over-install in
  Phase 2, the fix is a minimal build-number bump and rebuild, not deleting the
  app. Release archive uses signing disabled and is packaged as
  `Payload/HuaSideload.app` without any profile or secret.

- **D-013 — First installable artifact is the unsigned platform IPA; no watch work yet.**
  Phase 1 ends with `build/HuaSideload-1.5.3-platform-unsigned.ipa`
  (SHA-256 `91a53a16eedfa29c422db14d5b3663b7562757d1d25639333122921affdd5a1c`),
  validated Info.plist/background modes/no URL scheme/no secrets. The baseline
  rollback IPA and the user's original IPA remain untouched. Physical install
  verification belongs to C4/Phase 2; `companion.js` and watch changes stay out
  of scope until Phase 3.

## 2026-12-16 — C4 physical deployment decision

- **D-014 — Over-install accepted on device; proceed to Phase 3.**
  The user verified on the physical iPhone + Huawei Watch Fit 4 that the
  Signulous-signed Phase 1 IPA installed over the existing app; force-close and
  reopen reconnects instantly, Bluetooth stays connected in the background,
  notifications and prior health data are preserved, and the Companion
  services/App permissions sections show Echo enabled. C4 is passed. Phase 3
  now starts with the existing `com.vesstra.watchplayer` project and signing
  material; no second disposable watch app will be created for testing
  (deferred per user scope adjustment).

## 2026-12-16 — C5 scope and signing decision

- **D-015 — Reuse WatchPlayer for C5; physical multi-app verification deferred.**
  Per the user's C5/C6 scope adjustment, the existing
  `com.vesstra.watchplayer` Lite Wearable project is the only physical watch
  app for Phase 3A/3B. A second disposable app will **not** be created;
  multi-app routing/permission tests will be automated in C6 and physical
  multi-app verification deferred until the first useful second watch app
  (after Spotify). C5's installable artifact remains a signed
  `WatchPlayer.bin`.
- **D-016 — Signing needs the AGC debug certificate chain (resolved).**
  The local `p12` + signed profile are sufficient for the tool, except
  `hap-sign-tool` insists the `-appCertFile` be a 3-cert chain whose
  intermediate (`Huawei CBG Developer Relations CA G2 DRE`) is not published on
  the public CBG PKI portal and is not present locally. The user downloaded
  `WatchPlayerDebugCert.cer` from AGC; the chain was verified and saved as
  `signing/watchplayer.cer` (leaf→intermediate→root). The chain must not be
  replaced with a self-signed or OpenHarmony certificate.

## 2026-12-16 — C5 signing and legacy Lite build

- **D-017 — AGC certificate chain verified; signing unblocked.**
  `signing/watchplayer.cer` contains the AGC debug chain; p12 public key matches
  the leaf; existing p12/profile are reused unchanged. `hap-sign-tool sign-app`
  succeeds. `hap-sign-tool verify-app -inForm bin` has a tool bug for `.bin`
  (`elf magic verify failed`); use `tools/check-watch-bin.py` plus profile/
  signature-block inspection for validation instead.
- **D-018 — Use upstream legacy-Lite builder for the installable `.bin`.**
  Hvigor 6.1 emits the newer `/assets/js/MainAbility` + `*.png.bin` layout and
  192/128 icons; `check-watch-bin.py` flags that as not installable for the
  legacy bin path. WatchPlayer source now uses `js/default`, a legacy
  `config.json` schema, and 114×114/41×41 icons. `scripts/build.sh` invokes the
  verified upstream `tools/build-watch-app.sh` with the installed SDK/Node and
  then `scripts/sign.sh`; the signed `WatchPlayer.bin` checks OK. Physical
  install/testing remains pending; C5 is not passed until it runs on the watch.
- **D-019 — Use the watch Developer UDID in the provisioning profile, not the debug UDID.**
  The first reissued profile authorized the watch's debug UDID (`5D1754…`),
  which would fail installation with 103 at 10%. The user registered the
  Developer UDID `8C1E3912A8DD627667C5600ED4E70F9026935C47603FBD3C2D33EBC27BB54E5E`
  in AGC and downloaded a new profile; `verify-profile` confirms it is signed
  and authorizes only that UDID. The bin was re-signed with the existing
  certificate/private key; `scripts/sign.sh` now pre-verifies the profile and
  prints its authorized device IDs. The old profile is kept only as a local
  `.wrong-udid.bak` and must not be used for builds.

## 2026-12-16 — C5 watch UI fix (1.0.2)

- **D-020 — Lite Wearable UI must use the verified fixed-pixel component/layout subset.**
  1.0.1 installed/launched on the Fit 4 but rendered only the background and
  title: percentage sizes, containers without explicit dimensions,
  `padding`/`margin` shorthands, `flex-wrap`, `space-between` and other
  non-sample CSS caused the rows/buttons to collapse. 1.0.2 uses a fixed 466×466
  canvas with explicit pixel width/height on every div/text, static classes,
  spacer-separated fixed two-column button rows, and only CSS properties seen in
  the verified upstream samples. UI is static and renders before/independently
  of companion state; all companion calls are wrapped in `try/catch` and
  `init`/`err` rows display failures. Watch-only change; no iPhone companion,
  certificate, p12 or profile changes. Signed 1.0.2 bin validated (`RESULT: OK`,
  SHA-256 `cf6ab1bc…`); physical verification pending.

## 2026-12-16 — C5 physical validation and hardening scope

- **D-021 — Core communication architecture physically validated; proceed to
  hardening and C6.**
  The user verified WatchPlayer 1.0.2 on the physical Huawei Watch Fit 4 +
  iPhone: install/launch and corrected UI, init `companion ok`, link `linked`,
  Ping `hello watch`, Batch `n=5`, Fail `net`, Big `too_big`, Clear, Slow 2s
  timeout, and communication with HuaSideload backgrounded/locked iPhone
  (measured RTT 360 ms). Physical results are kept separate from automated tests
  and unverified hardware scenarios. Next: harden reliability/concurrency on
  both sides with automated failure-scenario tests, then complete C6 identity,
  permissions, service isolation and multi-app routing. Physical multi-app
  testing remains deferred until a second useful watch app exists; Spotify does
  not start yet.

## 2026-12-16 — reliability hardening and C6 decisions

- **D-022 — Bounded concurrency and recovery without transport rewrite.**
  Keep one in-flight Wear Engine P2P request per watch page/session and keep the
  existing BLE/session/upload/install stack. The watch SDK adds a bounded
  prioritized queue (max 4 total; commands preempt/skip reads; poll lowest),
  cancellation, one 250 ms retry on failed sends (same `cid`, new wire id),
  hide/show session rotation, link status listeners and capped bridge-start
  retries. The phone router keeps the 8-request per-package inbox but caps each
  service at 4 so slow services cannot starve others, aborts waiters immediately
  on disconnect/supersede, cancels deadline timers on completion, keeps 32
  retired sids and deterministic bounded dedupe. `WatchLink` reconnects with
  bounded exponential backoff (500 ms → ×2 → 30 s cap), a 12 s connect watchdog
  and foreground retry. Platform outbound sends are serialized per package
  (bounded 8) with remaining-deadline checks. Backoff policy is pure and
  unit-tested; retries never loop at full speed.
- **D-023 — C6 verifies app identity from P2P source fingerprint TLV 0x05,
  failing closed; destination fingerprint is diagnostic only.**
  Expected fingerprints come from installed `.bin` profiles
  (`package + "_" + developerKey`). Per-app services require an exact
  source-fingerprint match for the sending package plus an explicit grant keyed
  by the certificate fingerprint; missing/mismatched fingerprints stay
  `.unverified` and unknown packages `.unknown`. Destination-fingerprint
  mismatch is logged but does not drop the frame, preserving open Echo and
  existing feature routing if the device omits or formats the metadata
  differently. Grants are reconciled on catalog/service changes (removed apps,
  changed certificates and removed services lose stale grants). Settings lists
  verified apps with toggles and unverified/unknown apps without toggles.
  Physical multi-app/fingerprint validation remains deferred per D-015; C6 is
  complete in code, automated tests and physical validation (new unsigned IPA
  `f89f7be0…`).

## 2026-12-16 — C6 physical validation and C7/C8 start

- **D-024 — C6 physically validated; proceed to Spotify integration while
  keeping remaining hardware scenarios explicitly unverified.**
  The updated signed C6 HuaSideload IPA and WatchPlayer 1.0.3 installed on the
  physical iPhone + Huawei Watch Fit 4; communication works with the iPhone
  unlocked and locked; Features → App permissions displays
  `com.vesstra.watchplayer` with Verified certificate. Unverified hardware
  scenarios remain listed separately in `IMPLEMENTATION_NOTES.md` and
  `WATCH_COMMUNICATION_TEST.md`: real incoming fingerprint TLV `0x05`
  population/format on the Fit 4, two-app physical routing/independent grants
  (deferred), Bluetooth off/on reconnect, force-quit recovery, 20× lifecycle/heap
  stability, iOS background wake/network timing, and physical Spotify polling
  battery/usage. C7/C8 Spotify implementation proceeds with API facts
  re-verified 2026-12-16 (Personal tier, owner Premium + up to 5 users,
  Authorization Code + PKCE, custom-scheme redirect exact match, 1 h access
  tokens, 6-month refresh tokens, playback-control endpoints, `/me/library`,
  `/playlists/{id}/items`, `product` removed from `/me`, 429 quota vs rate
  limit).

## 2026-12-16 — C7 Spotify auth/service decisions

- **D-025 — Spotify Web API with Authorization Code + PKCE and Keychain-only
  tokens.** No client secret or App Remote framework; public Client ID from
  `Config/local.env` via Info.plist (`SpotifyClientID`), redirect
  `huasideload-spotify://callback` registered exactly in Dashboard/Info.plist;
  access tokens in a dedicated Keychain service (`AfterFirstUnlockThisDeviceOnly`,
  no UserDefaults fallback); refresh tokens rotated and authorizedAt preserved
  with a 170-day reauth warning; single-flight refresh with per-waiter deadline
  and connection-loss cancellation. Tokens never sent to the watch/logged.
- **D-026 — Spotify service is a normal `.perApp` companion service.** It is
  registered alongside Echo in `ServiceRegistry`; verified identity + explicit
  per-app grant + global enable all apply. `enter`/`poll`/`state` use one
  coordinated deadline and a shared single-flight fetch (no multi-second stale
  cache on entry); stale snapshot only as fallback on network/5xx/rate with
  `nx` backoff; 401 refreshes once and retries once in the same budget;
  commands never auto-retry; `like` uses `/me/library` and
  `/me/library/contains` (Dec 2026 endpoint shape); playlist item browsing
  uses `/playlists/{id}/items` and treats editorial/404 browsing failure
  separately from `playpl` playback. `SpotifyPollTracker` reuses the pure
  `AdaptivePollPolicy`; no phone polling timer. WatchPlayer 1.0.4 source/build
  scripts/tests are included in Git under `watch-apps/watchplayer` with
  signing materials kept local.

## 2026-12-16 — C8 controls, playlists and measurement decisions

- **D-027 — C8 playlist browsing follows December 2026 Personal-tier behavior
  and separates browsing availability from playback.** `pls` lists accessible
  user playlists (no ownership filter); `pli` uses
  `/playlists/{id}/items` (current `item` plus deprecated `track`) with
  UTF-8-safe 8-item pages and stable offsets (placeholders for unavailable
  entries); editorial/404 item responses show “Playlist unavailable” while
  `playpl` remains available because Spotify playback of the context URI is
  independent. Mutating controls all require `cid` and rely on router
  serialization/dedupe; no mutation is auto-retried; post-command state fetch
  failures return a stale snapshot marked stale with `nx=0` rather than
  failing a succeeded command.
- **D-028 — Measurement counters are bounded and redacted; physical battery/
  quota sessions remain pending.** Settings shows state fetch split by
  enter/poll/state, commands, stale fallbacks, list/device/error counts and
  refresh count. Automated 30-minute playing simulation yields 78 adaptive
  polls vs 600 fixed-3s polls (~7.7× reduction), with 0 polls while
  paused/idle/hidden. The physical handoff requires the explicit grant-off
  denial → grant-on locked-iPhone read check and 30-minute device sessions;
  these remain listed as pending/unverified until observed on hardware.

## 2026-12-16 — WatchPlayer 1.0.5 layout/device decisions

- **D-029 — Fit 4 screens use a fixed 408×480 portrait viewport with 376px safe
  content and explicit pixel sizes.** Now Playing, Devices, Playlists and
  Playlist pages all use 408×480 CSS (no 466×466, no percentages), large
  transport buttons inside 16px edges, single-line UTF-8-safe truncation for
  long titles. A Node layout test enforces the viewport/safe edges for every
  page stylesheet.
- **D-030 — Device selection is explicit and distinct from Bluetooth
  disconnection.** When Spotify reports no active playback, the watch fetches
  `devices` once on entry/manual refresh; restricted devices are excluded;
  selecting a controllable device stores its id and all player commands carry
  optional validated `d` as Spotify `device_id` (Resume via `play` with no body,
  playlists via `playpl` offset). The idle panel shows “Open Spotify on a
  device” + Refresh when no device is available; Bluetooth/phone offline stays
  “Disconnected / Open HuaSideload on iPhone”. Browsing stays available while
  idle. Paused tracks show **Resume**.

## 2026-12-16 — WatchPlayer 1.0.6 Library decisions

- **D-031 — One Library hub on Now Playing; library pages fetch on demand.**
  Liked Songs (`GET /me/tracks`), Saved Albums (`GET /me/albums`), existing
  Playlists and Devices are reachable from a single Library button. New read
  ops `liked`/`albs`/`albi` reuse `user-library-read`, the existing paged
  `it/mr/off` encoder (≤1000-byte frames), authorized-request deadline/refresh
  semantics and per-app permission gate. Tap liked song -> `play` track URI
  with optional selected `device_id`; Saved Albums -> album tracks page; Play
  album / tap track -> `play` with `spotify:album:<id>` context + optional
  `off` position + optional `device_id`. Command dedupe/serialization,
  adaptive polling and browsing-while-idle remain unchanged; 1.0.5 artifacts
  are kept separately from 1.0.6.

## 2026-12-16 — WatchPlayer 1.0.7 hardware fixes

- **D-032 — Persist selection across Lite pages via `@system.storage`, not
  module state.** Each page has its own JS module runtime, so selection is
  stored as a small JSON string (`wpSel`) and loaded in onShow. Device picker
  carries pending play intent (`pendingOp`/`pendingArgs`) and executes it with
  `device_id`; standalone selection returns to a visible **Selected: iPhone** +
  Resume next action; idle transition revalidates the target once. Empty device
  list, Spotify command rejection and phone timeout have distinct UI states.
  Track lists use 4×64px tappable two-line rows and backend pages of 4;
  Now Playing header/footer inset to 360px content / 14px top margin.

## 2026-12-16 — Idle iPhone playback recovery decision

- **D-033 — Recover `NO_ACTIVE_DEVICE` once by transferring playback to the
  already-selected iPhone, then replay the exact selection.** A watch-selected
  play/playpl that fails with `NO_ACTIVE_DEVICE` first logs diagnostics, then
  re-fetches devices on the same request deadline. Only if the selected device
  is still listed and not restricted does the service call Transfer Playback
  once (`PUT /me/player`, `device_ids`, `play:false`), wait for `is_active`,
  and resend the original command once with the same `device_id`. No retry is
  added to other commands; router `cid` dedupe and one-in-flight mutation
  semantics stay unchanged. Every stop point has a stable log token.

## 2026-12-17 — WatchPlayer 1.0.9 UI decisions

- **D-034 — Four 72px rows, explicit parent Back, and a separate crown-volume
  view.** Every secondary list uses 376×72px full-width rows (four maximum),
  title/artist lines for tracks, and a 96×44 Back control to the real parent;
  list offsets persist in the selection file. Devices page Auto and each device
  on its own row, four per page. Now Playing replaces the thin progress bar
  with a wide debounced seek slider and pauses interpolation while dragging.
  Volume is its own crown-focus page (`rotation({focus:true/false})`) using the
  existing `vol` command and snapshot `supports_volume`/`volume_percent`;
  unsupported or rejected volume is reported, never assumed. Touch size and
  crown behavior remain unverified until the Fit 4 hardware test.

## 2026-12-17 — 1.0.10 seek/volume correction

- **D-035 — Use a 0–100 percentage slider and let Spotify decide volume.**
  Binding the Lite slider `max` to track milliseconds produced an unusable
  one-direction/end-stop gesture; the watch now uses a literal 0–100 range and
  converts the percentage to milliseconds for one debounced `seek`.
  `supports_volume=false` with a known `volume_percent` is not treated as proof
  that volume is unavailable: the watch offers the volume view and the phone
  allows one `vol` call, with `novol` still reported as the authoritative
  limitation.

## 2026-12-17 — WP-1.0.11 volume decisions

- **D-036 — Latch Spotify `VOLUME_CONTROL_DISALLOW` per Connect device.**
  The 403 maps to `novol`; phone and watch remember the rejected device so
  refresh/reopen does not resend `vol`. Capability/display/write target come
  from `volstate` for the same device. Other devices remain eligible.
- **D-037 — iPhone media volume is a separate opt-in service.** `mv` is
  default-off, uses only the hidden `MPVolumeView` set/readback technique from
  the pinned MIT plugin revision, and never activates/changes the audio
  session or route. It is reachable only by explicit watch debug buttons;
  Spotify rejection never invokes it. If readback does not change, the step
  fails.

## 2026-12-18 — WP-1.0.11 follow-up decision

- **D-038 — Volume state is single-device and phone-owned.** Spotify volume
  capability, write and readback all resolve one Connect device by id; the
  active playback snapshot is never substituted for another device. The phone
  latches `VOLUME_CONTROL_DISALLOW` per device across page reopen and clears it
  on auth reset; the watch has no persistent volume block. Refresh cancels
  pending debounced input and ignores stale replies.
