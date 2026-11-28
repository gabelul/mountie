# booplex.com project page draft

Where: `/projects`, same format as the other entries. The site is DB-managed through `/hq`, so this is copy to paste in, not a code change.

**Title:** Sparse Manager

**One line:** A menu bar app that keeps APFS volumes on a drive that isn't APFS.

**Body**

My Mac is always almost full, so my projects live on an external SSD. That drive is exFAT. No symlinks, no resizing, and a `._` file next to every file I touch.

I found the way around it by accident: a sparsebundle is a real APFS volume stored on the exFAT drive as a folder of small files. Venvs, node_modules and git all behave. Then I had seven of them and a stack of `hdiutil` commands I kept looking up, so I made a menu bar app. Mount, eject, resize, create, and pin a volume to mount at login.

It's one Swift file and it's built for my setup. If you have the same problem, the notes on what broke (`hdiutil` exit codes lie, among other things) are in the repo and probably more useful than the app.

**Links:** GitHub `gabelul/sparse-manager` · demo video

**Image:** `.github/assets/demo-1.png` (real screenshot, not the mockup)

**Meta description (under 160 chars):** A macOS menu bar app that mounts, ejects and resizes APFS sparsebundles stored on an exFAT external drive.
