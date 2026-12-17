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
- **Checkpoint 6: reliability/concurrency hardening — complete** (iPhone
  platform + watch SDK; automated failure-scenario tests; WatchPlayer 1.0.3
  rebuilt/signed; see below).
- **Checkpoint 7 (C6): verified identity, per-app permissions, service
  isolation and multi-app routing — complete in code and automated tests;
  physical validation PASSED on device** (updated signed HuaSideload IPA +
  WatchPlayer 1.0.3 installed; communication works unlocked and locked;
  App permissions shows `com.vesstra.watchplayer` Verified certificate;
  see below). Physical multi-app routing remains deferred until a second
  useful watch app exists.
- **Checkpoint 8 (C7): Spotify authentication, secure tokens/refresh,
  SpotifyService in registry/permissions, adaptive read-only snapshots and
  WatchPlayer remote — complete in code and automated tests; pending Spotify
  developer registration/account authorization/physical deployment** (see
  below).
- **Checkpoint 9 (C8): controls, playlist browsing/playback, duplicate
  protection and measurement — complete in code, automated tests and
  documentation; physical Spotify deployment pending user registration/
  authorization** (see below).
- **Checkpoint 10: idle-iPhone playback recovery — complete in code and
  automated tests; test IPA built; physical hardware result pending** (see
  below).
- **Checkpoint 11: WatchPlayer UI pass — complete in code and automated
  tests; signed 1.0.10 watch binary and updated IPA built; Fit 4
  touch/crown/seek verification pending** (see below).
- **Checkpoint 12 (WP-1.0.11): Spotify volume latch and opt-in native iPhone
  media-volume probe — complete in code and automated tests; hardware gate
  pending** (see below).

## Checkpoint 8 (C7) — Spotify authentication, adaptive service and watch player

Date: 2026-12-16. API requirements re-verified against Spotify's December 2026
Personal-tier documentation before coding (sources at the end of this section).

### Verified Spotify facts (2026-12-16)

- **Tiers/eligibility:** new apps are **Personal** (formerly Development Mode).
  App owner needs an active **Spotify Premium** subscription; Personal apps can
  serve the owner and up to **5** other users added in User Management (shared
  developer-account quota). Business tier is for registered businesses/KYB.
- **Auth:** Authorization Code + **PKCE S256**, no client secret. Custom mobile
  scheme redirect is allowed and must match the Dashboard exactly:
  `huasideload-spotify://callback`. Access tokens last **1 hour**; **refresh
  tokens expire after 180 days from original authorization** and refreshing does
  not extend that. Refresh with PKCE sends `grant_type=refresh_token`,
  `refresh_token`, `client_id` (no secret, no Basic header). Rotate the stored
  refresh token when returned. `invalid_grant` -> clear tokens + re-authorize;
  `invalid_client` -> configuration error, keep tokens; 429/5xx/network ->
  keep tokens.
- **Playback restrictions:** player commands require Premium and an **active
  Spotify Connect device** (404 `NO_ACTIVE_DEVICE`); 403 can mean Premium or
  restricted device; honor `actions.disallows` and `device.is_restricted`.
  `/me` no longer returns `product`, so Premium is detected from command
  errors, not profile.
- **Endpoints used:** `GET /me/player` (with
  `additional_types=episode`), `/me/player/devices`, `PUT /me/player/play`
  (optional body `uris` / `context_uri` / `offset`), `PUT /me/player/pause`,
  `POST /me/player/next|previous`, `PUT /me/player/seek|volume|shuffle|repeat`,
  `PUT`/`DELETE /me/library?uris=...`, `GET /me/library/contains?uris=...`,
  `GET /me/playlists`, `GET /playlists/{id}/items` (December 2026 correction:
  accessible user-owned playlists expose items without ownership/collaboration,
  subject to visibility/auth; Spotify-owned editorial playlists return 404).
- **Quota/rate limits:** both return HTTP 429 + `Retry-After`; body
  `reason:"QUOTA_EXCEEDED"` is quota (stop automatic polling/retries until user
  action/later), otherwise rate limit.
- **Scopes requested:** `user-read-playback-state`,
  `user-modify-playback-state`, `user-read-currently-playing`,
  `playlist-read-private`, `playlist-read-collaborative`, `user-library-read`,
  `user-library-modify`.
- **Account/scopes not verified live:** no real account authorization or
  physical device test has run yet (requires the user's Client ID and Premium
  sign-in).

### iPhone implementation

| File | Role |
|---|---|
| `Services/Spotify/SpotifyConfig.swift` | Public Client ID from Info.plist (`SpotifyClientID`), fixed redirect `huasideload-spotify://callback`, scopes, authorize URL builder, strict Spotify URI/playlist ID validation. No secret. |
| `Services/Spotify/SpotifyModels.swift` | Typed Spotify errors -> protocol `ServiceErrorCode` mapping, shared deadline budget, cancellation/deadline-aware `spotifyAwait` race helper, token/response models, playback state + compact snapshot mapper (UTF-8 byte truncation), disallow/restricted bitmask, `SpotifyPollTracker` using the existing pure `AdaptivePollPolicy`, and UTF-8 byte-safe page encoders capped at 880 data bytes so the final frame stays ≤1000 bytes. |
| `Services/Spotify/SpotifyTokenStore.swift` | Dedicated Keychain backend (`HuaSideloadSpotify` service, `AfterFirstUnlockThisDeviceOnly`, device-only) with injectable backend for tests; no UserDefaults fallback. |
| `Services/Spotify/SpotifyAuthManager.swift` | PKCE S256 verifier/challenge/state, `ASWebAuthenticationSession` boundary, state-checked callback handling, code exchange (8 s foreground budget), token expiry with 60 s margin, 170-day reauth warning, single-flight refresh shared by waiters with per-waiter deadline (timed-out waiter does not cancel another waiter; all waiters gone/connection loss cancels), refresh-token rotation, `authorizedAt` preservation, invalid_grant/invalid_client/network handling, bounded refresh counter. |
| `Services/Spotify/SpotifyAPIClient.swift` | Explicit `SpotifyHTTPTransport` boundary + ephemeral URLSession transport whose request timeout is the remaining deadline; OAuth token form requests; API request builder; maps 401/403/404/429/5xx and token errors; parses `Retry-After`; all endpoints used above. |
| `Services/Spotify/SpotifyService.swift` | `CompanionService` (`id:"sp"`, `.perApp`, `mutatingOps`); single-flight state fetch (`enter`/`poll`/`state`) with no multi-second stale cache on entry; 401 refresh-once/retry-once within the same deadline; stale snapshot fallback on network/5xx/rate with adaptive `nx` backoff; quota/auth/reauth/premium/no-device/novol error mapping; optional liked lookup with bounded per-session cache; commands (`play`, `pause`, `next`, `prev`, `seek`, `vol`, `shuffle`, `repeat`, `like`, `playpl`) with post-command fresh snapshot or stale fallback when the follow-up read fails, never reporting a succeeded mutation as failed; paged `pls`/`pli`/`devices`; `auth` op returns only `in`/`reauth`; connection-loss/new-session cache clearing; redacted logs and bounded usage counters. No tokens ever sent to the watch or logged. |
| `Services/Spotify/SpotifyWebAuthSession.swift` | App-only live `ASWebAuthenticationSession` wrapper + presentation anchor. |
| `Services/Spotify/SpotifySettingsView.swift` | Existing-style Spotify section in Features: configuration hint, status, reauth warning, error text, Sign in/Cancel/Sign out, usage/refresh counters. No tokens shown. |

### Integration and configuration

