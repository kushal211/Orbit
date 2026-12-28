# Backup and restore: dated tar.gz archives of chosen files and folders

Date: 2026-12-28. Status: approved by the user on 2026-12-28 (backup first, then the Restore section added at the
user's request).

## Intent
The user backs up by typing the `tar -czvf` commands in their own written
guide. Orbit should do the same from a new Backup section: browse the Mac
as in Finder, tick what to back up, choose where to save, and get the same kind of archives.
The user has not said what the backups are for, so nothing here depends on a guess about it.

## Asked for by the user
- Choose the folders and files before each backup, with access to everything, as in Finder.
- Choose where the backup is saved.
- Archives made the way the guide does it.
- Suggested items: Claude, Agents, Codex, Downloads, Documents, Desktop, and, if they exist, provisioning profiles
  and Keychain certificates.
- Restore: choose a `.tar.gz` file, and Orbit asks whether to restore to the original location or to a chosen one.

Everything below is a proposal by the designer unless it says the user picked it.

## Non-goals for this version
Schedules, encryption of the tar.gz files, removing or
rotating old backups, cloud upload, copying installed apps, backup from the menu bar app.

## Must never happen
- A backup is called complete when a file was missed or an archive failed its check.
- A backup overwrites an existing file, or changes, moves or removes a source file.
- A restore loses the current version of a file, or writes outside the place shown in the review.
- The certificate password is stored, logged, or passed on a command line.

## Approaches
1. A file browser inside Orbit with tick boxes. PICKED by the user, with the suggested items on top. Picks from many places at once, shows hidden items and
   sizes, remembers the ticks. More to build.
2. The standard macOS file window that fills a list. Quicker, but one folder at a time, and hidden files need a shortcut.

## Screen

    Backup                                       Save to: [ Samsung T7 / Backups   Choose… ]
    Suggested                                   | Selected: 3 items, 5.4 GB
     [x] Claude                     2.6 GB      |  Claude      6 paths
     [ ] Agents                     3.5 MB      |  Codex       2 paths
     [x] Codex                      …           |  Downloads   ~/Downloads
     [x] Downloads                  2.6 GB      | Free on Samsung T7: 800 GB
     [ ] Provisioning profiles      40 files    |
     [ ] Keychain certificates                  |  [ Review and back up ]
    Browse     Home > DATA    [ ] Show hidden files
     [-] DATA
         [x] Projects
         [ ] Other

- Browse starts at Home, and can go to the whole disk and other drives. Files and folders can be ticked, and items
  can be dragged in from Finder.
- Sizes are measured in the background. Until known, the row says "Measuring".
- Nothing is ticked the first time. Ticks, exclusions and the save folder are remembered. A remembered item that is
  gone is shown as "No longer there" and is not backed up.
- Ticking a folder includes everything in it. Unticking something inside a ticked folder leaves it out of that
  folder's archive, and the review says so. An item is never archived twice through a ticked parent: a ticked item
  inside a ticked folder is part of the folder's archive. This also applies between suggestions and browsed items,
  except that a ticked Claude, Codex, Agents or provisioning profile group keeps its own archive and is left out of the
  parent's. If the group is not ticked, its files are part of the parent's archive like any others.
- `/`, `/Volumes` and `/System` can be browsed but not ticked as a whole. An archive never crosses into another drive.
- If a ticked item or a path in a group is a symbolic link, the archive holds the link and what it points to, and the
  review says so. Links deeper inside are stored as links, as in the guide.
- A suggestion appears only if at least one of its paths exists. Missing paths in a group are skipped.

## Suggested items

| Item | Paths | Output name |
| --- | --- | --- |
| Claude | `~/.claude`, `~/.claude.json`, `~/Library/Application Support/Claude`, `~/claude-memory`, `~/.claude-accounts`, `~/.claude-accounts.sh` | `claude-backup-<stamp>.tar.gz` |
| Agents | `~/.agents` | `agents-backup-<stamp>.tar.gz` |
| Codex | `~/.codex`, `~/Library/Application Support/Codex` | `codex-backup-<stamp>.tar.gz` |
| Downloads, Documents, Desktop | the folder | `Downloads-backup-<stamp>.tar.gz` and so on |
| Provisioning profiles | `~/Library/Developer/Xcode/UserData/Provisioning Profiles`, `~/Library/MobileDevice/Provisioning Profiles` | `provisioning-profiles-backup-<stamp>.tar.gz` |
| Keychain certificates | login keychain | folder `Keychain-<stamp>` |

- The two `.claude-accounts` paths are not in the guide. They are added because this Mac keeps Claude data there now.
- Browsed items use their own name: `Projects-backup-<stamp>.tar.gz`. If two items share a name, the parent folder's
  name is added in front.
- `<stamp>` is `yyyy-MM-dd_HH-mm-ss`, one value for the whole run. If a name is taken, a number is added.

- Files inside an item (added 2026-12-28 at the user's request): a click on an item under Save to opens its files in the large
  panel, and the review opens the same list in place. Parts of a suggested group are kept in `BackupChoices.leftOut`. What is
  left out of a group is in no archive, also when a folder around it is ticked. Every change in the review prepares the plan
  again, and the backup cannot start until that has finished.
- The ring fills its whole band while a backup or restore runs, closes when everything was checked, and then shows the result.
- AI agents (added 2026-12-28 at the user's request): a list of known tools in `BackupKit/Agents.swift`, for any Mac, shown only
  when they have files. Hidden folders in Home, `.config` and `.local/share` that hold MCP settings or an agent file such as
  AGENTS.md, or two typical folders such as skills and sessions, are offered as well, with the reason. All AI agents ticks
  all of them; Choose shows them one by one in place of the file list. Claude, Agents and Codex moved into this list.
- All Home folders (added 2026-12-28 at the user's request) ticks every visible folder in Home, own folders included. Each
  gets its own archive. Library is hidden and not included. Parts that were left out inside a folder stay left out. A folder
  made later is not ticked by itself; the box then shows partly selected.

## Making the archives
The guide's commands, which the output must match (no other flags or exclusions):

    tar -czvf <save folder>/claude-backup-$(date +%Y-%m-%d_%H-%M-%S).tar.gz ~/.claude ~/.claude.json ...
    tar -xzvf <file> -C /
    security find-certificate -a -p ~/Library/Keychains/login.keychain-db > login-certificates.pem
    Keychain Access, My Certificates, Export Items, .p12 with a password

- One archive per item, one after the other, with `/usr/bin/tar` and gzip. Paths are stored relative to `/`, as in the
  guide, so `tar -xzvf <file> -C /` restores to the original place. Default bsdtar handling of macOS metadata is kept.
- Paths reach tar without a shell and without being read as options or patterns, so spaces, `*`, quotes, newlines and a
  leading `-` are safe.
- Backup files directly inside the save folder (`*-backup-*.tar.gz`, `.partial`, `Keychain-*`) are always left out of every
  archive. Other files in that folder are included: leaving out the whole folder would silently drop a ticked Desktop when
  the backup is saved on the Desktop.
- Each archive is written under a `.partial` name in the save folder, readable only by the user, and gets its final name
  only after its check passed.
- Before tar starts, Orbit makes its own list of every expected file with size and date. It does not rely on tar's count.
- Check: read the whole archive back, and compare names, sizes and content with Orbit's list. Anything expected but absent, and
  any folder Orbit could not read, is "missed". Then compare sizes and dates on disk again; a difference is "changed".
  A file rewritten with the same size and date cannot be noticed.
- An archive that reads back correctly is kept even when files were missed or changed, and the result lists them.
- Sockets and pipes hold no data and cannot be archived. They are listed but do not count as missed.
- One failed item does not stop the others. If the drive is full or gone, the run stops.
- Cancel stops tar and keeps finished archives. After a cancel or failure the `.partial` file goes to the Trash through
  SafeRemover. If that is refused or the drive has no Trash, the file stays and the result shows its path. On a full
  drive Orbit says that emptying the Trash frees the space. A `.partial` left by a crash is shown on the next visit.
  No new permanent delete is added.
- The Mac is kept from idle sleep during a run. Quitting Orbit during a run asks first.
- `ORBIT_DRY_RUN=1` shows the review and writes nothing.

## Keychain certificates
- Written as in the guide: `certificates.p12` holds the certificates with private keys, and `login-certificates.pem`
  holds all public certificates. Not put in a tar.gz; the p12 is already encrypted.
- The review asks for an export password, twice. It is required, is kept in memory only until the export ends, and is
  handed to Apple's Security framework inside the app. Orbit reminds the user to save it in a password manager.
- macOS may ask for the login password once per key. A key that macOS refuses to export, or that the user declines, is
  listed by name as not included.
- All keys are exported in one step. If macOS refuses the whole step because of one key, Orbit exports each certificate to
  its own .p12 with the same password, which can make macOS ask again; the screen says so first.
- Check: open each p12 again in memory with the password and compare its certificates with the list; compare the number of
  certificates in the .pem with the keychain. Nothing is imported into a keychain.
- Only the login keychain. If it has no certificates, the item is not shown. Checking for it exports nothing.

## Review before starting
Lists every path, what is left out, the output names, total size, save folder and free space. It also says, when true:
- The save folder is on the same disk as the files, so it does not protect against a disk failure.
- The total before compression is more than the free space. This warns and does not block, as compression may help.
- The drive's format cannot hold files over 4 GB (FAT32) and an item is larger.
- Full Disk Access is off, so some folders may not be readable, with a button to open the setting.
- Some files are only in iCloud, and macOS will download them. Shows how many and their size against the Mac's free
  space, with a "Leave out" box. A download that fails counts as missed.
- The drive cannot limit files to one user (FAT32, exFAT), so anyone with the drive can read the archives.
- An item holds earlier backup archives (`*-backup-*.tar.gz`). Lists them with their size, each with a "Leave out" box,
  unticked.
- An item can contain keys or logins (Claude, Codex, `~/.ssh`), and a tar.gz is not encrypted.
- Claude or Codex is open, so its files may change during the backup.

## Progress and result
- Progress shows the current item, items done, and data read against the measured size. No invented time left.
- Result per item: "Saved and checked", "Saved, but 3 files were missed" or "changed during the backup" with the list, or "Not saved" with the reason.
  Buttons: Show in Finder, Back up again. The overall title says "complete" only if every item is saved and checked;
  a missed file, a changed file or a certificate not included means it does not.
- The last result stays visible until the next run. There is no other history in this version.

## Restore

    Backup    [ Back up | Restore ]
    Archive     agents-backup-2026-12-26_15-23-51.tar.gz                       [ Choose… ]
    Contents    ~/.agents    295 items, 3.5 MB
    Restore to  (•) Original location    ~/.agents
                ( ) Another location     [ Choose… ]
    Already there  280 the same, 12 different, 3 not on this Mac
                (•) Restore the backup's version, set the current one aside
                ( ) Keep the current version
                                                                 [ Review and restore ]

Approaches: running `tar -xzvf <file> -C /` as in the guide is simplest, but overwrites with no way back, so it is ruled
out by Orbit's safety rules. Unpacking to a separate folder first, then moving files into place, is the design.

- Any `.tar.gz` works, including the ones made with the guide. It can be chosen or dragged in. One archive at a time.
- Neither location is chosen beforehand: the user must pick one, as they asked to be asked.
- Orbit reads the whole archive first. If it is damaged, nothing is restored.
- It unpacks into a new hidden folder on the destination drive, then moves files into place. This needs free space for the
  unpacked size; with too little, it does not start. Current files are untouched until unpacking has succeeded.
- **Another location:** everything goes into a new folder there, named after the archive, without the leading
  `Users/<name>`. An existing folder is never merged into or overwritten.
- **Original location:** works like tar: folders are merged, and extra files on the Mac stay. Files that are the same are
  skipped. For different ones the user picks above. A current file that is set aside is moved to
  `Orbit replaced files/<stamp>/` with its folder path kept, in Home, or at the top of the drive when the file is on
  another drive. Orbit never empties that folder, and the result has a Show in Finder button for it. If a file cannot be
  set aside, it is kept and reported as not restored.
- If the archive comes from a different user name, "Original location" means the same place in this Home, and says so.
- An archive with absolute paths, `..`, or entries that go through a link in the archive is refused as a whole, with the
  first such name. If a folder on the Mac is itself a link, the review shows the real place.
- If a folder is now where the archive has a file, or the other way round, a folder is never set aside for a file: that
  entry is reported as not restored.
- Files that need administrator rights are reported as not restored. Orbit does not ask for a password.
- If Claude or Codex is open and its files would change, Orbit asks the user to quit it before the restore can start.
- The review lists every path with new, different, same or refused, the choice for different files, and the place.
- Cancel while unpacking changes nothing. Cancel while moving stops after the current file, and the result says which
  files were restored. The unpacked folder goes to the Trash through SafeRemover, or its path is shown if that is refused.
- Afterwards Orbit compares kinds and sizes with the archive. "Restored and checked" needs every chosen file in place.
- A `.p12` is not restored here. It is opened with Keychain Access, as in the guide.
- Quit guard, idle sleep and `ORBIT_DRY_RUN=1` work as for a backup. The Assistant cannot start a restore.

## New picker (1.2.0, 2026-12-28)
Approved by the user as a mock-up of every screen. It replaces the picker and the side panel described above.
- The panel From this Mac, To stays on top while picking and in the review. A drive that is not connected is named as such.
- `BackupChoices.last` keeps the ticks of the last backup with what was left out. A test run does not set it.
- Home is one list by name, with files and, when switched on, hidden items in it (changed by the user in 1.2.1). A click on a folder's name opens it.
- `/Users` cannot be ticked as a whole, like `/System`. A home folder in it can.
- While it runs, a list next to the ring shows every item in the order it is saved. A restore shows its steps in the real order: unpack, move, check.
- Restore finds earlier backups by their file name, directly in the folder to save in. Nothing is read before one is picked.

## Added after the code review (2026-12-28)
- The review and the result name everything that is left out on purpose: another drive connected inside a chosen folder, and
  Orbit's own backups in the save folder. A ticked suggestion that no longer exists is named too.
- One backup or restore at a time. Quitting stops it.
- A file that cannot be read to its end makes tar give up. Orbit finds such files, makes the archive once more without
  them and lists them as missed.
- An archive that holds more than one user, or two names that this disk sees as the same, is refused as a whole with the reason.
- An archive of the whole Users folder is restored from the user folder down, so it never writes into another home.
- A certificate folder is named `.partial` until it is complete. An error of the keychain is never shown as an empty keychain.
- Known limits: a second name of a hard-linked file always shows as different. Room is checked on one disk only when an
  archive spans two. An archive with a name that is not valid text cannot be restored in Orbit; tar in Terminal still can.

## Structure
- `OrbitCore`: a `backup` case in `SectionID`, the plan and result types, and a `BackupProviding` protocol.
- New `Packages/BackupKit`, depends only on OrbitCore: suggestions, plan, tar runner, checks, certificate export, restore.
- `OrbitUI`: `BackupModel` and `BackupScreen`, sample data, and OrbitShots scenes. `App`: wiring and the quit guard.
- The Assistant can open the section. It cannot start a backup.

## Tests
Temporary folders and a temporary keychain only. Cover odd file names, exclusions, save folder inside a source, overlap,
name clashes, unreadable files, cancel, a damaged archive, a full disk, dry run, and extracting an archive into a
temporary folder to compare it with the source. For restore, also cover: both locations, both choices for different files, a
set-aside file with the right contents, `..` and link attacks, another user name, a file that cannot be replaced, too little
space, and cancel in both steps. Never restore over real files. Look at the screens in dark and light.

## Left to the builder
Types, layout details, colours within the existing look, how progress is read from tar, and how iCloud-only files are found.
