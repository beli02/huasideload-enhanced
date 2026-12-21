# Decisions

Short, dated architectural/product decisions. The full reasoning lives in
[`PLATFORM_PLAN.md`](PLATFORM_PLAN.md); this file is the durable decision log.

## HuaSideload architecture rules

**D-039 (2026-12-18) — HuaSideload is the shared iPhone companion for
watch apps.** We build the companion layer that lets the Fit 4 use iPhone
capabilities. Design every new module and layer for reuse at its own boundary.

- Watch apps send capability requests and render the results. HuaSideload
  owns iPhone APIs, credentials, permissions, and capability availability.
- Register each capability once through the existing service registry and
  router. Use per-app grants for sensitive operations and keep transport,
  service policy, and platform implementation at their respective boundaries.
- Keep each iPhone capability reusable across watch apps. Give the service a
  small interface that can be tested independently of Bluetooth and watch UI.
- Treat iPhone media volume as its own capability (`mv`). Spotify Connect
  volume remains in Spotify. Local volume requires an explicit request and
  grant. The Fit 4 test reported a jump to maximum in both directions while
  HuaSideload's readback stayed at 60%. Keep experimental writes disabled
  until the replacement passes real-device verification. Crown control
  requires separate locked-iPhone validation.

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
## 2026-12-18 — HUA-MV-02 audio-session probe decision

- **D-040 — Acquire the shared audio session only for the single foreground probe.**
  `mv` checks that another Hua feature (watch speaker) is not using the session, then
  snapshots prior configuration, configures `.playback` + `.mixWithOthers`, activates,
  rereads starting output/level and rechecks foreground/deadline/cancellation before
  one direct `slider.value` assignment. It restores prior configuration and releases
  only the lease it acquired on every exit; no ducking, route overrides, silent loops,
  synthetic touches, or automatic retries.

- **D-041 — Detached one-view writer, one write per explicit tap.**
  `SystemMediaVolume` keeps one off-screen `MPVolumeView` on the main actor and does
  not require HuaSideload to be foregrounded or have a window. Each granted, deduped
  explicit tap gets exactly one direct `slider.value` assignment scheduled on the next
  main-queue turn after rechecking the slider, starting level, output identity,
  deadline and cancellation; a bounded verification readback happens while the
  exclusive audio-session lease is held, then the lease is released and prior
  configuration restored on every exit. This supersedes the foreground gate and
  one-attempt latch from D-040 while keeping `mv` default-off, per-app grants and
  router `cid` deduplication.

- **D-042 — Active-session volume is authoritative; post-restore read is diagnostic.**
  After a locked-phone session becomes inactive, `AVAudioSession.outputVolume` can
  report a stale 0 even after physical volume-up. `mv` therefore acquires and
  activates its audio-session lease, waits a main-queue turn, reads the starting
  level while active and computes the target from it; true 0/100 endpoints return
  `No change` without a write. The active-session readback verifies success and
  supplies the watch response while the lease is still held. A post-restore read
  may be stale again, so it is logged only as a diagnostic and never rejects a
  verified active write.

- **D-043 — Resolve level from MPVolumeView/system notification when outputVolume is stale.**
  On iOS 18+, `AVAudioSession.outputVolume` can stay stale after background/locked
  physical volume changes even after reactivation. `mv` resolves the level from the
  retained `MPVolumeView` slider and the system volume-change notification, using
  `outputVolume` only as fallback, and logs all sources for device diagnosis.
  WatchPlayer 1.0.16 exposes both `− iPhone` and `+ iPhone` buttons, each sending one
  explicit `mv/step` direction.

- **D-044 — Inline crown volume and right-swipe navigation.**
  WatchPlayer 1.0.17 adds an inline iPhone volume slider on Now Playing with
  crown focus, backed by a per-app `mv/set` absolute mutation using the same
  guard/write/readback/cleanup path as `mv/step`. Seek and volume sliders transfer
  crown focus when tapped. Subpages return on right-swipe; the main player exits
  the app on right-swipe. This replaces the need to open the Volume page for the
  normal local-volume flow.

## 2026-12-19 — HUA Phase 1 native Music card bridge

- **D-045 — Music card reuses the shared `sp` and `mv` services; volume uses `mv`.**
  `PlatformFeature` sets `ownsMusicScreen = true` and delegates
  `musicScreenOpened`/`musicButton` to `MusicBridge`, which calls the already
  registered `SpotifyService` and `MediaVolumeService` instances directly (no
  second auth stack, no router/permission bypass for watch apps). Transport
  buttons map to `sp` `play`/`pause`/`prev`/`next`; volume up/down and absolute
  volume map to `mv/step` and `mv/set`. `sp/vol` is never used for the card
  because local iPhone Spotify returns `NO_VOLUME`. Watch volume steps (0…15)
  convert to percent with rounding; the verified `mv` active-session readback is
  published directly rather than re-reading `mv/state` after restore.