- `PlatformFeature` now constructs the Spotify config/token store/auth
  manager/service and registers `[EchoService(), SpotifyService]` in the
  existing `ServiceRegistry`/`ServiceRouter`; per-app verified identity + grant
  gate is unchanged (Spotify is `.perApp`, default deny). Auth changes notify
  the registry so settings status refreshes.
- `PlatformSettingsView` renders `SpotifySettingsView` and keeps the existing
  Companion services/App permissions sections.
- `project.yml`: adds `SpotifyClientID: ${SPOTIFY_CLIENT_ID}` (public, from
  local config) and `CFBundleURLTypes` scheme `huasideload-spotify`;
  `UIBackgroundModes` unchanged. `generate.sh` exports `SPOTIFY_CLIENT_ID`
  (default empty); `Config/local.env.example` documents it and the exact
  redirect URI. `Config/local.env` remains local/ignored.
- `Package.swift`: adds the new pure Spotify files to the macOS test target.
- **Shared upstream files touched:** `Platform/PlatformFeature.swift`,
  `Platform/PlatformSettingsView.swift`, `Platform/ServiceRegistry.swift`
  (additive `notifyChanged()`), `project.yml`, `generate.sh`, `Package.swift`,
  `.gitignore`. Core BLE/pairing/session/bridge/Hello/ContentView unchanged.
- **WatchPlayer 1.0.4 source is included in Git** at
  `watch-apps/watchplayer/` with build/sign scripts (local signing materials
  stay outside Git via `WATCHPLAYER_SIGNING_DIR`) and `tests/watch/run.mjs`.
  C7 commit snapshot contains the player page; C8 adds playlist pages.

### WatchPlayer player UI (C7)

- New `common/spotifyView.js` pure ES5 view logic: snapshot→view mapping,
  disallow/restricted flags, loading/disconnected/unauthorized/denied/premium/
  no-active-device/nothing-playing/ad/error states, local progress
  interpolation and page-label helpers.
- New `pages/player` fixed 466×466 Lite layout (explicit pixel sizes, only
  proven CSS properties): link/refresh top bar, artwork placeholder, title/
  artist/device, progress bar + elapsed/duration/status, Prev / Play-Pause /
  Next, Like, state panels with Retry. `onShow` opens a fresh page session and
  immediately sends `sp/enter`; polls only from phone `nx` while visible and
  idle; local 1 s progress interpolation with no network; commands use
  `companion.command` with per-intent `cid` and 8 s budget; rapid taps blocked
  while busy; auth/denied/premium/node-device/timeout/api states handled;
  `onHide`/`onDestroy` clear timers/session. Version bumped to `1.0.4`
  (`1000004`).
- `common/bridge.js`, `common/companion.js` reused unchanged (verified C5/C6
  libraries); `pages/index` now routes to `pages/player` after the splash.

### Automated validation

- `swift test`: **177 tests, 0 failures** (156 existing + **21** new Spotify
  tests in `Tests/HuaSideloadParsingTests/SpotifyTests.swift`). Coverage:
  authorize URL/scopes/URI validation; PKCE RFC vector/charset; token store
  round-trip/corrupt/no fallback; sign-in success/bad state/cancel/denied/
  invalid_client/missing config; proactive refresh rotation/authorizedAt/
  invalid_grant/invalid_client/network/missing tokens/reauth-soon; single-flight
  refresh with short-waiter timeout and connection-loss cancellation; snapshot
  mapper/disallow/restricted/episode/ad/no-device/UTF-8 truncation/wire size;
  adaptive poll policy + 30-minute simulation (far below fixed 3 s polling);
  UTF-8 page encoders ≤1000-byte frames; API error mapping (429 quota vs rate,
  403 premium, 404 nodevice vs playlist 404, 5xx, token errors) and request
  query/body/header/timeout construction; service reads fresh snapshot/liked
  cache/stale interpolation and backoff/quota/rate/timeout/noop; 401
  refresh-once/retry-once and second-401 reauth; commands request shapes/args/
  no-volume/post-fetch stale ok/no mutation retry; playlist/device/editorial
  404 separation; single-flight concurrent reads; auth op/session reset/
  counters/sign-out; router+registry permission fail-closed/denied/grant/
  disabled/mutating cid requirement/duplicate cid replay without second Spotify
  call/connection loss/≤1000-byte frame.
- `node tests/watch/run.mjs`: **15 tests, 0 failures** (13 existing + 2 Spotify
  view/simulated flow tests: snapshot states/disallows/interpolation; simulated
  enter→adaptive poll→`nx=0` stop→command cid/dl→auth error→playlist response).
- WatchPlayer 1.0.4 C7 build with existing legacy-Lite pipeline + local
  signing: `RESULT: OK`, C7 repo snapshot artifact SHA-256
  `1491986bcbc9f19ae80c5c8e29d944e0bc857f2d70d1ff19e06a3b6b57ed201f`
  (rebuilt from `watch-apps/watchplayer` with
  `WATCHPLAYER_SIGNING_DIR=.../signing`). C8 adds playlist pages and rebuilds.
- iPhone Release archive for `generic/platform=iOS` with signing disabled:
  **ARCHIVE SUCCEEDED**. Unsigned validation IPA:
  `build/HuaSideload-1.5.3-spotify-c7-unsigned.ipa` (~2.5 MB),
  SHA-256 `84eea130ed97852847c5d322a7f7a6cc452b35c377d4781e39caf40e373b23c0`;
  Info.plist has `CFBundleURLTypes` scheme `huasideload-spotify`,
  `SpotifyClientID=""` (no placeholder/secrets), bundle
  `com.example.huasideload`, background modes unchanged, unsigned.
- **Not yet done (requires user):** create Spotify Developer app/Personal tier
  (needs Premium owner), set Client ID/redirect in Dashboard +
  `Config/local.env`, sign/install IPA through Signulous, authorize account,
  grant Spotify for verified `com.vesstra.watchplayer`, physical permission
  denial/approval read test with iPhone locked, physical playback/controls/
  playlists/polling measurement. No live Spotify account/device test has run.

### Sources verified (2026-12-16)

Spotify for Developers Personal docs: Access tiers, Authorization Code with
PKCE Flow, Redirect URIs, Scopes, Quotas & Rate Limits, Refresh Tokens, Access
Token, December 2026 changelog, February 2026 changelog, Control Playback
tutorial, Get Playlist Items, Check/Save Library Items.

## Checkpoint 9 (C8) — controls, playlists, duplicate protection and measurement

Date: 2026-12-16. Scope: mutating controls, playlist browsing/playback,
WatchPlayer playlist UI/tests, duplicate/error UX, usage counters and
measurement documentation. iPhone service command/paging ops were implemented
with C7 and are exercised by the automated suite; C8 adds the watch playlist
experience, its simulated flow tests and measurement/acceptance notes.

### Implemented / verified in C8

- **Controls:** `play` (resume or optional validated `u`/`c`), `pause`, `next`,
  `prev`, `seek` (clamped to known duration), `vol` (0–100; `novol` when
  `supports_volume` is false), `shuffle`, `repeat`, `like` (PUT/DELETE
  `/me/library?uris=...`; current track or validated URI) and `playpl`
  (`context_uri` + optional `offset.position`). All require `cid` through the
  router; commands are serialized per app/service, conflicting commands
  return `busy`, duplicate completed `cid` returns the cached result without a
  second Spotify call, and timeouts/cancellations are marked `unknown` and
  never replayed. The watch player disables controls from `actions.disallows`/
  restricted-device bits, blocks rapid taps while busy, shows an error and
  resyncs state after uncertain failures, and exposes only one mutating action
  at a time.
