# 2. adb and scrcpy are found on the Mac, not bundled

droidbar runs the `adb`, `scrcpy`, `emulator` and `xcrun simctl` already installed, with paths that can be overridden in the config file. Bundling `adb` and `scrcpy` would add about 100 MB, and two different adb versions on one Mac kill each other's server. A missing tool disables only the features that need it.