- **D-046 — Card polling is open-scoped and uses `nx` plus a slow idle resync.**
  Opening the card runs `sp/enter` as a user action; subsequent polls use
  `sp/poll` with the snapshot's adaptive `nx` (clamped 1–120 s). When `nx = 0`
  (paused or nothing playing) the card keeps a 60 s resync while open;
  transient state failures retry in 15 s; auth/premium failures stop automatic
  polling. Exit (`0x25/0x03` with no button/volume), `connectionLost()` and
  `watchPaired()` cancel the poll task and invalidate queued work. Buttons are
  ignored while no card is open. Background freshness still needs physical
  verification.

## 2026-12-19 — HUA-P1.1 Music card hardening

- **D-047 — The native Music card honors the global service switches.**
  `PlatformFeature` passes a `ServiceRegistry.isEnabled` closure into
  `MusicBridge`. `sp` off leaves the card inactive and stops polling/transport;
  `mv` off ignores volume events and keeps the last snapshot volume. The card is
  authorized as the phone's own feature, not through watch-app per-app grants;
  WatchPlayer's router identity + grant path is unchanged.

- **D-048 — Music-card workers are generation- and token-scoped.**
  `MusicBridge` tags each drain with the card generation and a worker token. A
  late reply from a closed card may finish but cannot clear a reopened card's
  worker handle or start its queued commands early.

- **D-049 — Card and WatchPlayer have separate Spotify request lifecycles.**
  `ServiceContext.client` distinguishes `.watchApp` from `.musicCard`. Card
  requests never rotate `currentSessionID` or cancel a watch fetch. A watch
  session change cancels only stale single-client watch work; a card-origin or
  multi-waiter fetch is allowed to finish and is shared by both clients.

- **D-050 — Resume uses the exact Connect device and one transfer recovery.**
  `sp` snapshots expose the exact device id (`di`) and the card sends it as `d`.
  The service's existing `playWithRecovery` therefore runs for a still-listed,
  controllable paused device. Without an id the card resolves `sp/devices` once
  and retries. A missing or restricted remembered device fails cleanly rather
  than moving playback to another device, because card volume is always the
  iPhone `mv` route.

- **D-051 — Crown absolute-volume events coalesce.**
  The card keeps one `mv/set` in flight and replaces every pending absolute
  target with the newest one; intermediate crown values are not replayed.
  Pending volume is discarded on card exit/disconnect. Relative `mv/step`
  buttons remain discrete operations.

## 2026-12-19 — HUA Phase 0 reviewer fixes + capability dump

- **D-052 — Live HR reopens itself after a reconnect.**
  The BLE session and the watch's HR stream die together; on disconnect the
  link remembers the stream was on, clears the display, and after the next
  successful pairing re-sends the open command. Manually stopping HR clears
  the "resume on reconnect" intent, so the user's explicit choice wins.

- **D-053 — WatchSpeaker never dies on a dead route.**
  BLE loss and an audio `routeChange` (`.oldDeviceUnavailable`, last
  `.bluetoothHFP` output gone) both end an active ring/play call, release the
  `AudioSessionOwnership` reservation and deactivate the session. A session is
  never left "playing" against a watch that is no longer there.

- **D-054 — Long notifications are sliced like any large request.**
  `sendNotification` sends `sliced: true`; bodies over the BLE write limit
  travel as `sliceSize` frames and are reassembled by the watch, matching the
  HiChain/P2P paths. Covered by a reassembly test (`HuaweiProtocolSliceTests`).

- **D-055 — The capability dump is a first-class app action.**
  `probeCapabilities` is now reachable from the Log tab (button, enabled when
  paired) and reused by the Mac `HUASIDELOAD_DIAG` path. It reports supported
  services, per-service **queried / supported / untested** command lists for
  15 known services, unknown reported services, and extended-capability bits.
  The output lands in the English log, so the existing Copy/Share buttons
  export the whole report. This is the gate that decides whether Phase 2
  builds weather/alarms/Find Phone and later contacts/calendar/camera.

- **D-056 — Phase 2 ships as one batch: Find Phone, Weather, Alarms, Contacts, Calendar.**
  The capability dump confirmed every target (0x0B, 0x0F, 0x08, 0x03, and calendar P2P
  bits 171/184), so the five services are built together instead of one at a time. Each is
  a `WatchFeature` under a `PhoneServices` aggregate; raw protocol access for features goes
  through four narrow host methods (`sendCommand`, `requestCommand`, `sendP2PCommand`,
  `uploadFile`) rather than exposing the whole `HuaweiSession`.
