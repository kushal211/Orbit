# Orbit

A personal macOS care app: cleanup, protection, performance, app removal, clutter, disk map, backup, assistant, plus a menu bar app.
It deletes files on the user's real Mac, so losing user data is the worst possible failure.

- `README.md`: features, install, limits. `docs/DESIGN.md`: approved design, safety rules, look. Read it before changing behaviour.
- `docs/superpowers/specs/` and `plans/`: design and plan per feature.
- macOS 26+, Swift 6.2 tools in Swift 5 language mode, SwiftUI with AppKit where needed. Local SwiftPM packages, no Xcode project, no third-party code.

## Commands

    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # needed: the Command Line Tools lack the macros and Testing
    swift test --package-path Packages/<Name>                         # one package
    swift test --package-path App                                     # wiring tests, about 20 s
    ls -d App Packages/* | xargs -P 4 -n 1 swift test -j 3 --package-path   # everything
    scripts/build-app.sh                                              # build/Orbit.app, ad-hoc signed
    scripts/release-app.sh                                            # notarized build/Orbit-<version>.zip, needs a certificate

Checks for the interface, with sample data. They read nothing private:

    swift run --package-path Packages/OrbitUI OrbitShots <folder> [name filter]   # main window as PNG
    swift run --package-path Packages/OrbitUI OrbitShots <folder> --smoke         # real clicks and keys
    swift run --package-path Packages/OrbitUI OrbitShots <folder> --menus         # names inside the pull-downs
    swift run --package-path Packages/MenuUI MenuShots <folder> [--live]          # menu bar panel

Look at the PNG files after a visual change, in dark and light.

## Layout

| Path | Holds | Depends on |
| --- | --- | --- |
| `Packages/OrbitCore` | models, protocols, `SafeRemover`, `Permissions`, Deep scan types | nothing |
| `Packages/CleanupKit` | Cleanup and My Clutter engines | OrbitCore |
| `Packages/AppsKit` | Applications engine, updates | OrbitCore |
| `Packages/MonitorKit` | live readings, Performance engine | OrbitCore |
| `Packages/GuardKit` | Protection engine, Space Lens mapper | OrbitCore |
| `Packages/SweepCore` | runs the malware script, reads its log | nothing |
| `Packages/DeepScanKit` | script approval, lock, runs, history, schedule | OrbitCore, SweepCore |
| `Packages/BackupKit` | Backup and Restore engine | OrbitCore |
| `Packages/OrbitUI` | main window | OrbitCore |
| `Packages/MenuUI` | menu bar panel | OrbitCore |
| `App` | `Orbit`, `OrbitMenu`, `OrbitWiring` (connects engines to UI, Assistant), `OrbitSelfTest` | all |

UI packages know only OrbitCore protocols. Never import an engine into OrbitUI or MenuUI; connect it in `App`.

## Safety rules

- Remove files only through `OrbitCore.SafeRemover`. It moves to the Trash and records an undo. Never call `FileManager.removeItem` on user files.
- Only two things delete permanently: Empty Trash and Clean in Deep scan. Both need their own confirmation. Do not add a third.
- Every removal is preceded by a review that lists each full path. Uncertain matches and personal files start unticked, with the reason.
- Use `ORBIT_DRY_RUN=1` or a temporary folder in tests and when you run the app or the self-test. Never test a removal on real files.
- Never run Clean or `--clean` of the malware script yourself.
- The Assistant can read and open sections. It must not be able to remove anything.
- Do not show invented numbers, and do not show "safe" when a check was skipped. If something cannot be read, say so.

## Deep scan

It runs the user's own script, chosen in Settings. The script is not part of this project; do not edit it.

- A script runs only if its SHA-256 matches the approved version. This is checked again inside the elevated command.
- Clean needs a finished preview of the same script and folder in this session, a confirmation and the password.
- One run at a time across both apps (`RunLock`). The lock follows the script, not the app.
- "Clean" needs the script's own verdict **and** exit status 0. A missing Full Disk Access lowers it to incomplete.
- `SweepCore` is a copy from the separate Sweep app and has changed since. Do not overwrite it with the original.
- The script reports anything that runs from `/tmp`. A test tool started there causes a false alarm.

## Backup and restore

- Archives must stay restorable with `tar -xzvf FILE -C /`, so names in them are absolute paths without the first slash.
- A backup counts as complete only after the archive was read back and the content of every listed file matches. Anything left out has to be shown.
- Restore never deletes. A replaced file moves to `~/Orbit replaced files`. Never test a restore to the original location on real files; the engine takes a test root.
- Give tar exact paths through standard input with `--null -T -` and `--no-recursion`. Names on the command line can act as options or patterns.
- Write with `-f FILE`. When tar writes to standard output it pads the gzip file, and `gzip -t` complains.
- tar skips `._` files silently and exits 0 when an entry goes through a link. The engine checks for both; keep that.
- A new AI tool needs one line in `BackupKit/Agents.swift`. Ids are saved in the settings, so never change them.
- The certificate password goes only to the Security framework: never on a command line, in a log or in settings.

## Signing and installing

- Default signing is ad-hoc. Full Disk Access is tied to the signature, so installed builds need a Developer ID.
- Which certificate to use is private and stands in `CLAUDE.local.md`. Without that file, build ad-hoc or ask. Ask before you use any other certificate.
- To install: make sure no scan is running, quit `com.kushal.orbit.app` and `com.kushal.orbit.menu`, wait until both have ended, keep the old app until the new one works, copy with `ditto`, then run `codesign --verify --deep --strict`.
- Every build has the hardened runtime. Orbit controls Finder only through the entitlement in `App/Resources/Orbit.entitlements`; keep it, or protected items and Empty Trash fail.
- The notarization login is in the keychain under `orbit-notary`. The user saves it; never ask for the password.
- macOS asks the menu bar app for nothing extra: its Full Disk Access follows Orbit.

## Things that have caused bugs

- `OrbitSwitch` draws no label, and macOS builds menu choices as toggles. Use `PillMenu`, which resets the style, or pull-downs lose their names.
- Settings are shared between both apps in the `com.kushal.orbit.shared` defaults. `MenuTile` (OrbitUI) and `TileKind` (MenuUI) must keep the same raw values.
- Saved settings beat new defaults. To change a tile default for existing users, add a step to `MenuTileUpgrade`.
- The script writes through `tee`, which can outlive it. `ScriptRunner` waits for the output to settle; keep that.
- `@Observable` needs one variable per declaration.
- Tests must not write to `~/Library/Preferences`. Use a temporary path or `InMemoryDefaults`.

## Conventions

- Write a failing test first, then the fix. Tests use swift-testing; SweepCore uses XCTest.
- Interface text: plain sentence case, says exactly what happens, no slogans, no fear, no emoji.
- Support dark and light, Reduce Motion, keyboard and VoiceOver labels.
- Everything is original. Do not copy code, rules, text or artwork from other care apps.
- Update `README.md` and `docs/DESIGN.md` when behaviour changes, and `CHANGELOG.md` for every change a user notices.
- The repository is public. Test logs and samples use made-up names, paths and `example.invalid` addresses, never real ones.
- The version is in both files in `App/Resources`. Keep them the same.
