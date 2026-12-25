# Austera
🌬️ macOS menu bar app for Sony WH-1000XM4 headsets: noise cancelling, Speak-to-Chat, equalizer and more. Forked from [Borea](https://github.com/SapphoSys/borea).

## Build
Needs Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
`Scripts/build.sh` generates `Austera.xcodeproj` from `project.yml` and builds into `build/`.

```sh
./Scripts/build.sh            # Debug → build/Build/Products/Debug/Austera.app
./Scripts/build.sh --run      # build and launch
./Scripts/build.sh --test     # unit tests
./Scripts/build.sh Release
```

### Signing
Builds are signed ad-hoc by default. To sign with your Apple Development identity, which also
keeps macOS's Bluetooth permission across rebuilds:

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig   # then set DEVELOPMENT_TEAM
```

### Release
```sh
./Scripts/package.sh 0.2.0                   # dist/Austera-0.2.0-macOS.dmg
./Scripts/package.sh 0.2.0 --sign-notarize   # Developer ID signed, notarized and stapled
```

`--sign-notarize` needs a Developer ID Application certificate and a notarytool profile, created once:
`xcrun notarytool store-credentials austera-notary --apple-id <apple id> --team-id <team id>`.
Pushing a `v*` tag makes CI publish an ad-hoc signed build; replace it with the notarized DMG using
the `gh release upload` command `package.sh` prints.

## Debugging
Run Austera with the `AUSTERA_DEBUG=1` flag to receive debug logs.

```sh
AUSTERA_DEBUG=1 build/Build/Products/Debug/Austera.app/Contents/MacOS/Austera
```

## License
Austera is licensed under the GNU Affero General Public License v3.0 (see `LICENSE`), because its
headset protocol support is ported from [Gadgetbridge](https://codeberg.org/Freeyourgadget/Gadgetbridge),
which is AGPL-3.0. Austera is a fork of Borea, whose code was released under the zlib License;
that notice is kept in `LICENSE-zlib`.

## References
- https://codeberg.org/Freeyourgadget/Gadgetbridge
- https://github.com/Plutoberth/SonyHeadphonesClient
- https://helpguide.sony.net/mdr/wh1000xm4/v1/en/contents/TP0002752772.html
- https://www.sony.com/electronics/support/wireless-headphones-bluetooth-headphones/wh-1000xm4/specifications
