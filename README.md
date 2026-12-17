# Droidbar

A macOS menu-bar app for connecting to and mirroring Android devices over Wi-Fi or USB, and for starting Android emulators and iOS simulators.

- Finds and reconnects to known devices without reading the Wireless debugging port off the phone.
- Mirrors with [scrcpy](https://github.com/Genymobile/scrcpy), using named Profiles and per-device options.
- Pairing by code, optional fixed port 5555, port reverses, custom commands, screenshots, recording and APK install.

## Requirements

macOS 14 or later, Xcode, and these tools installed separately:

```sh
brew install scrcpy xcodegen
brew install --cask android-platform-tools   # or the Android SDK's platform-tools
```

## Build

```sh
xcodegen generate
xcodebuild -project Droidbar.xcodeproj -scheme Droidbar -configuration Release -derivedDataPath build build
open build/Build/Products/Release/Droidbar.app
```

Logic tests: `cd Core && swift test`.

Settings live in `~/.config/droidbar/config.json`. The design is in [docs/SPEC.md](docs/SPEC.md) and the vocabulary in [GLOSSARY.md](GLOSSARY.md).
