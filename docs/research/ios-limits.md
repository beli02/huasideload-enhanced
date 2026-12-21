# iOS limits for a sideloaded (Signulous-signed, non-jailbroken) companion app for Huawei Watch Fit 4

Research date: 2026-12-18. Current iOS generation at research time: iOS 26 (2025) and iOS 27 (2026, "Golden Gate"). The target app: Swift, bundle `com.example.huasideload`, deployment target iOS 17, signed by Signulous (developer/enterprise-style signing, no App Store review, no jailbreak). Talks to the watch over BLE (Huawei Wear Engine P2P-style, ≤1000 B JSON frames, ~360 ms RTT, 1 request in flight); watch is also paired as an HFP hands-free device.

Each finding has: **Verdict** (PUBLIC API / PRIVATE API that works on stock non-jailbroken sideloaded apps via dlopen / NEEDS SPECIAL ENTITLEMENT / IMPOSSIBLE), **Confidence** (VERIFIED with source / LIKELY / UNKNOWN), and sources.

---

## Hardest walls (TL;DR)

1. **Reading other apps' notifications**: no public API on any iOS 17–27. The only non-jailbreak route is the **MFi/iAP ANCS GATT route, which requires an MFi authentication coprocessor in the *accessory* — i.e. the watch, not the app**. An app on the phone cannot read notifications. (Q1)
2. **Reading other apps' Now Playing metadata**: no public API. Private `MediaRemote.framework` works only when private MediaRemote entitlements are injected into the signed binary; Apple has been enforcing entitlement checks since ~iOS 16–17 and tightened in iOS 18. Status on iOS 26/27: not confirmed. (Q2)
3. **Observing cellular calls (state + caller ID) and answering/hanging up**: not possible with public API; CXCallObserver sees only your own app's calls. Answering a cellular call is impossible for third parties on all versions. (Q3)
4. **Programmatic Siri**: impossible, all versions including iOS 26/27. You can only *expose* App Intents for Siri to call. (Q8)
5. **Sending SMS/iMessage/WhatsApp/Telegram with zero user interaction from your app**: impossible directly; only Shortcuts automations can send iMessage silently ("Show When Run" off), and your app can only *launch* Shortcuts into the foreground. (Q9)
6. **Controlling the stock Camera app shutter**: impossible publicly; private HID injection needs platform entitlements that developer/enterprise signing cannot grant. (Q10)
7. **Wallet/Apple Pay, NFC card emulation, Find My network for your own device, auto-unlock, Handoff to non-Apple watches**: all closed. Find My needs MFi hardware certification; no app-level API. (Q15)
8. **VoIP background mode**: you cannot keep a long-running background "call" alive without actually reporting a CallKit call or using PushKit; iOS kills apps that get VoIP pushes without reporting a call. (Q4/Q5)
9. **Focus / DND state**: `INFocusStatusCenter` requires `com.apple.developer.focus-status`, which needs a per-App-ID approval request to Apple; sideloaded/free-signed apps can't get it. (Q6)
10. **TrollStore-style arbitrary entitlements** would solve several walls, but TrollStore is capped at iOS ≤ 17.0 (CoreTrust bug patched 17.1+), so it is not an option on a modern device. (Q5)

---

## Q1. Reading OTHER apps' notifications

- **Public API**: **IMPOSSIBLE** — **VERIFIED** (absence). `UNUserNotificationCenter` only surfaces *your own app's* notifications. There is no NotificationListenerService equivalent. Apple exposes other apps' notifications only to accessories via ANCS. Sources: https://developer.apple.com/documentation/usernotifications , ANCS discussion https://news.ycombinator.com/item?id=43401245
- **Private API from a sideloaded app**: **UNKNOWN / LIKELY IMPOSSIBLE**. I searched for any private framework (SpringBoard/BaseBoard/`UserNotificationsUIKit`) usable from a stock app to read notification content; no working, documented sideload solution found. Jailbreak tweaks use SpringBoard hooks, which are not available without jailbreak.
- **Shortcuts personal automation trigger**: **PUBLIC (system feature, not an app API)** — **VERIFIED for iOS 27, NOT available on iOS 26 and earlier**. MacRumors (Sept 2026, iOS/macOS 27 Golden Gate): "Shortcuts automations can now be triggered simply by taking a screenshot or receiving a notification". Apple's Shortcuts guide also lists "a notification being received" as a trigger in its current (iOS 27-era) documentation. Whether the automation receives the notification's *content* (title/body) or just the triggering app is **UNKNOWN**. Sources: https://www.macrumors.com/2026/09/17/new-features-changes-macos-27/ , https://www.macrumors.com/guide/ios-27-shortcuts/ , https://support.apple.com/guide/shortcuts/add-automations-apdfbdbd7123/ios , user report: https://www.reddit.com/r/actualbudgeting/comments/1wi33mv/
  - Consequence for HuaSideload: on iOS 27 you could have the user build a Shortcuts automation "when notification from [app] arrives → run shortcut that pings HuaSideload" (e.g. via App Intent or URL). This is per-app manual setup, not a general listener.