- **Playlists (December 2026 Personal-tier rules):** `pls` uses
  `GET /me/playlists?limit=8&offset=N` without an ownership filter (accessible
  user-owned playlists can expose items even when the signed-in user does not
  own them, subject to visibility/authorization); `pli` uses
  `GET /playlists/{id}/items?limit=8&offset=N` and accepts the current `item`
  shape plus the deprecated `track` alias, preserving entry positions with
  placeholders for local/unavailable entries so `playpl` offsets stay accurate.
  Editorial/404 item responses return a friendly API error for browsing while
  playback remains independent: the playlist page shows “Playlist unavailable”
  for the list but keeps the “Play playlist” button usable. Items/playlist
  names are UTF-8 byte-safe truncated and page payloads fit ≤1000-byte frames.
- **WatchPlayer 1.0.4 playlist pages:**
  - `pages/playlists` — fixed 466×466 8-row list with Prev/Next paging (offset
    ±8), loading/empty/offline/error/retry states, no polling.
  - `pages/playlist` — playlist header, Play playlist button, 8-row track list
    (`name - artist`, tap row to play playlist at that offset), paging,
    loading/unavailable/error/retry states; `playpl` command uses `cid` +
    8 s budget; success returns to the player which immediately sends `enter`.
  - `common/selection.js` holds only one playlist id/name/offset between the
    two pages; both pages share the existing `companion.js` session lifecycle
    (fresh `sid`, no timers while hidden, `end()` on destroy).
- **Git reproducibility:** WatchPlayer source, playlist pages, build/sign
  scripts and `tests/watch/run.mjs` are in Git at
  `huawei-watch-sideload-ios/watch-apps/watchplayer/`. Signing materials stay
  local (`WATCHPLAYER_SIGNING_DIR`); profile/p12/cert/password/bin are ignored.
  Verified by rebuilding from the repo copy with the local signing directory:
  `check-watch-bin.py` → `RESULT: OK`.
- **Usage/measurement:** Settings → Spotify shows bounded counters (state
  fetches split enter/poll/state, commands, stale fallback, lists, devices,
  errors) and token refresh count, with no tokens/payloads. Redacted host logs
  record command/op metadata and error codes only.
  - Automated 30-minute playing simulation (test
    `testPollTrackerAdaptivePolicyAndThirtyMinuteSimulation`): adaptive policy
    emits **78** poll requests vs **600** for fixed 3 s polling (~7.7× fewer);
    paused/idle/no-active-device `nx=0` yields 0 automatic polls; local 1 s
    watch interpolation makes no network calls; track changes/commands reset
    backoff to 10 s; track-end clamps the poll near end; transient failures
    back off 5/10/20/60 s; rate limits clamp `Retry-After`; quota stops polling.
  - **Physical measurement pending:** 30-minute device sessions (hidden/idle,
    visible paused, visible playing with a command every 2 min, manual refresh
    heavy), watch/phone battery impressions, locked-phone/background network
    timing, and real quota behavior require the physical handoff below.

### Final artifacts / validation

- `swift test`: **177 tests, 0 failures** (includes 21 Spotify tests).
- `node tests/watch/run.mjs`: **16 tests, 0 failures** (13 existing + 3
  Spotify view/simulated flow/playlist 404 tests).
- WatchPlayer **1.0.4 (1000004)**: built and signed with the existing
  credentials/profile; `check-watch-bin.py` → `RESULT: OK`; local
  `WatchPlayer.bin` SHA-256
  `6a7cd9e29dd24071d91313c27760df35d2d71b6aa9a24001983540465f24ae07`
  (276 KB); repo-copy rebuild also `RESULT: OK` (artifact contains the watch
  UDID/profile; keep private, do not commit).
- iPhone Release archive for `generic/platform=iOS` signing disabled:
  **ARCHIVE SUCCEEDED**. Final unsigned validation IPA:
  `build/HuaSideload-1.5.3-spotify-final-unsigned.ipa` (~2.5 MB), SHA-256
  `8b6bd8ded817182e9daf13ba9b58e8a12dbbf9f5eaa796dea2542b610c8127b2`.
  Bundle `com.example.huasideload` 1.5.3 (14), `UIBackgroundModes` unchanged,
  `CFBundleURLTypes` includes `huasideload-spotify`, `SpotifyClientID=""`
  (configured later from local config; no secret/placeholder committed),
  unsigned/no profile.
- **Required physical handoff permission check (pending until tested on
  hardware):** with Spotify grant **off** for verified
  `com.vesstra.watchplayer`, open WatchPlayer and send a real Spotify read
  (`enter`) — expect fail-closed denial/unverified state and no Spotify network
  call; then enable the Spotify grant in Features → App permissions and confirm
  the read succeeds with the **iPhone locked**. Also verify that the incoming
  P2P source fingerprint TLV `0x05` is populated on the physical Fit 4 so the
  per-app gate can pass; if it is absent, per-app Spotify stays fail-closed as
  designed by C6 and the incoming identity value must be captured before
  proceeding.

### User intervention required before physical Spotify validation

1. Confirm the Spotify account has **Premium** (Personal-tier app owner
   requirement; up to 5 users; shared developer quota).
2. Create a Spotify Developer app at `developer.spotify.com/dashboard`
   (Personal tier is automatic for new apps), note the public **Client ID**
   (no client secret is needed or embedded), and add the redirect URI
   **exactly** `huasideload-spotify://callback` in app settings.
3. Put `SPOTIFY_CLIENT_ID=<client id>` in
   `huawei-watch-sideload-ios/Config/local.env` (ignored; public value) and run
   `./generate.sh` before rebuilding/packaging the unsigned IPA; sign via
   Signulous with the usual identity and install over the existing app (do not
   delete it). Keep the existing C4/C6 rollback IPA.
4. Install the new `WatchPlayer.bin` (1.0.4) through HuaSideload from Files.
5. Perform the pending permission check above (grant off → denied, grant on →
   read works with iPhone locked).
6. Open Features → Spotify → Sign in with Spotify, authorize, open Spotify on
   the iPhone/Connect device, then open WatchPlayer; report player/controls/
   playlist results, error states, locked/background behavior, counters and
   battery observations.
7. Profile/certificate in `signing/` expires **2026-12-30 10:26 UTC**; renew
   in AGC and re-sign/reinstall before then.

### Remaining unverified hardware (cumulative, preserved)

- Real Fit 4/Wear Engine fingerprint TLV `0x05` population/format and per-app
  grant/denied dispatch on device (the C6 physical pass showed the Verified
  certificate row derived from the installed `.bin`; the permission check
  above is pending).
- Two physical watch apps sharing one companion and independent grants
  (deferred until a second useful watch app exists).
- Bluetooth off/on automatic reconnect, force-quit phone app recovery, 20×
  page enter/exit/long-run heap stability, iOS background wake/network timing
  during suspension.
- Physical Spotify OAuth custom-scheme return after Signulous signing,
  Premium/active-device command behavior, adaptive polling quota/battery over
  30-minute sessions, locked iPhone Spotify reads/commands, and Fit 4 visual
  verification of the new player/playlists pages.

## Checkpoint 10 — WatchPlayer 1.0.5: Fit 4 portrait layout, device selection and Resume

Date: 2026-12-16. Kept as a separate artifact/milestone before Library.

### Changes

- **Portrait Fit 4 layout (408×480 viewport, 376px safe content = 16px margins):**
  all watch screens (`index`, `player`, `devices`, `playlists`, `playlist`)
  replaced the 466×466 canvas with fixed 408×480 portrait CSS, explicit pixel
  sizes on every component, no percentages, large transport buttons inside the
  safe edges (Prev 88×78, Play/Resume 132×88, Next 88×78, row 376px). Automated
  Node viewport test scans every page CSS: `.page`/`.container` must be
  408×480, no `%`, all other widths ≤376px and heights ≤480px.
