# Space Goblin — project notes

## Read-only by design
Space Goblin is a visualization and analysis tool only. It must never create, modify, move, or
delete the user's files, or change their metadata (timestamps, xattrs, "last opened" dates).
Don't add actions like Trash, Compress, Rename, or Open; the user does those in the Finder.

## Versioning
Every change gets a new, clearly named version:
1. Bump `CFBundleShortVersionString` (MAJOR.MINOR.PATCH: minor for features/behavior changes,
   patch for fixes and tweaks) and increment `CFBundleVersion` by 1 in `Resources/Info.plist`.
   Edit the plist text directly; `plutil -replace` re-sorts all the keys.
2. Add an entry at the top of `CHANGELOG.md`.
3. When committing, tag the commit `vX.Y.Z` (e.g. `v2.1`).

The app reads the version from Info.plist (embedded in the binary by `Package.swift`) and shows
it in a bottom corner (bottom-left on Home/Scanning, right end of the treemap status bar).
