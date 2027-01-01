# Mountie Product Backlog

**Product Vision:** Make external drives work like native Mac storage without reformatting them. Mountie creates a Mac-compatible APFS workspace inside a sparsebundle on the existing drive (exFAT, APFS, HFS+ — macOS supports exFAT writes natively; NTFS is read-only without third-party software), then manages mount/eject/auto-mount/safe-removal reliably.

**Target User:** People who use external drives with Macs and hit "Disk Not Ejected Properly" / exFAT corruption / manual mount hassle. Technical enough to have the problem, not technical enough to script `hdiutil` reliably. Primary focus: exFAT drives (native macOS read/write); APFS/HFS+ also supported.

---

## Competitive Landscape (Primary Sources)

| App | Price | Model | Core Focus | Mountie Differs By |
|-----|-------|-------|------------|-------------------|
| **Jettison** | $4.95 (direct, 2022 review — unconfirmed) / 15-day trial | One-time | Auto-eject before sleep, remount on wake | Sparsebundle workspace creation + management, not just ejection |
| **Mountain** | $5.99 (MAS) / trial on site | One-time | Menu-bar mount/eject, groups, sleep eject | Sparsebundle creation/resize/verify, exFAT-native workflow |
| **Ejectify** | €6.99 (direct, Mac utility) | One-time | Sleep eject/remount, encrypted APFS unlock | Workspace creation + management, not just ejection |
| **Ejectify iPhone** | $3.99 IAP (separate product) | One-time + IAP | iPhone companion for Ejectify Mac | N/A — different product |
| **DropDMG** | $24.99 (MAS/direct) | One-time | Pro disk image creation (DMG, sparsebundle, etc.) | Menu-bar runtime manager, auto-mount, safe removal workflow |
| **Spundle** | Free (Howard Oakley) | Free | Create/resize/compact sparsebundles | Runtime mount/eject/auto-mount/pinning, menu-bar UI |

**Key Insight:** No competitor combines **sparsebundle workspace creation** + **menu-bar runtime management** + **auto-mount on drive connect** + **safe removal workflow** in one app. Mountie's moat is the *end-to-end exFAT workspace workflow*.

---

## Backlog Items

### P0 — Paid Beta (Commercial MVP)

