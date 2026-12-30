<p align="center"><img src="docs/icon.png" width="104" alt="HuaSideload Enhanced icon"></p>

# HuaSideload Enhanced

**Your Huawei Watch Fit 4 can do a lot more with an iPhone.** Ring your phone when it slips between the couch cushions, put your next calendar event on your wrist, or pick a Spotify track without pulling out your phone. You can also load your own watch faces, install watch apps you build, and take your own music with you when you leave the phone behind.

[**Get the iPhone app**](https://github.com/beli02/huasideload-enhanced/releases) · [Check your watch and firmware](#compatibility) · [Build from source](#build-from-source)

## What you can do

- **Use the watch's built-in apps.** Send upcoming iPhone calendar events, selected contacts, and current weather to the watch. Read and edit watch alarms from the iPhone, ring the phone from the watch, or locate the watch from the phone.
- **Browse Spotify from your wrist.** [WatchPlayer](watch-apps/watchplayer/) puts Liked Songs, saved albums, playlists and a Spotify Connect device picker on the Fit 4. Pick a track, skip or seek from the watch, and control volume on supported Spotify devices. Enhanced also connects Spotify to the watch's built-in Music card. This requires the [Spotify setup below](#spotify-and-watchplayer).
- **Make the watch yours.** Import compatible `.hwt` faces, remove faces you installed, or turn a photo into a Gallery face. Install signed Lite Wearable `.bin` apps from Files, or start building one from the [sample watch app](watch-apps/sample/).
- **Load music for a phone-free walk.** Send your own MP3, M4A, AAC, FLAC, WAV or OPUS files to the watch's local player.
- **See your watch data on the iPhone.** View live heart rate, recent heart rate and blood oxygen, and daily activity. Set high and low heart-rate alerts. You can also export supported measurements to Apple Health if your iPhone signing profile grants HealthKit access.

<p>
  <img src="docs/face-donen.png" width="112" alt="Donen watch face">
  <img src="docs/face-light-speed.png" width="112" alt="Light Speed watch face">
</p>

Donen and Light Speed are two watch faces included in the app.

## Compatibility

Enhanced is developed on a **Huawei Watch Fit 4 running HarmonyOS 6.0.0.23**. The iPhone app requires **iOS 17 or later**. Support for individual features depends on the watch and its firmware. For reports on other models, see the [original HuaSideload compatibility notes](https://github.com/burak4arslan/huawei-watch-sideload-ios#1-what-it-does-and-doesnt-do).

**Check your firmware before trying custom faces.** HarmonyOS 6.1 blocks third-party `.hwt` installs on the Fit 4. See the [firmware notes](docs/research/fit4-firmware-6.1.md) for what changed.

<a id="3-install-the-iphone-app-and-pair-the-watch"></a>

## Install and pair

1. Download the unsigned iPhone IPA from [Enhanced Releases](https://github.com/beli02/huasideload-enhanced/releases) and sign and install it with your usual iPhone sideloading tool, such as [Sideloadly](https://sideloadly.io/) or [AltStore Classic](https://altstore.io/). You can also [build from source](#build-from-source).
2. Set up the watch once with Huawei Health. Close Huawei Health before pairing with Enhanced.
3. In HuaSideload, open **Watch → Find watch**, select your watch, then tap **Pair**. Accept the prompt on the watch if it appears.
4. Open **Install** to add a face, **Health** for watch measurements, or **Features** for phone services. Leave HuaSideload in the background for reconnects.

### Build from source

On a Mac, install Xcode and XcodeGen, then clone the Enhanced repo.

```bash
git clone https://github.com/beli02/huasideload-enhanced.git
cd huasideload-enhanced
cp Config/local.env.example Config/local.env
# Set your signing team and bundle ID in Config/local.env.
./generate.sh
open HuaSideload.xcodeproj
```

Select your iPhone in Xcode and run the app.

### Spotify and WatchPlayer

The built-in Music card and WatchPlayer use the Spotify connection in the iPhone app. They require a Spotify Premium account with access to a Spotify developer app and a playback device with Spotify open.

To enable Spotify, set `SPOTIFY_CLIENT_ID` in `Config/local.env` before generating your Xcode project. Register `huasideload-spotify://callback` as the redirect URI in your Spotify app. You can then sign in under **Features**. The public IPA is built without a Spotify Client ID.

For library browsing from the watch, build and sign [WatchPlayer](watch-apps/watchplayer/) for your watch, install it through Enhanced, and grant it Spotify access in the iPhone app. Spotify playback runs on the selected Spotify device. Playlist contents and volume control depend on the account and device.

<a id="31-listening-on-the-watch-speaker"></a>

### Listening on the watch speaker

If your watch is connected for calls, open **Features → Watch speaker**, start the route, and answer the incoming call on the watch. Play audio on the iPhone as usual. This uses the call audio route, so expect call-quality sound. Hang up on the watch to end the route.

<a id="5-troubleshooting"></a>

## Troubleshooting

- **Can't find or pair your watch?** Close Huawei Health and check whether the watch is still connected to another phone. For account setup prompts and older pairing methods, see the [original pairing guide](https://github.com/burak4arslan/huawei-watch-sideload-ios#5-troubleshooting). Pairing with Enhanced can interrupt your Huawei Health connection.
- **Watch app install stops at 10% with error 103?** Check the developer UDID and use a debug profile for your watch. See the [watch-app troubleshooting guide](docs/DEVELOPMENT.md).
- **Looking for screenshots?** The Fit 4 build still has an unresolved watch-to-phone screenshot transfer issue. The [development notes](docs/DECISIONS.md) cover the work so far.

If you try Enhanced, [tell us what worked on your watch](https://github.com/beli02/huasideload-enhanced/issues/new). Include the watch model, firmware, iOS version, and the feature you tried. If something fails, add the steps and a redacted excerpt from the **Log** tab. Reports from other models help build a compatibility list people can actually use.

## Build for the watch

A watch app can use the Bluetooth bridge to ask its iPhone companion for data or actions. WatchPlayer is one example. The iPhone handles Spotify sign-in and API requests, and the watch handles the interface. Start with the [developer guide](docs/DEVELOPMENT.md) for the sample app, device signing, and phone messaging, or dig into the [companion platform design](docs/PLATFORM_PLAN.md).

## Thanks to Burak Arslan

Thanks to [Burak Arslan](https://github.com/burak4arslan) for building the [original HuaSideload](https://github.com/burak4arslan/huawei-watch-sideload-ios) and porting Gadgetbridge's Huawei Bluetooth implementation to Swift. His work got Huawei watches pairing directly with an iPhone and made it possible to install watch faces, apps and music over Bluetooth. That’s the foundation Enhanced builds on. Thanks also to the [upstream contributors and testers](https://github.com/burak4arslan/huawei-watch-sideload-ios/blob/1912ec2a214d0985302c9600698b5af0108450df/README.md#6-credits-and-license) who helped bring it to more watches.

HuaSideload Enhanced is a modified version of HuaSideload, licensed under [AGPL-3.0](LICENSE). See the [modification notice](NOTICE.md) and [third-party notices](docs/THIRD_PARTY_NOTICES.md). This is an independent project with no affiliation with Huawei.
