# Changelog

Every change to Space Goblin gets a new version. The version is set in `Resources/Info.plist`
and shown in a bottom corner of the app (e.g. `v2.1`); the build number is in About Space Goblin.

- **Version** (`CFBundleShortVersionString`): `MAJOR.MINOR.PATCH`. Bump MINOR for new features
  or behavior changes, PATCH for bug fixes and small tweaks, MAJOR for a rewrite.
- **Build** (`CFBundleVersion`): a whole number that goes up by one with every version.

## 2.24.1 (build 29) — 2026-12-04

- **Hide/Show menu sizes are rounded badges** on the right (macOS's own style), instead of
  plain grey text.
- **Still Scanning Space is gone from the menu once a scan is complete.** On a stopped scan it's
  still there, grey, and can still be switched.

## 2.24.0 (build 28) — 2026-12-04

- **Possible Duplicates**: the list beside the map has a second tab (or Navigate → Show Possible
  Duplicates, ⇧⌘D) listing files in the current folder that match another by name, size and
  date modified, and folders whose contents all match that way, whatever the folders are called.
  Matching folders are listed once, not every file inside them as well. Biggest extra space
  first; click a group to see its copies, and a copy to select it on the map (right-click for
  Show in Finder, Quick Look and Copy Path). It goes only by what the scan already knows: file
  contents are never read or compared, so check before deleting anything. Hidden items are
  left out, and it waits for a running scan to finish. A million files take about half a second.
- **The Hide/Show menu shows how much each row is**, in grey on the right: Free Space,
  Unreadable & System Space, Hidden Files and Still Scanning Space. Hidden Files shows a file
  count instead with Size By: Number of Files.
- **Folder scans leave out the disk-only rows** (Free Space, Unreadable & System Space, Still
  Scanning Space) from the Hide/Show menu. They're still in Settings as defaults for disk scans.
- **Still Scanning Space is last** in the Hide/Show menu, and grey when no scan is running
  (it can still be switched).
- **Fix:** things being hidden were hard to see shrinking away unless you held Shift for slow
  motion. The animation now waits until its first frame is on screen before it starts, so a
  slow first frame no longer uses up the shrinking step, and that step is a little longer.
- Developer aid: `--duplicates <folder>` scans a folder and prints its possible duplicates.

## 2.23.0 (build 27) — 2026-12-04

- **The Restricted Files rule is gone** from the Hide/Show menu and Settings. It hid files owned
  by another user or the system, but most of those (everything in /Applications, for one) are
  perfectly readable, ownership doesn't decide what you can clean up, and it never hid folders,
  because hiding root-owned /Users would have hidden your whole home folder.
- **Folders the scan couldn't open are just "unreadable" now**, not also "restricted". On a disk
  scan their contents are part of Unreadable & System Space, as before; the "N folders couldn't
  be read" list (with its "Restricted by permissions" group) is unchanged.
- **The ownership badge stays**: hover over something that isn't yours and it still says
  "Owned by the system (root)" or "Owned by *name*". It's checked when you hover instead of
  during the scan, so scans no longer ask for each item's owner.
- Saved scans from earlier versions load as before.

## 2.22.0 (build 26) — 2026-12-04

- **Hiding and showing animate in steps at every level**, not just the top two: when something
  deep inside a folder is hidden or shown, every box around it on the way up (and beside it)
  slides as well, and its own folder leaves a blank space for it.
- **The hide/show animation runs on the graphics hardware** (Core Animation) instead of being
  redrawn on every frame, so it stays smooth however many boxes move. Before, frames took around
  25–30 ms on a typical folder, with a stall at the start; done the old way, every level would
  have taken up to a second a frame on a deep folder such as /Library.
- A very big change (over 2,500 boxes moving) still falls back to animating the top two levels.
- Developer aids: `--morph-bench <folder>` prints how many pieces an animation uses and how long
  it takes to set up; `SG_DEMO_MORPH=<slowdown>` hides and shows a deep box every few seconds,
  slowed down; `SG_DEMO_FREEZE=<0…1>` holds each animation at that point.

## 2.21.0 (build 25) — 2026-12-04

- **The Hide/Show menu points things out on the map.** While the mouse is on Free Space,
  Unreadable & System Space, Still Scanning Space, Hidden Files or Restricted Files, those boxes
  get a yellow outline and the rest of the map dims (when that thing is shown; small items lumped
  together are outlined if any of them count).
- **Animation speed setting** (Settings → General → Zoom and hide animations): Off, Slow, Normal
  or Fast, in place of the on/off switch.
- **Hold Shift as an animation starts for slow motion**, as older macOS did with its animations.
- **Hiding and showing animate in steps:** something hidden goes away first and leaves a blank
  space, then the rest close the gap; for something shown again, the rest make room first, then
  it appears.
- **Spacing presets instead of sliders** (Settings → Map Appearance → Spacing): Cozy (the old
  defaults) and Compact (corners 4 pt, no space between boxes except a hairline between top-level
  folders, 2 pt inside folders, 0.5 pt around files). Earlier slider settings go back to Cozy.
- **Rescan (the toolbar button and ⌘R) rescans the folder you're looking at** and stays there;
  at the top it rescans everything. Its hover text names the folder, and its right-click menu
  adds Rescan Everything when you're in a folder.
- **New Scan of This Folder** in the right-click menu of folders in the path and on the map: a
  separate scan of just that folder. The scan you were in is kept (it's on the Home screen).
- **Fix:** the startup disk showed as "/" in hover text (the path's tooltip and Rescan's); it's
  now "Macintosh HD (/)".

## 2.20.0 (build 24) — 2026-12-04

- **Hide is now Hide/Show** in the toolbar button, its menu and Settings (tab and heading).
- **Hidden things get a slashed eye** instead of a blank, in the Hide/Show menu and Settings.
  The eyes are drawn as plain pictures, so they also show (and the titles line up) on macOS
  versions that leave symbols out of menus, as Golden Gate did.
- **Right-clicking the gear or eye button opens its menu on every macOS.** When there's no
  pop-up button to click (as on Golden Gate), the right click is passed on as a left click.
- **Settings… at the bottom of the gear menu**, with the gear and ⌘, like the one in the menu bar.
- **Rescan and List are separate buttons** in the toolbar instead of sharing one shape.
- **The Rescan button's hover text says Rescan “path” (⌘R).**
- **Fix:** the size at the end of the path in the toolbar was cut off ("1.61…") when it grew in
  place, e.g. after a rescan or while scanning. The path now always takes its full width.

## 2.19.0 (build 23) — 2026-12-04

- **Rescan button in the toolbar**, to the right of the Hide (eye) button; the List button is
  now last. While a scan runs it restarts the scan.
- **The path in the toolbar highlights under the mouse** (like the Home and back buttons), so
  you can see where a click goes. Its right-click menu adds **Rescan** for that folder.
- **Hide uses eyes, like layers in Adobe apps:** an eye when something is shown, nothing when
  it's hidden, instead of check marks (Hide menu) and switches (Settings → Hide). The menu's
  top section is just **Hide**, and **Unhide All in This Scan** only appears when you've hidden
  items.
- **Size Boxes By comes before Color By** in the Options menu.
- **Quick Look is gone from the right-click menus** (map and list). Space, ⌘Y and double-clicking
  a file in the list still open it.

## 2.18.0 (build 22) — 2026-12-04

- **Number of Files shows counts everywhere.** With Size Boxes By: Number of Files, the list
  (its column is **Files**, sorted by it), the list's header, the path in the toolbar, the
  right-click menu's title and the selected item in the status bar show file counts instead of
  sizes. The hover card shows both, with Files on top, and Files now has a percentage like Size
  (also shown for the small-items box).
- **"N smaller items" boxes are hatched (or dotted)** when everything in them is online-only.
- **Show Online-Only Files at Full Size** is the new name for Count Online-Only Files at Full
  Size, and **Draw online-only items** can be changed whether it's on or off.
- **Right-click menus in the toolbar work.** Right-clicking the path offers Show in Finder and
  Copy Path again, the list button Show/Hide List, and Zoom Out (when zoomed in) Zoom Out and Go
  to Top, instead of AppKit's "Icon and Text / Icon Only" menu. The Options and Hide menus now
  open a moment after the right-click rather than inside it, in case that's what left the
  toolbar unresponsive.
- **Hide free space from a right-click.** Right-clicking Free space or Unreadable & system in the
  list, or those blocks (and Still scanning) on the map, offers to hide them in this scan.
- **Combine Nested Folders in more right-click menus:** on every folder that would be combined
  (the innermost one too), not just the outermost.

## 2.17.0 (build 21) — 2026-12-04

- **Hide settings belong to each scan.** The Hide menu (the eye) now turns free space, unreadable
  & system space, still-scanning space, hidden files and restricted files on or off for just this
  scan, along with the items you've hidden in it. **Settings → Hide** is now only the defaults new
  scans start with; changing it leaves scans that are already open or saved alone. The list of
  hidden items is gone from Settings (it's in each scan's Hide menu), and the Hide menu has
  **Defaults for New Scans…** to get there.
- **Hiding and unhiding is animated.** When something is hidden or shown again (or Size By,
  Combine Nested Folders, Show Packages as Files, Show Folder Names or Count Online-Only Files at
  Full Size changes), the boxes slide to their new places, and anything that went away shrinks
  out, so it's easy to see what changed. Follows the Animate Zooming and Hiding setting.
- **Online-only folders are hatched too** (folders with nothing downloaded in them), and the
  hatching is lighter. New **Draw online-only items** setting (Settings → General): Hatched, or
  Dotted Outline (a slightly faded box with a dotted edge).
- **"…" strips.** With Show Folder Names set to a few levels deep, folders at the first level
  without names get a "…" strip, so it's clear there's more inside.
- **Shorter Options menu** (the gear): While Scanning, Live Map Updates, Show List, Animate
  Zooming, Rounding/Spacing/Text Size/File Types and Full Disk Access are gone from it (they're
  in Settings; Show List is the toolbar button and ⌥⌘L). **Size Boxes By** is now listed like
  Color By, and **Zoom Out** and **Go to Top** only show when you're zoomed in.
- **Full Disk Access** is in Settings → General, with whether it's on.
- **Right-click menus:**
  - The path at the top: **Show in Finder** and **Copy Path** for the folder clicked.
  - The gear and eye open their menus; the list button offers **Show List / Hide List**.
  - Tab options (New Tab, Close Tab, Show/Hide Tab Bar) only show on the tab bar or blank space
    in the toolbar.
  - The list beside the map: **Hide List** from its header or empty space.
  - On the map: a combined folder (or one that could be combined) offers **Combine Nested
    Folders**, and a package or anything inside one offers **Show Packages as Files**.

## 2.16.0 (build 20) — 2026-12-04

- **Count online-only files at full size.** New **Count Online-Only Files at Full Size** setting
  (Options menu, or Settings → General). Online-only files (in Dropbox, iCloud Drive and the like,
  not downloaded) take no space on this Mac, so normally they count as 0 bytes. With this on, they
  count at their full size, the way the Finder lists them, and are drawn **striped** so they don't
  read as space taken. Changing it doesn't need a rescan. A disk scan's progress and its "Still
  scanning" block still go by space on disk, so 100% still means the whole disk.
- **Hover info for online-only items:** files show a "Not downloaded" badge and their full size;
  folders show how much inside them is online-only.

## 2.15.0 (build 19) — 2026-12-04

- **Hidden items belong to their scan.** Items you hide with Hide now only apply to the scan you
  hid them in, instead of to every scan. The Hide menu lists and unhides just this scan's items;
  Settings → Hide groups them by scan. They're kept when you rescan, and forgotten when you close
  the scan. Items hidden before this version were given to each recent scan they're inside.
- **Hover info is always on.** The Show Info on Hover setting is gone.
- **Packages shown as files have square corners** (no folded corner), so they stand apart from
  real files.
- **"Protected by macOS privacy" with Full Disk Access on:** in the list of folders that couldn't
  be read, these are now called "Protected by macOS" and explained as folders macOS keeps closed
  even to apps with Full Disk Access (System Integrity Protection and some apps' private data),
  without the Full Disk Access button.
- **Who owns it:** the hover badge for restricted items now names the owner, e.g. "Owned by the
  system (root)", instead of "Owned by another user".

## 2.14.0 (build 18) — 2026-12-04

- **Show packages as files.** New **Show Packages as Files** setting (Options menu, or Settings →
  Map Appearance): packages like `.app`, `.photoslibrary` and `.bundle` are drawn as one file box,
  colored by their own type, instead of a folder with their contents inside. Double-click one
  for Quick Look; Zoom In (right-click, Return or ⌘↓) still opens it up. With Size Boxes By:
  Number of Files, a package's box is still sized by the files inside it.

## 2.13.0 (build 17) — 2026-12-04

- **Size boxes by number of files.** New **Size Boxes By** setting (Settings → General, or the
  Options menu): **Disk Space** (as before) or **Number of Files**, which sizes each box by how
  many files are inside it. Folder name strips then show file counts.
- **Edit the file-type colors.** Settings → **File Types** lists the categories Color By File
  Type uses: change a category's name, color and extensions, add or remove categories, drag to
  reorder (the first category that lists an extension wins), or Reset to Defaults. Packages
  whose extension is listed (not just apps) color everything inside them with their category.
  The legend in the status bar now opens these settings when clicked.
- **File names and folder names hide separately.** **Show Text** is replaced by **Show File
  Names** (names, sizes and block labels) and **Show Folder Names**, which now has an **Off**
  choice. An old Show Text setting that was off carries over as both off.
- **Settings has tabs** (General, Map Appearance, File Types, Hide), so the window isn't so tall.
- **Resizable Home sidebar.** Drag the divider beside New Scan and Recent Scans; the width is
  remembered.
- **Scan results are kept until you close them** instead of for 24 hours. "Scanned … ago" turns
  orange once results are over a day old and red after a week (Home screen, Recent Scans and the
  map's status bar).
- **Combine Nested Folders** now also combines a folder whose only other content is Finder
  clutter (`.DS_Store`, `.localized`, `Icon`), so two-folder chains like `folder/subfolder`
  combine as expected.
- **Fix:** the map's dark background no longer reaches up under the toolbar, which made an odd
  dark band in the header above the map.

## 2.12.0 (build 16) — 2026-12-04

- **Map appearance settings.** Settings → Map Appearance has sliders for **Corner rounding**
  (down to square), **Space between boxes**, **Space inside folders** (around nested boxes),
  **Space between files** and **Text size**, plus Reset Appearance.
- **Show Text** (Settings, or the Options menu): turn it off to hide every name, size and label.
  Folders lose their name strips too, which leaves room for more boxes.
- **Show Folder Names** down to a chosen level (top level only, 2–5 levels deep, or all).
  Folders deeper than that get no name strip, so their contents get the room.
- **Combine Nested Folders** (Settings or the Options menu): a folder that holds nothing but
  another folder (and so on) is drawn as one box named like `a/b/c`. Zooming into it goes
  straight to the innermost folder.
- **"Folders couldn't be read" opens a window** instead of a popover: a larger sheet
  over the window, with a Done button.
- **The list now starts below the toolbar** (and tab bar) instead of running up beside the
  title bar. Drag its left edge to resize it; the width is remembered.

## 2.11.0 (build 15) — 2026-12-02

- **Stop and resume scans.** Cancel Scan is now **Stop Scan**: it keeps everything read so far
  and shows the map, with **Resume Scan** (reads only the folders that weren't finished) and
  **Start Over**. Stopped scans are kept for 24 hours like finished ones; quitting during a scan
  stops and saves it so it can be resumed later.
- **Skip This Folder.** When one folder is taking a long time, skip it from the progress strip
  or by right-clicking it. It's listed with the unreadable folders as "Skipped" (this scan only;
  Rescan it later to read it).
- **Finished folders come alive mid-scan.** In the live map, folders still being read are muted;
  each one turns full-color as soon as it's done, and can then be selected, zoomed into and
  right-clicked while the rest of the scan continues.
- **Faster live map.** New **Live Map Updates** option: **Fast** (default, up to 5 times a
  second) or **Calm** (about every ¾ s). Updates slow down on their own when the map is
  expensive to draw, so scanning isn't held up.
- **List sidebar.** The List toolbar button (⌥⌘L) opens a sortable list of the items in the
  current view with their sizes. Click a row to select it on the map; double-click and
  right-click work like they do on the map.
- **Ignore is now Hide** (menu, right-click and Settings), and "Clear List" is **Unhide All**.

## 2.10.0 (build 14) — 2026-12-02

- **Huge folders no longer look stuck.** The file count and size now go up while a folder is
  being read, not only when it's finished. A folder that takes more than a couple of seconds
  (say, tens of thousands of render frames on a slow network drive) is named in the progress
  line with how many of its items have been read so far.
- **Cancel and Ignore stop a folder partway.** Cancelling a scan, or ignoring the folder being
  read, now takes effect within a fraction of a second instead of waiting for the whole folder.
- **Faster on network drives.** Folders are read with `getattrlistbulk`, which gets names and
  sizes in batches instead of asking the server about each file separately. Local scans are
  about 25–30% faster too.
- A few protected macOS system folders (e.g. data vaults under `/private/var/folders`) that
  were silently left out before now appear in the list of unreadable folders.

## 2.9.0 (build 13) — 2026-12-02

- **Results are kept for 24 hours, even across quits.** Finished scans are saved in Space
  Goblin's own Caches folder and come back (with "Results ready") the next time you open the
  app. Results older than 24 hours are dropped; Close Results or a rescan discards the saved copy.
- **Warning before quitting during a scan.** Quitting while a scan is running asks first, since
  the scan would stop and its progress would be lost.
- **Tabs from the title bar.** Right-click the top of the window for New Tab and Show/Hide Tab
  Bar (when only one tab is open); right-click a tab for Close Tab and Close Other Tabs. Also
  File → New Tab (⌘T) and the tab bar's + button.
- Removed the **View** menu.
- Recent Scans shows the home folder by its name instead of `~` (subfolders still show as
  `~/Developer` etc.).

## 2.8.0 (build 12) — 2026-12-02

- **Arrow keys pick a folder.** In the map, the arrow keys move the selection between the
  top-level items of the current view (nearest one in that direction); Return zooms into it.
- **Right-click works during a scan.** Quick Look, Show in Finder, Copy Path and Ignore are
  available while the map is still building (Zoom In and Rescan wait for the scan to finish).
  The "Clicking and zooming unlock when the scan finishes" hint is gone.
- **Ignoring a folder mid-scan skips it.** The scan stops reading inside a folder you ignore
  while it runs. If you un-ignore it later, it's read again once the scan is done.
- Live-scan map refreshes cut straight to the new layout instead of cross-fading.
- Removed the **Show/Hide Unscanned** button from the progress strip (it's still in Ignore →
  Still Scanning Space).
- Removed the empty **Edit** menu and the Home screen's toolbar Scan button (the New Scan card
  and ⌘O do the same).
- The version in the corner no longer shows the build number; About still does.
- Fixed: the toolbar turned black after opening a map until the window was resized.

## 2.7.0 (build 11) — 2026-12-02

- **Hide Still scanning space.** During a whole-disk scan, the live map can leave out the
  "Still scanning" block so what's been read so far fills the whole map. Toggle it with
  **Hide Unscanned / Show Unscanned** on the progress strip, Ignore → Still Scanning Space, or in
  Settings. The setting is remembered.
- The progress strip keeps its buttons whole in narrow windows; the folder path, then the
  "clicking unlocks when done" hint, give way first.
- New developer flag: `--snapshot-strip <folder> <out.png> <width>` renders the progress strip.

## 2.6.1 (build 10) — 2026-12-02

- **Full Disk Access now survives rebuilds.** `build.sh` signs with a local self-signed
  certificate (“Space Goblin Local Signing”) when it's in the keychain, instead of ad hoc. macOS
  now identifies the app by bundle ID and certificate rather than by a per-build fingerprint, so
  Full Disk Access granted once keeps working across updates. Falls back to ad hoc without it.

## 2.6.0 (build 9) — 2026-12-02

- **See which folders couldn't be read.** Clicking the orange "N folders couldn't be read" warning
  now lists them, grouped by cause: protected by macOS privacy (Full Disk Access fixes these),
  restricted by permissions (system folders and other users' home folders; normal, and Full Disk
  Access doesn't change it), removed during the scan (harmless), and other errors. Each has Show in Finder; the privacy group links to the
  Full Disk Access settings.
- **Unreadable & System block.** After a whole-disk scan, space the disk reports as in use but the
  scan couldn't see (unreadable folders, swap, local snapshots, other system volumes) is shown as
  a cross-hatched block next to Free Space in the lower right, so the map adds up to the disk.
  Hide it from the Ignore menu or Settings.
- The map now switches to full color the instant the scan is complete (no fade).
- **Fix:** scanning `/private/var`, `/private/tmp` or `/private/etc` directly gave an empty result,
  because the path was shortened to its `/var`-style symlink. Paths are now resolved with `realpath`.
- `--bench` lists unreadable folders by cause; the self-test checks that cancelling returns Home.

## 2.5.0 (build 8) — 2026-12-02

- **Grayed out while scanning.** The live map is drawn desaturated and slightly dimmed until the
  scan is complete, then fades back to full color, so it's clear the picture isn't final yet.
  Hover highlights stay at full strength.
- New developer flag: `--snapshot <folder> <out.png> [--scanning]` renders a folder's treemap to
  a PNG offscreen, for checking visuals without the UI.

## 2.4.1 (build 7) — 2026-12-02

- **Fix:** `build.sh` could produce an app whose executable still carried the previous version
  number, because the Swift build didn't relink when only `Info.plist` changed. It now always
  relinks, so the version shown always matches.

## 2.4.0 (build 6) — 2026-12-02

- **Best-guess live map.** While scanning, the treemap is laid out from everything read so far,
  including folders that aren't finished, so it shifts as the scan goes and ends up as the final
  map. Folders sit to the upper left; **Free Space** and (on whole-disk scans) the **Still
  scanning** block always go last, in the lower-right corner, during and after the scan.
- **Look-only while building.** Clicking, double-clicking, right-clicking, pinching, zoom keys and
  breadcrumbs are off until the scan finishes, so nothing moves out from under the pointer.
  Hovering still shows the info card. A folder you were zoomed into before a rescan is restored
  when the scan finishes.
- **Choose what to watch while scanning:** the **Live Map**, or a **Progress** screen with a
  progress bar and stats. Pick it under Options → While Scanning or in Settings, or switch
  mid-scan with Show Progress / Show Live Map. Live Map is the default.
- Replaces 2.3's completion-order layout and the double-click into the Still scanning block.

## 2.3.0 (build 5) — 2026-12-02

- **No more jumping during scans.** A folder now appears on the treemap only once it's completely
  scanned, and folders are placed in the order they finish, filling columns from the left. Each
  new one takes its space from the gray **Still scanning** block, so the ones already shown stay
  where they are. When the scan ends, the map switches to the usual largest-first layout.
- **Free space and Still scanning are always on the right**, in their own column (along the
  bottom in a tall folder), during and after the scan.
- Hovering the Still scanning block names the folders being read. **Double-click it** to look
  inside the biggest one, which uses the same rules.
- Removed the dashed "still scanning" folder outlines, since unfinished folders aren't drawn now.

## 2.2.0 (build 4) — 2026-12-02

- **Live treemap while scanning.** The treemap opens as soon as a scan starts and fills in as
  folders are read, so you can hover, zoom, Quick Look and Show in Finder mid-scan. Folders still
  being read have a dashed outline and "…" after their size; refreshes crossfade in about every ¾ s.
  On whole-disk scans a dotted **Not scanned yet** block shows the space still to be read.
  A progress strip under the map replaces the old full-screen progress view.
- **Background scans.** Going Home no longer cancels a scan, and several can run at once.
  Running scans appear on Home in a new **Scans** section with live progress.
- **Kept results.** Finished scans stay loaded until you quit, rescan that location (⌘R), or close
  them from Home. Opening a disk, location, recent, or dropped folder that has results shows them
  instead of rescanning; each remembers where you were zoomed. Badges mark what's loaded.
- Added **Cancel Scan** (⌘.). Rescanning a single folder is disabled until the scan finishes.
- Under the hood: scanner workers hand finished directory reads to the main thread, which
  attaches them and recomputes only the parts of the tree that changed (≈10 ms per refresh
  for 1.2 M files, no slowdown in scan time).

## 2.1.1 (build 3) — 2026-12-02

- **Fix:** network (SMB) drives and other non-APFS volumes showed as 100% full with 0 bytes free.
  macOS reports 0 "important usage" capacity for those volumes, which was used instead of the
  real available space. Space Goblin now uses the larger of the two values, on both the Home
  screen and the treemap's Free Space block.

## 2.1 (build 2) — 2026-12-02

- **Read-only.** Space Goblin no longer creates, modifies, moves, or deletes files, or changes
  their metadata. Removed **Compress**, **Move to Trash** (and its ⌘⌫ shortcut), and **Open**
  (opening a file records a "last opened" date on it). Use **Show in Finder** to act on files.
- `--selftest` is now read-only too.
- The version is shown in a bottom corner of every screen (bottom-left on Home, end of the status bar on the treemap).
- Builds are copied to the Dropbox "My Scripts and Utilities" folder.

## 2.0 (build 1) — 2026-11-26

- Rebuilt from scratch as a native macOS app (SwiftUI + AppKit): Home screen with disks,
  locations and recent scans; multi-threaded scanner; zoomable squarified treemap with hover
  info, breadcrumbs, and ignore filters.