| ID | Title | Description | Acceptance Criteria | Dependencies | Status |
|----|-------|-------------|---------------------|--------------|--------|
| P0-1 | **Sidebar navigation + filter chips** | Left sidebar: All Volumes, Mounted, Ejected, Pinned, Locations (configured folders). Counts update live. Combine with existing search + sort. | Sidebar visible; clicks filter list; counts match Store data; search/sort still work | P0-2 | `done` (sidebar + locations functional) |
| P0-2 | **Themed drive badges + status pills** | `Theme.swift`: dimensional drive badge (gradient + LED indicator), shared typography/spacing/adaptive colors. Text labels so status isn't color-dependent. | Badge shows mounted/ejected/offline with icon + text; works in light/dark; consistent across ManagerRow/PopoverRow | — | `done` (DriveBadge + StatusBadge) |
| P0-3 | **Consistent cards + compact popover** | `Components.swift`: ManagerRow and PopoverRow share card structure. Explicit Mount/Eject buttons. Readable capacity (used/total/%). Native accessible switches. | Visual parity between manager/popover; buttons labeled; VoiceOver reads state; capacity format consistent | P0-2 | `done` (ManagerRow + PopoverRow updated) |
| P0-4 | **First-run onboarding** | "Choose a drive → Create or find a workspace → Open in Finder". Explains permissions, auto-mount, safe removal in plain language. Bypass for configured users. Skip + reopen option. | Fresh launch shows onboarding; configured launch skips; completes workspace creation; Help menu has "Show Onboarding" | P0-1 | `in progress` (functional flow implemented) |
| P0-5 | **Persistent automation preferences (FIXED)** | `autoMountEnabled` in UserDefaults survives restart. `init()` checks preference before installing agent. | Disable auto-mount → restart → still disabled; pins unchanged | — | `done` (9404bd7) |
| P0-6 | **Atomic agent script updates (FIXED)** | `refreshInstalledScript()` uses `replaceItemAt` (APFS atomic) with fallback. No failure window. | Update app → script updates atomically; no "file exists" error | — | `done` (9404bd7) |
| P0-7 | **Verified image identity in Python agent** | `attach()` removes `up(table) or image_attached()` fallback. Only `image_attached()` (hdiutil info confirms specific bundle + mount point) proves success. | Same-named unrelated volume does NOT trigger false success | — | `pending` |
| P0-8 | **Safe removal workflow** | Distinguish ejecting a workspace (sparsebundle) from ejecting its physical host drive. Coordinate Mount/Eject/Eject All with shared lock. Identify busy apps via lsof. Never claim physical drive safe until verified. | Eject All only ejects workspaces; "Eject Drive" action separate; busy app list shown; physical drive unplug only after all workspaces ejected | P0-3 | `pending` |
| P0-9 | **Trustworthy storage reporting** | Separate: mounted FS usage (`df`), image footprint (band files), configured ceiling (Info.plist), remaining physical drive space. Display all four in manager + popover. | Four distinct numbers visible; units consistent; updates on mount/eject/resize | — | `pending` |
| P0-10 | **Meaningful verification** | Detached check parses Info.plist as plist (not UTF-8). Band-file test looks in correct directory (`bands/`). Result displayed with explicit limits: "Verified: structure OK (no checksum possible for sparsebundle)". | Verify action shows explicit result + limitations; no false "verified OK" | — | `pending` |
| P0-11 | **Native switch toggles (FIXED)** | Settings uses `.switch` with `tint(Theme.terracotta)`, proper labels, keyboard support. | VoiceOver reads toggles; Tab navigates; Space toggles; color matches theme | — | `done` (9404bd7) |
| P0-12 | **Settings scroll + footer (FIXED)** | Folders list scrollable. Done button in normal footer (not overlay). | Many folders scroll; Done at bottom; Enter dismisses | — | `done` (9404bd7) |

### P1 — Commercial v1

| ID | Title | Description | Acceptance Criteria | Dependencies | Status |
|----|-------|-------------|---------------------|--------------|--------|
| P1-1 | **Drive-specific automation rules** | Per-drive: auto-mount on connect, auto-eject on sleep, notify on mount/eject. | Per-drive toggles in Settings; rules apply only to that drive's bundles | P0-1 | `pending` |
| P1-2 | **Low-space alerts** | Notify when mounted FS > 90% or physical drive < 5% free. Configurable thresholds. | Notification fires at threshold; shows which volume/drive | P0-9 | `pending` |
| P1-3 | **Multiple workspace presets** | Save named configurations (folders + pins + rules) for different drives/workflows. Switch via menu. | Preset list in Settings; switch updates folders/pins/rules instantly | P0-1 | `pending` |
| P1-4 | **Diagnostics export** | "Export Diagnostics" bundles: last 100 log lines, Store state, mount table, hdiutil info, diskutil list. For support. | Button in Settings → saves .zip to Desktop; contains expected files | — | `pending` |
| P1-5 | **Recovery guidance** | On eject failure: "App X has files open on Volume Y. Quit X or Force Eject (may lose data)." On drive missing: "Drive Z disconnected. Volumes A,B,C will remount when reconnected." | Error messages actionable; include app names from lsoff; drive reconnect guidance | P0-8 | `pending` |
| P1-6 | **Direct-download update mechanism** | Sparkle or custom: check GitHub releases, download .app, verify signature, replace atomically. | "Check for Updates" in menu; downloads only newer versions; verifies codesign | — | `pending` |

### P2 — Validate Demand

