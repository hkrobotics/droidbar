# To do

Ideas agreed as worth building, not yet designed. When one is taken up, its design goes into `SPEC.md` and it leaves this list.

## Next

- [ ] **Copy one-time codes.** When a mirrored notification contains a code, the Mac notification gets a "Copy code" button.
- [ ] **Quick Open.** A global hotkey opens a search box for the Device's apps; the chosen one opens in an App Window.
- [ ] **Battery in the menu.** Level and charging on each Device row, and a Mac notification when it runs low.

## Later

- [ ] **Phone controls.** Media play/pause, volume, lock screen and Do Not Disturb from the Device's menu.
- [ ] **Send to Device.** Open the Mac's clipboard link on the Device, type the clipboard as text, or push a file.
- [ ] **Grab from Device.** Copy the latest photo or screenshot to the Mac.
- [ ] **Remembered windows.** Each app's App Window reopens at its last size and position; a hotkey per pinned app.
- [ ] **Developer tools.** Open a deep link, toggle dark mode, a clean status bar for screenshots, a live log for one app, clear data or uninstall.
- [ ] **Background recording.** Record with no window and an optional time limit.
- [ ] **Crop and lock orientation** as Profile options.

## Sound and camera

Listen and Camera exist only as Profiles under "Mirror With". These put them one click away.

- [ ] **A "Sound" submenu per Device.** Listen (the sound plays on both), Move Sound to Mac (`--audio-source=output`: the Device goes silent) and Phone Microphone (`--audio-source=mic`), each with no video and no window.
- [ ] **A "Camera" submenu per Device.** Front or back, torch, zoom, and "Record Camera" to the recordings folder.
- [ ] **"Use as Webcam" helper.** Opens the Camera window sized for OBS and explains the OBS Virtual Camera step. scrcpy cannot be a webcam on macOS by itself.

## Performance

In priority order. Measured on 0.2.0 with one Everyday Mirroring window and Notification Mirroring on: Droidbar itself is idle on the Mac (0% CPU); the cost is on the Device (scrcpy's server at about 20% of one core) and on the network.

- [ ] **Find the Wireless debugging port by mDNS first.** adb already lists the Device under its `_adb-tls-connect` name on this network. Use that (`adb mdns services`) before the 30000–50000 port scan; keep the scan as a fallback, or only on a click. A network monitor can flag the scan.
- [ ] **Fewer notification lookups.** (a) A per-Device list of apps to mirror or mute: the `notification_enqueue` line names the package before any `dumpsys` read, so a muted app costs nothing. (b) At most one `dumpsys` read about every 2 s, instead of one per 400 ms burst (each read is about 740 KB).
- [ ] **Pause Notification Mirroring while the Mac is locked or asleep**, and restart the stream on unlock.
- [ ] **30 fps for Everyday, as a switch** and not a new default, to cut the Device's encoding work.

Checked, nothing to do: Everyday, Crisp and Weak Wi-Fi already pass `--no-audio`. Audio is forwarded only when the Device's Audio switch is turned on.

Not worth doing: shrinking Droidbar's own memory or CPU; disconnecting idle Devices (it would break notifications and instant Mirroring).

## Known gaps

- [ ] **Audio hand-over.** Only one scrcpy process per Device plays its sound. When that window closes while others stay open, the sound goes back to the Device's speaker; the remaining windows were started silent. One of them should take the audio over.
- [ ] **Menu icons do not show** on the main development Mac (macOS 27.2), although every row sets one. Cause unknown.
