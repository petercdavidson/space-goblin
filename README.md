# Space Goblin

A native macOS disk-space visualizer. Scan a disk or folder and explore it as a nested,
zoomable treemap: every rectangle's area is proportional to how much space it takes.

Rebuilt from scratch in Swift / SwiftUI + AppKit (macOS 15 or later). The current version is
shown in a bottom corner of the app; see [CHANGELOG.md](CHANGELOG.md) for what changed.

## Build & run

Only the Xcode **Command Line Tools** are needed (full Xcode works too). To work in Xcode, open
`Package.swift` (`xed .`); `build.sh` is still what assembles the `.app` bundle.

```bash
./build.sh              # builds the app and copies it to the Dropbox folder below
./build.sh --install    # …and also copies it to /Applications
OUTPUT_DIR= ./build.sh  # only build into ./build
```

Each build is assembled in `build/` and then copied to
`~/Library/CloudStorage/Dropbox-Personal/My Scripts and Utilities/Space Goblin.app`, so it syncs to
other Macs. Set `OUTPUT_DIR=/some/folder` to copy it somewhere else instead.

For the most complete results, give the app **Full Disk Access** (System Settings → Privacy &
Security → Full Disk Access). The Home screen shows a banner when it's off, and the status bar
counts folders macOS refused to let it read.

### Code signing
`build.sh` signs with a self-signed certificate named **Space Goblin Local Signing** when it's in
the login keychain. macOS then recognizes every build as the same app (by bundle ID and
certificate), so Full Disk Access survives rebuilds and updates. Without the certificate, it signs
ad hoc, and each build counts as a new app that needs Full Disk Access granted again.
`SIGN_ID= ./build.sh` forces ad hoc; `SIGN_ID="Other Name" ./build.sh` uses another identity.

To set it up on another Mac that builds Space Goblin, create a self-signed code-signing
certificate with that name (Keychain Access → Certificate Assistant → Create a Certificate,
type “Code Signing”). The private key stays in the keychain; never commit it. Macs that only run
the app from Dropbox don't need the certificate.

## Features

**Home screen**
- **Disks**: every mounted volume with a usage bar and free space; click to scan.
- **Locations**: Home, Applications, Desktop, Documents, Downloads, Library, Movies, Music,
  Pictures, Public, iCloud Drive, and more; click to scan.