| ID | Title | Description | Acceptance Criteria | Dependencies | Status |
|----|-------|-------------|---------------------|--------------|--------|
| P2-1 | **Encrypted workspace creation** | "Create encrypted workspace" uses macOS APFS encryption (FileVault-style). Passphrase stored in Keychain. | Encrypted sparsebundle mounts without passphrase prompt after first unlock | P0-1 | `pending` |
| P2-2 | **Scheduled mounting** | "Mount at 9 AM weekdays" / "Eject at 6 PM" via launchd or XPC. | Schedule UI in Settings; runs reliably; logs to agent log | P1-1 | `pending` |
| P2-3 | **Per-drive rules UI** | Visual rule builder per configured folder: when drive connects → mount pinned / mount all / notify only. | Rule builder in Locations section; preview of what will happen | P1-1 | `pending` |
| P2-4 | **Storage history** | Track used/total over time (last 30 days). Sparkline in manager row. | Sparkline visible; data persists across restarts; privacy-respecting (local only) | P0-9 | `pending` |
| P2-5 | **Additional disk-image formats** | Support .dmg, .sparseimage, .iso mount/eject (read-only for .iso). | Format badge on row; mount works; verify works for supported formats | — | `pending` |

### Research Only (Separate Products)

| ID | Title | Why Separate |
|----|-------|--------------|
| R-1 | Drive health monitoring (SMART) | Different data source, different failure modes, liability |
| R-2 | Backup integrations (Time Machine, rclone, rsync) | Backup is a separate workflow; data integrity consequences |
| R-3 | Synchronization (iCloud, Syncthing, Resilio) | Sync engines are complex; Mountie is about the container, not the sync |
| R-4 | Pooling / JBOD presentation | Virtualization layer; kernel extension or FUSE territory |
| R-5 | NTFS/exFAT write support | macOS doesn't support reliably; requires kernel extension |

---

## Commercial Hypothesis

**Model:** Direct download, one-time purchase ($15–20), 14-day trial. Direct distribution avoids Mac App Store sandbox requirements (notarization still required for public release; kept deferred).

**Test:** Build P0 → 50 beta users via TestFlight/direct → measure: trial→paid conversion, daily active use, support tickets/week.

**Go/No-Go (proposed experiment):** ≥15% trial→paid at $15 + ≥3 DAU/week + ≤2 critical bugs/week → proceed to P1. These are experimental thresholds, not established benchmarks.

---

## Verification Requirements (Pre-Release)

| Area | Test | Tool |
|------|------|------|
| Filtering | All/ Mounted/ Ejected/ Pinned/ Locations filter correctly | `scripts/test.sh` + manual |
| Preferences restart | Disable auto-mount → restart → still disabled; pins persist | Manual + `scripts/test.sh` |
| Registry migration | Move bundle → pin moves; Delete bundle → pin removed | `scripts/test.sh` |
| Unknown image state | Half-attached bundle → resize/delete/move abort | `scripts/test.sh` |
| Duplicate volume names | Two bundles with same internal volume name → attach correct one | Manual + Python test |
| Agent concurrency | Swift + Python both try same bundle → lock prevents conflict | Manual stress test |
| Mounted verifyVolume | Mounted volume → verify runs `diskutil verifyVolume` | Manual |
| Light/Dark mode | All screens render correctly in both appearances | Manual + screenshot CI |

---

## Decision Log

| Date | Decision | Rationale |
|------|----------|-----------|
| 2026-12-31 | Direct download, one-time purchase | Avoid MAS sandbox + notarization friction for disk utilities |
| 2026-12-31 | $15–20 price point | Between Jettison ($5) and DropDMG ($25); reflects workspace creation value |
| 2026-12-31 | P0 scope = paid beta | Onboarding + reliable auto-mount + safe removal = minimum commercial value |
| 2026-12-31 | Exclude backup/sync/pooling | Separate products; Mountie's moat is the exFAT workspace workflow |