- **Long titles/strings:** single-line title truncated to 34 chars with ASCII
  ellipsis (UTF-8/surrogate-safe helper), artist/device labels bounded;
  `spotifyView.js` tests cover truncation.
- **Paused state now shows `Resume`** (`spotifyView.readyView` playLabel);
  existing Play/Pause semantics and disallow/restricted bits preserved.
- **No-active-playback / device selection:**
  - `spotifyView` maps no-active snapshots and `nodevice` errors to **Open
    Spotify on a device** with **Refresh**; Bluetooth/phone disconnection stays
    distinct as **Disconnected / Open HuaSideload on iPhone**.
  - Watch on `enter` or manual `state` refresh when no active playback fetches
    `sp/devices` once; shows devices hint or the exact “Open Spotify on a
    device” + Refresh state when none; Library/browsing stays available while
    idle (bottom navigation always visible, playlist playback errors no longer
    replace the list).
  - New `pages/devices` (408×480) lists Auto (active device) plus up to 5
    controllable devices from `devices` op; restricted devices (`is_restricted`)
    are excluded via `SpotifyDeviceSummary.isRestricted` encoded as `r`; tap
    selects `selection.deviceId/deviceName` and returns to Player.
  - All player controls/commands (`play`, `pause`, `next`, `prev`, `seek`,
    `vol`, `shuffle`, `repeat`, `playpl`, and album/context `play`) accept
    optional validated `d` -> Spotify `device_id` query param. Selected device
    is used for Resume (`PUT /me/player/play?device_id=...` with no body) and
    playlist start (`playpl` with `off` + `device_id`). Invalid device IDs are
    rejected as `bad`; `d`/`off` never bypass URI/arg validation.
  - Player gained a Resume button in the no-active state when a device is
    selected; top/state Refresh button retained.
- **App logo:** provided 1254×1254 PNG used for 114×114 `icon.png`, 41×41
  `icon_small.png`, splash logo and Now Playing artwork (`common/images/logo.png`
  160×160). Source image kept locally as `WatchPlayer-icon-concept.png` (not
  needed at runtime; icons/logo PNGs are committed in the watch source).

### Validation / 1.0.5 artifacts (preserved for hardware testing)

- `swift test`: **178 tests, 0 failures** (22 Spotify tests; new device_id/
  resume/album context/restricted-device tests).
- `node tests/watch/run.mjs`: **18 tests, 0 failures** (new viewport test and
  no-active/devices/device_id flow test).
- Signed 1.0.5 watch artifact: `WatchPlayer-1.0.5.bin` (root project; also
  local `WatchPlayer.bin`), SHA-256
  `345df383b40cfd404aa3030367c9498a1802677b5e6e7753328fa55905b2a33f`,
  `check-watch-bin.py` → `RESULT: OK`, version `1.0.5` / `1000005` with
  `pages/devices/devices`.
- Unsigned 1.0.5 iPhone validation IPA:
  `huawei-watch-sideload-ios/build/HuaSideload-1.5.3-spotify-1.0.5-unsigned.ipa`,
  SHA-256 `ad69ce32ea51cbb46769ae022765981579be20664d325bdd71c5921e76610426`,
  Release archive succeeded.
- Hardware checks pending: physical 408×480 rendering/safe edges/long titles,
  Resume label on paused track, device picker/device_id Resume and playlist
  start, Open Spotify on a device + Refresh state, distinct Bluetooth
  disconnected state. 1.0.5 artifacts kept intact when 1.0.6 is built.

## Checkpoint 11 — WatchPlayer 1.0.6: Library (liked songs, saved albums, playlists)

Date: 2026-12-16. Built on the 1.0.5 portrait/device foundation; keeps the
existing Spotify service, watch SDK, signing and build pipeline.

### Changes

- **One Library button on Now Playing** replaces the separate Playlists button
  in the 376px bottom row (Like / Library / Devices). `pages/library` is a
  portrait 408×480 hub with **Liked Songs**, **Saved Albums**, **Playlists** and
  **Devices**; all pages fetch on demand (no prefetch/poll) and keep browsing
  available while idle. Playlists back returns to Library.
- **Liked Songs (`sp/liked` -> `GET /me/tracks?limit=8&offset=N`):** bounded
  8-row page, same `it/mr/off` shape, UTF-8 byte-safe truncation, Prev/Next
  paging; tap a song sends `play {u:"spotify:track:<id>", d?:device_id}` and
  returns to Now Playing on success; local/unavailable/id-less rows are
  placeholders and tapping them shows “Unavailable track” without a request.
- **Saved Albums (`sp/albs` -> `GET /me/albums?limit=8&offset=N`):** 8-row
  paged list (album + artist); tap stores selection and opens `pages/album`.
- **Album tracks (`sp/albi` -> `GET /albums/{id}/tracks?limit=8&offset=N`):**
  portrait album page with Play album button and 8 track rows; Play album sends
  `play {c:"spotify:album:<id>", off:0, d?}`; tapping track N sends context
  URI + `off=(pageOffset+N)` so playback starts at the beginning or selected
  track through the existing validated `play` op. Browsing/errors keep the
  list visible; no device is still distinct from Bluetooth offline.
- **Library backend:** `SpotifyAPIClient.fetchLikedTracks/fetchSavedAlbums/
  fetchAlbumTracks`; `SpotifyService` read ops `liked`/`albs`/`albi` use the
  existing authorized-request (401 refresh-once/retry-once within deadline),
  shared deadline, error mapping and page encoder (≤880 data bytes -> ≤1000
  byte frame). New bounded counters `likedRequests`, `albumRequests`,
  `albumTrackRequests`. No new scopes: reuses `user-library-read` and the
  existing playlist/playback/device selection; per-app permission gate, `cid`
  command dedupe/serialization, adaptive polling and 1,000-byte limit unchanged.
- **Navigation paths:** Player -> Library -> Liked/Albums/Playlists/Devices;
  Liked/Albums/Playlists back -> Library; Album -> Albums; Playlist -> Playlists;
  Devices returns to its caller (`returnUri`) and selection applies to all
  playback commands.
- **Logo:** new PNG used for 114×114/41×41 app icons, splash and Now Playing
  artwork.

### Validation / 1.0.6 artifacts

- `swift test`: **179 tests, 0 failures** (new Library pages/placeholders/
  paging/frame-size/device_id album/liked tests).
- `node tests/watch/run.mjs`: **19 tests, 0 failures** (new 1.0.6 Library
  simulated flow; layout test now covers all 9 page stylesheets at 408×480 with
  376px safe edges; repo-copy tests also 19 passed).
- Signed 1.0.6 watch artifact: `WatchPlayer-1.0.6.bin` (root; local
  `WatchPlayer.bin`), SHA-256
  `678806bcacdbde541f63772deeef5be906014dfcb64ff36ab61c0964f19c9869`,
  `check-watch-bin.py` → `RESULT: OK`, version `1.0.6` / `1000006`.
- Unsigned 1.0.6 iPhone validation IPA:
  `huawei-watch-sideload-ios/build/HuaSideload-1.5.3-spotify-1.0.6-unsigned.ipa`,
  SHA-256 `2b56dc5497591311ad31d2e147bdd2a59afc244d14f49a38193aa698748df49f`,
  Release archive succeeded.
- **1.0.5 artifacts preserved unchanged:**
  `WatchPlayer-1.0.5.bin` SHA-256
  `345df383b40cfd404aa3030367c9498a1802677b5e6e7753328fa55905b2a33f`
  and `build/HuaSideload-1.5.3-spotify-1.0.5-unsigned.ipa` SHA-256
  `ad69ce32ea51cbb46769ae022765981579be20664d325bdd71c5921e76610426`.
