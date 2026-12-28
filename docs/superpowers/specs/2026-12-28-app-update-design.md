# Updates of Orbit itself

Orbit finds newer versions on its GitHub releases page and installs them after a click.

## What the user sees
- A daily check, on by default, with a switch in Settings, General. It is silent when there is no news or no connection.
- A check by hand: Settings, the Orbit menu, and the version in the side menu. It always answers, and shows a skipped version again.
- A window with the version, the size and the notes, and three choices. Skip this version: not offered again by itself.
  Later: the side menu keeps showing it, and the next daily check opens the window again. Download and install: one click, with a Stop button while it downloads.
- Orbit closes and opens again when the new version is in place.

## Rules
- Source: the latest release of kushal211/Orbit. Drafts and test versions are ignored. The tag is `v1.2.3` and the file `Orbit-1.2.3.zip`.
- Checked before anything changes: size, the SHA-256 that GitHub lists, the signature of every file, the team of the installed copy,
  the bundle identifier, the version and the macOS it needs. If one fails, nothing is changed.
- The swap is a move on the same disk. If the new app cannot be placed, the old one is moved back from the Trash.
- It waits while a backup, a restore, a removal or a deep scan runs, also one started by the menu bar app. This is asked again right before the swap.
- A copy without a developer certificate, one in a folder that cannot be changed and one that macOS runs from a temporary place cannot
  update themselves. They say why and open the download page.
- A test run never checks by itself and never installs.

## Approaches
- Own code on top of the GitHub API: chosen, because the project has no third-party code and the releases are there already.
- Sparkle: well tested, but a third-party framework with its own key and feed file.
- Only a link to the download page: simplest, but leaves the installation to the user, who asked for it to be done.

## To publish a version
Raise the version in both plists, run `scripts/release-app.sh`, tag `v<version>`, and attach `Orbit-<version>.zip` to the release.
The notes are shown in Orbit from their first heading on.