- **MFi/iAP accessory route**: **NEEDS MFi HARDWARE CERTIFICATION (effectively IMPOSSIBLE for your app; possible for the watch)**. Apple Notification Center Service (ANCS) is a GATT service iOS exposes over BLE; per Apple's Accessory Design Guidelines / MFi Accessory Interface Specification, accessories using ANCS must contain an Apple Authentication (MFi) coprocessor. Your *app* cannot register itself as a "virtual accessory" — the BLE peer must be the physical device. If the Watch Fit 4's firmware implements ANCS/AMS (Huawei watches paired with iPhones do receive notifications), the notifications arrive at the watch directly from iOS, mediated by Huawei Health pairing only for configuration. Sources: MFi Accessory Interface Spec for Apple Devices R2: https://www.scribd.com/document/325596037/MFi-Accessory-Interface-Specification-for-Apple-Devices-R2 , iAP2 auth guide: https://www.scribd.com/document/861042852/iap2 , Apple Platform Security Guide: https://help.apple.com/pdf/security/en_US/apple-platform-security-guide.pdf , ANCS overview: https://www.slideshare.net/slideshow/a-quick-look-at-ancs-apple-notification-center-service/48109137
- **What Garmin/Fitbit/Zepp/Huawei Health actually forward**: they don't read notifications at the app level on iOS; the *watch hardware* subscribes to iOS's ANCS over BLE and fetches attributes (app id, title, subtitle, message, date) and can perform positive/negative actions (dismiss). The companion app only handles pairing/config/permission. Content-level replies are Apple-ecosystem-only, which is why Garmin/Huawei on iOS cannot do canned text replies. **LIKELY–VERIFIED**. Sources: ANCS discussion https://news.ycombinator.com/item?id=43401245 , Huawei-on-iOS limits (no quick replies on iOS, Android-only): Reddit r/smartwatch reports and Huawei setup guides surfaced in search; e.g. "HUAWEI Watch Fit 5 Pro – enable notifications on iPhone" (YouTube), Reddit "Just bought Huawei Fit 4 Pro for iPhone" — no stable URLs, LIKELY.
- **Design implication**: the watch should consume ANCS itself (it likely already does when paired via Huawei Health). Your app cannot improve on that; at most it can relay *its own* notifications.

## Q2. Reading/controlling other apps' media (Now Playing)

- **MPNowPlayingSession (iOS 16+)**: **PUBLIC API** — **VERIFIED**: it manages Now Playing info and remote commands for *your own app's* multiple players only; it cannot enumerate, read, or control other apps. Sources: https://developer.apple.com/documentation/mediaplayer/mpnowplayingsession , WWDC "Explore media metadata publishing and playback interactions".
- **MPRemoteCommandCenter**: **PUBLIC API** — **VERIFIED semantics**: commands (play/pause/next/prev/seek) are delivered to whichever app is currently the system Now Playing app (last one to publish now-playable content); your app receives them only while it owns Now Playing. There is no public API to query another app's metadata. Source: https://developer.apple.com/documentation/mediaplayer/mpremotecommandcenter
- **WWDC 2026 "Meet the Now Playing framework"**: new Swift framework for *publishing* your own sessions — not a reader. **VERIFIED (exists), UNKNOWN (any read side)**. Source: surfaced via https://developer.apple.com/videos/ search.
- **MediaRemote.framework (private)**: **PRIVATE API that works only WITH INJECTED ENTITLEMENTS** on stock iOS.
  - iOS 16.x/17: Apple began enforcing MediaRemote entitlements on device; log lines like `[MRNowPlaying] ... application does not contain entitlement` and `Ignoring setPlaybackState because application does not contain the entitlement`. Sideloaded apps break unless the entitlements (`com.apple.mediaremote.get-now-playing-info`, `com.apple.mediaremote.set-playback-state`, etc.) are added to the app before signing; community workaround is a **paid developer account + manual entitlement injection** before signing. **VERIFIED**. Sources: https://www.reddit.com/r/sideloaded/comments/1b7j0wi/been_having_issues_with_a_couple_of_apps , https://www.georgegarside.com/blog/ios-add-custom-entitlement/ , private-entitlement reference databases tracking iOS 9–18 entitlements exist (e.g. newosxbook.com "OS X & iOS Entitlement Database", Theos entitlements repo); exact MediaRemote entitlement keys are listed there — I did not fetch the raw plist in this pass.
  - iOS 18: security research notes indicate playback state remains queryable and media commands are accepted from unprivileged processes, while *registering as the now-playing app* requires entitlements; Apple tightened checks around this era. **LIKELY**. Sources: https://github.com/timb-machine-mirrors/dmaynor-apple-vuln-research/blob/main/PROGRESS.md , https://www.reddit.com/r/sideloaded/comments/1vuekvu/
  - iOS 26/27: **UNKNOWN** — I searched for specific confirmations of MediaRemote (info reading or command sending) working or broken on iOS 26/27 from sideloaded apps; nothing conclusive found. Plan for breakage.
  - macOS parallel worth knowing: macOS 15.4+ entitlement-checks `mediaremoted` clients, breaking `MRMediaRemoteGetNowPlayingInfo` from apps; adapter projects work around it via entitled system binaries (iOS has no such escape). Sources: https://github.com/ungive/mediaremote-adapter , https://github.com/nohackjustnoobb/media-remote