- **Remaining hardware/account checks (stop point):** physical install of
  1.0.5/1.0.6; Fit 4 visual verification of 408×480 portrait layout/safe
  edges/logo/long titles; paused **Resume**; idle “Open Spotify on a device” +
  Refresh; device picker + device_id Resume/playlist/album/liked playback;
  Library Liked Songs/Saved Albums/album tracks on real account; existing
  pending Spotify OAuth/redirect/Premium/active-device physical checks and the
  grant-off denied → grant-on locked-iPhone read permission check. User must
  configure the Spotify Client ID (`Config/local.env`) and install/sign as
  documented in C8.

## Checkpoint 12 — WatchPlayer 1.0.7: Fit 4 hardware fixes

Date: 2026-12-16. Targeted fixes from the physical 1.0.6 observations.

- **Cross-page selection persistence (root cause):** Lite Wearable builds each
  page into its own webpack module runtime, so `common/selection.js` in-memory
  fields did not survive `router.replace`. Selection (playlist/album, device
  id/name, return URI, pending play intent) now persists as a small JSON string
  in `@system.storage` (`wpSel`) with async `selection.load()` on every page's
  `onShow` and `selection.save()` on every change. No tokens/secrets stored.
- **Picker-to-play and standalone device tap:** `devices.js` saves the selected
  controllable device and:
  - standalone tap returns to caller; Now Playing visibly shows **Selected:
    iPhone** (`stateSelected` and `deviceLine`) with **Next: tap Resume** + a
    Resume button; idle transition revalidates the selected target once by
    fetching devices and clears it only if no longer controllable;
  - playback initiated from Liked Songs, playlist tracks, album tracks or
    player Resume/Play that hits `nodevice` stores `pendingOp`/`pendingArgs`
    (`play {u}` / `playpl {u,off}` / `play {c,off}` / resume `play {}`) then
    opens Devices. Selecting a device executes the pending command with
    `device_id`, clears the pending intent and opens Now Playing on success.
  - device errors are distinct: empty list → **Open Spotify on a device** +
    Refresh; Spotify command rejection → **Playback rejected** (list kept for
    retry); phone timeout → **Disconnected / Open HuaSideload on iPhone**.
  - paused playback shows **Resume** and keeps the persisted selected device so
    pausing ~5 s/30 s does not lose control; transitioning to idle revalidates
    once and keeps Selected + Resume available.
- **Track rows:** Liked Songs, album tracks and playlist tracks now use **4
  rows per page, 64px high**, with title and artist on separate lines and the
  entire row tappable; backend `liked`/`pli`/`albi` request `limit=4`, watch
  paging offsets by 4 (playlist/album summary lists remain 8). Previous/Next
  enabled state follows offset/more.
- **Now Playing inset:** header top margin 14px and header/footer/content width
  360px (24px sides; 14px bottom clearance) to stay clear of Fit 4 rounded
  corners; transport buttons remain inside safe edges (Prev 84×76, Play/Resume
  132×86, Next 84×76).
- **Bugs/optimizations preserved:** per-app verified identity + grant gate,
  mutating `cid` dedupe/serialization, adaptive `nx` polling, stale/error
  mapping and ≤1000-byte frames unchanged. Backend pages remain on demand.
- **Validation:** `swift test` **179 tests, 0 failures**; `node tests/watch/run.mjs`
  **21 tests, 0 failures** (new cross-page selection/picker-to-play test and
  four-row/paging/inset layout test). WatchPlayer 1.0.7 signed artifact
  `WatchPlayer-1.0.7.bin` (`WatchPlayer.bin`) SHA-256
  `0a136e2a79a698238c08c4b4f696e6b129fc204c3da55ab289e40c37d42e7be4`,
  `check-watch-bin.py` RESULT: OK. Unsigned iPhone IPA
  `build/HuaSideload-1.5.3-spotify-1.0.7-unsigned.ipa`; Release archive
  succeeded. 1.0.5/1.0.6 artifacts left untouched.
- **Hardware pending:** start a selected song from the watch without first
  playing on the phone; resume after 30 seconds paused; comfortably tap adjacent
  64px rows; verify header/footer clear rounded corners and Selected/Resume
  confirmation on device.

## Checkpoint 10 — idle-iPhone playback recovery

Date: 2026-12-16.

**Problem:** after Spotify had been idle with the iPhone locked, a song
selected on the watch could fail with `404 NO_ACTIVE_DEVICE`. This experiment
checks whether Transfer Playback can recover when the selected iPhone is
still listed in Spotify Connect.

**Recovery (phone service, one attempt per watch command):**

1. Log the command failure with HTTP status and a sanitized Spotify reason.
2. Fetch a fresh device list on the same request deadline and log whether the
   selected device is present, controllable (not restricted) and active.
3. If Spotify confirmed no active device and the selected iPhone is still
   controllable, call **Transfer Playback** once:
   `PUT /me/player` with `{"device_ids":[id],"play":false}`.
4. Poll the device list within the existing 7 s request deadline until the
   target reports `is_active`.
5. Replay the exact original selection once with the same `device_id`
   (`play` track/context/album or `playpl` playlist/offset). No other command
   retry is added; router `cid` dedupe/serialization and the single attempt are
   unchanged.
6. If any step stops, log the stable stop reason: `devices_failed`,
   `device_not_listed`, `device_not_controllable`, `transfer_failed`,
   `target_not_active`, `active_check_failed` or `retry_failed`.

**Log lines to send on failure** (HuaSideload activity log, filter `Spotify`):

```text
Spotify play failed: status=404 reason=NO_ACTIVE_DEVICE
Spotify play recovery: device=iPhone controllable=1 active=0
Spotify play recovery: transfer=ok device=iPhone play=0
Spotify play recovery: active=1 device=iPhone polls=1
Spotify play recovery: retry=ok device=iPhone
Spotify play recovery stopped: <reason> ...
Spotify play failed: code=<code> status=<status> reason=<reason>
```

**Validation:** `swift test` **182 tests, 0 failures** (3 new recovery tests:
successful transfer/replay, restricted-device stop, device-list stop);
`node tests/watch/run.mjs` **21 passed, 0 failed**. One test IPA:
`build/HuaSideload-1.5.3-spotify-idle-recovery-unsigned.ipa` (SHA-256
`acddeed408c2029524f341086cd5c859d806719c4701fadc0c42205f6b2fab9c`),
Release archive succeeded, bundle `com.example.huasideload` 1.5.3.

**Physical results, 2026-12-16, with WatchPlayer 1.0.8 and the idle-recovery IPA:**

- With Spotify open and idle on the iPhone, the user confirmed that WatchPlayer
  could browse albums and start a selected song from an album or Liked Songs.
- After locking the idle iPhone, the user reported that the selected song did
  not start. At 23:56:18–19, HuaSideload logged `404 NO_ACTIVE_DEVICE` followed
  by `device_not_listed` for the selected target. The fresh Spotify device
  list omitted that ID, so no transfer or replay was attempted in this run.
- The same log contains three successful Play/Pause pairs and a separate
  `502 SERVER_ERROR` at 23:58:35. The log does not record the iPhone lock state
  for those individual commands.
- The deliberate C7 grant-off/grant-on comparison remains unverified.

## Checkpoint 11 — WatchPlayer 1.0.9 UI pass

Date: 2026-12-17. Continues the local 1.0.8 selection-persistence fix (Lite
storage values are too small, so `common/selection.js` uses an app-local JSON
file and waits for the write before navigation).

