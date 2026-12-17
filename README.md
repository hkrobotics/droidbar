# Droidbar

A macOS menu-bar app for connecting to and mirroring Android devices over Wi-Fi or USB, and for starting Android emulators and iOS simulators.

- Finds and reconnects to known devices without reading the Wireless debugging port off the phone.
- Mirrors with [scrcpy](https://github.com/Genymobile/scrcpy), using named Profiles and per-device options.
- Pairing by code, optional fixed port 5555, port reverses, custom commands, screenshots, recording and APK install.

## Install

```sh
brew install --cask hkrobotics/tap/droidbar
```

This also installs scrcpy. Droidbar needs `adb` as well; if you don't have the Android SDK, install it with:

```sh
brew install --cask android-platform-tools
```

Requires macOS 14 or later. The app is signed and notarized. To update, run `brew upgrade --cask droidbar`.

Settings live in `~/.config/droidbar/config.json`.

## Build from source

Needs Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
xcodegen generate
xcodebuild -project Droidbar.xcodeproj -scheme Droidbar -configuration Release -derivedDataPath build build
open build/Build/Products/Release/Droidbar.app
```

Logic tests: `cd Core && swift test`. The design is in [docs/SPEC.md](docs/SPEC.md) and the vocabulary in [GLOSSARY.md](GLOSSARY.md).