- **Open-source sideload apps using MediaRemote on stock iOS**: **UNKNOWN**. Most open-source MediaRemote projects (ungive/mediaremote-adapter, ejbills fork, nohackjustnoobb/media-remote) are **macOS**. Cowabunga Lite / Nugget / SparseBox / LiveContainer do *backup/eligibility/signing* tricks, not MediaRemote. The concrete iOS evidence found is community: r/sideloaded users adding MediaRemote entitlements with paid certs (e.g. ArcticSign) for sideloaded YT Music/Spotify mods; iOS-version confirmations beyond "iOS 17/18" were not found.
- **Practical verdict for HuaSideload**: metadata + control = **NEEDS SPECIAL ENTITLEMENT (private, injectable at signing time)**; works iOS 17–18 per community evidence, **UNKNOWN for 26/27**. Requires Signulous to sign the binary with the injected MediaRemote entitlements — verify with them.

## Q3. Observing/controlling cellular calls; AVRCP/HFP

- **Observe cellular call state**: **IMPOSSIBLE (public)**. `CTCallCenter` is deprecated (iOS 10+) and only delivered events while foreground; `CXCallObserver` (iOS 13+) reports **only your own app's CallKit calls**, not cellular/FaceTime/others. **VERIFIED**. Sources: https://developer.apple.com/documentation/callkit/cxcallobserver (scope: "observes the calls *made by your app*"), headers archive for private CallHistory.framework: https://headers.alexandra.lu/ (referenced in search).
- **Caller identity**: for *your* reported calls only. For identifying numbers in the Phone app, Call Directory extension can add identification/labels for numbers you know — it does not give you incoming caller info in real time. **LIKELY–VERIFIED**. Source: https://developer.apple.com/documentation/callkit/cxdirectoryextension
- **Private CoreTelephony** (e.g. `CTCall` state, dial/facetime-ish private calls): **UNKNOWN** for stock iOS 17–27; last credible reports are old; no evidence of a working sideload path found in this research.
- **Answer/hang up/place cellular calls**: **IMPOSSIBLE**. No API to answer/end cellular calls. `tel:` URL opens the Phone app/dialer with user confirmation and only works from the foreground (background app has no permission to open URLs meaningfully). **LIKELY–VERIFIED** (Apple URL scheme docs: https://developer.apple.com/documentation/uikit/core-app/linking-to-other-apps ; community).
- **AVRCP / HFP buttons from the watch**: **SYSTEM BEHAVIOR, no app needed** — **VERIFIED/LIKELY**. When the watch is paired as an HFP/AVRCP Bluetooth accessory, iOS itself handles AVRCP transport commands and forwards them to the current Now Playing app via that app's `MPRemoteCommandCenter`; play/pause/next/prev/seek on the watch speaker's buttons control iPhone media with no companion app involved. HFP call answer/reject buttons are handled by iOS telephony directly. Sources: https://developer.apple.com/documentation/mediaplayer/mpremotecommandcenter , AVRCP overviews surfaced in search (naenka.com blog, etc. — LIKELY).
  - Implication: **media control from the watch works today, for free**, regardless of your app. Your app only needs to *know* it happened (hard — see Q2) — you cannot intercept AVRCP for your own routing.

## Q4. CallKit and PushKit rules

- **Reporting an incoming call without VoIP push**: **PUBLIC API, allowed** — **VERIFIED**. `CXProvider.reportNewIncomingCall` needs no push; the app must merely be running (foreground, or woken by any background mode — BLE event, audio session, push). No rule forces VoIP-push-only reporting. iOS 26-era note: newer CallKit adds transaction-based reporting (`CXCallTransaction` / `reportNewIncomingTransaction`) — semantics same requirement. Sources: https://developer.apple.com/documentation/callkit/cxprovider , community summaries in search.
- **VoIP push must produce a CallKit report**: **VERIFIED** — since iOS 13, receiving a PushKit VoIP push without immediately reporting a CallKit call gets the app **killed** ("Killing app because it never posted an incoming call... after receiving a PushKit VoIP push"), enforced through iOS 17+; guideline violations also kill App Store eligibility (irrelevant for sideload). Sources: Apple docs https://developer.apple.com/documentation/pushkit/pushkit-supporting-voip , community summaries.
- **Using the CallKit audio session with a Bluetooth HFP watch**: **PUBLIC API, VERIFIED**. On `provider(_:didActivate:)` you receive the `AVAudioSession` you may play/record through; the system routes to the paired HFP device (watch speaker + mic) exactly as for native calls. Do not configure/activate your own session during a CallKit call; gate your engine on the didActivate/didDeactivate callbacks. Sources: https://developer.apple.com/forums/tags/avaudiosession?page=2 , https://developer.apple.com/forums/tags/avaudiosession?page=3 , https://pub.dev/packages/gravix_rtc/versions/0.14.0 , https://code.eigin.ai/dev/eigin/-/work_items/243 ("CallKit routes audio to [BT watch] via HFP, making the watch the mic/speaker just like a native phone call"), https://fixedseed.com/blog/meta-rayban-display/building-the-atlas-ios-app (BT glasses mic = HFP input).
- **"Fake call" apps**: well-established pattern (many App Store apps report incoming CallKit calls not tied to real VoIP); **LIKELY** safe technically — on sideload there is no review, only the technical kill-switch above which you avoid by not using VoIP pushes for non-call purposes. **LIKELY**.
- **LiveCommunicationKit (iOS 18+)**: exists as a parallel framework for communication apps; details for sideload use **UNKNOWN** — not researched further.

## Q5. Background execution and entitlements available to sideloading services

- **CoreBluetooth state restoration (`bluetooth-central`)**: **PUBLIC API** — **LIKELY–VERIFIED**. When iOS relaunches/awakens your app for a central event, you get the standard short background budget (~10 s, extendable with `beginBackgroundTask` to ~30 s); ordinary `URLSession` requests complete fine inside it (368 ms RTT is well within). Use a background `URLSession` if you need more. Must re-init `CBCentralManager` with the same restoration identifier and handle `willRestoreState`. Sources: https://developer.apple.com/documentation/corebluetooth/cbcentralmanagerdelegate/centralmanager(_:willrestorestate:) , community summaries in search (exact 10 s figure is community lore; Apple does not publish a number — LIKELY).
- **Background audio (silence-keeping)**: **PUBLIC API** — **VERIFIED** mechanics, **LIKELY** rejection only on App Store (irrelevant for sideload). `UIBackgroundModes: audio` + an active audio session keeps the app running indefinitely; silent audio is the classic trick; battery cost; Apple kills review-wise, not technically. No dedicated source found beyond general practice — mark LIKELY.
- **Location updates (`location`)**: **PUBLIC API** — **VERIFIED**. With `allowsBackgroundLocationUpdates` + permission, continuous GPS works indefinitely; battery cost significant (relevant for own turn-by-turn, Q14).
- **VoIP (`voip` background mode)**: since iOS 13 must pair with PushKit; a VoIP push without CallKit report → kill (Q4). Using `voip` mode alone as a keep-alive is dead. **VERIFIED**.
- **BGAppRefresh / BGProcessingTask**: opportunistic minutes; not user-controllable timing; processing can get multi-minute runs (often charging/overnight). **LIKELY–VERIFIED**. Source: https://developer.apple.com/documentation/backgroundtasks
- **What Signulous & co. can grant**:
  - Signulous signs with Apple-issued developer certificates on their cloud and claims "all necessary entitlements" (https://www.signulous.com). Community threads confirm UDID-registration services have historically supported HealthKit / push / Sign in with Apple (https://www.reddit.com/r/sideloaded — "Signulous NOT revoked" thread). Specific, current per-entitlement confirmation for Signulous: **UNKNOWN** — test `com.apple.developer.healthkit`, `homekit`, push, `increased-memory-limit` before building features on them.
  - Free personal accounts (AltStore/SideStore/Sideloadly): 3 apps/device, 7-day resign, App Groups and Push stripped. **VERIFIED**. Sources: https://www.reddit.com/r/AltStore/comments/11zjx4e/ , https://github.com/SideStore/SideStore
  - Paid developer program accounts keep App Groups, push, HealthKit, HomeKit, WeatherKit etc. (explicit-App-ID capabilities). **LIKELY–VERIFIED** (standard provisioning model).
  - `get-task-allow` (debugging/JIT) is a development-signing property, not present on distribution-signed apps; JIT needs special handling (AltStore JIT enables via debugger entitlement on dev-signed builds). **LIKELY**.
  - **TrollStore**: arbitrary entitlements incl. `com.apple.private.*` without jailbreak, but only iOS ≤ 17.0 (CoreTrust bug patched in 17.1+). Not an option for an iOS 17.x+–27 device. **VERIFIED**. Sources: https://github.com/iOS-TrollStore , https://trollstore.app , https://news.ycombinator.com/item?id=42860507
  - **Scarlet / ESign**: enterprise-cert repos; enterprise certs get arbitrary distribution but Apple kills certs regularly and they cannot add *restricted* entitlements Apple gates (focus-status, protected private ones). **LIKELY–UNKNOWN** (not individually researched in depth).

## Q6. System state readable by the app

- **Lock/unlock**: `UIApplication.protectedDataWillBecomeUnavailable` / `...DidBecomeAvailable` notifications fire on lock/unlock when data protection is in use. Reliability caveat: only delivered while your process can receive them (running or woken); a suspended app gets them retroactively on wake. No direct "is locked" API; you infer from current availability. **VERIFIED (mechanism) / LIKELY (reliability in background)**. Sources: https://stackoverflow.com/questions/3806455/ , Apple notification docs.
- **Battery**: `UIDevice.batteryState/.batteryLevel` + `UIDevice.batteryLevelDidChangeNotification` — **PUBLIC, VERIFIED**. Works while app runs.
- **Focus / Do Not Disturb**: `INFocusStatusCenter` (iOS 15+) requires `com.apple.developer.focus-status`, granted only after Apple approves a request form per App ID; sideloaded apps effectively cannot get it (approval tied to App Store use cases). **VERIFIED**. Source: https://developer.apple.com/contact/request/focus-status-entitlement/ , https://developer.apple.com/documentation/intents/infocusstatuscenter
- **Ringer/silent switch**: **IMPOSSIBLE (public)**; private `AVSystemController` (dlopen) historically worked — **UNKNOWN** on iOS 17–27 stock, not confirmed in this research. Also note: on iPhone 15+/iOS 17+ the "Action Button" and silent state may be observable via no public API; keep UNKNOWN.
- **Screen brightness**: `UIScreen.main.brightness` — **PUBLIC, VERIFIED** (readable and writable).
- **Connected Bluetooth audio devices**: `AVAudioSession.currentRoute` (outputs incl. `.bluetoothHFP`/A2DP) + route-change notifications — **PUBLIC, VERIFIED**. `CBCentralManager.retrieveConnectedPeripherals` for BLE GATT peers — PUBLIC. `EAAccessoryManager.connectedAccessories` only lists MFi/iAP2-protocol accessories (watch appears only if it speaks iAP; a pure BLE+HFP watch will not appear in EAAccessory). **VERIFIED**. Sources: https://developer.apple.com/documentation/avfaudio/avaudiosession (currentRoute), https://developer.apple.com/documentation/externalaccessory
- **Frontmost app**: private FrontBoard/RunningBoard APIs — **UNKNOWN**. No confirmed working stock-sideload solution found for iOS 17–27 in this research; treat as unreliable.
- **Clipboard**: reading `UIPasteboard.general` triggers the iOS 16+ system paste banner unless the user grants "Allow Paste from Other Apps" (Settings) or the read happens from a user gesture/keyboard; system controls, not entitlements. **LIKELY–VERIFIED** (iOS 16 release-notes behavior; no fresh source fetched).

## Q7. Audio output (ping iPhone, TTS, HFP routing)

- **Loud background sound ("ping my iPhone")**: **PUBLIC API — VERIFIED/LIKELY**. With the `audio` background mode and an active, non-mixable session your app can play at full volume any time it is running; if triggered by a BLE wake, you have ~10–30 s — enough for a beep (start audio immediately, then extend with `beginBackgroundTask`). Whether the sound breaks through silent mode: an app playing audio is not muted by the silent switch while its session category is `.playback` (silent switch applies to notification sounds, not active playback) — **LIKELY** (standard AVFoundation behavior; verify on device).
- **AVSpeechSynthesizer in background**: **PUBLIC API — LIKELY**. Works with the `audio` background mode while an audio session is active; keep the session running so the synthesizer isn't suspended. Community-verified pattern; no fresh iOS 26/27 source found.
- **Routing your app's audio into an existing HFP call**: **IMPOSSIBLE** for the *cellular* call's audio stream (that session belongs to the system/telephony), and you cannot inject into another app's CallKit call audio unit. You CAN run **your own CallKit call** and route its audio to the watch over HFP (Q4). **VERIFIED (mechanism)/LIKELY (absence of injection)**.

## Q8. Voice

- **On-device speech recognition from the HFP watch mic during your CallKit call**: **PUBLIC API — LIKELY, with constraints**. `SFSpeechRecognizer` with `requiresOnDeviceRecognition = true` (iOS 13+) runs on-device for supported locales; new iOS 26 `SpeechAnalyzer`/`SpeechTranscriber` APIs are Apple's replacement (details not verified here — UNKNOWN). Audio input from the watch = the CallKit-activated `AVAudioSession` (Q4) with HFP input.
  - Quality constraint: HFP is a call-codec path — narrowband 8 kHz (mSBC wideband 16 kHz when negotiated); recognition accuracy is degraded vs built-in mic; `.allowBluetooth` selects HFP (call-quality) input; recognition tasks must be restarted on route changes; SFSpeechRecognizer does not automatically pick the BT mic — you must `setPreferredInput`. **VERIFIED** (mechanics). Sources: https://shinyorg/speech (route-change restarts), https://csdcorp/speech_to_text README (BT mic handling), https://stackoverflow.com/questions/30021667 , Apple forums AVAudioSession threads.
  - Number-of-licenses: on-device recognition availability per locale/device is Apple-controlled — verify for your locales. UNKNOWN.
- **Invoking Siri programmatically**: **IMPOSSIBLE** on all versions incl. iOS 26/27 — no public or known private dlopen-able path from a stock app. iOS 26's App Intents/Apple Intelligence work in the *opposite* direction: you expose intents and Siri can invoke them (even autonomously), and iOS 26 dialog/scheme changes further deprecate URL-based automation. Private "AssistantsDK" — no evidence of usability on stock devices. **VERIFIED (absence)**. Sources: https://stackoverflow.com/questions/47073363/ , https://medium.com/@bhumibhuva18/app-intents-are-quietly-killing-url-schemes-and-ios-26-is-finishing-the-job-8821f1599267 , https://developer.apple.com/documentation/appintents

## Q9. Messaging from the app

- **MFMessageComposeViewController (SMS/iMessage)**: **PUBLIC API** — **VERIFIED**: requires user tap on Send, app must be foreground. Source: https://developer.apple.com/documentation/messageui
- **WhatsApp/Telegram**: **IMPOSSIBLE** to send programmatically; only URL schemes prefilled content requiring user confirmation. **LIKELY–VERIFIED**; search noted WhatsApp Shortcuts sending always requires confirmation.
- **Shortcuts "Send Message" without confirmation**: **VERIFIED (system feature)** — the Send Message action sends iMessage silently when its "Show When Run" is off; automations run without prompting when "Ask Before Running"/"Notify When Run" is off (iOS 17+ behavior). Sources: https://www.reddit.com/r/shortcuts/comments/1f3hch4/ , https://support.apple.com/guide/shortcuts/add-automations-apdfbdbd7123/ios
- **Launching a shortcut from your app**: `shortcuts://run-shortcut?name=...` and `shortcuts://x-callback-url/run-shortcut` **open the Shortcuts app into the foreground** — VERIFIED. x-callback returns to your app afterwards. Sources: https://support.apple.com/guide/shortcuts/run-a-shortcut-from-a-url-apd624386f42/ios , https://support.apple.com/guide/shortcuts/use-x-callback-url-with-shortcuts-apdcbd726542/ios , https://support.apple.com/guide/shortcuts/apd19ebae39d/ios
- **App Intents cross-app invocation (third-party app invoking another app's intents directly)**: **UNKNOWN** — no public API found for app→app intent invocation on iOS 18–27; app intents are invokable by system surfaces (Siri, Shortcuts, Spotlight). Assume not available; revisit iOS 27 notes.
- **Practical pattern for HuaSideload**: watch button → BLE → app opens Shortcuts (visible) which sends an iMessage; or the user pre-builds an automation. Fully silent sending from a watch button without foregrounding anything is not possible.

## Q10. Camera remote

- **Controlling the stock Camera app**: **IMPOSSIBLE** publicly; HID/volume-event injection requires platform (`com.apple.private.*`) entitlements unavailable to developer/enterprise signing. **LIKELY–VERIFIED (absence of API)**. Huawei's own iOS integration confirms this: the Fit-series camera remote "only works if you manually open the iPhone's camera app" (searched Huawei guides/Reddit; LIKELY).
- **Running your own AVCaptureSession**: **PUBLIC API** — **VERIFIED** that capture must run while foregrounded (background capture is not permitted; app can be woken and briefly capture? no — no public background camera). Volume-button-as-shutter for your *own* session: observe `AVAudioSession` output volume changes (public workaround) — **LIKELY**.
- **Low-bandwidth live preview to the watch**: your own session in foreground + JPEG frames to the watch. Bandwidth math with Wear Engine constraints (1000 B frames, ~360 ms RTT, 1 in flight): ≈ **2.7 KB/s effective** → a 160×120 grayscale JPEG (~5–8 KB) every 2–3 s at best; real "viewfinder" is not feasible over this channel; BLE as raw GATT would do ~100 KB/s+ but still not video. **VERIFIED arithmetic from given constraints**.

## Q11. Health

- **HealthKit entitlement with sideloaded signing**: HealthKit is a standard App ID capability enabled in the developer portal / Xcode (needs explicit App ID + paid account) — docs: https://developer.apple.com/documentation/xcode/configuring-healthkit-access . Whether **Signulous** provisions it: **UNKNOWN** (their marketing says "all necessary entitlements"; community threads are unsure). Test first. Clinical Health Records (`com.apple.developer.healthkit.background-delivery` / clinical types) have extra restrictions — **UNKNOWN** for sideload.
- **Writing workouts/steps/heart rate/sleep/SpO2 to Apple Health**: **PUBLIC API — VERIFIED** (`HKHealthStore.save`, HKWorkout sessions, etc.).
- **What Huawei Health iOS already syncs from Watch Fit**: steps, heart rate, workouts sync to Apple Health; sleep syncs in simplified form; **SpO2 reportedly does NOT sync** (frequent user complaint); stress/temperature/ECG: not observed syncing. **LIKELY** (App Store reviews, Reddit, YouTube setup guides; no official Huawei matrix found). Sources: https://apps.apple.com (Huawei Health reviews), Reddit r/HuaweiWatchGT threads, YouTube "HUAWEI Watch Fit 5 Pro iPhone + Apple Health" guide — no stable URLs; also https://www.reddit.com/r/smartwatch (Fit 4 Pro for iPhone thread).
- **Implication**: your app can *read* whatever Huawei Health writes into Apple Health via HealthKit (public), and write anything the watch sends you directly.

## Q12. Calendar/Reminders, AlarmKit, Weather

- **EventKit read/write in background**: **PUBLIC API — VERIFIED (API) / LIKELY (background)**. EventKit reads/writes any time your app runs; there is no EventKit push; in background you only get data during wake windows (BLE ~10–30 s) or BGTask refresh slots. Sources: https://developer.apple.com/documentation/eventkit
- **AlarmKit (iOS 26+)**: **PUBLIC framework — NEEDS its entitlement** (apps must include a dedicated AlarmKit entitlement in provisioning). Alarms break through Silent/Focus, show on Lock Screen/Dynamic Island/StandBy (and a paired Apple Watch — not your Huawei). Whether a dev-signed sideloaded app can get the AlarmKit entitlement: **UNKNOWN**. Sources: MacRumors iOS 26 AlarmKit coverage, Apple forums threads surfaced in search; docs at https://developer.apple.com/documentation/alarmkit
- **WeatherKit**: needs the WeatherKit capability on your explicit App ID with a paid developer account; JWT auth tied to the App ID — works for dev-signed (non-App-Store) apps; free accounts cannot. **LIKELY–VERIFIED**. Source: https://www.anupdsouza.com/blog/weatherkit-jwt-auth-error , https://developer.apple.com/documentation/weatherkit
- **Open-Meteo**: free, keyless weather REST API — no Apple gating at all; recommended fallback. **VERIFIED (general knowledge; open-meteo.com)**.

## Q13. HomeKit

- `com.apple.developer.homekit` is a standard, self-service capability for explicit App IDs (paid account); controlling accessories via `HomeKit` framework is public. Sideloaded dev-signed apps should work; whether Signulous provisions it: **UNKNOWN — test**. No App Store review is inherently required for the entitlement. **LIKELY (works) / UNKNOWN (Signulous)**. Sources: https://developer.apple.com/documentation/homekit , standard provisioning docs.

## Q14. Navigation

- **Reading Apple Maps navigation state**: **IMPOSSIBLE** publicly (no API); private Navigation/GeoServices frameworks — no confirmed stock-sideload path; heuristics (speed/course via CoreLocation) are the practical proxy. **VERIFIED (absence)/LIKELY (heuristics)**. Sources: search summaries incl. https://developer.apple.com/documentation/mapkit (no read-back API), DOJ context article https://www.nytimes.com/interactive/2024/03/21/technology/apple-lawsuit.html
- **Own turn-by-turn in background**: **PUBLIC API — VERIFIED** (`UIBackgroundModes: location` + `allowsBackgroundLocationUpdates`, `CLNavigationMode`-style continuous GPS on iOS 17+); battery cost is the dominant factor (continuous GPS ≈ several %/hour). Sources: https://developer.apple.com/documentation/corelocation

## Q15. Confirmations of closed systems (iOS 17–27, stock, no jailbreak)

| System | Verdict | Confidence |
|---|---|---|
| Apple Pay payments / card presentation | IMPOSSIBLE for third-party apps | VERIFIED (absence of API) |
| Wallet passes | PARTIALLY OPEN: third-party apps CAN create/add passes via PassKit | VERIFIED (PassKit public) — note this *corrects* the assumption in the question |
| NFC card emulation | IMPOSSIBLE (Core NFC = read-only tag/NDEF reading, needs NFC entitlement; no HCE) | VERIFIED |
| Find My network for your own device (watch as findable device) | IMPOSSIBLE without MFi "Find My" hardware certification; no app API | VERIFIED (HN https://news.ycombinator.com/item?id=26877484 , Apple dev forums) |
| Auto-unlock iPhone/Mac with a watch | IMPOSSIBLE (Apple Watch-only continuity protocols) | VERIFIED (absence) |
| Handoff/Continuity to non-Apple watches | IMPOSSIBLE | VERIFIED (absence) |
| Siri activation | IMPOSSIBLE (see Q8) | VERIFIED |

## Q16. Apple Watch ↔ iPhone integration benchmark (features to map against)

General knowledge (well-documented Apple feature set; no per-item source fetched — treat each line as LIKELY-VERIFIED common knowledge):

- **Notifications**: mirroring of all iPhone notifications over BLE; per-app config; content fetch (title/body) via private ANCS; **actions**: dismiss; **canned/typed replies** for Messages/Mail (typed via iPhone keyboard or scribble/voice on watch).
- **Notification reply path**: watch reply → sent as if from iPhone Messages (private Continuity, app-level impossible).
- **Calls**: incoming call UI + answer/decline; audio via HFP-to-watch (watch is an HFP device — same mechanism your project uses); Cellular calls can also go *out* from the watch (LTE models).
- **Siri**: raise-to-talk + "Siri" text queries on watch; results incl. HomeKit, messaging, timers (private system integration).
- **Now Playing**: remote screen of iPhone Now Playing (metadata + artwork + scrubber + volume); controls via AVRCP + private channel.
- **Wallet**: Apple Pay on wrist, passes (private NFC + Secure Element integration).
- **Camera Remote**: live viewfinder + shutter control of the iPhone Camera (private `CameraRemoteKit`-class integration; stock Camera app extensible only by Apple).
- **Ping iPhone / Find Watch**: bidirectional pinging (sound + flash) over the proprietary link.
- **Home control**: HomeKit accessories from wrist (public HomeKit data, private transport).
- **Weather / Calendar / Reminders / Alarms**: native complications + AlarmKit alarms ring on watch (iOS 26 AlarmKit mirrors third-party alarms to a *paired Apple Watch*).
- **Walkie-Talkie / Intercom**: push-to-talk voice over Apple's servers to other Watches.
- **Audio playback to watch**: stream Apple Music/podcasts directly (LTE/Wi-Fi models) or route iPhone audio via A2DP.
- **Health**: steps/HR/workouts/rings, Mindful minutes; Activity sharing; HR high/low notifications; fall/crash detection; ECG/SpO2/temp (hardware features).
- **Auto Unlock**: Mac unlock + Apple Pay auth via watch proximity (private).
- **Handoff**: app/website handoff to/from watch face surfaces (private).
- **Focus mirroring**: watch follows iPhone Focus state (private).
- **Photos**: synced memory photos on watch face.
- **Offline music**: Apple Music/Music app library sync to watch storage.
- **Live Activities / Smart Stack widgets**: watch-ified Live Activities from iPhone apps (public: WidgetKit for watchOS; **your Huawei cannot receive these** — no widget surface).
- **Gestures/assist**: Double Tap, AssistiveTouch, wrist gestures (hardware+OS).
- **Fall/crash detection, Emergency SOS, Medical ID**: system integration.

---

## Confidence gaps / things I could not confirm

1. **MediaRemote on iOS 26/27**: whether `MRMediaRemoteGetNowPlayingInfo` / `MRMediaRemoteSendCommand` (with injected entitlements) still work from sideloaded apps on iOS 26/27. Evidence stops at iOS 18 (community + security research). Searched: Reddit r/sideloaded, GitHub mediaremote topics, security research notes. Needs a device test.
2. **Signulous's actual entitlement matrix** (HealthKit, HomeKit, push, app groups, MediaRemote injection, custom entitlement support at all). Their site is marketing-level; community threads are dated. Searched: signulous.com, r/sideloaded. Needs a test signing.
3. **iOS 27 Shortcuts notification trigger payload**: whether the automation exposes the notification's title/body/app only, and whether a shortcut can then hand that content to another app (App Intents parameters, URL). Searched: Apple Shortcuts guide, MacRumors iOS 27 coverage.
4. **AlarmKit entitlement availability to dev-signed (non-App-Store) apps** on iOS 26/27.
5. **Private CoreTelephony / ringer switch / frontmost-app (FrontBoard/RunningBoard) status on stock iOS 17–27**: no working sideload evidence found; last credible data points are years old.
6. **Huawei Health ↔ Apple Health exact sync matrix for Watch Fit 4** (SpO2/stress/temp/ECG): sources are user reports (App Store reviews, Reddit, YouTube), not an official Huawei document; and "watch implements ANCS on iPhone" is inferred from feature behavior, not Huawei documentation.
7. **SpeechAnalyzer/SpeechTranscriber (iOS 26)** details, locale coverage, and BT-mic support: not fetched in this pass.
8. **AVAudioSession behavior vs. silent switch** for "ping" sound while backgrounded: standard-practice reasoning, not re-verified on iOS 26/27.
9. **Exact background-time budget after a CoreBluetooth wake** (10 s vs 30 s figures are community lore; Apple publishes no number).
10. **App Intents cross-app invocation** on iOS 18–27: no public API found; absence is hard to prove.
