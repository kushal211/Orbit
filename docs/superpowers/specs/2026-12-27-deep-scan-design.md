# Deep scan: bringing Sweep into Orbit

Date: 2026-12-27. Status: approved by the user on 2026-12-27.

## Intent
Sweep and Orbit become one app. Orbit's Protection section gains a Deep scan that runs the user's own
`scan-and-clean-malware.sh`. The script stays where it is, and the user chooses it inside Orbit.

## Goals
- Choose, change or remove the script in Settings.
- Scan, preview a clean, and clean from Protection, with live progress and results grouped into cards.
- Show the existing logs as history, with no migration.
- Scheduled scans and a notification with the result.
- Smart Care and the menu bar show the last deep scan result.

## Non-goals
- Changing the script, its checks or its output.
- Rewriting the checks in Swift, or merging them with Orbit's own check.
- Sweep's look, themes and window. Changing or removing Sweep itself.

## Must never happen
- "Clean" is shown when the script did not say so, or skipped checks are hidden.
- A script that changed since the user approved it runs without asking.
- Clean runs without a preview, a confirmation and the administrator password.

## Approaches
1. Script inside the Orbit app. Protected by the app's signature, but every script edit needs a rebuild.
2. Script stays in its folder and is chosen in the app. PICKED by the user. Edits apply without a rebuild;
   the script can be moved or altered, which the approval step below deals with.
3. Rewrite the checks in Swift. Most work, and could miss threats the script finds today.

## Design
Everything below is a proposal by the designer unless it says the user picked it.

### Choosing the script (picked by the user)
Settings, Protection:

    Malware script    ~/scripts/scan-me/scan-and-clean-malware.sh     [Choose…] [Remove]
                      Approved 27 Dec 2026
    Scan folder       Home folder                                     [Choose…]
    Schedule          Daily at 11:30

- Nothing runs until a script is chosen. If the usual path exists, Orbit suggests it.
- The file must be readable and mention `--scan`, `--clean` and `--dry-run`. Orbit never runs a file to test it.
- Choosing a script approves it: Orbit stores its path and SHA-256 fingerprint.
- Before every run Orbit compares the fingerprint. If it changed, Orbit says so and offers Show in Finder,
  Approve and Cancel. Administrator runs repeat the comparison inside the privileged command, just before starting.
- The Gradle guard file that the script installs from its `gradle` folder is covered by the same fingerprint check.
- Limits: the fingerprint and path are stored in the user's own settings, and a tiny gap remains between the
  comparison and the start. This catches edits; it does not stop malware that already runs as the user.

### Protection screen

    Protection            [ Quick check | Deep scan ]
    Deep scan:  ring with progress "9 of 23 checks"      cards: Persistence, Developer files, Apps, macOS security...
                [Scan]  [Scan as administrator]          each card opens its checks and details
                [Preview clean]                          History   Show log

- Quick check is today's scan, unchanged.
- Scan needs no password and marks root-only checks as skipped. Scan as administrator runs all checks.
- Verdicts: Nothing detected, Problems found, Incomplete (with the skipped checks listed), Unknown.
  They come only from the script's verdict line. Without one, the result is Unknown and the log is offered.
- Scans take from 2 to 80 minutes on this Mac, so they run in the background, can be stopped, and do not
  block other sections.
- With no script chosen, the tab explains what Deep scan does and has a Choose script button.

### Clean
1. Preview clean runs `--dry-run` and lists what would happen. It cannot see everything that needs root, and says so.
2. Clean is available only after a preview with the same script fingerprint and scan folder.
3. The confirmation says: files are deleted permanently, not moved to the Trash, and it cannot be undone or stopped.
4. macOS asks for the administrator password. The script then rescans by itself, and that result is shown.

This is the one exception to the rule that only SafeRemover removes files. docs/DESIGN.md will say so.
With ORBIT_DRY_RUN=1, Clean is refused.

### Schedule and notifications
- OrbitMenu, which already runs all the time, starts scheduled scans: off, hourly, daily, weekly or monthly.
  A time missed during sleep runs once after waking. No new LaunchAgent; the menu bar app must be open.
- Scheduled scans are always read-only and never ask for a password.
- If the script is missing or changed, the scan is skipped and a notification says why.
- orbitapp:// links still only open screens and never start a scan.
- A shared lock stops Orbit and OrbitMenu from running two scans at once. Orbit cannot see runs started by Sweep
  or in Terminal, so turn off Sweep's schedule, if one is set, before turning on Orbit's.

### Smart Care and menu bar
- Smart Care shows the last deep scan result and its date, but does not start one because it takes too long.
- The menu bar Protection tile shows the last deep scan as well as the quick check.

### History
- Reads the script's own `log` folder, including Terminal and Sweep runs. Filters: all, only problems.
- Actions: open details, Show in Finder. Orbit does not delete logs.

### Code
- `Packages/SweepCore`: a copy of Sweep's package with its tests. The Sweep project is not touched.
- New `Packages/DeepScanKit`: approval, runs, schedule and lock, on top of SweepCore. No interface code.
- SweepCore's no-password runner is marked for development only. It becomes the supported way to scan without a
  password, and still refuses Clean.
- OrbitCore gets the protocol and result types, so OrbitUI does not depend on SweepCore.
- Not used from SweepCore: its LaunchAgent, its settings import, and its app names and prompts.
- Quitting during a Clean warns that it is still deleting. Quitting during a scan stops the scan.

## Testing
- SweepCore's tests keep passing, with new tests for approval, changed or missing scripts, the preview rule, the lock,
  schedule times and verdicts.
- Tests use harmless fake scripts in temporary folders. No automated test runs the real script or Clean.
- Comparison on this Mac: an Orbit scan and a Terminal scan with the same script and folder must agree on every check.
- Clean on the real system is tried only if the user asks for it.

## Rollout
Orbit is rebuilt with a Developer ID certificate, after confirming it with the user again. Sweep stays
installed until the user is satisfied, and removing it is their decision.

## Left to the builder
File layout, card grouping details, exact spacing and animation.
