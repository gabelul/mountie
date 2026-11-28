# Sparse Manager

A small macOS menu bar app that manages APFS sparsebundles living on an exFAT external drive.

I keep a 1 TB exFAT SSD (`MyEXT`). exFAT can't be resized and can't hold symlinks, so anything that needs a real filesystem (Python venvs, node_modules, git worktrees) goes into a sparsebundle: an APFS volume that lives as a folder of 8 MB band files on the drive and only takes the space it uses. This app is the remote control for those.

## What it does

- Lists every `.sparsebundle` under `/Volumes/MyEXT` (root, `SparseVolumes/`, one level of subfolders)
- Mount / eject, with used vs. ceiling size
- Create, resize (grow is instant, shrink is limited by used space), delete to Trash
- Move a bundle into `MyEXT/SparseVolumes/` (eject, move, re-attach)
- Pin a bundle to auto-mount at login
- Mounts `MyEXT` itself if the drive is plugged in but macOS hasn't mounted it yet

## Build

```
SIGN_ID=<codesign identity hash> scripts/build.sh
```

Needs macOS 13+, Xcode command line tools. Installs to `~/Applications/Sparse Manager.app`.

Sign with a real Apple Development identity (`security find-identity -v -p codesigning`). Ad-hoc signing changes the app identity on every build and macOS asks for removable volume access again each time.

## How auto-mount works

Pinned bundles are listed in `~/Library/Application Support/SparseManager/automount.conf`, one `<bundle path>|<mount point>` per line. The app installs `sparse-manager-automount.py` to `~/Library/Scripts/` and a LaunchAgent (`com.booplex.sparse-manager.automount`) that runs it at login and on every filesystem mount.

The script waits up to two minutes for `MyEXT`, mounts it if needed, then attaches each pinned bundle that isn't already up.

## Things that cost me hours

- **`StartOnMount`, not `WatchPaths`.** Attaching a bundle writes band files inside MyEXT, which re-fires a `WatchPaths` watch on that folder. The agent looped forever. `StartOnMount` is a plain boolean and fires per mounted filesystem.
- **Never pass `-mountpoint` to `hdiutil attach`.** macOS mounts at `/Volumes/<APFS volume name>` on its own. A failed attach with `-mountpoint` leaves an orphan directory in `/Volumes` that you can't remove without sudo.
- **`hdiutil` exit codes lie.** It can print "attach failed" while the volume mounts fine, and a blind retry attaches the same bundle twice. Check the mount table (`mount`), not the exit code.
- **`hdiutil info` image-path goes stale** after a bundle is moved while mounted. The live path is in `lsof -p <hdid-pid>`. Safest is eject, move, re-attach.
- **Half-attached images.** "no mountable file systems" often means the image is attached but its volume never mounted. Detach the whole-disk device (`hdiutil detach /dev/diskN`), not the mount point.
- **`diskutil image attach` is ~12x faster than `hdiutil attach`** when DiskImages is in a bad state (hdiutil waits ~125 s on a helper timeout), but launchd refuses it with "Operation not permitted". The script tries hdiutil first, with a 150 s leash, and falls back to diskutil. `diskutil image` has no `detach`; use `hdiutil detach`.
- **Never scan the drive on the main thread.** An unbounded directory walk of MyEXT blocked the UI for 9 s on a busy drive. Scans run on a background queue, depth-limited to 2, and never descend into a bundle.
- **`lsof` without `-p` on this machine hangs for minutes** and its zombies hold `diskarbitrationd` hostage. Use `ps | grep` or `lsof -p`.
- **Capturing a covered LSUIElement window:** `CGWindowListCopyWindowInfo` for the window id, then `screencapture -o -l <id>`.

## Layout

```
Sources/SparseManager.swift          the whole app
Resources/sparse-manager-automount.py  login agent script
Resources/Info.plist, AppIcon.icns, icon-1024.png
scripts/build.sh                     compile, bundle, sign, install
scripts/migrate-to-folder.sh         one-off: move bundles into SparseVolumes/
```