**UI:** Library, Liked Songs, Saved Albums, album tracks, Playlists, playlist
tracks and Devices now use 376×72px full-width tappable rows with at most four
rows per screen. Track rows keep title and artist on separate lines. Devices
pages Auto and each device on its own row (four per page), and all secondary
pages expose a visible 96×44 **Back** control that returns to the actual parent.
List offsets persist in the selection file (`positions`), so Back restores the
page where practical; Back from Devices clears pending Play but keeps the
selected device. Library Back returns to Now Playing.

**Seek:** the thin progress bar is replaced by a wide 352×46 slider. Changes
preview the timestamp and are debounced into one existing `seek` command.
Polling and local interpolation do not move the thumb while dragging. Rejection
restores the actual position and shows a short error; Spotify's `seeking`
disallow bit and zero duration disable the control.

**Volume:** a separate `pages/volume` view reads `supports_volume` and
`volume_percent` from `sp/state`, requests Lite crown rotation focus only there,
releases it on exit/unsupported, and coalesces rapid crown/slider changes into
one `vol` command. `novol` reports the limitation and releases focus. The
Volume button on Now Playing is only enabled when the current snapshot supports
volume.

**Validation:** `node tests/watch/run.mjs` **23 passed, 0 failed** (new tests for
72px/four-row/Back layout, seek debounce/restore wiring, crown-volume view,
snapshot volume/seek flags and seek preview). The legacy-Lite builder compiled
with **0 warnings**; signed `WatchPlayer.bin`/`WatchPlayer-1.0.9.bin` SHA-256
`14020d83dd26aeca32446df869df41ab19072daf25d9693356789c66eba2f812`;
`check-watch-bin.py` RESULT: OK. The 1.0.8 rollback binary is preserved
(`WatchPlayer-1.0.8.bin`, SHA-256
`e3651bba58dc1e96681e0a9edc6a9aa327e5df0a7ca81e98b02a8540b46965`).
No phone code changed, so the idle-recovery IPA was not rebuilt.

**Physical pending (do not claim verified until Fit 4 test):** comfortable
72px row taps; Back on every secondary screen and return to the real parent;
Devices paging/Auto row and Back cancelling pending Play while keeping the
selection; draggable seek with timestamp preview and one command; paused/idle/
error/long-title overlap; crown volume focus, volume changes, and `novol`
limitation. The user confirmed that starting one song from iPhone Control
Center makes WatchPlayer work; preserve that working path.

## Checkpoint 11a — 1.0.10 seek and volume corrections

Date: 2026-12-17, after the first Fit 4 pass. Back navigation and 72px rows were
confirmed good. Two follow-ups:

- **Seek:** the Lite slider now uses a literal 0–100 percentage range instead of
  binding `max` to the track duration. The watch converts the thumb percentage
  to milliseconds for the single debounced existing `seek`; this removes the
  one-direction/end-stop behaviour seen with the duration-valued slider. The
  timestamp preview, drag lockout of polling/interpolation, and restore-on-
  rejection behavior are unchanged.
- **Volume:** `supports_volume=false` is no longer treated as final when Spotify
  still reports a real `volume_percent`. The watch enables the volume view when
  either signal is usable, and the phone allows one `vol` attempt instead of
  rejecting locally; Spotify's `novol` response remains the authoritative
  limitation. This requires phone code, so the IPA was rebuilt.

**Validation:** Swift `swift test` **182 passed, 0 failed** (volume-known case),
watch **23 passed, 0 failed**; legacy-Lite compile **0 warnings**; signed
WatchPlayer 1.0.10 SHA-256
`033b7fc89b2e56eae28346bdc68e37077757c9a8e7f565e94593fe663518e141`;
1.0.9 rollback SHA-256
`14020d83dd26aeca32446df869df41ab19072daf25d9693356789c66eba2f812`.
IPA `build/HuaSideload-1.5.3-spotify-1.0.10-unsigned.ipa` SHA-256
`8e721dc85733ec8c767388d4394b5059bb0b5cd494829ab348518e22f2ea5d0e`.

**Hardware pending:** drag seek left and right across the full track; tap the
track at an arbitrary point; verify exactly one seek after release and the
preview timestamp; try crown volume now that a known `volume_percent` is
allowed, and report the Spotify rejection if `vol` is still unsupported.

## Checkpoint 12 — WP-1.0.11 volume handling and native probe

Date: 2026-12-17. Base/HEAD `4196a5c`.

**Spotify volume:** HTTP 403 reason `VOLUME_CONTROL_DISALLOW` now maps to
`novol`. The watch asks `sp/volstate {d}` so capability and displayed volume
come from the same Connect device that receives `vol {v,d}`. A rejection is
latched in the phone service for that device and in the watch selection file,
so refresh/reopen does not retry it. Supported other devices remain eligible;
queued crown writes are cleared and focus released on rejection. Stale replies
after leaving the page are ignored with a page epoch.

**Native iPhone volume (default off):** `MediaVolumeService` (`mv`) is a normal
`.perApp` companion service, registered disabled by default, with `step` as its
only mutation. It uses a hidden `MPVolumeView` and `AVAudioSession.outputVolume`
readback only, ported from `cordova-plugin-boogie-volumebuttons` revision
`8b8c14f971ba6bdf137e25f139e8abbc38a4cb0c` (MIT, attribution in
`docs/THIRD_PARTY_NOTICES.md`). No Cordova, ambient loop, CallKit, category or
session activation is used, so the active route is not changed. One `mv/step`
logging `route`, before, requested and readback; no observed change returns
`volfail`. The watch exposes it as a separate explicit `iPhone −/+` block in
the volume page, never as a Spotify fallback.

**Validation:** Swift **190 tests, 0 failed** (volume 403 mapping/latch,
default-off/denied/disabled, duplicate cid, unchanged readback, route change);
watch **23 passed, 0 failed** (latch persistence, separate local action, stale
reply guard). The signed watch and IPA artifacts are recorded in the handoff.

**Hardware gate (pending):** play Spotify through the iPhone speaker; verify
one local step unlocked and one after HuaSideload is suspended/locked; confirm
audible change, readback and unchanged route. Do not expose crown opt-in iPhone
volume until that passes. Spotify iPhone volume should show one clean latched
limitation, not repeated failing requests.

## Checkpoint 12a — WP-1.0.11 follow-up (2026-12-18)

- Spotify `vol` now resolves the exact Connect device from `/me/player/devices`
  (explicit `d`, otherwise the active device), checks that device's capability,
  writes with its id, and reads back only that device's `volume_percent`. It
  never falls back to the active playback snapshot for a selected device.
- Only `403 VOLUME_CONTROL_DISALLOW` on `me/player/volume` maps to `novol`.
- Phone per-device latch persists across page sessions and clears on auth reset
  (`onTokensCleared`); the persistent watch-side `noVol` short circuit is removed.
- Volume page Refresh cancels the debounce timer, releases crown focus and
  invalidates in-flight replies; stale replies are ignored by epoch.
- `mv` remains default-off, separately granted, and tap-only; no crown opt-in
  for iPhone volume was added.
- Tests: Swift **192 passed, 0 failed**; watch **24 passed, 0 failed**
  (selected B while A active, Refresh during debounce/readback rejection,
  reopen latch, sign-out reset, exact 403 mapping).

## Checkpoint 12b — WP-1.0.11 volume edge cases (2026-12-18)

- Resolved device IDs are validated with `SpotifyConfig.isValidDeviceID` before
  any capability read or PUT; missing/invalid active or listed IDs fail with
  `nodevice`. `volstate` returns the exact valid ID (not truncated) and the
  same ID is used for write and readback.
- After an accepted PUT, unavailable readback (`volume_percent < 0`, missing
  device, or readback fetch error) returns success with `uv:1`, `vo:-1`,
  `di` and `rq`. The watch shows `Level unverified`, refreshes the same device
  with `volstate` only, and never repeats the PUT.
