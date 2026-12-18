<p align="center">
  <img src="docs/images/banner.png" alt="Droidbar. Every Android device. One click away. Connect, mirror and control from the Mac menu bar." width="100%">
</p>

<p align="center">
  <a href="https://github.com/hkrobotics/droidbar/tags"><img src="https://img.shields.io/github/v/tag/hkrobotics/droidbar?label=version&color=3b82f6" alt="Latest version"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-111827" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Swift-6-f05138" alt="Swift 6">
  <img src="https://img.shields.io/badge/signed%20%26%20notarized-yes-22c55e" alt="Signed and notarized">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/hkrobotics/droidbar?color=6b7280" alt="License"></a>
</p>

# Droidbar

A macOS menu-bar app for connecting to and mirroring Android devices over Wi-Fi or USB, and for starting Android emulators and iOS simulators. It drives [scrcpy](https://github.com/Genymobile/scrcpy) and `adb` for you, so you never type a serial, a port or a flag.

```sh
brew install --cask hkrobotics/tap/droidbar
```

<p align="center">
  <img src="docs/images/features.png" alt="Droidbar features: one-click mirroring, 44 MB of memory while idle, use the Device as a speaker, camera or keyboard and mouse, wireless reconnection, App Windows, notifications, developer tools, and a 2.9 MB download" width="100%">
</p>

## What it does

**Connect**

- Finds and reconnects to known Devices without reading the Wireless debugging port off the phone.
- Pairs by code, scans the network, or adds a Device by IP.
- Can keep a Device reachable on a fixed port (5555) until it restarts.

**Mirror**

- One click mirrors a Device. Named Profiles (Everyday, Crisp and your own) hold the scrcpy options; each Device can override audio, Always on Top, screen off and stay awake.
- Opens a single Android app in its own Mac window, or an empty desktop to open apps on.
- Mirror All, and a keyboard shortcut for the Device you used last.

**Use the Device as**

- **Sound:** hear the Device on the Mac without a mirroring window.
- **Camera:** the Device's camera in a window, with 1×, 2× or 5× zoom.
- **Keyboard & Mouse:** control a USB-connected Device with the Mac's keyboard and mouse.

**Everyday tools**

- Screenshots (to a file or the clipboard), recording, and recording in the background.
- Send files, install APKs, type the Mac's clipboard text on the Device, grab the latest photo or screenshot.
- Phone notifications on the Mac, with per-app muting.
- Phone controls, such as dark mode and keeping the Device awake.

**For developers**

- Port Reverses, shared or per Device, re-applied on every connection.
- Live app log, deep links, clear app data, uninstall, clean status bar for screenshots.
- Custom Commands in the menu.
- Android emulators and iOS simulators: boot, cold boot, shut down, wipe.

## Light on your Mac

Droidbar is a native AppKit and SwiftUI app, with no Electron and no background helper of its own.

| | |
|---|---|
| Memory while idle | 44 MB |
| CPU while idle | 0.0% (0.03 s of CPU time over 2 minutes) |
| Threads while idle | 4 |
| Installed size | 5.7 MB |
| Download | 2.9 MB |

Measured on version 0.4.3, on an Apple M4 running macOS 27.2, with the app open in the menu bar and no Device connected. Mirroring itself is done by scrcpy, which uses its own memory and CPU while a window is open.

## Install

```sh
brew install --cask hkrobotics/tap/droidbar
```

This also installs scrcpy. Droidbar needs `adb` as well; if you don't have the Android SDK, install it with:

```sh
brew install --cask android-platform-tools
```

Requires macOS 14 or later. The app is signed and notarized. To update, run `brew upgrade --cask droidbar`.

Settings live in `~/.config/droidbar/config.json`, a plain file you can edit by hand or keep in your dotfiles.

## Build from source

Needs Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
xcodegen generate
xcodebuild -project Droidbar.xcodeproj -scheme Droidbar -configuration Release -derivedDataPath build build
open build/Build/Products/Release/Droidbar.app
```

Logic tests: `cd Core && swift test`. The design is in [docs/SPEC.md](docs/SPEC.md) and the vocabulary in [GLOSSARY.md](GLOSSARY.md).
