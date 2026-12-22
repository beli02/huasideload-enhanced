<p align="center"><img src="assets/icon.png" width="160" alt="WatchPlayer icon"></p>

<h1 align="center">WatchPlayer</h1>

<p align="center"><b>A Spotify remote for the Huawei Watch Fit 4.</b><br>Now Playing, Library, devices, volume — on the watch.</p>

**WatchPlayer is the watch half of [HuaSideload Enhanced](https://github.com/beli02/huasideload-enhanced).**
It draws the Spotify UI on the watch and sends commands; the iPhone app holds the Spotify session, the Huawei
protocol bridge, the signing pipeline and the bundled watch-app installer. *Neither does anything useful on its own:*
install this app **through HuaSideload Enhanced**, and keep the phone app connected.

- iPhone companion (required): <https://github.com/beli02/huasideload-enhanced>
- Watch app (this repository): <https://github.com/beli02/watchplayer>
- License: AGPL-3.0, same as the companion (`LICENSE`). Derived from HuaSideload by
  [Burak Arslan](https://github.com/burak4arslan); see the companion's `NOTICE.md`.

Bundle name: **`com.vesstra.watchplayer`**. Lite Wearable (JS FA: HML/CSS/JS),
reusing the verified HuaSideload bridge (`common/bridge.js`), the hardened
`common/companion.js` SDK, the existing signing key/certificate/profile and the
upstream legacy-Lite build pipeline. Signing materials are **not** committed;
keep them in the local project's `signing/` folder (or point
`WATCHPLAYER_SIGNING_DIR` at it).

## Pages

- `pages/index` — plain splash; routes to the player after ~400 ms (the verified
  bridge must not start on the first launch page).
- `pages/player` — portrait 408×480 Spotify now-playing remote: title, artist,
  device, playing / paused (shows **Resume**) / stale status, local 1 s
  progress interpolation, a wide draggable seek slider with a timestamp
  preview (one debounced `seek`), large Prev / Play-Resume / Next, Like,
  Library, Devices, Volume, Refresh and phone/link status. State panels cover
  loading, disconnected (distinct from **Open Spotify on a device** + Refresh),
  not signed in / reauth, denied/unverified/disabled, Premium required, no
  active device (fetches devices once on entry/manual refresh; Resume uses the
  selected `device_id`), nothing playing, advertisement, quota/rate/API errors
  and stale snapshots. App logo used for icons/splash/artwork.
- `pages/devices` — Auto + each controllable Spotify device on its own
  72px row, four rows per page, from `sp/devices`; selection stored in
  `common/selection.js` and applied as `device_id` to player commands/playlist
  playback. Back cancels a pending Play but keeps the selected device.
- `pages/library` — one Library button on Now Playing opens a portrait hub:
  **Liked Songs**, **Saved Albums**, **Playlists**, **Devices**. All lists fetch
  on demand (no prefetch/poll).
- `pages/liked` — 4-row paged Liked Songs (`sp/liked` -> `GET /me/tracks`),
  72px full-width tappable rows with title/artist on separate lines; tap a song
  to play it (`sp/play` with track URI + optional selected `device_id`).
- `pages/albums` and `pages/album` — 4-row paged Saved Albums (`sp/albs` ->
  `GET /me/albums`) and album tracks (`sp/albi` -> `GET /albums/{id}/tracks`);
  Play album or tap a track starts album context at the beginning/selected
  offset (+ optional `device_id`).
- `pages/playlists` — 4-row page of the signed-in user's playlists (`sp/pls`),
  UTF-8 byte-safe names from the phone, Prev/Next paging, no polling.
- `pages/playlist` — 4-row page of playlist items (`sp/pli`), Play playlist /
  tap a track to play via `sp/playpl` with the playlist offset. Editorial
  playlists may return 404 for items; the Play playlist button stays available
  because playback availability is separate from browsing.
- `pages/volume` — own crown-focus view for the iPhone's `supports_volume` and
  `volume_percent`; rapid crown/slider turns are debounced into one existing
  `vol` command, and focus is released on exit. Unsupported or rejected volume
  is reported without claiming support.
- All secondary pages have a visible 96×44 **Back** button (or equivalent
  Devices control) that returns to the actual parent; list offsets are stored
  in the selection file so returning from a child restores the page.

## Adaptive polling and commands

- On page entry the player immediately sends `sp/enter` (budget 6000 ms,
  `dl=5000`). While playing, the phone returns `nx` (initial 10 s, ×1.5 up to
  30 s, clamped near track end); the watch schedules one `sp/poll` only while
  visible and idle. `nx=0` stops polling (paused / idle / no device / errors).
- Progress advances locally once per second with no network traffic; snapshots
  resync the anchor.
- Mutating controls (`play`, `pause`, `next`, `prev`, `like`, `playpl`) use
  `companion.command` with a per-intent `cid`, budget 8000 ms (`dl=7000`),
  button disable while in flight, command preemption of reads and no automatic
  mutation retries. After an uncertain timeout the UI falls back to a
  disconnected/refresh state before destructive actions are re-enabled.

## Build and sign (existing pipeline)

The builder is vendored in `tools/`, so this repository builds on its own. From this directory, with the local
Huawei signing materials available:

```bash
WATCHPLAYER_SIGNING_DIR=/path/to/HuaweiWatchSideloading/signing ./scripts/build.sh
```

`scripts/build.sh` invokes `tools/build-watch-app.sh`
(the verified legacy Lite Wearable builder: ace-loader + restool + haptobin)
and then `scripts/sign.sh`, which uses `hap-sign-tool.jar` and validates with
`tools/check-watch-bin.py`. Outputs `WatchPlayer.bin` (signed; keep private,
contains the watch UDID/profile) and `build/out/unsigned.bin`.

`WATCHPLAYER_SIGNING_DIR` must contain `watchplayer.p12`,
`keystore-password.txt`, `watchplayer.cer` (leaf→intermediate→root) and
`WatchPlayerProfileDebug.p7b` (bundle `com.vesstra.watchplayer`, watch Developer
UDID). None of these files are in Git. The debug profile currently expires
2026-12-30 10:26 UTC.

## Automated tests

```bash
node tests/watch/run.mjs
```

Simulated Wear Engine tests for the bridge/companion SDK plus pure
`spotifyView.js` snapshot/state/interpolation/seek-preview tests and the Spotify
enter→adaptive-poll→command→error→playlist flow. The suite also enforces
408×480 layout, 72px rows, four rows max, visible Back controls, the debounced
seek slider and crown-focus volume view. No watch or Bluetooth needed.


## 1.0.9 UI pass (2026-12-17)

- 72px minimum, full-width tappable rows (maximum four on screen) across
  Library, Liked Songs, Saved Albums, album tracks, Playlists, playlist tracks
  and Devices; Auto and every device get their own row and Devices pages by 4.
- Visible Back on every secondary screen, returning to the real parent; list
  positions persist across page modules in the app-local selection file.
- Now Playing uses a wide draggable slider: timestamp preview while moving,
  one debounced `seek`, polling/interpolation paused while dragging, and
  position restored with a short error if Spotify rejects the seek.
- Volume moved to its own crown-focus view using the existing `vol` command and
  the phone's `supports_volume`/`volume_percent` snapshot.
- Keeps the existing logo, page structure, transport controls, device
  selection, Library, auth, pairing and BLE behavior.


## 1.0.10 follow-up (2026-12-17)

- Seek uses a literal 0–100 Lite slider; the watch converts the thumb percentage
  to track milliseconds and sends one debounced `seek`.
- Volume is offered when either `supports_volume` is true or a real
  `volume_percent` is present. The phone attempts one `vol` and reports
  Spotify's `novol` rejection instead of deciding locally.


## 1.0.11 volume handling (2026-12-17)

- Spotify `VOLUME_CONTROL_DISALLOW` is shown as a latched limitation for that
  Connect device; capability and write target come from `sp/volstate`.
- A separate `iPhone −/+` block appears only when the default-off `mv`
  companion service is enabled and granted. It sends one explicit `mv/step`;
  it is never used as a fallback for a rejected Spotify volume command.


## 1.0.12 volume follow-up (2026-12-18)

- Volume reads `sp/volstate` for the selected device, writes with that resolved
  id, and displays only readback for the same device; a mismatched readback is
  rejected.
- Refresh cancels pending debounced volume input and stale replies. The watch
  keeps no persistent volume block; the phone latches per device and clears on
  auth reset.
