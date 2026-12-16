# Install the Phase 1 companion platform IPA via Signulous

This is the Phase 1 foundation build: existing HuaSideload features plus the
companion platform/Echo diagnostic service. It contains **no watch app changes
and no Spotify integration**.

## Artifact

- File:
  `/Users/kserdi/Documents/HuaweiWatchSideloading/huawei-watch-sideload-ios/build/HuaSideload-1.5.3-platform-unsigned.ipa`
- Size: ~2.4 MB
- SHA-256:
  `91a53a16eedfa29c422db14d5b3663b7562757d1d25639333122921affdd5a1c`
- Bundle ID: `com.example.huasideload` (same as the installed app)
- Version: `1.5.3` (build `14`) — same app identity as the installed version
- Signing: **unsigned**; Signulous supplies the signature at install time.
  No provisioning profile, signature, password or secret is embedded.

Verify on the Mac before uploading:

```bash
shasum -a 256 \
  "/Users/kserdi/Documents/HuaweiWatchSideloading/huawei-watch-sideload-ios/build/HuaSideload-1.5.3-platform-unsigned.ipa"
```

The hash must match the value above.

## Before installing

1. Keep the app currently installed on the iPhone; **do not delete it first**.
2. Keep the rollback IPA unchanged:
   `build/HuaSideload-1.5.3-baseline-unsigned.ipa`
   (SHA-256 `6f7bc310684af697bccc4fda63866911c77c1da0a0452a35af02d229d9a209bd`).
   Your original iCloud IPA is also untouched.
3. Unlock the iPhone and keep it near the Mac/online. Confirm it is the same
   registered device (`Dimitar's iPhone`, iPhone 17) in Signulous.
4. This build has the same bundle ID and version as the installed app
   (`com.example.huasideload`, 1.5.3 build 14). That is intentional, so it
   installs **over** the existing app and can retain pairing Keychain entries,
   UserDefaults and imported watch apps. If Signulous/iOS reports that the same
   version is already installed, capture the exact message and stop; do not
   delete the app. We can bump the build number in the next build.

## Signulous steps

1. Open the Signulous dashboard for the registered iPhone.
2. Choose **Upload custom IPA** (or the equivalent custom app/IPA upload).
3. Select
   `/Users/kserdi/Documents/HuaweiWatchSideloading/huawei-watch-sideload-ios/build/HuaSideload-1.5.3-platform-unsigned.ipa`.
4. Select the registered iPhone (`Dimitar's iPhone`).
5. Choose **Sign App**. If Signulous asks which signing identity/certificate to
   use, use the same one used for the currently installed HuaSideload (or the
   default active Signulous certificate if only one is offered).
6. Choose **Install App**. When prompted to replace/update the existing
   HuaSideload, **install over it**. Do not uninstall or delete the app, do not
   use "Forget pairing", and do not reset the watch.

## After installing — checks for Phase 2

Open HuaSideload and report each item:

- [ ] App launches without crashing.
- [ ] Existing screens/tabs look unchanged: Watch, Install, Health, Features,
      Log; existing settings and layout are intact.
- [ ] Features tab shows a new **Companion services** section:
      - **Echo (diagnostics)** with its toggle on by default;
      - **App permissions** explaining that no verified watch apps exist yet
        (this is expected in Phase 1).
- [ ] Watch pairing/connection state on the Watch tab is still present
      (or note the exact state if re-pairing is requested).
- [ ] Imported watch apps in Install are still listed (if any were present).
- [ ] Existing Bluetooth/reconnect/background behavior still works as before
      (basic check: lock/unlock, background/foreground, watch remains connected).
- [ ] No unexpected signing/installation error in Signulous or on the iPhone.

Do not test watch-app communication yet — there is no `companion.js` or watch
test page in this phase. That is Phase 3 after Phase 2 sign-off.

## If something regresses (rollback)

1. Do not delete the app.
2. Upload
   `build/HuaSideload-1.5.3-baseline-unsigned.ipa`
   (the clean upstream build from Checkpoint 1) to Signulous.
3. Sign with the same identity and install **over** the same bundle ID.
4. Report what failed and what state remains after rollback (pairing, imported
   apps, permissions). This information is required for Phase 2 sign-off.

## What was validated on the Mac before delivery

- `swift test`: 131 tests, 0 failures (90 upstream + 34 platform + 7 adaptive
  policy).
- `xcodegen generate` succeeds with bundle ID `com.example.huasideload`.
- Unsigned Release archive succeeds (`ARCHIVE SUCCEEDED`).
- IPA layout is `Payload/HuaSideload.app` with only the expected app files.
- `Info.plist`: bundle ID `com.example.huasideload`, version `1.5.3` (14),
  `UIBackgroundModes = [bluetooth-central, audio, voip]`,
  `NSBluetoothAlwaysUsageDescription`, no `CFBundleURLTypes` (no URL scheme
  before Phase 4).
- `codesign` reports the app is not signed; no `embedded.mobileprovision`,
  `_CodeSignature` or secret/config/signing files are inside the IPA.
- The built binary contains the `HuaSideloadPrivateFeatures` Objective-C class
  metadata (the existing runtime hook) and the platform/Echo strings.

Post-Signulous signature, entitlements, URL scheme (when added in Phase 4) and
on-device behavior are verified in Phase 2/4; they cannot be verified unsigned
on this Mac.
