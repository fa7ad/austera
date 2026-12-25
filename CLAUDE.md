# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Austera is a macOS 13+ menu bar app (AppKit, no SwiftUI, no storyboards) that controls a paired Sony WH-1000XM4 headset over classic Bluetooth RFCOMM. Built with xcodebuild from an XcodeGen `project.yml` (app target `Austera`, hosted unit-test target `AusteraTests` using swift-testing), no dependencies. `Austera.xcodeproj` is generated: edit `project.yml`, never the project file. A fork of Borea, renamed; licensed AGPL-3.0 because the protocol support is ported from Gadgetbridge, with Borea's zlib notice kept in `LICENSE-zlib`.

## Commands

```sh
Scripts/build.sh                         # xcodegen + Debug build → build/Build/Products/Debug/Austera.app
Scripts/build.sh --run                   # build and launch (kills a running Austera first)
Scripts/build.sh --test                  # protocol encode/decode tests (no hardware needed)
Scripts/build.sh --test -- '-only-testing:AusteraTests/decodesSettings()'   # one test
Scripts/build.sh Release
AUSTERA_DEBUG=1 build/Build/Products/Debug/Austera.app/Contents/MacOS/Austera   # verbose protocol logs to stderr
Scripts/package.sh <version> [--sign-notarize]   # Release zip in dist/; optionally Developer ID + notarized
```

Signing: `Config/Signing.xcconfig` signs ad-hoc (what CI uses) and includes the gitignored `Config/Local.xcconfig`, which sets the owner's Apple Development team. `--sign-notarize` overrides with "Developer ID Application" and needs the `austera-notary` notarytool keychain profile (or `NOTARY_PROFILE`). Hardened runtime is on for Release only, because Debug hosts the test bundle. `main.swift` skips the app delegate when `XCTestConfigurationFilePath` is set, so tests don't connect to the headset.

CI (`ci.yml`) installs XcodeGen and runs tests plus a Release build. Pushing a `v*` tag makes `release.yml` publish an ad-hoc signed zip; the notarized one is uploaded over it by hand. Update `CHANGELOG.md` for user-visible changes.

Anything beyond encode/decode needs real hardware: a WH-1000XM4 paired in System Settings. `Support/Info.plist` (`LSUIElement`, `NSBluetoothAlwaysUsageDescription`) only applies inside the bundle, so prefer running the built `.app` when debugging connection issues.

## Protocol reference

Command layouts come from Gadgetbridge's `SonyProtocolImplV1.java` (WH-1000XM4 uses protocol v1; its capability list is in `SonyWH1000XM4Coordinator.java`), and expected bytes from `SonyProtocolImplV1Test.java`. When adding a feature, port the request/reply layout from there and add its fixture to `Tests/AusteraTests`.

Gadgetbridge is not always right for this firmware (3.0.1): touch panel is sub-ID `d1` (Gadgetbridge's `d2` is multipoint), and the speak-to-chat query reply has `00` in byte 2. Verify against the headset: run with `AUSTERA_DEBUG=1` to log every frame, or capture Sony's Android app with the phone's Bluetooth HCI snoop log (`adb bugreport`, then `FS/data/misc/bluetooth/logs/btsnoop_hci.log`; the control channel is RFCOMM 9). The `d0 <id>`/`d1 <id>` capability reply names each `d6`/`d8` sub-ID (e.g. `TOUCH_PANEL_SETTING`). Never send command `22` on this protocol: it powers the headset off.

## Architecture

`main.swift` starts `NSApplication` with `.accessory` policy (no Dock icon). `AppDelegate` owns one `SonyBluetoothClient` and one `MenuController`.

- **`SonyProtocol.swift`**: pure, tested. Framing: `0x3E` + escaped(`dataType, seq, len(4B BE), payload, checksum`) + `0x3C`; checksum is the byte sum; `0x3C`–`0x3E` are escaped as `0x3D, byte & 0xEF`. Data types: `0x01` ACK, `0x0C` command 1, `0x0E` command 2 (only voice guidance). Request builders return `SonyRequest`; `decode(_:into:)` applies a reply/notification (get code +1 / +3) to `HeadsetSettings` and returns a `SonyMode` if the frame reports one. `HeadsetToggle` drives every on/off setting generically (title, key path, request).
- **`SonyBluetoothClient`**: connection + state. Finds the paired device by name containing `WH-1000XM4`, finds Sony's service via SDP by a fixed UUID, opens RFCOMM, then queues the init handshake (`00 00`) followed by `SonyProtocol.initialQueries`.
  - Send queue: one request in flight; the next goes out only after the headset ACKs, and the outgoing sequence number is taken from that ACK. No ACK within 1s → resend, dropped after 3 attempts. Queued requests with the same `SonyRequest.key` replace each other, so slider drags don't pile up.
  - Every non-ACK incoming frame is ACKed; a frame identical to the previous one (same seq + payload) is a retransmission and ignored.
  - Threading: Bluetooth I/O, the queue and parsing run on a private serial `queue`; `mode`, `settings` and `connectionState` are mutated on main.
  - Optimistic UI: setters update `mode`/`settings` immediately. `setMode` also records a `pendingMode` for 0.7s, during which notifications of a *different* mode kind are ignored as stale.
  - Battery comes from the headset (notifications plus a 60s query).
- **`MenuController`**: builds the `NSStatusItem` menu from hand-laid-out `NSView` menu items (330pt wide): status header, `ModePickerView`, ambient slider + Focus on Voice (ambient mode only), Wind Noise Reduction (noise mode only; wind shares the "Noise" segment), volume. `menu.autoenablesItems = false`, so `isEnabled` is set explicitly. `refreshMenu()` re-reads all client state on any callback.
- **`HeadsetSettingsMenu`**: Speak-to-Chat, Equalizer (presets + `EqualizerBandsView` sliders) and Headset Settings submenus, plus the NC Optimizer item. Items stay disabled until the headset has reported that setting (`nil` in `HeadsetSettings`).
- **`VolumeController`**: sets `kAudioDevicePropertyVolumeScalar` on the headset's own Core Audio device (Bluetooth transport, name contains `WH-1000XM4`), not the default output, so it works when the system output is an aggregate containing the headset. macOS forwards that to the headset over Bluetooth absolute volume, so Sony's protocol volume command (`0xa6`–`0xa9`) is deliberately not used. Slider is disabled when the headset isn't an audio device.
- **`Log`**: `Log.debug` prints only when `AUSTERA_DEBUG=1`; all output goes to stderr with a `[Austera]` prefix.
