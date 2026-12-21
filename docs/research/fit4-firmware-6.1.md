# Huawei Watch Fit 4 — HarmonyOS 6.1 firmware research (2026-12-21)

## The update

- Latest rollout for the Watch Fit 4 / Fit 4 Pro: **HarmonyOS 6.1, firmware 6.1.0.117** (staged
  since ~April 2026, global rollout June 2026).
- The field watch (SYA-B09) runs **6.0.0.23 (SP5C00M03)** — HarmonyOS 6.0, one minor version
  behind, so the notification is for 6.1.

## What breaks for third-party companions

**Watch-face installation (.hwt) is dead on 6.1.** Documented by Gadgetbridge:
- Known issue on gadgetbridge.org: "HarmonyOS 6.1 and later are unable to install watchfaces."
- Issue #6005 (open) + #6199 (closed as duplicate): the watch accepts the upload (progress bar
  completes) but the face never appears. Maintainer investigation: Huawei changed the flow in the
  firmware — custom faces now require a **signature that only Huawei's servers can produce**; the
  "install without signature check" path was removed. Maintainer conclusion: dead end without a
  private-key leak or firmware jailbreak.
- Reporters: firmware **before 6.0.0.328** still installs .hwt normally — the field watch
  (6.0.0.23) is in the working range today.
- A third-party repository (WristMirror) claims a resource-replacement workaround; unverified.

**Our exposure:** the app's watch-face upload (0x27/0x28 .hwt path) uses the same protocol as
Gadgetbridge, so 6.1 is expected to break that feature the same way.

## Everything else

No documented 6.1 breakage for pairing, notifications, alarms, contacts, calendar (P2P), weather,
music card, find-phone/find-watch, heart-rate stream, screenshots or HealthKit. Gadgetbridge's
docs hedge "this might also apply to other recent firmware updates from 2026 onward", but the
only confirmed casualty is the watch-face signature path.

New 6.1 features are mostly cosmetic or **Android-only** (remote shutter, AI voice, voice-to-text
when paired with Android). Nothing in 6.1 benefits an iPhone companion.

## Update constraints

- Update notifications **cannot be disabled** (Huawei support: "Notifications for wearable system
  updates cannot be disabled. Version rollback is not supported after an update.").
- Rollback after updating is impossible.

## Recommendation

Do not install 6.1 while custom watch-face uploads matter; the update adds nothing an iPhone
companion needs and permanently removes the unsigned-install path. If it is ever installed, the
expected casualty is watch-face installation; the rest of the app's protocol surface has no known
6.1 regression.

Sources: gadgetbridge.org "Huawei / Honor gadgets" known issues; Codeberg Gadgetbridge issues
#6005, #6199, #6098, #5968; huaweicentral.com (HarmonyOS 6.1 feature pack); Huawei support pages on
wearable updates.