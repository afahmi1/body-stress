# Body Stress for Apple Watch — build and validation

**0.4.1 prototype** · standalone watchOS app built with SwiftUI, HealthKit and WidgetKit. It does not modify Morning Check or require an iPhone companion. Nothing in the app sends data off the Watch. It sends no alerts and makes no HealthKit or journal writes.

## What it shows

- **Today:** Latest scored window, its time, recent bars, and separate score versus pulse-only coverage. The score can come from earlier today. A hollow dot means pulse only; a gap is not evidence of calm.
- **Look up a time:** Choose a day and time in the past 28 calendar days. Review the matching 15-minute window, nearby windows, or the whole day. A scored window shows its quiet HRV, how it ranked against comparable history, quiet heart rate if available, and relevant movement context. A gap shows why it could not score when that is known.
- **Pause recording:** Default 1–7 a.m. local Watch time. Set **From** and **Until** in Settings (whole hours; the window can cross midnight). HealthKit can still wake the app inside the pause, but the callback returns without a HealthKit read or score. A manual refresh reviews daytime readings only. Saved sleep stages mask sleep, including naps when HealthKit has a record; there is no live sleep gate.
- **Smart Stack:** Optional recent bands and window start times. The widget is off by default in the app. It never receives raw HRV, heart rate, or pulse-only marks. It checks opt-in before loading its cache and marks derived content as sensitive. WidgetKit can retain a previously rendered view for a while after opt-out; remove the widget from the Stack for immediate hiding.

The bands describe physiology relative to previous Watch readings, **not your emotions, a cause, or a medical result**. This is a Watch-adapted algorithm, not Oura’s production score. The Watch adapter starts from recorded asleep stages, not in-bed or awake samples alone; the engine groups nearby stages into sleep windows. Previous Mac replay coverage used its original export selection, so it does not establish coverage for this adapter.

## Build with Xcode

Requires Xcode with a watchOS 27 SDK (tested with Xcode 27.2), XcodeGen 2.46+, and a watchOS 27 simulator. A compatible Watch that actually records Recovery HRV is needed for physical validation.

```sh
xcodegen generate --spec project.yml
swift test
xcodebuild -project BodyStressWatch.xcodeproj -scheme 'Body Stress' \
  -destination 'generic/platform=watchOS Simulator' \
  -derivedDataPath .build/watch-simulator build CODE_SIGNING_ALLOWED=NO
```

Open `BodyStressWatch.xcodeproj` and choose the **Body Stress** scheme. A signed device build needs a team and matching profiles for the app and widget. Register the same App Group for both IDs in Xcode Signing & Capabilities; the spec uses one YAML anchor for the entitlement and Info.plist setting. The app also requires HealthKit and HealthKit background delivery. Check the signed entitlements and embedded provisioning profiles before installing. If you regenerate the project, changes made only to generated settings can be overwritten.

If both profiles omit the shared App Group, `xcodegen generate --spec project-watch-app-only.yml` creates `BodyStressWatchAppOnly.xcodeproj`. It uses the same Watch app ID and HealthKit read/background entitlements but includes no widget or shared container. It is suitable for the first device test and can be upgraded in place after the full build is provisioned. Confirm the app and exact build on the physical Watch after installation.

The app has no HealthKit fixture or simulator import. For a no-data rendering pass in a **Debug watch simulator build**, launch with `SIMCTL_CHILD_BODY_STRESS_UI_PREVIEW=1`. `SIMCTL_CHILD_BODY_STRESS_PREVIEW_ROUTE` accepts `lookup`, `moment`, `settings`, or `widget`. The latter renders the same card inside the app, not in the actual Smart Stack host. The preview paths never read HealthKit and are compiled out of device builds. The `-bodyStressMode light` launch arguments render the Light app appearance with the system clock against a dark header.

## Physical Watch acceptance check

1. **Install and connect.** Launch on the unlocked Watch. Use **Connect Health** to review the read request. Request completion is not proof of permission; require actual Watch-origin Recovery HRV to appear. No values returned can mean unsupported hardware, denied reads, or no samples.
2. **Verify a matching timestamp.** Compare a recent Watch Recovery HRV sample with a 15-minute lookup window. Check that missing-data, moving, sleep, and post-workout states are not presented as evidence of calm. Watch **Settings** shows the newest HRV end time and the last successful check time. Their difference at a manual check is **not** measured background delivery lag.
3. **Check unattended delivery and the pause.** On the physical Watch, compare sample-end times with when new samples first become visible to the app across multiple foreground and background observations. Test a cold launch and a locked/unlocked cycle. With a temporary tracking schedule, check that Settings’ last-check time does not advance out of hours without a manual refresh, then verify that the next daytime opening backfills saved readings. Check score and pulse-only coverage separately from timing. watchOS decides when background callbacks run; do not expect one right at the start hour.
4. **Check the Smart Stack separately.** Add **Body Stress**. With sharing off, verify no bands are shown. Enable **Show bands in Smart Stack**, verify dates and gaps, check lock/redaction and expiry behavior, then disable sharing and verify that no new sensitive timeline is generated. Check the UI when Health access is revoked or shared storage fails.
5. **Validate the scoring separately.** Keep the same algorithm settings across later whole days. Compare physiological measurements, coverage, and timing separately from any felt-stress labels. Ratings, if collected later, are never inputs to the app.

Tests cover missing data, interval boundaries, day rollover, repeated daylight-saving hours, pulse-only isolation and widget ageing. Simulator previews exercise app layout without reading HealthKit. A prior app-only build was verified in a physical Watch inventory; that does not establish installation or HealthKit delivery for this build. The full Watch app and widget require profiles that grant the same App Group.