- **D-057 — Weather uses a preset-city picker, not CoreLocation.** Open-Meteo is keyless and
  needs no location permission if the user picks the city; no usage description, no permission
  prompt, works with the screen locked. Coordinates are also sent as the coarse GPS/time
  packet so the watch's sun/moon display stays right.
- **D-058 — Alarms are app-owned, not a read of Apple's Clock.** iOS has no public API for the
  stock Clock app, so the app keeps its own ≤ 5-slot list (mirroring the watch's event-alarm
  slots), seeds a fresh install from the watch via 0x08/0x03, and pushes with 0x08/0x01. The
  smart alarm (0x08/0x02) is not written back.
- **D-059 — Calendar syncs over the native P2P module, not a companion watch app.** The watch's
  stock calendar answers `hw.unitedevice.calendarapp`; the phone pings it (`com.huawei.health`),
  offers sync (command 1/1) and uploads the JSON event file (type 7) when the watch asks. No
  new watch app or AGC profile needed.
- **D-060 — Find My Phone rings the phone itself under *.playback*.** `WatchSpeaker` is for
  phone audio *through* the watch; Find-device needs the phone's own speaker, so a separate
  `AVAudioEngine` tone player takes the `.playback` audio session and keeps looping in the
  background until stopped from the watch, the app, or a disconnect.

- **D-061 — Phone-service features are registered individually, not as one aggregate.**
  A single feature returning a `VStack` of sections made the Features tab's `List` treat them
  as one giant row, so one interactive control (a Picker) swallowed the others' taps. Each of
  the five services is now its own entry in `WatchFeatures.load()` and returns its own
  `Section` — the correct List structure.
- **D-062 — Weather auto-locates the phone rather than importing Apple Weather cities.**
  There is no public API for the cities saved in Apple's Weather app. The iPhone equivalent is
  device location: CoreLocation "When In Use" once, then Open-Meteo for the real coordinate,
  reverse-geocoded to the city name — matching the automatic import behavior of Contacts and
  Calendar. A preset-city menu remains as the no-permission fallback. WeatherKit (the exact
  Apple data source) is an entitlement-gated follow-up like HealthKit.

- **D-063 — Find-my-phone teardown is phone-driven and never trusts only the watch.**
  Field testing showed a stuck ring that the watch could not stop and that then blocked the
  next attempt. The phone now ends every ring (0x0B/0x02 StopRequest so the watch leaves its
  screen), treats any non-`0x01` value as stop, auto-stops after 60 s, and logs the exact
  inbound tags so the hardware stop path stays verifiable.

- **D-064 — Never answer a Find-device acknowledgement.** The watch answers our `0x0B/0x02`
  StopRequest with `0x0B/0x02 [7F=100000]`; build 16 treated that as a new stop and answered,
  creating an infinite 0.36 s ping-pong (confirmed in the field log). The stop request is sent
  only when a ring actually ends; inbound acks while silent are ignored. Also: the Fit 4's
  Find-device *end* signal is `0x0B/0x02`, kept as a stop trigger.

- **D-065 — Find-phone pre-activates the audio session for background wakes.** iOS declines a
  brand-new playback session started from a background BLE wake, so the ring made no sound when
  the app was backgrounded. `FindPhoneTone.prepare()` activates `.playback` at launch/pairing and
  holds it (stop no longer deactivates), making background rings audible. Force-quitting the app
  remains a hard iOS limit (no relaunch for manual kills).
- **D-066 — The Fit 4's weather is current-only.** The 0x0F/0x08 forecast frame is rejected with
  115001 and the capability table lists weather cmd 0x01 only, so the app stops sending forecast
  on this watch; current conditions drive the weather app.

- **D-067 — A silent find-phone ring must log its audio error, never pretend to ring.** The tone
  used to swallow every `setActive`/`engine` failure, so a ring that made no sound logged
  "ringing" and shipped as if working. Build 19 surfaces the exact session error to the Log tab
  and the feature now tells the truth (`🔇 Ring could not start: audio session busy`) when the
  tone is not audible, so the next field test proves the cause instead of re-guessing.

