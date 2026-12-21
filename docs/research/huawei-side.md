# Huawei / watch-side research for the HuaSideload feasibility document

Date: 2026-12-18. Scope: Huawei-side facts only (watch, Huawei Health, Gadgetbridge, Wear Engine, lite-wearable platform, signing). iOS-side limits are covered by a separate document.

Confidence labels used everywhere:

- **VERIFIED** = read directly in an official Huawei page, an official SDK header/sample, or the upstream source code (path given).
- **LIKELY** = strong indirect evidence, not confirmed by a primary source.
- **UNKNOWN** = not found; what was searched is stated.

Corrections to the brief (details in the sections below):

1. The WATCH FIT 4 model numbers are **SYA-B19 (Fit 4)** and **SYA-B29 (Fit 4 Pro)**, not TIA-B19/B29/B39. TIA-B09/B19/B29 are the 2020 WATCH FIT family.
2. The default Bluetooth name suffix is **three hex digits** ("HUAWEI WATCH FIT 4-30F"), not four.
3. Gadgetbridge drives the Fit 4 over **Bluetooth Classic RFCOMM**, not BLE. Its BLE path (service FE86) is what HuaSideload uses.
4. Huawei Health on iOS **can** transfer music to a Fit 4 and **can** let the watch control iPhone playback (Health >= 16.0.8.305, watch on HarmonyOS 6.0+). What iOS cannot do: install third-party watch apps, reply to messages from the watch, or use the wallet.

---

## Key takeaways

