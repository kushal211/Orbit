# Orbit: design document

Status: approved by the user on 2026-12-27 (structure, look, sections, All apps). Personal app for one Mac.
Never for the App Store: no sandbox, no licensing, no accounts, no analytics, no telemetry.

## Why
The user wants their own Mac care app with the same kinds of features as CleanMyMac: cleanup, protection,
performance, app removal, clutter, disk map, assistant and a live menu bar app. It must look and feel PREMIUM.

## Not goals / would be a failure
- Copying MacPaw code, rules, text, artwork, icons or name. Everything is original.
- Removing anything the user did not review. Losing user data is the worst possible failure.
- Fake numbers in the shipped app. If a value cannot be read, say so or hide it.
- Cloud Cleanup (removed by the user).

## Approaches considered
1. One shared engine, a main app and a menu bar app (PICKED by the user).
2. One app for everything: simpler, but must stay open for monitoring.
3. Fork the open-source Stats app: monitoring sooner, tied to its structure.

## Architecture
macOS 26+, Swift 6.2 tools, Swift 5 language mode, SwiftUI with AppKit where needed, local SwiftPM packages, no third-party code.

    Packages/OrbitCore      models, protocols, SafeRemover (the ONLY code that removes files)
    Packages/CleanupKit     Cleanup and My Clutter engines
    Packages/AppsKit        Applications engine, updates of Orbit itself
    Packages/MonitorKit     live system monitor and Performance engine
    Packages/GuardKit       Protection engine and Space Lens mapper
    Packages/SweepCore      runs a script, reads its log (copied from the Sweep app)
    Packages/DeepScanKit    Deep scan: approval, runs, history, schedule
    Packages/BackupKit      Backup and Restore, with the tar tool of macOS
    Packages/OrbitUI        design system and every main-window screen
    Packages/MenuUI         menu bar panel
    App/                    Orbit.app + OrbitMenu.app (login item inside Orbit.app), Assistant, wiring

UI packages depend only on OrbitCore protocols. App/ connects the engines to the UI.

## Safety rules
- Files are removed only through OrbitCore.SafeRemover, which moves to the Trash and records an undo.
  One exception, chosen by the user: Clean in Protection, Deep scan runs the user's own script as administrator, which deletes
  permanently. It needs an approved script (SHA-256), a finished preview, a confirmation and the password.
  See docs/superpowers/specs/2026-12-27-deep-scan-design.md.
- Nothing is permanently deleted, except emptying the Trash after an explicit confirmation that says so.
- Every removal is preceded by a review screen listing each full path and size, with a checkbox per path.
- Uncertain matches are shown unticked with a note explaining why.
- Personal files (duplicates, large files, Space Lens, similar photos) start unticked, except extra exact copies.
- Items needing admin rights go through Finder, which asks for the password. No permanent root helper.
- A restore replaces a file only after a review that lists it, and moves the current one to `~/Orbit replaced files`. It never deletes it.
  See docs/superpowers/specs/2026-12-28-backup-design.md.
- An update of Orbit itself replaces the app only after a click, and only with a download that has a Developer ID signature of the
  same team as the installed copy. The old app goes to the Trash. This does not go through SafeRemover, which always refuses Orbit.
  See docs/superpowers/specs/2026-12-28-app-update-design.md.
- ORBIT_DRY_RUN=1 makes every removal and system change a no-op. Tests and agents must use it or temp folders.

## Sections
1. Smart Care: runs Cleanup, Protection, Performance, app updates and duplicates together; each links to its review.
2. Cleanup: user caches, logs, Xcode data and simulators, developer tool caches (npm, pip, Homebrew, Gradle, CocoaPods,
   SwiftPM), browser caches, AI tool leftovers and local models, old installers in Downloads, Mail downloads,
   iOS backups (unticked), broken login items and preferences, Trash.
3. Protection: launch agents/daemons with signature checks, browser extensions with risky permissions, Downloads checked
   by signature, notarization, quarantine origin and built-in rules; privacy traces (recent items, browser history, unticked).
   Honest wording: "No known threats found", never "100% safe".
4. Performance: maintenance tasks (flush DNS, rebuild Spotlight, rebuild Launch Services, thin local snapshots, free up
   purgeable space), login items, background items.
5. Applications: a badge says who signed each app, and only a name that Apple's certificate confirms is shown as the developer.
   System apps can be hidden. All apps (every installed app; search; sort by size, name, last opened; multi-select; expand to every
   connected path), Unused, Large, Leftovers, Updates (Sparkle feeds, App Store and Homebrew where detectable).
   Uninstall and Reset. Apple built-in apps are marked protected. Running apps must be quit first, after asking.
6. My Clutter: exact duplicates (size, then partial hash, then full SHA-256; one copy always kept), similar photos
   (Vision feature prints), large and old files.
7. Space Lens: disk map with drill-down, breadcrumb with full path, ring plus list.
8. Backup: chosen files and folders as dated .tar.gz archives in a chosen place, each read back and checked; keychain
   certificates as .p12. The review can also show the backup as tar commands for Terminal. Restore to the original location, after a comparison, or into a new folder.
   The picker always starts in Home: from here to there on top, suggested groups and the last backup as cards, then the files as icons or a list.
   Something ticked is never out of sight: hidden or from another place, it still has a row in Home. Restore lists the backups in the folder to save in.
9. Assistant: on-device FoundationModels with tools that read results and open sections. It never removes anything itself,
   and never starts a backup or a restore.
Plus: first-run Full Disk Access guide, Settings (look, login item, menu bar tiles, alerts, ignored paths).

## Menu bar app
Icon with an optional live value. Panel tiles: Protection, Deep scan (last result, starts an administrator scan), Storage, Memory, Battery, CPU, Network, Devices, Updates (off by default), with
details and top processes. Alerts: low disk, high memory pressure, app not responding, low Bluetooth battery, app moved to Trash
(offers leftovers). Actions: quit or force quit (after confirming), eject, free up memory hint, network speed test, open Orbit.

## Look
docs/mockup.html is the approved reference for layout and flow. The real app must be clearly better than it.
- Signature: the ring. It shows what takes space, matches list colors, fills live during a scan and holds the main button. In a backup or restore the whole band fills.
- Section grounds: Smart Care 0E3B43, Cleanup 123A5C, Protection 4A1F3D, Performance 5A2C17, Applications 174034,
  My Clutter 3A2A5E, Space Lens 14324F, Backup 2A2E62, Assistant 4D2437. Segments: FFD166 FF7A59 7FD8BE 7CC4FF C9A7FF F3A6C0. Button FFD166.
- Deep look in Dark Mode, Light look in Light Mode (follows the system, can be overridden).
- SF Pro and SF Pro Rounded (monospaced digits), SF Symbols, real app icons, materials/Liquid Glass used with restraint.
- Fluid motion: spring transitions, ring segments that morph, number roll. Respect Reduce Motion and Reduce Transparency.
- Hover, pressed, focus, empty, loading, error and permission states are designed. Keyboard shortcuts and VoiceOver labels.
- Copy: plain sentence case, says exactly what happens. No slogans, no fear tactics, no emoji.

## Left to the builder
File layout inside packages, internal types, exact spacing and animation curves.