- **D-068 — Find-phone re-arms the shared audio session after any other audio.** The pre-activated
  session is deactivated by iOS the moment another player takes the hardware (build 19 field log:
  silent ring after Spotify / music-card traffic until a manual in-app ring re-armed it). The tone
  now observes interruption/route notifications, retries activation on a short ladder, and
  re-activates on `.ended` (the "any audio played once" case). Applies to the shared session:
  while the ring holds it, `WatchSpeaker.finish()` and the media-volume probe never call
  `setActive(false)` and instead ask the ring to re-arm (`FindPhoneAudioHold`). Accepted limit:
  no guaranteed audible ring while another app is actively playing from deep background (would
  need Option A, an always-on silent engine loop and its battery cost).

- **D-069 — Find Watch rings the watch over DataSync 0x37/0x01, not 0x0B.** Service 0x0B is
  watch→phone only; the reverse (phone→watch "find device") is a DataSync config command to the
  `hw.unitedevice.finddevice` module (id 900100002, action 2 start / 1 stop), gated on expand bits
  79 + 83 (both set on the Fit 4 / 6.1.0.117). The reply is matched by a new session waiter
  predicate because the watch floods unrelated unsolicited 0x37/0x01 frames; the ack's package
  tags come back swapped (the watch is then the source). A vibrating notification (0x02) is the
  fallback whenever the DataSync path is absent or fails, so the feature never silently does
  nothing. Build 21.

- **D-070 — The calendar file's first int32 is the sync flag, not the minor version.** Gadgetbridge's
  proven `HuaweiP2PCalendarService` sends `[int32 syncFlag][≤10-event chunks: int32 len + JSON
  {major, minor, scheduleList}]` with a cumulative per-chunk minor; a nonzero flag means an
  incremental sync the watch silently drops when it holds no base. Our old format put the minor
  counter there (always ≥ 1), so every upload was an "incremental" the watch discarded — upload
  succeeded, nothing rendered. Build 22 matches Gadgetbridge byte-exactly, honors the watch's
  `scheduleCount`/`days`, uses its empty-file vs 1/4 decision tree, defaults `calendar_id` to "0",
  acks P2P ping/data with 0xCF, and requires the ping reply (0xCA/0xCD) to prove the app is present.

- **D-071 — Apple Health write-back: per-minute deltas + start-date dedupe, no markers.** Steps,
  energy and distance are written as per-minute deltas (the day-totals command is deliberately not
  written — double counting); heart rate, resting heart rate and SpO2 as minute samples (SpO2 as a
  fraction). The writer queries each type's existing sample start dates in the window and skips
  overlaps, so re-syncs and reinstalls never double-write and no persisted markers can go stale.
  Auto-sync: 1 day after every health pull; enabling the feature backfills 7 days. Sleep (TruSleep)
  and workouts (0x17) wait for captured traffic from the target watch before being ported.

- **D-072 — The HealthKit gate is the embedded provisioning profile, not `isHealthDataAvailable()`.**
  `HKHealthStore.isHealthDataAvailable()` is true on any iPhone even when the app is signed without
  the `com.apple.developer.healthkit` entitlement, and touching authorization/saves in that state
  aborts the app with an uncatchable Objective-C exception (field crash, build 22). Build 23 parses
  `embedded.mobileprovision` for the entitlement and short-circuits before any HKHealthStore is
  constructed (`lazy` store + `featureAvailable` gate); a missing entitlement disables the feature
  with a named issue instead. HealthKit syncs pull day by day so one bad day never cancels a
  multi-day backfill.

- **D-073 — The HealthKit gate reads the code signature, not the provisioning profile (supersedes
  the profile-first wording of D-072).** A profile lists what CAN be granted; signing services may
  advertise HealthKit there while signing the binary without embedding the entitlement — the kernel
  enforces the signature, so build 23's profile probe still let the crash through once. Build 24
  parses the entitlements blob out of the executable's own code signature (Mach-O → LC_CODE_SIGNATURE
  → SuperBlob slot 5), which is the same source the kernel uses; unsigned/unparseable = not entitled.
  Also: calendar uploads wait for the session's upload slot (`waitForUploadIdle`) instead of racing
  pairing-time uploads, and auto health sync only runs in the foreground (consent sheet).

- **D-074 — Calendar ids in the upload JSON must be numeric.** Gadgetbridge sends Android
  CalendarContract ids (numbers) for `event_id`/`event_uuid`/`calendar_id`; EventKit identifiers
  are UUID strings, and the watch's calendar app parses those fields as numbers — one bad id makes
  it reject the whole scheduleList (upload succeeds, schedule renders empty). Build 25 hashes any
  identifier to a stable positive 31-bit FNV-1a value, keeps `<id>_<begin>` uuids, and fills
  account_name/account_type from the EventKit source. Numeric ids are stable across syncs so
  future update/delete operations remain addressable.