- **Watch identity.** FIT 4 = SYA-B19, FIT 4 Pro = SYA-B29 (VERIFIED). Unveiled 2025-05-15, launched 2025-05-19 in China. BT 5.2, "BR + BLE", 2.4 GHz. Fit 4 has no ECG, no temperature sensor, no depth sensor (those are Pro-only). NFC only on the Grey colour.
- **Official iOS benchmark (Huawei's own compatibility table).** On iOS 13+ the Fit 4 supports: watch face market, all workouts and health sync, Bluetooth calling with call log and contacts, notifications, weather, calendar, alarms, find phone, remote shutter, screenshot, music control and (with Health >= 16.0.8.305 and HarmonyOS 6.0+) music import. **Not supported on iOS:** Application Market (third-party apps), quick SMS replies, "reply with SMS to reject a call", OneHop face, wallet cards, ride linkage, voice-memo sync to phone.
- **Gadgetbridge.** One coordinator covers Fit 4 and Fit 4 Pro (`HuaweiWatchFit4ProCoordinator`), marked experimental. Everything is capability-negotiated at runtime; there is no Fit 4 specific code. It implements the watch's native music remote, call accept/reject, weather, alarms, calendar push, canned replies, contacts, camera remote, find phone/device, GPS feed, app and watch face install. gadgetbridge.org rates Fit 4 "Unknown support", Fit 4 Pro "Mostly supported".
- **Wear Engine P2P.** Official limit: **1 KB per message** (split larger data). Files up to 4 MB per file (Android only; the iOS SDK does not do files). The phone can **start a watch app with ping** (so the phone can wake the app). Huawei's FAQ lists "watch app not running in the foreground" as a cause of error 206, and Huawei's own sample keeps the screen on. The official iOS SDK is only a relay through Huawei Health (authorisation redirects into Health; Huawei Health must be installed). HuaSideload's direct BLE port avoids that dependency.
- **Lite app lifecycle (ArkUI.Lite, official).** App: `onCreate`, `onDestroy` (on exit). Page: `onInit -> onReady -> onShow`, `onHide`, `onDestroy`. Pushing another page **destroys** the previous page. A crown API exists (`setMonitorForCrownEvents`) but only since API 24; the Fit 4 on 6.1.0.117 reports API 23. No official number exists for JS heap size or for timers with the screen off.
- **Signing.** Manual install needs a debug certificate plus a debug profile that lists the watch UDID. Debug certificate is valid **1 year with identity verification, 14 days without**. Release-signed packages only install through AppGallery, and HarmonyOS release needs an invitation from Huawei. Up to 100 devices per account per year, 3 debug certificates per account, 100 devices per profile.
- **HarmonyOS 6.1 watch faces.** Gadgetbridge maintainers conclude that 6.1 firmware removed the unsigned watch-face install path; the signature is RSA, generated on Huawei servers, and cannot be replayed. Third-party **apps** still install with a debug profile (different service, 0x2A), confirmed on a Fit 4 at 6.1.0.117, provided the profile carries the "developer UDID" (SHA-256 of serial + pairing MAC).

---

## 1. WATCH FIT 4 identification

| Item | Finding | Confidence | Source |
|---|---|---|---|
| Model, Fit 4 | **SYA-B19** ("HUAWEI WATCH FIT 4 (SYA-B19) Fluoroelastomer Strap", "… Grey Nylon Strap") | VERIFIED | https://consumer.huawei.com/en/support/wearables/watch-fit4/ |
| Model, Fit 4 Pro | **SYA-B29** | VERIFIED | https://consumer.huawei.com/en/support/wearables/watch-fit4-pro/ |
| TIA-B19 / TIA-B29 / TIA-B39 | Not Fit 4. TIA-B09/B19/B29 are the 2020 WATCH FIT family (Huawei user guide title "TIA-B09 & B19 & B29"); TIA-B39 is reported as a 2020/21 "Special Edition"/Fit 2 code | VERIFIED that Fit 4 is SYA; LIKELY for the TIA mapping (search-result summaries, one eBay/Manuals listing; no Huawei page read) | search results only; Fit 4 support page above |
| Launch | Unveiled and pre-sale **2025-05-15** (ITHome); launched **2025-05-19** at the nova 14 event in Chengdu; from CNY 999 | VERIFIED | https://www.ithome.com/0/853/333.htm ; https://news.mydrivers.com/1/1048/1048439.htm ; https://news.qq.com/rain/a/20250519A065GP00 |
| OS at launch | Compatibility table: "UX version: Harmony 5.1". MyDrivers: "HarmonyOS 5.0.1" | VERIFIED (both statements) | https://consumer.huawei.com/en/support/content/en-us16047877/ ; MyDrivers above |
| Current firmware line | User's unit: 6.1.0.117. Testers' Fit 4 and Fit 4 Pro report `6.1.0.117(SP20C00M05patch01)`, "HarmonyOS 6.1.0(23)", Lite Wearable API 23, platform "type 38", ProductType 100; codenames `Seiya-B19F` (Fit 4) and `Seiya-B29W` (Pro). The official music article names "HarmonyOS 6.0 or later" on the watch. Gadgetbridge issue #6005 discusses Fit 4 firmware updates but the version list is in a photo I could not read | VERIFIED that a 6.x line exists (project issue #7 for the exact identity strings); **UNKNOWN** what the latest version is | https://consumer.huawei.com/en/support/content/en-us00754824/ ; https://codeberg.org/Freeyourgadget/Gadgetbridge/issues/6005 ; https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/7 |
| Display | 1.82" AMOLED, 480 x 408, 347 PPI, 2000 nit; 60 Hz (MyDrivers) | VERIFIED | https://consumer.huawei.com/en/wearables/watch-fit4/specs/ |
| Bluetooth | "2.4 GHz, supports BT5.2 and BR + BLE" (same text for Pro) | VERIFIED | specs pages above |
| LE Audio | Not mentioned anywhere in the specs; "BR + BLE" only. Expected no | LIKELY (absence in official spec) | specs page |
| NFC | "Supported – Only the Grey version supported" (Pro: all units) | VERIFIED | specs page |
| Classic profiles on an iPhone | HFP: yes (Bluetooth calling is a headline feature and the user's watch is paired as hands-free). A2DP sink: **no** (HuaSideload README: "the watch is no Bluetooth music receiver (A2DP)", audio reaches the speaker only through the call channel). AVRCP controller: **UNKNOWN** | HFP VERIFIED (feature); A2DP = project's own first-hand report, not independent; AVRCP UNKNOWN | https://consumer.huawei.com/en/wearables/watch-fit4/ ; https://github.com/burak4arslan/huawei-watch-sideload-ios (README section 3.1) |
| Default Bluetooth name | "HUAWEI WATCH FIT 4-XXX": the suffix is the **last three hex digits of the Bluetooth MAC**. HuaSideload's `LegacyPairing.swift`: "Huawei names end in the MAC's last three hex digits ('HUAWEI WATCH GT 3 SE-CB8' for …:CC:B8)" and it accepts only `s.count == 3 && allSatisfy(isHexDigit)`. Gadgetbridge matches `"huawei watch fit 4-.*"` case-insensitively. "Watch Fit 4-30F" therefore means a MAC ending in `:30F` | LIKELY (project code and the user's own device agree; no Huawei document states the rule) | https://github.com/burak4arslan/huawei-watch-sideload-ios/blob/master/HuaSideload/LegacyPairing.swift ; Gadgetbridge `HuaweiConstants.HU_WATCHFIT4_NAME` |
| Rename | The watch name can be changed in Huawei Health (device details) | LIKELY (search summary of Huawei support; page not read) | search only |

---

## 2. Huawei Health on iOS: official feature set for WATCH FIT 4

### 2.1 The official compatibility table (the benchmark)

Source: "Compatibility of the HUAWEI WATCH FIT 4 & FIT 4 Pro Series and Android/iOS Phones", https://consumer.huawei.com/en/support/content/en-us16047877/ (VERIFIED; columns are Fit 4, Fit 4 Pro, Android 8+, iOS 13+).

Supported on iOS 13+ (per the table):

- Touch to light up the screen; sticker, pet and album watch faces; **watch face market**; watch face customisation is implied by the product page.
- All listed workouts (100+ modes, auto-detect, auto-pause, triathlon, ski, golf and 40 m diving on Pro, training status, running tools, offline colour map, route import/export).
- Heart rate/HRV, SpO2, sleep apnea (some countries), emotional wellbeing (some countries), cycle calendar, sleep; ECG, skin temperature and vascular test on **Pro only**.
- **Bluetooth call, call log, contacts** (watch app), weather, calendar, input method, **music** ("iOS phones cannot add music" in this table, see 2.2), **remote shutter** (on Android "Huawei phone" only; iOS "support"), compass, barometer, stopwatch/timer/alarm, flashlight, calculator, **find phone**, "negative screen", screenshot, screen-lock password, notepad.

**Not supported on iOS (VERIFIED, same table):**

| Feature | iOS status |
|---|---|
| Application Market (third-party watch apps / AppGallery) | **Not supported** |
| Quick message reply (WhatsApp/LINE/Telegram/Instagram/WeChat) | **Not supported** |
| Reply with SMS to a rejected call | **Not supported** |
| OneHop watch face | Huawei phones only / not supported |
| Wallet: transit card, access card, bank card | **Not supported** (NFC SKU only anyway) |
| Overseas QR payments | iOS not supported |
| Ride linkage (watch launches the phone app) | Huawei phones only / not supported |
| Notepad voice-memo sync to phone | Huawei phones only |

Not listed in the table at all: DND sync, raise-to-wake, stock data, voice assistant.

### 2.2 Music (official article contradicts the table's remark)

Source: "Controlling music playback on your HUAWEI watch", https://consumer.huawei.com/en/support/content/en-us00754824/ (VERIFIED):

- **Phone music control from the watch works on iPhone.** "Open Huawei Health … tap Music, and toggle on Control phone music. **This setting is not required if you're using an iPhone.**" Then: "On your watch, swipe right on the home screen to enter the Assistant·TODAY screen, and tap the Music card. From there you can pause playback, switch between tracks, and adjust the volume."
- **Music transfer from iPhone is supported for the Fit 4**, with conditions: "When paired with an iPhone, this feature is only compatible with certain watch models, such as the HUAWEI WATCH GT 5/GT 6 Series and HUAWEI WATCH FIT 4/FIT 5 Series. … ensure that Huawei Health is updated to version 16.0.8.305 or later, and the watch is running HarmonyOS 6.0 or later." Path on iPhone: device details, Music, "Import from phone" (files must be in the Files app).
- The compatibility table (older text) says "iOS phones cannot add music"; the article is the newer, version-gated statement. Treat as: supported since Health 16.0.8.305 + HarmonyOS 6.0 on the Fit 4.

### 2.3 Notifications on iOS

- On iOS, notification forwarding is automatic for all apps; the user can only switch off certain apps. Source: "Unable to disable notifications for certain apps in the HUAWEI Health app on iOS", https://consumer.huawei.com/en/support/content/en-us15867276/ (VERIFIED): "caused by the message push restriction on the HUAWEI Health app on iOS … prevents the app from obtaining the detailed list of your phone apps … customized separate switches for some frequently used apps. Other apps are combined into 'Other'".
- Message length differs between Android, EMUI and iOS: "caused by the different message transfer systems", https://consumer.huawei.com/en/support/content/en-us00762711/ (VERIFIED).
- Mechanism: iOS does not let an app read other apps' notifications, so Health must consume the iPhone notification stream over Bluetooth (Apple's ANCS). LIKELY; Huawei does not document it.
- Replies from the watch: not on iOS (table above).

### 2.4 Other items from the brief

| Feature | iOS status | Confidence | Source |
|---|---|---|---|
| Bluetooth calling | Yes (via Health) | VERIFIED | table; product footnote 25 "Bluetooth calling is only available when the watch is connected to a phone through the Huawei Health app" https://consumer.huawei.com/en/wearables/watch-fit4/ |
| Remote camera shutter | Yes, iOS 13+ | VERIFIED | footnote 28 "Remote shutter is only available when the watch is connected to a phone running EMUI 8.1/iOS 13.0 or later"; support article on iPhone photos https://consumer.huawei.com/en/support/content/en-us16024686/ |
| Find my phone, weather, alarms, calendar | Yes | VERIFIED | table |
| DND sync | Not listed; UNKNOWN | UNKNOWN | searched the table and support search |
| Health data into Apple Health | App Store description: syncs **weight data** and **motion/workout data** with HealthKit, both directions for workouts. Other types (heart rate, sleep, SpO2): not stated | VERIFIED for those two; UNKNOWN for the rest | https://apps.apple.com/us/app/huawei-health/id1325481372 (via https://itunes.apple.com/lookup?id=1325481372) |
| Watch faces | Free and paid market works on iOS; custom/third-party `.hwt` cannot be installed | VERIFIED (table); second part = project's own README | table; HuaSideload README |
| Music transfer | Yes with conditions (2.2) | VERIFIED | en-us00754824 |
| Third-party watch apps | Not supported on iOS | VERIFIED | table |
| Speech-to-text quick replies | "only available when paired with a HUAWEI phone running EMUI 10.1 or later" | VERIFIED | product footnote 26 |
| Watch screenshots to phone | Via Health; iOS listed as supported | VERIFIED | footnote 27; table |
| Offline maps | Downloaded through Health; iOS "support" | VERIFIED | footnote 14; table |
| Health app version | iOS app **17.0.11.315**, released 2026-12-11, requires iOS 13.0, iPhone only | VERIFIED | App Store page / iTunes lookup |

For comparison, the newer FIT 5 Series table (https://consumer.huawei.com/en/support/content/en-us16125363/, VERIFIED) shows the same iOS gaps (no quick replies, no live notifications, no car key, no bank card) and lists AppGallery, Music and "AI Voice" as supported on iOS. So the iOS app itself is no longer the blocker for those; the Fit 4 generation is the limit.

---

## 3. Gadgetbridge support for Huawei WATCH FIT 4 (lite wearables)

Sources: shallow clone of https://codeberg.org/Freeyourgadget/Gadgetbridge at commit `708e60d` (2026-12-18), files under `app/src/main/java/nodomain/freeyourgadget/gadgetbridge/` (abbreviated below as `svc/` = `service/devices/huawei/`, `dev/` = `devices/huawei/`, `pkt/` = `devices/huawei/packets/`), and the gadget list https://gadgetbridge.org/gadgets/wearables/huawei-honor/ (repo `gadgetbridge_org`, branch `pages`).

### 3.1 Device entry and status

- One coordinator for both models: `dev/huawei/huaweiwatchfit4pro/HuaweiWatchFit4ProCoordinator.java` matches `"huawei watch fit 4-"` or `"huawei watch fit 4 pro-"`, `isExperimental() == true`, `supportsUnicodeEmojis() == true` ("HarmonyOS watch"), `DeviceKind.WATCH`. There is no `huaweiwatchfit4` package. (VERIFIED)
- It extends `HuaweiBRCoordinator` with `ConnectionType.BT_CLASSIC` and `HuaweiDeviceType.BR`, and uses `HuaweiBRSupport` (RFCOMM, SDP UUID `82FF3820-8411-400C-B85A-55BDB32CF060`, constructed with buffer size 1032). An HCI capture by a user in Gadgetbridge issue #6005 (GT Runner 2 on HarmonyOS 6.x, not a Fit 4) shows the same link: "SDP service 82ff3820-…, Service name: Private COM, RFCOMM server channel 16". HuaSideload instead uses the BLE service `FE86` with write `FE01` and notify `FE02` (`HuaweiConstants.UUID_SERVICE_HUAWEI_SERVICE`, `…_WRITE`, `…_READ`; same three UUIDs in HuaSideload `HuaweiProtocol.swift`), and the Fit 4 answers on it (project issue #7). The iOS reason (no RFCOMM API for third-party apps) is general iOS knowledge, not re-verified here. (VERIFIED)
- Capabilities are discovered at runtime, not per model: service/command tables (`GetSupportedCommandsRequest`), the expand-capability bitmap (`GetExpandCapabilityRequest`), notification capabilities and constraints. `dev/HuaweiState.java` has ~150 `supports…()` getters keyed on those. (VERIFIED)
- Status on gadgetbridge.org (VERIFIED): **Huawei Watch Fit 4: "Unknown support … Experimental … Added based on feedback from issue #4864, without access to the device. It is not tested"**. **Huawei Watch Fit 4 Pro: "Mostly supported … Not heavily tested."** Both "No-vendor pair". CHANGELOG: "Experimental support for Huawei Watch Fit 4 / 4 Pro".
- Broken for HarmonyOS 6.1 firmware (Fit 4 included, per HuaSideload's testing): watch face upload (see section 5.3).

### 3.2 Capabilities implemented (all of them apply to Fit 4 only if the watch reports the service/command)

| Area | Classes | Protocol notes |
|---|---|---|
| Notifications | `svc/HuaweiNotificationsManager`, `svc/requests/SendNotificationRequest`, `SendNotificationRemoveRequest`, `pkt/Notifications.java` | Service 0x02 cmd 0x01. TLVs: msgId 0x01, type 0x02 (call 0x01, sms 0x02, WeChat 0x03, QQ 0x0B, email 0x0F, outgoing call 0x32, generic 0x7F), text items 0x8D (sender, title, body; `TextType`), source app id 0x11 (max 127 chars), category 0x12, reply key 0x18, phone number 0x17, timestamp 0x15, notification key/id/channel 0x19-0x1B, VoIP type 0x29, picture 0x34. Length limits from `GetNotificationConstraintsRequest`. Remove single: cmd 0x06 (expand bit 120) |
| Notification icons / pictures | `svc/p2p/HuaweiP2PAppIcon` (module `hw.unitedevice.notificationpushapp`, expand bit 77), `svc/datasync/HuaweiDataSyncNotificationPictures` (bit 256) | Icons uploaded per app |
| Canned replies on the watch | `svc/p2p/HuaweiP2PCannedRepliesService` | Module `hw.unitedevice.smsquick`, package `com.huawei.watch.home`; commands 7001 query, 7002 update, 7003 connect; 10 slots (`getCannedRepliesSlotCount`); defaults "OK", "Yes", "No"; expand bit 82 |
| Reply sent from the watch | `pkt/Notifications.NotificationReply.ReplyResponse` (cmd 0x10), `SendSMSReplyAck`, `HuaweiNotificationsManager.onReplyResponse` | Emits `GBDeviceEventNotificationControl.REPLY`; only when expand bit 73 (`supportsNotificationsReplyActions`) |
| Calls | `svc/requests/SendNotificationRequest.buildNotificationTLVFromCallSpec`, `StopNotificationRequest`, `pkt/Calls.java`, `svc/AsynchronousResponse.handleCallControls` | Incoming call = notification type 0x01; accept/start = stop notification with type `startCall` (0x0D) or `stopNotification` (0x0C). **Watch buttons: service 0x04 cmd 0x01, TLV 0x01 = 0x02 accept, 0x01 reject** -> `GBDeviceEventCallControl` ACCEPT/REJECT |
| Native music remote | `pkt/MusicControl.java`, `svc/requests/SetMusicRequest`, `SetMusicStatusRequest`, `svc/HuaweiSupportProvider.onSetMusicState/onSetMusicInfo/sendSetMusic`, `AsynchronousResponse.handleMusicControls` | Service 0x25. **Watch opens Music: cmd 0x01 (status request); phone answers 0x7F = 0x000186A0 and sends MusicInfo cmd 0x02 (artist, song, play state, max volume, current volume).** **Watch buttons: cmd 0x03, TLV 0x01 = 1 play, 2 pause, 3 previous, 4 next, 5 volume up, 6 volume down; TLV 0x02 = absolute volume.** Requires service 0x25 cmd 0x02 (`supportsMusic`) |
| Music transfer to watch | `svc/HuaweiMusicManager`, `SendMusicOperation`, `GetMusicList`, `GetMusicPlaylist…`, `GetMusicInfoParams`, `GetExtendedMusicInfoParams`, `dev/HuaweiMusicUtils` | Service 0x25 cmds 0x04-0x0D |
| Weather | `svc/HuaweiWeatherManager`, `SendWeather{Current,Forecast,Start,Device,Error,Support…}Request`, `pkt/Weather.java` | Service 0x0F (unit, forecasts, moon, tides, UV, hourly) |
| Alarms | `svc/requests/AlarmsRequest`, `GetEventAlarmList`, `GetSmartAlarmList`, `pkt/Alarms.java` | Service 0x08: 5 event alarms + 1 smart alarm (position 0) |
| Calendar push | `svc/p2p/HuaweiP2PCalendarService` | Module `hw.unitedevice.calendarapp`, package `com.huawei.ohos.calendar`; needs P2P (service 0x34 cmd 0x01) and expand bit 171 or 184 |
| Contacts | `SendSetContactsRequest`, `GetContactsCount`, `pkt/Contacts.java`, `svc/p2p/HuaweiP2PContactsService` | Service 0x03; max from device; P2P sync module `hw.unitedevice.contactsapp` (bit 271), UI limit 20 |
| Camera remote | `pkt/CameraRemote.java`, `SendCameraRemoteSetupEvent`, `AsynchronousResponse.handleCameraRemote`, `HuaweiSupportProvider.onCameraStatusChange` | Service 0x01: setup cmd 0x2A (enable/started/stopped); **watch events cmd 0x29: 1 open camera, 2 take picture, 3 close** -> `GBDeviceEventCameraRemote`. Needs cmd 0x29 in the service table |
| Find phone / find watch | `pkt/FindPhone.java` (service 0x0B), `StopFindPhoneRequest`, `AsynchronousResponse.handleFindPhone`; find device via `svc/datasync/HuaweiDataSyncFindDevice` (bit 79) | Watch -> phone start/stop; phone -> watch ring |
| GPS to the watch | `SendGpsDataRequest` (0x18 cmd 0x03), `SendGpsStatusRequest` (0x18/0x02), `GetGpsParameterRequest` (0x18/0x01), `SendGpsAndTimeToDeviceRequest` (0x18/0x06), `pkt/GpsAndTime.java`; `HuaweiSupportProvider.setGps/onSetGpsLocation` | Phone GPS streamed during workouts when enabled |
| GPS assistance | `svc/HuaweiEphemerisManager`, `SendEphemeris*` requests, `pkt/Ephemeris.java`, `EphemerisFileUpload.java` | Service 0x02 |
| Turn-by-turn navigation | `svc/p2p/HuaweiP2PDirection` | Module `com.huawei.maps.app`, package `com.huawei.ohos.maps.app`; JSON `{distance, iconId, roadName[]}` every 3 s |
| Time, units, language | `SetTimeRequest`, `SetTimeZoneIdRequest`, `SetDateFormatRequest`, `SetLanguageSettingRequest`, `setTemperatureUnit`, `SendCountryCodeRequest`, `SetWearLocationRequest`, `SetActivateOnLiftRequest`, `SetNavigateOnRotateRequest`, `SendDndAddRequest/SendDndDeleteRequest`, `SetNotificationRequest`, `SetWearMessagePushRequest` | Service 0x01 and 0x0C |
| Health data sync | steps/calories (`FetchActivityData`), sleep (`HuaweiTruSleepParser`, `HuaweiSleepSessionProvider`), stress (`HuaweiStressParser`), SpO2 (`HuaweiSpo2SampleProvider`), heart rate, HRV, temperature, ECG (`HuaweiEcgFileParser`), sleep apnea, emotion | Service 0x07, 0x17, 0x20, 0x23 and DataSync (0x37) |
| Realtime data | realtime heart rate toggle (0x07 cmd 0x1C, `devicesettings_huawei_heart_rate_realtime`), `SendNotifyHeartRateCapabilityRequest` (0x17 cmd 0x17) | General realtime workout streaming to the phone UI is not implemented |
| Workouts | `svc/HuaweiWorkoutSyncManager`, `HuaweiWorkoutGbParser`, `pkt/Workout.java`, `GetWorkoutCapability` | Service 0x17; recorded workouts with GPS/PDR files |
| App install / list / start / delete | `svc/HuaweiAppManager`, `GetAppInfoParams`, `GetAppNames`, `SendAppDelete`, `dev/HuaweiBinAppParser`, `HuaweiInstallHandler`, `pkt/App.java` | Service 0x2A; file upload service 0x28 (`HuaweiUploadManager`, `SendFileUploadInfo/Hash/Chunk/Complete/Ack`) |
| Watch faces | `svc/HuaweiWatchfaceManager`, `GetWatchfacesList`, `GetWatchfaceParams`, `SendWatchfaceOperation`, `SendWatchfaceConfirm`, `dev/HuaweiInstallHandler`, `HuaweiGpxRouteInstallHandler`, `pkt/Watchface.java` | Service 0x27 + upload 0x28. Broken on HarmonyOS 6.1 (section 5.3) |
| Firmware | `svc/HuaweiOTAManager`, `HuaweiFwHelper`, `pkt/OTA.java` | Service 0x09 |
| Routes / tracks / maps | `svc/p2p/HuaweiP2PFitnessData` (`hw.unitedevice.fitness`), `HuaweiP2PTrackService` (`hw.unitedevice.track`), `HuaweiP2PMapkitService` (`hw.unitedevice.mapkit`, bit 201) | GPX routes, course tracks, offline maps |
| Other P2P modules | `HuaweiP2PBatteryService` (`com.huawei.BatteryEventMgr`), `HuaweiP2PScreenshotService` (`hw.unitedevice.screenshot`), `HuaweiP2PDataDictionarySyncService` (`hw.unitedevice.datadictionarysync`: sleep, temperature, HRV, emotion, altitude, blood pressure, sleep apnea) | Via `HuaweiP2PManager` |
| Stock data | Not present | searched `p2p/` and `requests/` for stock/market: nothing |

### 3.3 Direct answers

- **(a) Native music remote: yes.** Service 0x25 as described above; the same mechanism Huawei's article describes for the watch's Music card on iPhone. (VERIFIED in source)
- **(b) Call accept/decline from the watch: yes.** Service 0x04 cmd 0x01, value 2 = accept, 1 = reject. (VERIFIED in source)
- **(c) Calendar and weather push: yes.** Calendar over P2P module `hw.unitedevice.calendarapp`; weather over service 0x0F. (VERIFIED in source)
- **(d) Location/GPS to the watch: yes.** Service 0x18 plus navigation over P2P. (VERIFIED in source)
- **(e) Alarm sync: yes.** Service 0x08, five event alarms plus one smart alarm; alarms are read on connect and written from the phone. (VERIFIED in source)
- **(f) Canned replies: yes.** The quick-reply list is written to the watch through P2P module `hw.unitedevice.smsquick`; replies chosen on the watch come back on service 0x02 cmd 0x10. Both are gated by expand-capability bits the Fit 4 has to report. (VERIFIED in source; whether Fit 4 firmware 6.1.0.117 reports bits 73/82 is UNKNOWN)
- **Fit 4 specific gaps:** nothing is hard-coded; the Fit 4 is "unknown support / experimental" upstream; watch faces fail on 6.1; everything else depends on the capability tables the watch returns (UNKNOWN until logged on the device; HuaSideload's `HUASIDELOAD_DIAG=1` prints them).

---

## 4. Wear Engine for lite wearables

### 4.1 The channel

- **P2P is not its own GATT service.** It is Huawei link-protocol service ID **0x34**, command **0x01** (`pkt/P2P.java`), carried inside `HuaweiPacket` frames (magic 0x5A, service/command IDs, TLVs, CRC16). Over BLE the frames go through service **FE86**, write **FE01**, notify **FE02** (`0000FE01-0000-1000-8000-00805F9B34FB` form). Over BR/EDR they go through the RFCOMM "Private COM" channel. Slicing: default slice size 0xF4 (244 bytes) per frame, negotiated in link parameters (`HuaweiPacket.ParamsProvider.slicesize`). (VERIFIED in Gadgetbridge and HuaSideload)
- P2P TLVs: 0x01 command (1 ping, 2 data, 3 ack, 4 get version), 0x02 sequence, 0x03 source package, 0x04 destination package, 0x05/0x06 fingerprints, 0x07 payload, 0x08 code. Gadgetbridge codes: 0xC9/0xCA ping ok, 0xCF ok, 0xD1 success, 0xD2 failure, 0xCC no data, 0xCD unsupported. (VERIFIED in source)
- Huawei's Wear Engine SDKs do not publish UUIDs: the Android/iOS SDKs route through Huawei Health (iOS: authorisation redirects into Health; error codes "Huawei Health not installed/logged in"; `LSApplicationQueriesSchemes` = `wearenginesdk`, `huaweihealthwearengine`, `huaweischeme`). (VERIFIED: https://github.com/Explore-In-HMOS/wear-engine-ios-to-watch-file-message `WearEngineSDK.framework/Headers/WESP2PMessage.h`, `WESAuthClient.h`)

### 4.2 Limits and timing

| Item | Finding | Confidence | Source |
|---|---|---|---|
| Max message | "The maximum size of a message is 1 KB. If the size of a message exceeds the limit, the message can be divided into several packets or files (with each no larger than 4 MB) can be sent instead." | VERIFIED | https://developer.huawei.com/consumer/en/doc/connectivity-Guides/send-message-0000001052460491 |
| Files | Watch -> phone up to 4 MB, one file of a type at a time. iOS SDK: "only supports P2P message communications … but not file transfers" | VERIFIED | same; https://developer.huawei.com/consumer/en/doc/connectivity-Guides/phone-send-message-ios-0000001875158886 |
| Throughput | No official figure. Huawei's iOS sample sends "long messages" as 900-byte chunks 50 ms apart (upper bound ~18 KB/s if sends were instant). HuaSideload's own measurement: about 0.3 s round trip per message. LIKELY a few KB/s in practice; **UNKNOWN** officially | sample VERIFIED; real rate UNKNOWN | sample `hmosdemos/managers/WearEngineManager.swift` `sendLongMessage`; HuaSideload `docs/DEVELOPMENT.md` |
| Receive path | Watch registers a receiver; "advised to call the unregisterReceiver method in or before the onDestroy lifecycle"; received files land in `internal://app/` | VERIFIED | send-message guide |
| Trust list | `setPeerPkgName` + `setPeerFingerPrint` (SHA-256, no colons); devices before HarmonyOS 2.0 use `config.json` meta-data `supportLists` = "package:fingerprint" (max 255 chars) | VERIFIED | send-message guide; sample `entry/src/main/config.json` |
| Phone OS seen from watch | `wearengine.getPeerDevice` returns `mOsType` 1 = Android/HarmonyOS, 2 = iOS | VERIFIED | https://developer.huawei.com/consumer/en/doc/connectivity-Guides/obtain-phone-system-0000001192285154 |

### 4.3 Starting the app, background, lifecycle

- **The phone can start a watch app with ping.** "If the deviceType of the wearable JS app contains liteWearable, the app can be installed on a lite smart wearable (sports watch) … Use the ping method on the phone to start the wearable app." Ping codes: 200 not installed, 201 installed but not running, 202 running; from the watch: 204 phone app missing, 205 present. After the start "the app needs to register a message listener … wait until the watch-based app is started before sending". (VERIFIED: send-message guide; iOS guide; SDK headers)
- iOS SDK: ping only phone -> watch, not the reverse. (VERIFIED: iOS guide)
- **Foreground requirement.** Huawei FAQ, error 206 causes: "The lite wearable device's app is not running in the foreground. There is no registered message receiver … The message sent is empty." (VERIFIED: https://developer.huawei.com/consumer/en/doc/connectivity-Guides/faq-0000001050818031)
- **Watch-initiated messages while in the background: UNKNOWN / LIKELY unreliable.** No Huawei page says it works; the FAQ above implies it does not. Searched: Wear Engine guides and FAQs, Huawei developer search API ("lite wearable lifecycle background", "onVisibleInBackground").
- **Launch by other events (timer, alarm, sensor): UNKNOWN.** Only the phone ping is documented.
- **Lifecycle (ArkUI.Lite, official).** App (`app.js`): `onCreate`, `onDestroy` ("The app exits"). Page: `onInit`, `onReady`, `onShow`, `onHide`, `onDestroy`. Sequences: open A `onInit -> onReady -> onShow`; open B on A `onHide -> onDestroy` (A is destroyed); back to A `onInit -> onReady -> onShow`; exit `onHide -> onDestroy`; hide `onHide`; re-show `onShow`. "Do not perform complex, time-consuming operations in a lifecycle function." (VERIFIED: https://developer.huawei.com/consumer/en/doc/harmonyos-references/js-lite-framework-lifecycle)
- **Timers with the screen off: UNKNOWN** (no official statement). Related, VERIFIED: `brightness.setKeepScreenOn` "On Lite Wearables … can only prevent the system from turning off the screen due to inactivity timeout (automatic). It cannot prevent screen-off caused by user actions (such as covering the screen) or the end of the keep-screen-on period" (https://github.com/openharmony/docs/blob/master/en/application-dev/reference/apis-basic-services-kit/js-apis-system-brightness.md). Huawei's sample calls `setKeepScreenOn` "so that the screen doesn't turn off during the test" (sample `mainPage.js`).

### 4.4 JS modules on lite wearables

Official ArkUI.Lite reference: https://developer.huawei.com/consumer/en/doc/harmonyos-references/arkui-js-lite-comp (Framework Description, Container/Basic/Canvas components, Global APIs, FA model). Modules marked "For lite wearables, this module is constantly maintained and available" in the OpenHarmony reference (https://github.com/openharmony/docs/tree/master/en/application-dev/reference):

| Module | Status | APIs |
|---|---|---|
| `@system.battery` | VERIFIED lite | `getStatus` (charging, level) |
| `@system.brightness` | VERIFIED lite | `getValue/setValue/getMode/setMode/setKeepScreenOn` |
| `@system.device` | VERIFIED lite | `getInfo` |
| `@system.file` | VERIFIED lite | `move copy list get delete writeText writeArrayBuffer readText readArrayBuffer access mkdir rmdir` |
| `@system.geolocation` | VERIFIED lite | `getLocation`, `subscribe`, `getLocationType` |
| `@system.sensor` | VERIFIED lite | accelerometer, compass, proximity, light, step counter, barometer, **heart rate**, **on-body state**, device orientation, gyroscope |
| `@system.storage` | VERIFIED lite | `get set clear delete` |
| `@system.vibrator` | VERIFIED lite | `vibrate` |
| `@system.app`, `@system.router`, `@system.configuration`, `@system.prompt`, `@system.fetch`, `@system.network`, `@system.notification` (`show`), `@system.cipher`, `@system.request` | Present in the reference without the lite policy line | `app.getInfo/terminate`, `router.push/replace/back/clear/getParams`, `configuration.getLocale`, `prompt.showToast/showDialog`, `fetch.fetch`, `network.getType/subscribe` |
| `@system.wearengine` | Huawei-only, VERIFIED in Huawei's SDK wrapper | `getWearEngineVersion setPackageName setFingerprint detect subscribeMsg unsubscribeMsg sendMsg uploadFile getPeerDevice` (older firmware: `FeatureAbility.*`) |
| `@system.timer`, `@system.audio`, `@system.record`, `@system.volume`, `@system.bluetooth` | Not in the current reference. Fit 3 owners report `@system.bluetooth` is `undefined` | UNKNOWN |
| `@system.sensorlite`, `@system.messagingservice`, `@system.wearable`, `@system.cyfsource` | No trace in Huawei docs or GitHub code search | UNKNOWN; probably not real module names |

- **Crown / rotary input: an official API exists, but the Fit 4's firmware is probably too old for it.** `setMonitorForCrownEvents(handler)` and `clearMonitorForCrownEvents()`, "supported since API version 24", `SystemCapability.ArkUI.ArkUI.Lite`, FA model only, one monitor per page, set in `onShow`, "Only devices equipped with a rotating crown are supported". Event fields `timestamp`, `angularVelocity`, `degree` (positive = counter-clockwise). The Fit 4 has a rotating crown (official specs), **but testers report the Fit 4 on 6.1.0.117 identifies as "HarmonyOS 6.1.0(23), Lite Wearable API 23"** (project issue #7). API 23 < 24, so the crown monitor is LIKELY unavailable until a newer firmware; built-in components (slider, lists) may still react to the crown. (VERIFIED API text; availability on this firmware UNKNOWN / LIKELY no) https://developer.huawei.com/consumer/en/doc/harmonyos-references/js-lite-common-monitorcrownevents
- **Swipes:** HML `onswipe` with `e.direction`; the standard exit is a right swipe -> `app.terminate()` (Huawei sample `index.js`, `mainPage.js`). (VERIFIED in sample)
- **Images / canvas:** ArkUI.Lite has image and canvas components. HuaSideload's testing: lite `canvas` has no `clearRect`, `fillText` needs a font family, images are compiled to `.bin`. A Fit 3 project: RegExp disabled in JerryScript. (Project reports, not independent)
- **Heap / memory limits: UNKNOWN officially.** The only number found is the ace_engine_lite **simulator** default: 64 KB (range 48-512 KB) (`frameworks/tools/qt/simulator/entry/simulator_config.h`). The real device heap is set by the vendor build. Searched: Huawei developer search, OpenHarmony docs, ace_engine_lite.
- **Internet from a watch app:** `@system.fetch` goes through Huawei Health's bridge (Fit 3 project: HTTPS only, about 7 KB buffer), so it does not work with HuaSideload alone. (LIKELY; community report)

---

## 5. WATCH FIT 4 hardware and HarmonyOS 6.1

### 5.1 Hardware (VERIFIED, https://consumer.huawei.com/en/wearables/watch-fit4/specs/ unless noted)

- 43.0 x 38.0 x 9.5 mm, about 27 g, aluminium case.
- Sensors: accelerometer, gyroscope, **magnetometer (compass)**, ambient light, optical heart rate, **barometer**. No temperature, ECG or depth sensor (those are on the Pro: https://consumer.huawei.com/en/wearables/watch-fit4-pro/specs/; QQ News: the Pro is the first Fit with an ECG sensor).
- **Speaker and microphone: yes.** GNSS L1 + L5 (GPS, GLONASS, Galileo, BDS, QZSS).
- **Buttons: "Home Button (Rotating Crown) and Side Button".** Screenshot = press Up and Down (product page). Up button opens the app list; crown adjusts volume on some watches (music article).
- Battery: up to 10 days max, 7 days typical, **4 days with AOD**, so an always-on display exists.
- System requirements: Android 8.0+ / iOS 13.0+.
- Raise-to-wake: not named in the official material; the compatibility table lists "touch to light up the screen". Gadgetbridge has `SetActivateOnLiftRequest` for Huawei watches. LIKELY available.
- Button shortcuts: UNKNOWN (the Fit 5 table lists "shortcut bar customisation"; the Fit 4 table does not).

### 5.2 Voice assistant on an iPhone

- The Fit 4 compatibility table has **no voice assistant row at all**; the Fit 5 table has "AI Voice" (also on iOS). Speech-to-text needs "a HUAWEI phone running EMUI 10.1 or later". (VERIFIED statements)
- Conclusion: the Fit 4 has **no usable voice assistant on iOS** (LIKELY none on any phone for this generation).

### 5.3 HarmonyOS 6.1 restrictions

- **Watch faces need a Huawei server signature.** Gadgetbridge issue #6005 (https://codeberg.org/Freeyourgadget/Gadgetbridge/issues/6005, read 2026-12-18), maintainer analysis of Huawei Health traffic: Health sends watch-face id, version, device and account data to Huawei's server and receives `{"content":{"huid","hitopId","version","deviceId","watchContentHash","status","recycle"},"contentSign"}`; the JSON (about 1155 bytes) is sent in service 0x27 cmd 0x03 ("activate", operation 1) tag 0x08 **before** the upload through service 0x28. "contentSign - is a RSA content sign. We can't do nothing with it without private key. I suppose it hosted on the Huawei side." "It is not depend on account region. All regions affected." "Installation path without signature checks completely removed from 6.1 firmware." Replaying a capture "does not work too" because per-connect server data is used in the check. "Firmware also signed with private key." (VERIFIED as the maintainers' finding; a EU/Germany GT 6 owner confirms it is not China-only.) The project's README reports the same on the Fit 4: faces transfer but never appear.
  - Unconfirmed leads in the same issue: installing in sleep mode makes faces appear until restart; "WristMirror" resource-replacement method (https://github.com/Escosis/WristMirror). (UNKNOWN)
- **Third-party apps: still installable with a debug profile on 6.1.** App install is service 0x2A/0x28 with the signed `.bin` (signing chain in section 6). The catch is the device ID: the installer checks the **"developer UDID"**, the value Huawei Health computes only for the package `com.huawei.deveco.assistant`, namely `SHA256((serial_number + mac_address) without colons)` upper-case hex, where the MAC is the one sent during security negotiation (service 0x01 cmd 0x33 tag 0x09), not the BLE MAC in tag 0x22. With that UDID in the debug profile, a Fit 4 (codename `Seiya-B19F`, firmware 6.1.0.117(SP20C00M05patch01), HarmonyOS 6.1.0(23), "Lite Wearable (type 38)", ProductType 100, DeviceIdType 1) installed, updated and launched a test app from the iPhone; a Fit 4 Pro (`Seiya-B29W`) is on the same firmware. With the other UDID the install fails with status 103 at 10%. (Huawei docs VERIFIED for the signing chain; UDID derivation and Fit 4 success = project's own issue #7, reverse-engineered from the Huawei Health Android app by a tester, confirmed on a GT 7 as well: https://github.com/burak4arslan/huawei-watch-sideload-ios/issues/7)
- **Dual-mode note:** since DevEco Studio 26.0.1 a lite app can be pushed to "wearables that support dual modes (Standard mode and Battery saver mode) … debugging is not supported … only manual signing"; UDID via `hdc shell hidumper -s 4606 -a "-b hybrid mcuUdid"`. Whether the Fit 4 is such a device: UNKNOWN. (VERIFIED text: https://developer.huawei.com/consumer/en/doc/harmonyos-guides/ide-run-device)

---

## 6. Signing lite-wearable apps

All VERIFIED on official pages unless noted.

| Item | Finding | Source |
|---|---|---|
| What is needed | Keystore `.p12` + CSR (DevEco "Build > Generate Key and CSR" or `hap-sign-tool.jar generate-keypair` / `generate-csr`), then in AppGallery Connect a **debug certificate** (`.cer`) and a **debug profile** (`.p7b`); sign with `SHA256withECDSA` (`hap-sign-tool.jar sign-app`). The profile carries bundle name, certificate and the **device list** | https://developer.huawei.com/consumer/en/doc/harmonyos-guides/ide-signing-manual ; HuaSideload `docs/DEVELOPMENT.md` 2.1 for the command-line form (project doc) |
| Manual install | "An app signed with the release certificate and profile cannot be manually installed on a wearable. It can only be installed after being released to AppGallery. In the development and debugging phases, only apps that are manually signed with the debug certificate and profile can be installed on a wearable." | https://developer.huawei.com/consumer/en/doc/huaweihealth-Guides/configure-signature-info-0000002376394481 |
| Debug certificate validity | "for a developer who has completed identity verification, the debug certificate is valid for **one year**. For a developer who has not completed identity verification, the debug certificate is valid for **14 days**." "Each account can request up to three debug certificates." | https://developer.huawei.com/consumer/en/doc/app/agc-help-debug-cert-0000002283256797 |
| Debug profile | Up to 100 profiles per app; one profile can list up to 100 devices; "A profile becomes effective once it is successfully requested"; editing devices generates a new profile; updating the certificate requires a new profile. No validity period stated | https://developer.huawei.com/consumer/en/doc/app/agc-help-debug-profile-0000002248181278 |
| Devices | "An account can register a maximum of 100 devices each year." UDID = 64 characters | https://developer.huawei.com/consumer/en/doc/app/agc-help-add-device-0000002283189937 |
| Getting the UDID of a lite wearable | Official route: a Huawei/Android phone with **HUAWEI DevEco Assistant** (tab "Lite Wearable") + Huawei Health; after pairing it shows the UDID. Newer watches (Fit 4, GT 7) check a different "developer UDID" in the profile; HuaSideload computes it as SHA-256 of serial number + pairing MAC (project's own reverse engineering of Huawei Health, section 5.3) | same page; HuaSideload issue #7 (project finding) |
| What happens on expiry | "Once the certificate expires, the app can no longer be properly signed for debugging." Whether an installed app stops launching when the certificate/profile expires was not stated | debug certificate page |
| Release path | Exists but is gated: "If you have not passed identity verification or have passed identity verification but have not been invited to use HarmonyOS-related services, you can only access functions for developing and debugging HarmonyOS apps but cannot perform HarmonyOS release operations." Invitation by e-mail to agconnect@huawei.com (one to three working days). Release = signed `.app` to AppGallery Connect | https://developer.huawei.com/consumer/en/doc/connectivity-Guides/app-release-0000001051058047 |
| Install checks the watch makes | From the OpenHarmony lite installer (`gt_bundle_installer.cpp`, read by the HuaSideload author): progress 10% = signature/profile check (UDID, package name, certificate), 50% = package content (icon, `version.code` must increase, same certificate for updates) | project documentation only (LIKELY) |

---

## Confidence gaps

1. **Latest Fit 4 firmware version and release notes** (UNKNOWN). The Gadgetbridge issue links Fit 4 firmware packages but the versions are in an image. No Huawei release-notes page for Fit 4 firmware was found through support search.
2. **Which expand-capability bits Fit 4 firmware 6.1.0.117 reports** (UNKNOWN): this decides reply actions, canned replies, contacts sync, calendar (171/184), app icons, notification pictures, offline maps. Needs a diagnostic log from the watch.
3. **Watch app behaviour when the screen is off or another app is in front** (UNKNOWN): timers, listener delivery, watch-initiated sends. Huawei only says the app should be "running in the foreground" (error 206) and documents `onHide`/`onDestroy`.
4. **JS heap size and CPU budget on the Fit 4** (UNKNOWN); only the simulator default (64 KB) is documented upstream.
5. **JS audio playback/recording APIs on the Fit 4** (UNKNOWN): `@system.audio`/`@system.record` are not in the current OpenHarmony or Huawei reference.
6. **Crown events on the Fit 4 with HarmonyOS 6.1.0.117** (LIKELY unavailable): the official monitor API is "since API version 24" and the watch reports API 23. Whether built-in components still respond to the crown is UNKNOWN.
7. **Default name suffix rule** (LIKELY): three hex digits = end of the MAC, per the project's own code; no Huawei source.
8. **AVRCP / A2DP on iPhone, LE Audio** (UNKNOWN / LIKELY none): only "BR + BLE" is published; A2DP absence is the project's observation.
9. **DND sync, raise-to-wake, button shortcuts, voice assistant** for the Fit 4 on iOS: not in the official table (UNKNOWN or LIKELY).
10. **HealthKit types beyond weight and workouts** (UNKNOWN).
11. **What happens to an installed debug app when the certificate or profile expires** (UNKNOWN).
12. **Whether the Fit 4 is a "dual-mode" wearable** for DevEco Studio 26.0.1 push (UNKNOWN).
13. **Realistic P2P throughput** (UNKNOWN officially; project measurement ~0.3 s per round trip).
14. **Workarounds for 6.1 watch faces** (UNKNOWN): sleep-mode install and WristMirror are unverified leads from issue #6005.
15. Sources marked "project's own" (HuaSideload README/DEVELOPMENT.md, note-fit3) are first-hand but not independent of the project.

Scratch material left for follow-up reading: `/tmp/hua-research/gadgetbridge` (clone at 708e60d), `/tmp/hua-research/repos/` (Huawei Wear Engine samples for iOS and lite wearable, HuaSideload upstream clone, gadgetbridge.org `pages` branch, note-fit3), `/tmp/hua-research/ohdocs/` (OpenHarmony `@system.*` references), `/tmp/hua-research/pages/` (fetched Huawei pages as text).
