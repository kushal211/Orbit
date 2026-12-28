# Changelog

All notable changes to Orbit are documented in this file.

## [1.3.0 (7)] - December 28, 2026

### Added

#### Updates — Orbit finds and installs its own new versions

Orbit looks at its GitHub releases once a day, or when you choose Check for updates. The window shows what is new, with Skip this version, Later, and Download and install. A download is installed only when it is signed by the same developer. The old version goes to the Trash.

- **Added**:
  - `Packages/OrbitCore/Sources/OrbitCore/OrbitUpdate.swift` — what an update is
  - `Packages/AppsKit/Sources/AppsKit/AppUpdater.swift` — finds, downloads, checks and installs it
  - `Packages/OrbitUI/Sources/OrbitUI/Model/UpdateModel.swift` — the daily check, skip and later
  - `Packages/OrbitUI/Sources/OrbitUI/Views/UpdateSheet.swift` — the window and the version in the side menu
- **Changed**:
  - `Packages/OrbitUI/Sources/OrbitUI/Views/SettingsView.swift` — a button and a switch under About
  - `App/Sources/OrbitLink/OrbitLink.swift` — opens Orbit again after an update

## [1.2.2 (6)] - December 28, 2026

### Added

#### Settings — links to the source code and the license

About names the MIT License and has buttons that open the project and the full license text on GitHub.

- **Changed**:
  - `Packages/OrbitUI/Sources/OrbitUI/Views/SettingsView.swift`

## [1.2.1 (5)] - December 28, 2026

### Changed

#### Backup — one Home list, and folder names open

Folders, files and hidden items in Home are in one list, sorted by name. A click on a folder's name opens it, and the checkbox ticks it.

- **Changed**:
  - `Packages/OrbitUI/Sources/OrbitUI/Model/BackupModel.swift` — the list and its order
  - `Packages/OrbitUI/Sources/OrbitUI/Views/BackupPicker.swift` — what a click does

## [1.2.0 (4)] - December 28, 2026

### Added

#### Backup — tick the last backup again

The Last backup card ticks the same items as last time, with the same files left out.

- **Changed**:
  - `Packages/OrbitCore/Sources/OrbitCore/Backup.swift` — remembers the last selection and the folders used to save in
  - `Packages/OrbitUI/Sources/OrbitUI/Model/BackupModel.swift` — ticks it, clears all ticks and tries again what was not saved

#### Restore — lists your earlier backups

Restore shows the backups in the folder you save in, by date. Another file can still be chosen or dropped.

- **Changed**:
  - `Packages/BackupKit/Sources/BackupKit/{BackupEngine,FileWalk}.swift` — finds them by their file name
  - `Packages/OrbitUI/Sources/OrbitUI/{Model/RestoreModel,Views/RestoreScreen}.swift` — the list

### Changed

#### Backup — a new screen to choose what to save

The top shows what is saved and where to. Below it are cards for whole groups, then your files as icons or as a list, biggest first. It always opens in Home, with tabs for Macintosh HD and connected drives, a Hidden files switch, From Finder and Clear. Choose files on an item leaves out parts of it.

- **New**:
  - `Packages/OrbitUI/Sources/OrbitUI/Views/BackupPicker.swift` — the screen
- **Changed**:
  - `Packages/OrbitUI/Sources/OrbitUI/Views/{BackupScreen,BackupContents}.swift` — the review, the list next to the ring, and Try again
  - `Packages/OrbitUI/Sources/OrbitUI/Design/Controls.swift` — symbols in the segment control
  - `Packages/BackupKit/Sources/BackupKit/Suggestions.swift` — app icons for the suggested items

#### Backup — the Users folder cannot be ticked as a whole

Open it and tick what is inside, as with System. An archive of every account would mostly miss files that macOS protects.

### Fixed

#### Backup — a missing drive was shown as this Mac

When the drive to save on is not connected, Orbit now says so and no longer shows the free space of the Mac.

#### Deep scan — the password note could outlast the scan

It now goes away in the same moment the scan ends.

- **Changed**:
  - `Packages/OrbitUI/Sources/OrbitUI/Model/DeepScanModel.swift`

## [1.1.1 (3)] - December 28, 2026

### Changed

#### Backup — a copy icon in every command box

Each Terminal command has a copy icon in its box, also when there is only one command. It turns into a checkmark after copying.