- **D-075 — Automatic HealthKit syncs require a verified write on this install.** A signing can
  carry an entitlement blob that the HealthKit daemon still refuses; the failure mode is an
  uncatchable exception, so correctness cannot rely on the probe alone. Automatic post-pull syncs
  therefore run only after a manual write has succeeded (`HuaSideload.healthkit.verified`); the
  first enable is an explicit action with a warning, and the UI names unsupported signings.

- **D-076 — Calendar event times are epoch milliseconds.** Gadgetbridge's JSON carries Android
  `Instances.BEGIN/END` values (millis) unchanged; seconds put every event in January 1970 and the
  watch renders an empty schedule even though the upload acks. Build 26 sends millis and also
  performs Gadgetbridge's empty-file reset when the watch reports a nonzero minor, so a schedule
  stored by an older build cannot make the watch ignore the corrected full sync.

- **D-077 — Weather pushes every field the watch's capability bits allow; the forecast frame is
  not sent.** The visible weather surface is the 0x0F/0x01 current frame: icon, wind (octant +
  Beaufort), high/low, location, temperature, unit, AQI/PM2.5, observation time, source, UV (expand
  bit 47) and humidity/wind-speed/feels-like (expand bit 192). Temperatures are signed bytes and
  icons come from the WMO mapper. 0x0F/0x08 (forecast) stays off — the watch does not advertise it
  and rejects it (115001).

- **D-078 — Watch→phone files use the 0x2C download protocol; screenshots are a P2P service on top.**
  The watch announces files with 0x2C/0x07 (filename/type/id/size/packages), the phone acks and
  downloads hash (0x02) → info (0x03) → blocks (0x04 requests, 0x05 data) → complete (0x06), then
  dispatches by source package. Ported from Gadgetbridge's HuaweiFileDownloadManager; every hop is
  logged because the Fit 4 does not advertise 0x2C (the same lesson as 0x37). Screenshots save to
  Photos (add-only) and the app's Documents/Screenshots folder.

- **D-079 — Heart-rate alerts are a pure evaluator plus local notifications.** Alert once per
  crossing, re-arm only after returning inside a 5 BPM band, 90 s cooldown, 25–250 BPM valid range.
  No recording, no upload; settings live in UserDefaults and the UI sits in the Live heart rate
  section.

- **D-080 — 0x25/0x02 music updates are fire-and-forget.** The watch never acknowledges the music
  info push (0x25/0x01 and 0x03 are not advertised either yet used by the watch); waiting produced
  a timeout and an error line on every update. Send-only matches Gadgetbridge's effective behavior.

**D-081 (2026-12-21) — The fork is named HuaSideload Enhanced and credits the original
author explicitly.** The repository was renamed `beli02/huawei-watch-sideload-ios` →
`beli02/huasideload-enhanced` (GitHub keeps a redirect from the old name) and its description
now names the upstream. Attribution follows AGPL-3.0 §5 and ordinary derivative-work practice:

- It stays a GitHub fork of `burak4arslan/huawei-watch-sideload-ios`; upstream history,
  authorship and copyright notices are not rewritten, and `upstream` stays configured.
- `NOTICE.md` states that this is a modified version, dates the modifications, lists them, and
  records the baseline commit (`1912ec2`).
- The README names Burak Arslan and links the original project above the fold, has a
  "What Enhanced adds" section (the derivative's own contribution), and Credits leads with the
  original author.
- The license stays AGPL-3.0 and no file is relicensed. The "Enhanced" name exists to keep the
  derivative distinguishable; the README says the project is not endorsed by the original author.
- The in-app display name stays `HuaSideload` for now: changing it would only relabel the binary,
  not the attribution, and it would cost a project regeneration plus a rebuild. Revisit together
  with the bundle ID if the app is ever distributed separately.

**D-082 (2026-12-22) — WatchPlayer has its own repository, cross-linked with HuaSideload Enhanced.**
`beli02/watchplayer` is the home of the watch app (its own README, AGPL `LICENSE`, vendored
`tools/build-watch-app.sh` + `check-watch-bin.py` so it builds standalone). The monorepo keeps its
copy under `watch-apps/watchplayer/` because the iPhone app bundles the signed app; history is shared
via `git subtree split --prefix=watch-apps/watchplayer`. Both READMEs say plainly that the watch app
and the iPhone app are useless apart: WatchPlayer draws the UI and sends commands, HuaSideload holds
the Spotify session, the protocol bridge, the signing pipeline and the installer. The README of the
iPhone app keeps Burak Arslan's text untouched and puts this fork's additions in one block directly
below his first paragraph; attribution lives there and in `NOTICE.md`.