- **New Scan**: pick any folder (⌘O), or drop a folder on the window or Dock icon.
- **Scans**: every scan from the last 24 hours, with live progress for ones still running.
  Scans keep going in the background when you return Home (several can run at once). Finished
  results are saved (in Space Goblin's own Caches folder) and kept for 24 hours, even across
  quits, unless you rescan that location or close the card (✕ on hover). Quitting while a scan
  is running asks first.
  Disks, locations, and recents with loaded results show a "Results ready" / "Scanning" badge
  and open those results instead of scanning again; use Rescan (⌘R) for a fresh scan.
- **Recent Scans**: path, last-scan date, and size. Double-click (or select → Open/Scan) to open.
  Right-click to rescan or remove one, or use Clear Recents.

**Treemap**
- Nested folders with name and size headers. Files are drawn as page icons with a folded
  corner and show their name and size.
- Items too small to draw are combined into an "N items" grid tile.
- On a whole-disk scan, **Free Space** appears as a striped block in the lower right, next to a
  cross-hatched **Unreadable & System** block: space in use that the scan couldn't see
  (unreadable folders, swap, local snapshots, other system volumes), so the map adds up to the disk.
- **"N folders couldn't be read"** in the status bar opens a list of those folders, grouped by
  cause (macOS privacy protection, permissions such as system folders or other users' homes,
  removed during the scan).
- **Hover** shows a card with icon, name, size, % of the current view, file count, modified
  date, full path, and badges for hidden items, items owned by others, and folders that
  couldn't be read.
- **Breadcrumbs** in the toolbar (click any level; long paths collapse into a menu), plus Home
  and Zoom Out buttons.
- **Zoom in** by double-clicking a folder, pressing Return, ⌘↓, or pinching out. **Zoom out**
  with Esc, ⌘↑, pinching in, or the mouse back button. Zooming is animated.
- **Right-click menu**: Quick Look, Show in Finder, Zoom In, Rescan, Hide, and Copy Path (plus
  Skip This Folder for a folder still being read).
- **List** (toolbar button or ⌥⌘L): a sidebar on the right listing the items in the current view
  with their sizes, sortable by name or size. Clicking a row selects it on the map;
  double-click and right-click work as they do on the map.
- **Possible Duplicates** (the list's second tab, or ⇧⌘D): files in the current view that match
  by name, size and date modified, and folders whose contents all match that way (whatever the
  folders are called), biggest extra space first. It goes only by what the scan already knows;
  file contents are never read or compared. Click a copy to select it on the map. Hidden items
  are left out, and it waits for a running scan to finish.
- **Read-only by design**: Space Goblin never creates, modifies, moves, or deletes files, or
  changes their metadata. Use Show in Finder to act on what you find.
- **Space** toggles Quick Look for the selection.
- **Options (gear) menu**: color by Folder or by File Type (with a legend of totals per type),
  hover info on/off, animation on/off, live map updates (Fast/Calm), Show List, Rescan, Show in Finder.
- **Hide/Show menu**: hide Free Space, Unreadable & System Space, Hidden Files, or Still
  Scanning Space, each with its size in a badge (Hidden Files: its file count with Size By:
  Number of Files). The disk-only rows are left out on a folder scan, and Still Scanning Space
  only shows while some of the disk is unread (grey on a stopped scan). Items you hide via right-click are listed there and can be
  unhidden one at a time or with Unhide All. Hidden items are left out of the map and its
  totals and aren't read by later scans. Settings persist and are also in Settings (⌘,).

**Scanner**
- Multi-threaded `getattrlistbulk` walker (names and sizes come back in batches, so network
  drives don't need a round trip per file; falls back to `readdir`/`fstatat`). Reports allocated
  size on disk (matches `du`), counts hard links once, and skips other mounted volumes and APFS
  system-volume duplicates.
- **Online-only files** (Dropbox, iCloud Drive and other cloud folders, not downloaded) take no
  space on disk, so they count as 0 bytes. **Show Online-Only Files at Full Size** (Options, or
  Settings → General) shows them at their full size instead, striped. Scan progress still goes by
  space on disk. Scanning never downloads file contents; a cloud folder that hasn't been listed on
  this Mac yet gets its listing fetched, as it would in the Finder.
- **While scanning**, choose (Options → While Scanning, or Settings) between:
  - **Live Map** (default): the treemap laid out from everything read so far. **Live Map
    Updates** (Options or Settings) is **Fast** (up to 5 times a second) or **Calm** (about every
    ¾ s); either way it slows down on its own if drawing the map takes long, so the scan isn't
    held up. Folders still being read are drawn in muted colors; a folder turns full-color as
    soon as everything inside it has been read, and then it can be selected, zoomed into and
    right-clicked while the rest of the scan goes on. Free space and, on disk scans, a dotted
    **Still scanning** block sit in the lower right (Hide → Still Scanning Space leaves it out).
  - **Progress**: a progress bar with files, folders, size, elapsed time and the current path.
  Switch mid-scan with **Show Progress** / **Show Live Map**.
- A progress strip under the live map shows files, size, elapsed time, % (for disks), and the
  current path, with **Stop Scan** (⌘.). Counts include folders still being read; a folder
  that takes more than a couple of seconds (e.g. a huge render folder on a slow server) is
  shown with how many of its items have been read so far, with a **Skip This Folder** button.
  A skipped folder is listed with the unreadable folders as "Skipped" for this scan only; Rescan
  it later to read it.
- **Stopping keeps what was read.** A stopped scan shows its map so far (unread folders muted)
  with **Resume Scan**, which picks up the folders that weren't finished, and **Start Over**.
  Stopped scans are kept for 24 hours like finished ones, and quitting during a scan stops and
  saves it.

## Project layout

```
Sources/SpaceGoblin/
  App/        SpaceGoblinApp.swift   app entry, menu commands, Dock/"Open With" handling
  Model/      FileNode, Scanner, ScanSession (live scans & kept results), WindowModel (per-window state & actions), Preferences/Recents
  Treemap/    TreemapLayout (squarified layout), TreemapRenderer (bitmap drawing),
              TreemapNSView (events, hover, context menu, Quick Look, zoom animation), Palette
  Views/      ContentView, HomeView, ScanningView (progress strip), TreemapScreen (breadcrumbs, menus, hover card, status bar)
  Util/       formatting, volumes/locations, permissions, benchmark & self-test
scripts/make_icon.swift   draws the app icon (build.sh turns it into AppIcon.icns)
```

## Developer flags

```bash
BIN="$(swift build -c release --show-bin-path)/SpaceGoblin"
"$BIN" --bench /Applications                  # scan + print stats, no UI
"$BIN" --duplicates ~/Pictures                 # scan + list possible duplicates, no UI
"$BIN" --selftest /path/to/scratch/folder     # exercises live scans, sessions, zoom/rescan/ignore/layout (read-only)
SG_TRACE=1 "$BIN" --selftest /Applications     # …and prints the cost of each live-scan refresh
open "build/Space Goblin.app" --args --scan ~/Downloads --focus ~/Downloads/Old
"$BIN" --snapshot /Applications/Utilities out.png --scanning   # render the map to a PNG
"$BIN" --snapshot-strip / strip.png 860                        # render the progress strip
```