- Regression tests: **195 Swift / 24 watch**, all passing.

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

## Checkpoint 6 — reliability and concurrency hardening

Date: 2026-12-16. Scope: make the physically validated communication path
production-ready without rewriting the BLE stack or the protocol. Every change
is covered by automated tests or simulated failure scenarios; physical retest is
not required for the behaviours that can be simulated, and the unverified
hardware scenarios are listed separately below.

### iPhone platform changes

| File | Change |
|---|---|
| `Platform/BackoffPolicy.swift` (new) | Deterministic bounded exponential backoff (`initial -> x multiplier -> max`, optional `maxAttempts`). Unit-tested. |
| `Platform/ServiceRouter.swift` | Per-package inbox remains 8, plus a **per-service cap of 4** so a slow service (e.g. future external API call) can never occupy the whole inbox or block unrelated services. Service work waiters are registered on the in-flight entry; disconnect, newer page session, or command supersede immediately releases waiters with `canceled` even if a service ignores cancellation. Deadline timers are cancelled when a request completes. Retired session history raised to 32 so old sids cannot resurface as a new session and hijack current state. Dedupe remains bounded (128 entries, 10-minute TTL) with deterministic oldest-eviction ordering (fixed same-millisecond tie). Outbound send failures are logged. |
| `WatchLink.swift` | Automatic reconnect scheduler: bounded exponential backoff (500 ms → ×2 → 30 s cap), retries after `didFailToConnect`/disconnect, 12 s connect watchdog for pending CoreBluetooth connects, retry on foreground (`didBecomeActive`), immediate recovery when Bluetooth powers back on; backoff resets on successful connect. Manual connect/disconnect cancel pending reconnect. No app restart required. |
| `HuaweiSession.swift` | P2P waiter timeout timer is cancelled on reply/reset (no lingering timer tasks). Added identity-aware incoming callback (see C6). |
| `WatchAppBridge.swift` | Platform response sends are serialized per watch package through a bounded queue (8 pending) with remaining-deadline checks; legacy `send`/`sendBatch` queue semantics remain untouched. Inbound platform identity metadata is forwarded; destination-fingerprint mismatch is logged but not dropped (routing is by source package and open diagnostics must keep working). |
| `Platform/PlatformIdentity.swift` | Verified-identity verifier: exact transport source fingerprint match against the installed app's derived fingerprint; missing/mismatched/other-package fingerprint fails closed (`.unverified`); unknown package is `.unknown`. |
| `Platform/PermissionStore.swift` | `retain(identities:serviceIDs:)` reconciles persisted grants with installed identities and registered services (removed app, changed certificate and removed service drop stale grants; same package + same certificate keeps grants). |
| `Platform/PlatformFeature.swift` | Installs the real `InstalledAppIdentityVerifier` backed by bundled + imported `.bin` fingerprints; refreshes the catalog on import/scan/forget via the additive `watchAppsChanged()` hook; forwards claimed source fingerprint into the router. |
| `Platform/PlatformSettingsView.swift` | App permissions section lists verified apps with default-off per-service toggles, and unverified/unknown apps with a warning and **no** grant controls. |
| `HuaweiFeatures.swift` / `HuaweiSession.swift` / `WatchAppBridge.swift` / `WatchFeature.swift` / `WatchLink.swift` | Minimal additive identity plumbing: `P2P.Message` parses source/destination fingerprint TLVs `0x05`/`0x06`; `HuaweiSession.onAppMessageWithIdentity` carries them (legacy callback untouched); `WatchFeature.handle(_:from:sourceFingerprint:)` has a default forwarding implementation; `WatchLink.route` forwards the fingerprint to features and sets bridges' identity callback; import/scan/forget call `watchAppsChanged()`. |

### Watch SDK changes (WatchPlayer 1.0.3)

- `common/bridge.js`: fatal startup failures now reset `starting` so `start()`
  can retry; concurrent start reports are queued; pre-start send queue is bounded
  to 8 (ninth fails immediately); callback exceptions are contained; exposes
  `isReady()`. Verified API surface (`start`, `listen`, `send`) unchanged.
- `common/companion.js`:
  - Keeps **one in-flight transport request** and adds a **bounded prioritized
    queue** (max 4 total: 1 active + up to 3 waiting). Commands (priority 2)
    preempt an in-flight idempotent read and jump ahead of queued reads; optional
    poll priority 0; when full, a command may evict a lower-priority queued read,
    otherwise the caller receives local `busy`. One-in-flight transport design
    is preserved.
  - Cancellation: `cancel(id)`, `cancelAll(reason)`; every callback fires once;
    `end()` cancels and clears timers/listeners; `onHide()` cancels in-flight and
    queued work, stops poll/start-retry timers, and rotates the page session id
    so late replies are ignored; `onShow()` resumes on the fresh session.
  - Deadlines: each request owns its full budget from `request()`; queued
    entries expire on their own deadline without being sent; active timeout
    clears pending once and marks link offline; late responses are ignored.
  - Bounded retry: a failed transport send is retried **once** after 250 ms
    backoff within the same deadline (commands reuse the same `cid` with a
    fresh wire request id; timeouts and commands are never retried beyond that);
    stopped immediately if the deadline is too close. Bridge start failures
    retry with 500 ms→5 s capped backoff, at most 5 attempts while the page is
    active.
  - Exact UTF-8 byte validation remains on outbound and inbound frames; wire ids
    skip active ids; response correlation checks `t`, `sid`, `id`.
  - Link status events via `onStatus(listener)`; adaptive `pollAfter(nx, cb)`
    only schedules while visible, linked and idle with bounded
    `[1000, 120000]` ms delay.
  - Memory footprint kept small: one active entry, max 3 queued entries, bounded
    listeners, no message history, callbacks/references cleared on finish.
- `pages/main/main.js`: subscribes to `onStatus` so the link row updates on
  offline/online transitions. UI layout files unchanged from the physically
  validated 1.0.2 fixed-pixel layout.
- `entry/src/main/config.json`: version `1.0.3` / code `1000003`.

### Watch artifact

- Built with the verified upstream legacy-Lite builder and signed with the
  existing `signing/watchplayer.p12` + reissued profile + `watchplayer.cer`
  (signing credentials unchanged).
- `WatchPlayer.bin`: 167,041 bytes, SHA-256
  `58b3e21f4a2f58340de5107ffbc2f276533dcbbe23720c63b81a3756fc962c6a`,
  `check-watch-bin.py` → **RESULT: OK** (profile bundle
  `com.vesstra.watchplayer`, developer UDID only). 1.0.2 remains the physically
  validated C5 artifact (`cf6ab1bc…`); 1.0.3 adds the hardening above and has
  not been physically retested.

### Automated tests for Checkpoint 6

- iPhone (`swift test`): **156 tests, 0 failures** — 90 upstream + 7
  `AdaptivePollPolicyTests` + 34 `PlatformTests` + 14 new
  `ReliabilityTests` + 11 new `C6 IdentityTests`. Reliability cases include:
  bounded per-service/overall inbox, slow-service isolation for the same and
  different packages, non-cooperative service deadline cutoff and slot release,
  immediate waiter release on disconnect/new session, repeated reconnect cycles,
  stale sessions across many new sessions, outbound deadline bound, dedupe TTL
  expiry, dedupe 128-entry eviction, multi-package session/permission/dedupe
  isolation and backoff bounds.
