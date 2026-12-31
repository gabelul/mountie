# Changelog

All notable changes to Mountie. Format loosely follows Keep a Changelog.

## [Unreleased]

### Added
- Settings panel (gear icon in manager window and popover):
  - Launch at login toggle (SMAppService)
  - Auto-mount volumes toggle (installs/removes the LaunchAgent)
  - Notifications toggle (defaults to on)
  - Scan folders list with add/remove
  - Open agent log button
  - App version display
- Event-driven refresh: NSWorkspace mount/unmount notifications replace blind polling (safety-net timer reduced from 4s to 30s)
- FSEvents watcher on configured folders — folder changes trigger instant refresh
- User notifications on mount/eject/delete/resize failures (requires one-time permission)
- Eject All button in the manager window
- Search field to filter bundles by name in the manager window
- Sort picker: name, size, or mount state
- Open-files detail in eject failure messages (via lsof)
- Verify integrity action: `diskutil verifyVolume` when mounted, bundle structure check when detached
- Integration test script (`scripts/test.sh`) with disposable sparsebundles — 13 tests covering create/attach/detach/resize/verify/data survival
- This CHANGELOG

### Fixed
- `refreshInstalledScript`: removed existing file before move so updates don't fail when the script already exists

## [0.1.0] - 2026-12-30

### Safety hardening (from advisor review)
- `detachAndVerify`: no `-force` — never pull a busy filesystem out from under an app
- `ImageState` enum: detached / attached / unknown, fails closed on inspection errors
- Half-attached images (attached, no mount point) correctly report `.attached`
- `resize`, `delete`, `moveToFolder`: exhaustive switches — `.unknown` aborts
- Cross-process advisory lock (flock) shared between Swift app and Python LaunchAgent
- `ensureDriveMounted`: verifies parent volume actually mounted, checks Info.plist, bounded polling
- Python `detach_image`: rejects mounted volumes, returns three-state result
- Python `attach`: removed unreliable fresh-mount-name acceptance
- Python `wait_for_drives`: fixed inverted pending list
- Registry migration on move, unregistration on delete
- Atomic script installation with `moveItem` (works on first install)
- Resize confirmation dialog before ejecting a mounted volume
- Re-attach errors surfaced instead of silently ignored