# NOTICE — attribution and modification notice

## Original project

**HuaSideload** — an iOS app that installs watch faces, apps and music on Huawei watches over Bluetooth LE,
pairs with them directly and gives them a message channel to the iPhone.

- Author: **Burak Arslan** — <https://github.com/burak4arslan>
- Source: <https://github.com/burak4arslan/huawei-watch-sideload-ios>
- License: GNU Affero General Public License v3.0 (see [`LICENSE`](LICENSE))
- Baseline of this work: upstream `main` at commit `1912ec2a214d0985302c9600698b5af0108450df` (2026-12-07)

## This repository

- Name: **HuaSideload Enhanced**
- Maintainer: Dimitar Blagoevski ([@beli02](https://github.com/beli02))
- Home: <https://github.com/beli02/huasideload-enhanced>
- Origin: a GitHub fork of the original project. `origin` is this fork, `upstream` is the original repository;
  upstream history and authorship are preserved unrewritten.
- License: **AGPL-3.0, unchanged**.

## Modification notice — AGPL-3.0 §5

This is a **modified version** of the original work. Modification began **2026-12-16**. Every change is in the
commit history and recorded in [`docs/DECISIONS.md`](docs/DECISIONS.md) (D-001 onward; the enhanced feature set is
D-039 … D-081). In summary, this fork adds:

- **Native phone↔watch services** implemented in the iOS app rather than in the watch's Huawei Health delegate:
  Find Phone, Find Watch, weather with the full field set, alarms, contacts and calendar.
- **Music card and Spotify remote**: the watch's music card is driven from the iPhone (fire-and-forget, as
  Gadgetbridge does), plus a companion watch app, **WatchPlayer**, with a Spotify Now Playing/Library UI.
- **Health**: live heart-rate alerts with local notifications, heart-rate/steps/spo2 polling, and an optional
  HealthKit write-back that is coded and gated behind an entitlements decision.
- **Watch face work**: install/uninstall of arbitrary `.hwt` faces, the photo watch face editor, and the
  signature/UDID research needed for HarmonyOS 6.x.
- **Screenshots**: watch-initiated screenshot capture, the watch→phone file-download transport
  (`FileDownloadCodec`, `HuaweiFileDownload`), saving to Photos and the Files-visible Screenshots folder.
- **Research notes** in [`docs/research/`](docs/research/) and a developer guide, including the current
  "do not install HarmonyOS 6.1 yet" finding for watch-face uploads.

The original copyright notices, author credits (`docs/THIRD_PARTY_NOTICES.md`, README *Credits and license*) and
license text are retained in full; no file is relicensed. The name **HuaSideload Enhanced** exists to distinguish
this modified version from the original. It does not imply endorsement by the original author, and this project is
not affiliated with Huawei.