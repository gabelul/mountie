<p align="center">
  <img src=".github/assets/banner.svg" alt="Mountie: a menu bar remote control for APFS sparsebundles" width="100%"/>
</p>

# Mountie

**A macOS menu bar app that mounts, ejects, resizes and auto-mounts the APFS sparsebundles stored on any folder or external drive.**

I made this out of necessity, not because I wanted another app.

My Mac is always almost full and I have a lot of projects. So everything lives on a 1 TB external SSD. Problem is, that drive is exFAT, and APFS just wasn't an option on it. And exFAT is miserable for dev work: it can't hold a symlink, so venvs and node_modules break, it can't be resized, and every file I touch gets a `._` AppleDouble twin sitting next to it. Git trips on them. Finder's sidebar gets weird about the whole drive.

I found the way out by accident. I made a sparsebundle for one project, just to get a real filesystem, and everything simply worked. It's an APFS volume that lives on the exFAT drive as a folder of 8 MB band files. Symlinks work, no `._` litter, and it only takes the space it actually uses.

Then I had seven of them. Seven volumes, a pile of `hdiutil` commands I kept googling, and an auto-mount agent that looped forever until I figured out why. So I wrapped the whole mess in a menu bar app. It's very much built for my setup, and it works.

<p align="center">
  <img src=".github/assets/demo-1.png" alt="Mountie window listing sparsebundles with usage bars, mount state, pin and overflow menu" width="760"/>
</p>

---

No account, no key, nothing to sign up for. macOS 13 or newer.

## Install

**Download:** grab `Mountie-<version>.dmg` from [Releases](https://github.com/gabelul/mountie/releases), drag Mountie to Applications.

The app isn't notarized (that needs a paid Apple Developer ID and I'm not putting my name on a certificate for a side tool), so macOS will refuse to open it the first time. Once:

1. Open Mountie. macOS says it can't verify it. Click Done.
2. System Settings, Privacy & Security, scroll down, click **Open Anyway** next to Mountie.
3. Open it again and confirm.

If you'd rather not trust a binary from a stranger, and that's fair, build it yourself. It's one Swift file:

```bash
git clone https://github.com/gabelul/mountie.git
cd mountie
scripts/build.sh
```

That compiles it, builds the `.app` and installs it to `~/Applications`. Needs the Xcode command line tools (`xcode-select --install`).

First launch: click **Add folder…** and point it at the folder or drive that holds your `.sparsebundle` images. Mountie looks two levels down. New volumes you create go in the first folder you added.

---

## What it does

- Lists every `.sparsebundle` in the folders you pick, with a used-versus-ceiling bar
- Mounts and ejects. The mount table decides if it worked, because `hdiutil` exit codes lie
- Creates new bundles, resizes them (growing is instant, shrinking stops at used space), sends them to the Trash
- Moves a bundle into a `SparseVolumes/` folder inside your first folder (eject, move, re-attach)
- Pins bundles to mount at login through a LaunchAgent
- Remounts the drive a folder lives on when it's plugged in but macOS hasn't mounted it yet (I haven't tested a real cold plug-in yet)

Built and tested on my own setup: one exFAT SSD, seven volumes. If yours behaves differently, [open an issue](https://github.com/gabelul/mountie/issues/new?template=volume-misbehaves.md).

## How auto-mount works

Pinned bundles go in `~/Library/Application Support/Mountie/automount.conf`, one `<bundle path>|<mount point>` per line. The app installs `mountie-automount.py` to `~/Library/Scripts/` plus a LaunchAgent, `com.booplex.mountie.automount`, that runs at login and whenever a filesystem mounts.

The script waits up to two minutes for the drives your pinned bundles live on, mounts them if needed, then attaches every pinned bundle that isn't already up. It uses `StartOnMount` rather than `WatchPaths`: attaching a bundle writes band files inside the drive, which re-fires a directory watch on it and loops the agent forever.

Log: `~/Library/Logs/mountie-automount.log`.

## Known rough edges

- When macOS disk services are in a bad state, `hdiutil attach` blocks for about 125 seconds. The script waits it out, then falls back to `diskutil image attach`, which is much faster but gets refused from a LaunchAgent. A restart clears it. Details in [docs/lessons.md](docs/lessons.md).
- The app dies on reboot. It lives in the menu bar and isn't a login item by default (System Settings, General, Login Items).
- Not notarized, see Install.

## Layout

```
Sources/Mountie.swift                  the whole app
Resources/mountie-automount.py         the login agent script
Resources/Info.plist, AppIcon.icns
scripts/build.sh                       compile, bundle, sign, install
scripts/make-dmg.sh                    build the release DMG
docs/lessons.md                        what went wrong, and why
docs/design/mockup-v1.png              the design mockup the UI was built from
```

---

## Related

Other tools for agents that care about quality:

- **[slopbuster](https://github.com/gabelul/slopbuster)** — AI text humanizer. 100+ patterns, two-pass audit, three-tier scoring. Makes AI-generated prose, code comments, and academic writing sound human.
- **[pixelslop](https://github.com/gabelul/pixelslop)** — Design quality scanner. Opens real pages in Playwright, measures actual pixels, catches visual AI slop.
- **[pixeltamer](https://github.com/gabelul/pixeltamer-gpt-image-skill)** — Generate, edit, and compose images with gpt-image-2. Real design output, not mangled AI text.
- **[stitch-kit](https://github.com/gabelul/stitch-kit)** — Design superpowers for AI coding agents. 35 skills for ideation, generation, iteration, and production conversion via Google Stitch MCP.

---

Built by Gabi @ [Booplex.com](https://booplex.com) — because exFAT and symlinks don't mix, and my Mac has no room left. MIT.
