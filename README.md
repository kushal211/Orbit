# Orbit

A care app for your Mac: cleanup, protection, performance, app removal, clutter, a disk map, backups, an assistant and a live menu bar app. It has no account, no analytics and no third-party code.

Version 1.3.0 · macOS 26 or later · [MIT license](LICENSE) · [Changelog](CHANGELOG.md)

Orbit started as a personal app and is not in the App Store. You can [download it](#download) or [build it](#build) from this source.

![Smart Care after a scan](docs/images/smart-care.jpg)

| Cleanup | Deep scan | Menu bar |
| --- | --- | --- |
| ![Cleanup results](docs/images/cleanup.jpg) | ![Deep scan results](docs/images/deep-scan.jpg) | ![Menu bar panel](docs/images/menu-bar.jpg) |

| Backup | Applications |
| --- | --- |
| ![Choosing what to back up](docs/images/backup.jpg) | ![Installed apps with who signed them](docs/images/applications.jpg) |

The pictures show sample data.

**Contents:** [Requirements](#requirements) · [Download](#download) · [Build](#build) · [Install](#install) · [Full Disk Access](#full-disk-access) · [Sections](#what-each-section-does) · [Deep scan](#deep-scan) · [Backup and restore](#backup-and-restore) · [Safety](#safety) · [Network](#what-uses-the-network) · [Known limits](#known-limits) · [Troubleshooting](#troubleshooting) · [Development](#development) · [Contributors](#contributors) · [Contact](#contact) · [License](#license)

## Requirements

- A Mac with Apple silicon and macOS 26 or later. The build script makes an Apple silicon app only.
- To build: Xcode with the macOS 26 SDK or later.
- For the Assistant's free answers: Apple Intelligence turned on. Without it the Assistant uses built-in answers.

## Download

1. Get `Orbit-1.3.0.zip` from the [releases page](https://github.com/kushal211/Orbit/releases) and open it to unpack Orbit.
2. Drag Orbit to Applications and open it. macOS blocks it the first time, because this version is signed but not notarized by Apple.
3. Open System Settings, Privacy & Security, scroll down to the message about Orbit and choose Open Anyway. You need to do this once for a version that you download yourself.

### Updates

From version 1.3.0 on, Orbit finds newer versions by itself. It looks at the releases page once a day, or when you choose Check for updates in Settings, in the Orbit menu or by a click on the version in the side menu. The daily check can be turned off in Settings, General.

The window with the new version shows what changed and lets you skip that version, decide later, or download and install it. Orbit installs a download only when it is signed with the same developer certificate as the copy you have, moves the old version to the Trash and opens again. A copy that you built yourself without a certificate opens the download page instead.

If you prefer not to allow that, build Orbit yourself as described below.

## Build

    git clone https://github.com/kushal211/Orbit.git
    cd Orbit
    scripts/build-app.sh

The result is `build/Orbit.app`, with the menu bar app inside it. The script builds both, draws the icon, signs and verifies them.

Signing is ad-hoc by default and does not touch your keychain. macOS ties Full Disk Access to the exact ad-hoc build, so after a rebuild you have to turn it on again. To avoid that, sign with a certificate you own. macOS may ask for your keychain password:

    security find-identity -v -p codesigning
    ORBIT_SIGN_IDENTITY="name from that list" scripts/build-app.sh

To make a zip that opens on other Macs, you need a Developer ID certificate and Apple's notarization. Save the login once; it stays in your keychain:

    xcrun notarytool store-credentials orbit-notary
    ORBIT_SIGN_IDENTITY="name from that list" scripts/release-app.sh

The script builds and signs the app, sends it to Apple for the check, unpacks the finished zip and checks that copy too. The result is `build/Orbit-<version>.zip`. It publishes nothing.

## Install

1. Quit Orbit and its menu bar app if they are open.
2. Drag `build/Orbit.app` to Applications.
3. Open it. The menu bar app starts with it.
4. To start the menu bar app at login, turn it on in Settings, Menu bar. Do this after moving the app to Applications.

## Full Disk Access

Without it Orbit works, but skips Mail downloads, Safari, Chrome data, app containers, device backups and often the Trash. It says so on the screen.

1. Open System Settings, Privacy & Security, Full Disk Access. The guide in Orbit opens this page.
2. Turn on Orbit, or add it with the plus button.
3. Quit and reopen Orbit.

macOS may ask separately for permission to control Finder. Orbit uses that for items that need an administrator password and for emptying the Trash.

## What each section does

| Section | What it does |
| --- | --- |
| Smart Care | Scans Cleanup, My Clutter, Protection and Performance and checks for app updates, then shows one review of what is ticked. |
| Cleanup | App and browser caches, logs, Xcode and developer caches, AI tool files, old installers, broken settings, Trash. |
| Protection | Checks startup items, apps, downloads, browser extensions and profiles against signatures and a small built-in list. Lists privacy traces. A second tab runs a [deep scan](#deep-scan). |
| Performance | Maintenance tasks, login items and background items that you can turn off and on again. |
| Applications | All installed apps with every connected path, and who signed them. A switch hides the apps that came with macOS. Uninstall, reset, unused, large, leftovers, updates. |
| Startup Programs | Login items and background items, each with a switch. Items for all users open System Settings instead. |
| My Clutter | Exact duplicates, similar photos, large and old files. One copy of each set is always kept. |
| Space Lens | A map of a disk or folder that you can open level by level. |
| Backup | Saves the files and folders you choose as dated `.tar.gz` archives, and [restores](#backup-and-restore) them. |
| Assistant | Answers questions about this Mac with Apple's on-device model, or with built-in answers when that is off. |
| Menu bar | CPU, memory, battery, network, storage, devices, protection and the last deep scan, with alerts and a speed test. Update status can be turned on in the panel's settings. |

## Deep scan

Protection has a second tab that runs your own malware script.

1. Choose the script in Settings, Protection. It has to support `--scan`, `--clean` and `--dry-run`.
2. Orbit remembers the exact version. After you edit the script, Orbit asks you to approve it again.
3. Scan needs no password but skips root-only checks. Scan as administrator runs all of them.
4. Clean needs a preview first. It deletes permanently, not to the Trash.

The menu bar app runs scheduled scans while it is open. Its Deep scan tile shows the last result, and the play button on it starts a scan as administrator. Logs stay in the `log` folder next to the script.

## Backup and restore

To back up:

1. Open Backup and tick what to save. It always opens in Home, as icons or as a list, sorted by name. The checkbox ticks a folder and its name opens it; among the icons, a click beside the name ticks it too. The cards under Suggested tick a whole group:
   - All Home folders: every folder you see in Home. Hidden folders such as Library are not part of it.
   - AI agents: every AI tool that Orbit finds; see [AI agents](#ai-agents).
   - Signing files: keychain certificates and provisioning profiles.
   - Last backup: the same items as last time, also with the same files left out. It replaces what is ticked now.

   Macintosh HD and connected drives have their own tabs. From Finder opens the file window of macOS, and you can drag files in. Hidden files adds what Finder hides to the same list. The disk itself, System and Users cannot be ticked as a whole; open them and tick what is inside.
2. Choose where to save, at the top right. Change lists the folders you used before and connected drives. An external drive is safest.
3. Look at the review, then choose Back up now.

Each item becomes one archive, such as `Documents-backup-2026-12-28_14-05-10.tar.gz`. Orbit reads each archive back and compares it with your files before it calls it complete, and lists every file that was missed or changed meanwhile. Orbit then unticks what was saved. What could not be saved stays ticked, and Try again reviews only that. The folder to save in is kept for next time.

### Back up from Terminal

In the review, choose Terminal commands. Orbit shows one plain `tar` command for each archive, such as:

    tar -czvf ~/Desktop/Documents-backup-$(date +%Y-%m-%d_%H-%M-%S).tar.gz \
      --exclude ~/Documents/Old \
      ~/Documents

Copy one, or all with Copy all, then paste it in Terminal and press Return. They leave out the same files as the review and give a new date each time, so you can run them again later without Orbit.

- They do not check the archive afterwards, as Orbit does. Look for errors at the end of the output.
- Keychain certificates are not included, and files that are only in iCloud are downloaded first.
- Terminal needs Full Disk Access for protected folders.
- They hold the choices of that review. After you tick something else, copy new ones.

### AI agents

Orbit knows where more than 40 AI tools keep their settings, chats, skills and logins, among them Claude, ChatGPT and Codex, Gemini and Antigravity, Grok, GitHub Copilot, Cursor, Windsurf, VS Code, Perplexity, OpenCode, Qwen, Kimi, DeepSeek, Kiro, Aider, Goose, Cline, Zed, Ollama and LM Studio. It shows only the ones that have files on this Mac, each as its own item.

A hidden folder that is not in the list is also offered when its files look like an AI tool, for example with MCP settings or with skills and sessions. The item says so when the pointer rests on it.

Each tool becomes its own archive. Logins in the macOS keychain are not included, and downloaded models of Ollama or LM Studio are, which can be large.

### Leaving files out

Choose files on a ticked item, here or in the review, shows its folders and files, also hidden ones. Untick what you do not need, or bring everything back with Include all. In the review, the cross takes a whole item out of the backup, with Undo. This only changes the backup; the files stay where they are. After each change Orbit looks at the files again, and Back up now waits until that is done. Orbit remembers what you left out until you untick the item or it is saved.

To restore, open the Restore tab. It lists the backups in the folder you save in, newest first. Pick one, or choose or drop any other `.tar.gz` file, and say where it goes:

- **Original location.** Orbit compares every file first and shows what is new, different or the same. Files that it replaces are not deleted; they move to `Orbit replaced files` in your Home folder.
- **Another location.** Everything goes into a new folder, so nothing is replaced.

The archives also work without Orbit. This writes over current files without asking:

    tar -xzvf FILE.tar.gz -C /

Keychain certificates are saved as a password-protected `.p12` file. Orbit does not keep that password. To bring them back, open the file with Keychain Access.

## Safety

- You see every full path and confirm before anything is removed.
- Files move to the Trash, and Orbit can put them back until the Trash is emptied. Two things delete permanently: Empty Trash, and Clean in Deep scan. Each asks separately.
- Uncertain matches are shown unticked, with the reason. After an uninstall, look at the unticked paths too: many apps keep their main data in a folder that matches only by name.
- Protected places such as keychains, Mail, Messages, Photos libraries and iCloud Drive are always refused.
- A restore never deletes the files it replaces, and an archive that is damaged or tries to write outside its place is refused.
- The Assistant can read results, start scans and open sections. It has no way to remove anything, and it cannot start a backup or a restore.

To try the app without changing anything:

    ORBIT_DRY_RUN=1 build/Orbit.app/Contents/MacOS/Orbit

## What uses the network

- Update checks ask Apple, Homebrew and each app's own update feed.
- The check for a newer Orbit asks api.github.com once a day, unless you turn it off, and downloads from github.com after your click. It sends nothing about you or your Mac beyond what every web request shows.
- The speed test, only when you start it, uses speed.cloudflare.com and can transfer several hundred megabytes.

## Known limits

- Protection knows a short built-in list of threats and checks signatures. It is not an antivirus and does not replace the protection in macOS.
- For other apps, Orbit shows updates and opens the download page or the App Store. It installs only its own.
- Apps added under Open at Login cannot be read. A button opens that page in System Settings.
- Copies made by the Mac file system can share space, so removing a duplicate may free less than shown. Duplicates inside code projects and files under 16 KB are not listed.
- macOS hides the Wi-Fi name without Location access, so the panel shows "Wi-Fi".
- Backup archives are not encrypted. Anyone who can open the drive can read them, including logins kept in the Claude and Codex folders.
- A backup is not a snapshot. Quit apps that write to the chosen folders first, or their files may be listed as changed.
- The tar tool in macOS skips files whose names start with `._`. Orbit lists them as missed.
- Certificates whose private key cannot be exported are not in the `.p12` file.
- Moving files to the Trash frees no space until the Trash is emptied.

## Troubleshooting

| Problem | What to do |
| --- | --- |
| Orbit says Full Disk Access is off, but the switch is on | macOS tied the switch to an older build. Remove Orbit from the list with the minus button, add it again and reopen Orbit. |
| Full Disk Access is lost after every build | Sign with a certificate, see [Build](#build). |
| "The script changed after you approved it" | Look at the script, then approve it again in Settings, Protection. |
| "Another deep scan is running" | A scan from the other Orbit app or the schedule is still going. Wait until it has finished. |
| Scheduled scans do not start | The menu bar app has to be open, and the script has to be approved. |
| No message when a scan ends | Allow notifications from Orbit in System Settings, Notifications. |

## Development

    Packages/OrbitCore      models, removal rules, SafeRemover (the only code that removes files)
    Packages/CleanupKit     Cleanup and My Clutter
    Packages/AppsKit        Applications
    Packages/MonitorKit     live readings and Performance
    Packages/GuardKit       Protection and Space Lens
    Packages/SweepCore      runs the malware script and reads its log
    Packages/DeepScanKit    Deep scan: approval, runs, history, schedule
    Packages/BackupKit      Backup and Restore
    Packages/OrbitUI        main window
    Packages/MenuUI         menu bar panel
    App                     both apps, the Assistant and the self-test

The build script finds Xcode by itself. For the commands below, point the terminal at Xcode first, because the Command Line Tools alone lack the SwiftUI macros and the Testing library:

    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

Then run `swift test` in any of these folders, or all of them at once:

    ls -d App Packages/* | xargs -P 4 -n 1 swift test -j 3 --package-path

These draw every screen with sample data, for a look at a visual change:

    swift run --package-path Packages/OrbitUI OrbitShots /tmp/orbit-shots
    swift run --package-path Packages/MenuUI MenuShots /tmp/orbit-menu

The self-test runs the real engines read-only and prints counts, sizes and times. File names appear only with `--examples`:

    cd App
    ORBIT_DRY_RUN=1 swift run -c release OrbitSelfTest
    ORBIT_DRY_RUN=1 swift run -c release OrbitSelfTest cleanup --examples
    ORBIT_DRY_RUN=1 swift run -c release OrbitSelfTest assistant
    ORBIT_DRY_RUN=1 swift run -c release OrbitSelfTest backup

Links open a section: `orbitapp://cleanup`, `orbitapp://applications/leftovers`, `orbitapp://protection/deep`, `orbitapp://backup/restore`.

More: [design and safety rules](docs/DESIGN.md), [Deep scan design](docs/superpowers/specs/2026-12-27-deep-scan-design.md), [Backup design](docs/superpowers/specs/2026-12-28-backup-design.md), [notes for Claude Code](CLAUDE.md).

## Contributors

- **Kushal Panchal**, design and development

## Contact

**Kushal Panchal**<br>
Technical Architect, IndiaNIC Infotech Limited<br>
Ahmedabad, India

- Website: [kushalpanchal.in](https://kushalpanchal.in)
- Company: [www.indianic.com](https://www.indianic.com)
- Problems and ideas: [GitHub issues](https://github.com/kushal211/Orbit/issues)

## License

Orbit is released under the [MIT license](LICENSE). Copyright (c) 2026 Kushal Panchal.
