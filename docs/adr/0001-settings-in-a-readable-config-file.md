# 1. Settings live in a readable config file

Known Devices, Profiles, Port Reverses and Custom Commands are stored in `~/.config/droidbar/config.json`, not in macOS preferences (`UserDefaults`). The file can be edited by hand and kept in dotfiles, so a new Mac gets the whole setup. The cost is that the app must tolerate outside edits: it re-reads the file when the menu opens and before every save, and never overwrites a file it cannot parse.

Window positions and similar UI state stay in `UserDefaults`.
