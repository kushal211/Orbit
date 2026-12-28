# Changelog

All notable changes to Orbit are documented in this file.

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