- **Changed**:
  - `Packages/OrbitUI/Sources/OrbitUI/Views/BackupScreen.swift` — the icon in place of the Copy button

## [1.1.0 (2)] - December 28, 2026

### Added

#### Backup — run it from Terminal with plain tar commands

The review shows one `tar` command for each archive. Copy one or all of them with a click and run them in Terminal, also on later days. Keychain certificates are not included.

- **New**:
  - `Packages/BackupKit/Sources/BackupKit/TerminalCommand.swift` — writes the commands from the reviewed plan
- **Changed**:
  - `Packages/OrbitUI/Sources/OrbitUI/Views/BackupScreen.swift` — the button and the screen with Copy and Copy all

#### Orbit — shows its version

The version is above the free space in the side menu, and with the build number in Settings under About.

- **New**:
  - `Packages/OrbitUI/Sources/OrbitUI/Model/AppVersion.swift` — reads the version of the build
- **Changed**:
  - `Packages/OrbitUI/Sources/OrbitUI/Views/{RootView,SettingsView}.swift` — show it

### Changed

#### Backup — saved items are unticked when a backup is done

The ticks stayed after a backup, so the next one started with the old selection. Orbit now unticks each item that was saved. Items that could not be saved stay ticked, and the folder to save in is kept.

- **Changed**:
  - `Packages/OrbitUI/Sources/OrbitUI/Model/BackupModel.swift` — unticks what was saved when a run ends

### Fixed

#### Backup and Restore — the light on the progress ring no longer jumps

The light that glides over the ring jumped to another place each time the progress changed. It now moves evenly from start to end.

- **Changed**:
  - `Packages/OrbitUI/Sources/OrbitUI/Design/ProgressBand.swift` — one round of the light always takes the same time

## [1.0.0 (1)] - December 28, 2026

The first public release.

### Added

#### Backup — save chosen files and folders, and restore them

Saves what you tick as dated `.tar.gz` archives, reads each one back and lists every missed file. A restore compares first and never deletes a replaced file. Archives are not encrypted.

- **New**:
  - `Packages/BackupKit` — archives, checks, certificate export, restore
  - `Packages/OrbitUI/Sources/OrbitUI/Views/{BackupScreen,BackupContents,RestoreScreen}.swift` — the screens

#### Backup — finds the files of more than 40 AI tools

Shows the AI tools that have files on this Mac and saves each as its own archive. Hidden folders that look like an AI tool are offered too. Logins in the macOS keychain are not included.

- **New**:
  - `Packages/BackupKit/Sources/BackupKit/Agents.swift` — the list of tools and the detection

#### Smart Care — one scan with one review

Scans Cleanup, My Clutter, Protection, Performance and app updates together, then shows one review of what is ticked before anything changes.

- **New**:
  - `Packages/OrbitUI/Sources/OrbitUI/Views/SmartCareScreen.swift` — the screen

#### Cleanup and My Clutter — free up space

Finds caches, logs, developer and AI tool files, old installers, exact duplicates, similar photos and large files. Items move to the Trash after a review of every path.

- **New**:
  - `Packages/CleanupKit` — both engines
  - `Packages/OrbitCore/Sources/OrbitCore/SafeRemover.swift` — moves files to the Trash and records an undo

#### Protection — quick check and deep scan

The quick check looks at startup items, apps, downloads and extensions. The deep scan runs your own approved malware script, with a preview, history and schedule. Its Clean deletes permanently.

- **New**:
  - `Packages/GuardKit` — the quick check, and the disk map of Space Lens
  - `Packages/DeepScanKit` — approval, runs, history, schedule
  - `Packages/SweepCore` — runs the script and reads its log

#### Applications — who signed each app, uninstall and updates

Lists every app with its connected files and a badge for its developer. Offers uninstall, reset, leftovers and update checks. Updates are shown, not installed.

- **New**:
  - `Packages/AppsKit` — inventory, signatures, leftovers, updates

#### Performance and menu bar — live readings and startup items

Maintenance tasks, startup items with a switch, and a menu bar panel with CPU, memory, battery, network, storage and devices.

- **New**:
  - `Packages/MonitorKit` — live readings and maintenance tasks
  - `Packages/MenuUI` — the panel

#### Assistant — answers questions about this Mac

Uses Apple's on-device model, or built-in answers when that is off. It can read results and open sections, but cannot remove anything or start a backup.

- **New**:
  - `App/Sources/OrbitWiring` — the Assistant, and the connection between engines and screens