- Watch SDK (Node, `node tests/watch/run.mjs`): **13 tests, 0 failures**
  driving the real `bridge.js` + `companion.js` with a fake Wear Engine API:
  bounded bridge queue, ping framing/counters/stale responses, exact 1000-byte
  accept/1001/multibyte reject, oversized/mismatched incoming responses, command
  preemption, bounded queue priority/eviction/busy, cancel active/queued,
  send-failure retry once with backoff and same cid, timeout once + late
  response ignored + recovery, queued deadline expiry, hide/show cleanup + sid
  rotation, adaptive poll scheduling, bridge start failure backoff recovery and
  link status.
- iPhone Release archive for `generic/platform=iOS` with signing disabled:
  **ARCHIVE SUCCEEDED**.

### Unverified hardware scenarios after hardening (kept separate from physical C5)

- Bluetooth off/on automatic reconnect and queued-request recovery on the real
  Fit 4/iPhone.
- Force-quit phone app recovery after reopening.
- 20× page enter/exit and long-running memory/heap stability on Fit 4.
- iOS background wake timing during suspension.
- Signulous-signed installation/behaviour of the new IPA on the device.

## Checkpoint 7 — C6 verified identity, permissions, isolation and multi-app routing

Date: 2026-12-16. Status: **complete in code, automated tests and physical
validation**. Physical multi-app testing is deferred per the agreed scope until
a second useful watch app exists.

### What is implemented

- **Verified app identity (fail-closed):**
  - Incoming P2P data messages expose `0x05` source and `0x06` destination
    fingerprint TLVs; `HuaweiSession.onAppMessageWithIdentity` ->
    `WatchAppBridge.receive` -> `WatchLink.route` -> `WatchFeature` overload ->
    `ServiceRouter.handle(..., claimedFingerprint:)`.
  - `InstalledAppIdentityVerifier` derives expected fingerprints
    (`package + "_" + base64(EC public key)`) from bundled/imported `.bin`
    profiles (`WatchAppCatalog`) and requires an exact source-fingerprint match
    for the sending package. Missing, empty, malformed, another package's, or a
    changed certificate's fingerprint yields `.unverified`; unknown package
    yields `.unknown`. Only `.verified` can reach a `perApp` service (and still
    needs an explicit grant).
  - Identity catalog refreshes on import/scan/forget without restarting the
    app.
  - Open diagnostic `EchoService` remains open and works without identity
    metadata; destination-fingerprint mismatch is only logged so existing
    diagnostics are not broken by an unexpected metadata format.
- **Per-application permissions:**
  - Grants remain bound to `(package, certificateFingerprint, serviceID)`,
    default deny; `PermissionStore.retain` reconciles persisted grants on every
    platform request/status refresh: removed app, changed certificate, or
    removed service loses its grants; same package + same certificate keeps
    them.
  - Global service enable/disable is still separate and still required.
  - `PlatformSettingsView` shows verified apps with default-off toggles per
    per-app service, and unverified/unknown apps with warnings and no toggles.
- **Service isolation:**
  - Per-service inbox cap (4 of 8) plus independent per-package/per-service
    request state; slow per-app service work does not block unrelated services
    or other packages. Commands serialize per app/service; reads single-flight;
    disabled/errored one service leaves others working.
- **Multi-app routing:**
  - Per-package `PackageState` (current sid, retired-session history, epoch,
    bounded inbox, reads, mutations), per-package bridges/outbound timeout,
    per-identity dedupe, independent grants and responses addressed to the
    sender package. Same sid/cid values in different apps are independent;
    one app's session retirement or slow service does not affect another.
- **Tests:** `IdentityTests.swift` adds 11 tests covering P2P
  fingerprint TLV request/parse, exact per-package fingerprint verification and
  fail-closed cases, destination helper, router claimed-fingerprint gate,
  permission retain/reconciliation on certificate change and app removal,
  per-app service isolation with grants and global disable, real-verifier
  multi-app routing/independent grants, and mixed verified/unverified/unknown
  settings statuses. `ReliabilityTests` adds multi-package routing/isolation
  coverage.

### Validation status and unverified hardware scenarios

- Automated: `swift test` **156 tests, 0 failures** (includes C6 identity,
  permission reconciliation, service isolation and multi-app routing).
- Physical multi-app test: **deferred** until a second useful watch app exists
  (approved scope). Not yet observed on hardware:
  - whether the physical Fit 4/Wear Engine populates TLV `0x05` on incoming
    data messages and its exact fingerprint encoding (if absent, per-app
    services remain fail-closed as designed and open Echo still works);
  - two physical watch packages routing through one companion and independent
    per-app grants in the settings UI;
  - background reconnect and multi-app behavior after Bluetooth interruptions
    on the physical devices.
- No Spotify implementation has started.

### C6 physical validation (PASSED — 2026-12-16)

User-verified on the physical **Huawei Watch Fit 4** + paired **iPhone** with
the updated C6 signed HuaSideload IPA and the signed **WatchPlayer 1.0.3** bin:

- The updated HuaSideload IPA installed successfully over the existing app and
  the WatchPlayer 1.0.3 watch app installed successfully.
- Communication works with the iPhone both **unlocked** and **locked**.
- Features → App permissions shows **`com.vesstra.watchplayer` — Verified
  certificate**.

**Still unverified on hardware (preserved, not implied by the above):**

- Real Fit 4/Wear Engine source fingerprint TLV `0x05` population/format on
  incoming P2P data messages (the settings Verified certificate is derived from
  the installed `.bin`; a per-app service request still requires the incoming
  claimed fingerprint to verify, and the first physical per-app test will be
  Spotify).
- Two physical watch apps sharing one companion and independent per-app grants
  (deferred until a second useful watch app exists).
- Bluetooth off/on automatic reconnect and queued-request recovery; force-quit
  phone app recovery; 20× page enter/exit and long-run heap/memory stability on
  the Fit 4; iOS background wake timing/network during suspension; long-run
  adaptive Spotify polling/battery.

### New unsigned validation IPA

- `build/HuaSideload-1.5.3-reliability-c6-unsigned.ipa` (~2.4 MB)
  SHA-256 `f89f7be0fa210e180ae0b26062c2d2bedb9835a13d2e9a1492ac688212a7bdd1`
- Archive: `build/HuaSideload-reliability-c6.xcarchive` (**ARCHIVE SUCCEEDED**).
- Bundle ID `com.example.huasideload`, version `1.5.3` build `14`,
  `UIBackgroundModes=[bluetooth-central, audio, voip]` preserved, no URL scheme
  added, unsigned (no profile/certificate/secrets), signing credentials
  untouched. Signed via Signulous and physically validated in the C6 physical
  check above.

### Test log additions (automated vs physical)

| Date | Checkpoint | Check | Result |
|---|---|---|---|
| 2026-12-16 | C6 | `swift test` (reliability + C6) | Pass — 156 tests, 0 failures (automated) |
| 2026-12-16 | C6 | `node tests/watch/run.mjs` | Pass — 13 tests, 0 failures (automated/simulated) |
| 2026-12-16 | C6 | iPhone Release archive + unsigned IPA validation | Pass — ARCHIVE SUCCEEDED (automated) |
| 2026-12-16 | C6 | WatchPlayer 1.0.3 rebuild + sign + `check-watch-bin.py` | Pass — RESULT: OK (automated) |
| 2026-12-16 | C6 | Updated HuaSideload IPA + WatchPlayer 1.0.3 install on physical iPhone/Fit 4 | Pass (physical) |
| 2026-12-16 | C6 | Communication unlocked and locked iPhone | Pass (physical) |
| 2026-12-16 | C6 | App permissions shows `com.vesstra.watchplayer` Verified certificate | Pass (physical) |
| — | C6 | Real Fit 4 fingerprint TLV population/format, two-app physical routing, background reconnect/BT toggle, force-quit recovery, heap stress | Unverified on hardware (deferred/not required for C6 code completion) |
