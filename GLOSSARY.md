# droidbar

A macOS menu-bar app for finding, connecting to, pairing and mirroring Android devices on the desk, over Wi-Fi or USB, and for starting Android emulators and iOS simulators.

## Devices

**Device**:
One physical Android device, identified by its hardware serial number. It stays the same Device whatever its address or transport.
_Avoid_: Phone (a Device may be a TV), serial, endpoint

**Known Device**:
A Device droidbar remembers between launches, with its nickname, last address and per-device settings.
_Avoid_: Saved device, favourite

**Pending Device**:
An IP added by hand that has never been Connected, so it has no serial number yet. It becomes a Known Device the first time it connects.
_Avoid_: Manual device, placeholder

**Kind**:
Whether a Device is a Phone or a TV. Detected from the Device, with a manual override; it only picks sensible defaults.
_Avoid_: Type, category

**Virtual Device**:
An Android emulator or iOS simulator on this Mac. It can be started and stopped but is never Paired, Scanned or given a Pinned Port.
_Avoid_: Emulator or simulator as the general word, AVD

**Address**:
The IP and port where a Device can be reached right now. It changes; the Device does not.
_Avoid_: Device ID, endpoint

## Lifecycle

**Discovered**:
Seen on the network or found by a Scan, not necessarily trusted.

**Paired**:
The Device trusts this Mac for Wireless debugging. Done once per Device and Mac, with a pairing code or QR code. Says nothing about USB.
_Avoid_: Connected (different state), authorized

**Connected**:
adb has a live connection to the Device right now, over Wi-Fi or USB. A USB-connected Device is Connected whether or not it is Paired.
_Avoid_: Paired, online, attached

**Mirroring**:
A scrcpy session is running for the Device.
_Avoid_: Casting, streaming, session

## Mirroring

**Profile**:
A named set of mirroring options with a purpose, such as Everyday or Gaming, shared across Devices. Each Known Device has a default Profile.
_Avoid_: Preset, config, flags

**App Window**:
One Android app running on its own virtual screen, shown in a resizable Mac window. The Device's own screen stays free.
_Avoid_: App mirror, desktop mode, virtual display

**Desktop**:
An App Window with no app: an empty virtual screen to work in.
_Avoid_: Second screen, DeX

**Notification Mirroring**:
A Device's opt-in setting that shows the notifications it receives as Mac notifications.
_Avoid_: Notification sync, forwarding

## Reaching devices

**Pinned Port**:
A Device's opt-in setting that keeps classic adb listening on port 5555. Unencrypted; droidbar re-applies it after the Device reboots.
_Avoid_: tcpip mode, fixed port, 5555 mode

**Scan**:
Probing an Address range for an open debugging port. Automatic Scans only touch the last known IP of Known Devices; scanning a whole subnet is always an explicit action.
_Avoid_: Discovery (that includes listening for announcements), sweep

**Auto-connect**:
A Known Device's setting, on by default. When off, the Device stays listed but droidbar never connects to it or Scans for it unasked.
_Avoid_: Enabled, active

**Forget**:
Removing a Known Device and everything remembered about it.
_Avoid_: Delete, unpair (the Device may still trust this Mac)

**Port Reverse**:
An opt-in rule that makes a port on the Device reach the same port on the Mac. Kept as a shared list plus per-Device extras, and re-applied on every connect.
_Avoid_: Port forwarding (that is Mac to Device), tunnel

**Custom Command**:
A shell command the user defines that appears in a Device's or Virtual Device's menu.
_Avoid_: Script, action, shortcut
