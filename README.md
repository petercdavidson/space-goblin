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

## Features

**Home screen**
- **Disks**: every mounted volume with a usage bar and free space; click to scan.
- **Locations**: Home, Applications, Desktop, Documents, Downloads, Library, Movies, Music,
  Pictures, Public, iCloud Drive, and more; click to scan.
- **New Scan**: pick any folder (⌘O), or drop a folder on the window or Dock icon.
- **Recent Scans**: path, last-scan date, and size. Double-click (or select → Scan) to rescan.
  Right-click to remove one, or use Clear Recents. "Return to …" reopens the last results
  without rescanning.

**Treemap**
- Nested folders with name and size headers. Files are drawn as page icons with a folded
  corner and show their name and size.
- Items too small to draw are combined into an "N items" grid tile.
- On a whole-disk scan, **Free Space** appears as a striped block.
- **Hover** shows a card with icon, name, size, % of the current view, file count, modified
  date, full path, and hidden/restricted badges.
- **Breadcrumbs** in the toolbar (click any level; long paths collapse into a menu), plus Home
  and Zoom Out buttons.
- **Zoom in** by double-clicking a folder, pressing Return, ⌘↓, or pinching out. **Zoom out**
  with Esc, ⌘↑, pinching in, or the mouse back button. Zooming is animated.
- **Right-click menu**: Quick Look, Show in Finder, Zoom In, Rescan, Ignore, and Copy Path.
- **Read-only by design**: Space Goblin never creates, modifies, moves, or deletes files, or
  changes their metadata. Use Show in Finder to act on what you find.
- **Space** toggles Quick Look for the selection.
- **Options (gear) menu**: color by Folder or by File Type (with a legend of totals per type),
  hover info on/off, animation on/off, Rescan, Show in Finder.
- **Ignore menu**: hide Free Space, Hidden Files, or Restricted Files (owned by another
  user, e.g. system files). Items you ignore via right-click are listed there and can be
  restored individually or with Clear List. Settings persist and are also in Settings (⌘,).

**Scanner**
- Multi-threaded `readdir`/`fstatat` walker. Reports allocated size on disk (matches `du`),
  counts hard links once, and skips other mounted volumes and APFS system-volume duplicates.
- Shows live progress (files, folders, bytes, current path); you can cancel at any time.

## Project layout

```
Sources/SpaceGoblin/
  App/        SpaceGoblinApp.swift   app entry, menu commands, Dock/"Open With" handling
  Model/      FileNode, Scanner, WindowModel (per-window state & actions), Preferences/Recents
  Treemap/    TreemapLayout (squarified layout), TreemapRenderer (bitmap drawing),
              TreemapNSView (events, hover, context menu, Quick Look, zoom animation), Palette
  Views/      ContentView, HomeView, ScanningView, TreemapScreen (breadcrumbs, menus, hover card, status bar)
  Util/       formatting, volumes/locations, permissions, benchmark & self-test
scripts/make_icon.swift   draws the app icon (build.sh turns it into AppIcon.icns)
```

## Developer flags

```bash
BIN="$(swift build -c release --show-bin-path)/SpaceGoblin"
"$BIN" --bench /Applications                  # scan + print stats, no UI
"$BIN" --selftest /path/to/scratch/folder     # exercises zoom/rescan/ignore/layout (read-only)
open "build/Space Goblin.app" --args --scan ~/Downloads --focus ~/Downloads/Old
```
