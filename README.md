<p align="center"><img src="docs/icon.png" width="104" alt="HuaSideload Enhanced icon"></p>

# HuaSideload Enhanced

Thanks to [Burak Arslan](https://github.com/burak4arslan) for building the [original HuaSideload](https://github.com/burak4arslan/huawei-watch-sideload-ios). He ported Gadgetbridge’s Huawei Bluetooth implementation to Swift, giving iPhone users a way to pair directly and install watch faces, apps and music. Thanks to the [upstream contributors and testers](https://github.com/burak4arslan/huawei-watch-sideload-ios/blob/1912ec2a214d0985302c9600698b5af0108450df/README.md#6-credits-and-license) who brought it to more watches.

**This is HuaSideload Enhanced.** We’re building the iPhone companion we wanted for the Huawei Watch Fit 4. A calendar event you added on the phone should be there when you glance at your wrist. The watch’s Music card should be able to pick up what you were playing. And when the phone slips between the couch cushions, the watch should help you find it.

That’s the gap we’re trying to close. Enhanced talks to the watch’s built-in apps and gives custom watch apps a shared way to use the iPhone’s capabilities. WatchPlayer is the clearest example. You can dig through your Spotify library and pick a track or playback device from your wrist while the iPhone handles sign-in and the Spotify API.

[**Download the public preview**](https://github.com/beli02/huasideload-enhanced/releases/tag/enhanced-1.5.3-preview.1) · [**Read the iPhone setup and watch-face guide**](https://beli02.github.io/huasideload-enhanced/) · [Check compatibility](#compatibility)

## What Enhanced adds

| On your wrist | What Enhanced handles on the iPhone |
| --- | --- |
| **Calendar, Weather, Contacts and Alarms** | Sends upcoming iPhone events to the built-in Calendar, supplies current conditions with fields such as feels-like, wind and UV where supported, and shares contacts with permission. You can also read and edit watch alarms on the phone. |
| **Music card and WatchPlayer** | A configured Spotify connection feeds Now Playing to the built-in Music card and handles playback buttons. WatchPlayer adds Liked Songs, saved albums, playlists, seeking and a Spotify Connect device picker. [Spotify setup](#spotify-and-watchplayer). |
| **Find Phone and Find Watch** | Use the watch to ring a nearby iPhone, or trigger Find Watch from the phone while connected. |
| **Heart-rate alerts and Apple Health** | Get an iPhone notification when your live heart rate crosses a threshold you set. With compatible signing and your permission, Enhanced can save supported samples such as steps, heart rate and blood oxygen to Apple Health. |

The original sideloading tools are here too. Send a compatible `.hwt` face or set a Gallery photo, install a signed watch app from Files, or load your own music to play offline. The [watch-face guide](https://beli02.github.io/huasideload-enhanced/#install) walks through the first install.

## One iPhone companion for more watch apps

We built a shared service layer on top of the Bluetooth connection. A watch app can ask for data or send a command, and Enhanced handles the iPhone API and its permissions. Spotify sign-in stays on the iPhone and its tokens stay in the Keychain. Sensitive companion services require a grant for the requesting watch app. The built-in Music card and WatchPlayer reuse the same Spotify service, so there’s one place to maintain sign-in, playback and device selection.

We’ve tested watch-app communication on a physical Fit 4 with the iPhone unlocked and locked. There’s still work to do on background behavior and compatibility across models. The aim is to make the built-in watch features feel like part of an iPhone setup, and make it practical to build more useful watch apps on the same connection. See the [companion platform design](docs/PLATFORM_PLAN.md) and [device test notes](docs/IMPLEMENTATION_NOTES.md#c6-physical-validation-passed--2026-12-16).

## Compatibility

Enhanced is developed on a **Huawei Watch Fit 4 running HarmonyOS 6.0.0.23**. The iPhone app requires **iOS 17 or later**. Support for individual features depends on the watch and its firmware. For reports on other models, see the [original HuaSideload compatibility notes](https://github.com/burak4arslan/huawei-watch-sideload-ios#1-what-it-does-and-doesnt-do).

**Check your firmware before trying custom faces.** Third-party `.hwt` installs on the Fit 4 fail on HarmonyOS 6.1 with this Enhanced preview. See the [firmware notes](docs/research/fit4-firmware-6.1.md) for what changed.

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

Start with the [developer guide](docs/DEVELOPMENT.md) for the sample app, device signing and phone messaging. [WatchPlayer’s source](watch-apps/watchplayer/) shows how a full watch interface uses the shared services.

HuaSideload Enhanced is a modified version of HuaSideload, licensed under [AGPL-3.0](LICENSE). See the [modification notice](NOTICE.md) and [third-party notices](docs/THIRD_PARTY_NOTICES.md). This is an independent project with no affiliation with Huawei.
