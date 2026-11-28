# Things that cost me hours

Notes from getting `hdiutil` and `diskutil` to behave on a drive that wasn't built for this.

- **`StartOnMount`, not `WatchPaths`.** Attaching a bundle writes band files inside the drive, which re-fires a `WatchPaths` watch on that folder. The agent looped forever. `StartOnMount` is a plain boolean and fires per mounted filesystem.
- **Never pass `-mountpoint` to `hdiutil attach`.** macOS mounts at `/Volumes/<APFS volume name>` on its own. A failed attach with `-mountpoint` leaves an orphan directory in `/Volumes` that you can't remove without sudo.
- **`hdiutil` exit codes lie.** It can print "attach failed" while the volume mounts fine, and a blind retry attaches the same bundle twice. Check the mount table (`mount`), not the exit code.
- **`hdiutil info` image-path goes stale** after a bundle is moved while mounted. The live path is in `lsof -p <hdid-pid>`. Safest is eject, move, re-attach.
- **Half-attached images.** "no mountable file systems" often means the image is attached but its volume never mounted. Detach the whole-disk device (`hdiutil detach /dev/diskN`), not the mount point.
- **`diskutil image attach` is ~12x faster than `hdiutil attach`** when DiskImages is in a bad state (hdiutil waits ~125 s on a helper timeout), but launchd refuses it with "Operation not permitted". The script tries hdiutil first, with a 150 s leash, and falls back to diskutil. `diskutil image` has no `detach`; use `hdiutil detach`.
- **Never scan the drive on the main thread.** An unbounded directory walk of the whole drive blocked the UI for 9 s on a busy drive. Scans run on a background queue, depth-limited to 2, and never descend into a bundle.
- **`lsof` without `-p` on this machine hangs for minutes** and its zombies hold `diskarbitrationd` hostage. Use `ps | grep` or `lsof -p`.
- **Capturing a covered LSUIElement window:** `CGWindowListCopyWindowInfo` for the window id, then `screencapture -o -l <id>`.
