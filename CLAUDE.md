# droidbar

macOS menu-bar app for connecting to and mirroring Android devices, and for starting emulators and simulators.

- Use the terms in `GLOSSARY.md` in code, UI text and conversation. It holds vocabulary only.
- `docs/SPEC.md` is the agreed design and the build stages. `docs/adr/` holds the decisions that should not be reversed casually.
- The Xcode project is generated: edit `project.yml`, then run `xcodegen generate`. `Droidbar.xcodeproj` is not committed.
- Build: `xcodebuild -project Droidbar.xcodeproj -scheme Droidbar -configuration Debug build`. Logic tests: `swift test` in `Core/`.
- No device addresses, nicknames or personal paths in source code. They belong in the user's config file.
