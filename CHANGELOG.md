# Changelog

## Unreleased

- Renamed from Borea to Austera (fork); bundle ID is now `com.fa7ad.Austera` and the debug flag is `AUSTERA_DEBUG=1`
- Built with xcodebuild from an XcodeGen `project.yml` instead of SwiftPM; Developer ID signing and notarization via `Scripts/package.sh --sign-notarize`
- Releases are a DMG (drag to Applications) instead of a zip
- Relicensed under AGPL-3.0: protocol support ported from Gadgetbridge
- Wind Noise Reduction mode
- Speak-to-Chat: on/off, sensitivity, timeout, Focus on Voice
- Equalizer presets, Clear Bass and five custom bands
- DSEE Extreme, touch sensor controls, pause when taken off, power off when taken off, voice guidance toggles
- Noise Cancelling Optimizer
- Battery level and charging state read from the headset instead of macOS power reports
- Fixed: commands dropped when sent quickly (e.g. dragging a slider); commands now wait for the headset's ACK and are retried
- Fixed: missing init handshake with the headset
- Fixed: ambient level 1 switched to wind noise reduction
- Fixed: switching back to a mode within 8 seconds could be ignored

## 0.1.0 (as Borea)

- Initial native macOS menu bar app
- Connects to paired Sony WH-1000XM4 headsets over classic Bluetooth RFCOMM
- Noise Cancelling, Ambient Sound, and Sound Control Off controls
- Ambient level and Focus on Voice controls
- Battery status from macOS power reports
- macOS output volume slider
- Debug protocol logging via `BOREA_DEBUG=1`
