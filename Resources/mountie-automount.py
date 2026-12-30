#!/usr/bin/python3
"""Mountie - mount registered sparsebundles.

Runs at login (RunAtLoad) and whenever a filesystem mounts (StartOnMount).
Registry: ~/Library/Application Support/Mountie/automount.conf
One entry per line:

    <bundle path>|<mount point>

The mount point is optional (leave empty to let macOS pick
/Volumes/<VolumeName>). It is used only to decide whether the volume is
already up - the mount itself never passes -mountpoint, because a failed
attach with -mountpoint leaves a root-owned directory behind in /Volumes
that cannot be removed without sudo.
"""

import fcntl
import os
import plistlib
import subprocess
import time

HOME = os.path.expanduser("~")
CONF = os.path.join(HOME, "Library/Application Support/Mountie/automount.conf")
LOG = os.path.join(HOME, "Library/Logs/mountie-automount.log")
LOCK = os.path.join(HOME, "Library/Caches/Mountie/automount.lock")


def log(message):
    try:
        with open(LOG, "a") as fh:
            fh.write(message + "\n")
    except OSError:
        pass


def read_registry():
    """Registry entries as (bundle path, mount point) pairs."""
    try:
        with open(CONF) as fh:
            lines = fh.read().splitlines()
    except OSError:
        return []
    out = []
    for line in lines:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split("|", 1)
        path = parts[0].strip()
        mount = parts[1].strip() if len(parts) > 1 else ""
        if path:
            out.append((path, mount))
    return out


def mount_table():
    """Currently mounted filesystems, as one string."""
    try:
        return subprocess.run(["/sbin/mount"], capture_output=True,
                              timeout=30).stdout.decode("utf-8", "replace")
    except Exception:
        return ""


def is_mounted(table, mount_point):
    if not mount_point:
        return False
    return (" on %s " % mount_point) in table or (" on %s\n" % mount_point) in table


def volume_name(bundle):
    """Bundle file name without the .sparsebundle suffix."""
    return os.path.basename(bundle).replace(".sparsebundle", "")


def mounted_volumes(table):
    """Mount points under /Volumes, in table order."""
    points = []
    for line in table.splitlines():
        parts = line.split(" on ")
        if len(parts) < 2:
            continue
        point = parts[1].split(" ")[0]
        if point.startswith("/Volumes/"):
            points.append(point)
    return points


def image_devices(bundle):
    """Device nodes of the image attached from this bundle path.

    Returns None if inspection failed, [] if the image is not found,
    or a list of (device, mount_point) tuples if found.
    """
    try:
        info = subprocess.run(["/usr/bin/hdiutil", "info", "-plist"],
                              capture_output=True, timeout=60)
        images = plistlib.loads(info.stdout).get("images", [])
    except Exception:
        return None
    devices = []
    for image in images:
        if image.get("image-path") != bundle and image.get("image-alias") != bundle:
            continue
        for entity in image.get("system-entities") or []:
            dev = entity.get("dev-entry")
            mp = entity.get("mount-point")
            if dev:
                devices.append((dev, mp))
    return devices


def detach_image(bundle):
    """Detach an image that is attached but whose volume never mounted.

    A half-attached image makes the next attach fail with "no mountable
    file systems", because hdiutil refuses to attach a bundle twice.
    Never detaches a volume that has a mounted filesystem — that would
    pull the data out from under an application using it.

    hdiutil exit codes are unreliable, so we verify via hdiutil info that
    the device is actually gone before returning True.

    Returns True on verified detachment, False if still attached or
    volume is mounted, None if the state could not be determined.
    """
    devices = image_devices(bundle)
    if devices is None:
        return None  # inspection failed, can't tell
    if not devices:
        return True  # verified not attached
    whole = devices[0][0]  # (dev, mount_point) — take the device
    # Reject detach if any entity has a mounted filesystem.
    for dev, mp in devices:
        if mp:
            log("refusing to detach %s: volume mounted at %s" % (bundle, mp))
            return False
    try:
        subprocess.run(["/usr/bin/hdiutil", "detach", whole],
                       capture_output=True, timeout=300)
    except (subprocess.TimeoutExpired, OSError) as exc:
        log("detach failed: %s" % exc)
        return None
    remaining = image_devices(bundle)
    if remaining is None:
        return None  # can't verify post-detach state
    if remaining:
        return False  # still attached
    return True  # verified detached


def attach(bundle, mount=""):
    """Attach a bundle, retrying while a previous detach is still settling.

    Returns (ok, detail). hdiutil exit codes are unreliable - it sometimes
    reports failure for a volume that did come up, and reports success for
    an image that did not. The mount table is the only source of truth, so
    it is checked before and after every attempt. Retrying blindly would
    attach the same bundle twice.

    hdiutil is tried first with a short timeout because diskutil image attach
    is refused by the sandbox when it runs from a LaunchAgent ("Operation not
    permitted"). hdiutil can block for two minutes when a helper is in a bad
    state, so diskutil is the fallback.
    """
    name = volume_name(bundle)
    candidates = [p for p in (mount, "/Volumes/" + name) if p]

    def up(table):
        return any(is_mounted(table, c) for c in candidates)

    def image_attached():
        """True when hdiutil info lists this specific bundle with a mount point."""
        try:
            info = subprocess.run(["/usr/bin/hdiutil", "info", "-plist"],
                                  capture_output=True, timeout=30)
            images = plistlib.loads(info.stdout).get("images", [])
        except Exception:
            return False
        for image in images:
            if image.get("image-path") != bundle and image.get("image-alias") != bundle:
                continue
            ents = image.get("system-entities") or []
            mp = next((e.get("mount-point") for e in ents if e.get("mount-point")), None)
            if mp:
                return True
        return False

    detail = ""
    before = mounted_volumes(mount_table())
    for attempt in range(5):
        if attempt:
            time.sleep(4 * attempt)
            if up(mount_table()) or image_attached():
                return True, "attached"
        # hdiutil goes through DIHelperProxy and can block for the full two
        # minute timeout when a helper is in a bad state. diskutil talks to
        # the framework directly and returns in seconds, but it is refused by
        # the sandbox in launchd context. Try hdiutil with a short leash and
        # fall back to diskutil.
        try:
            result = subprocess.run(["/usr/bin/hdiutil", "attach", bundle],
                                    capture_output=True, timeout=150)
        except subprocess.TimeoutExpired:
            result = subprocess.run(["/usr/sbin/diskutil", "image", "attach", bundle],
                                    capture_output=True, timeout=300)
        text = (result.stdout + result.stderr).decode("utf-8", "replace").strip()
        low = text.lower()
        detail = text
        table = mount_table()

        if up(table) or image_attached():
            return True, "attached"

        # hdiutil exit codes and stderr messages are unreliable. Only
        # a verified mount point or hdiutil info confirms success.
        if "already attached" in low or "in use" in low:
            # The image is up but its volume may not be mounted yet.
            # Re-check rather than trusting the message.
            table = mount_table()
            if up(table) or image_attached():
                return True, "attached"
            # Attached but unmounted — not a usable state yet.
            return False, text

        if "resource temporarily unavailable" in low or "no mountable file systems" in low \
                or "no child processes" in low:
            # A stale diskimages-helper may still hold the bundle, or the image
            # may be attached with its volume never mounted. Do not auto-kill
            # helpers: killing the helper of a live volume pulls the data out
            # from under it. Try detaching any half-attached image instead.
            if any(is_mounted(table, c) for c in candidates):
                return False, text
            detached = detach_image(bundle)
            if detached is True:
                continue
            # False (still attached) or None (unknown) — fail closed.
            return False, text
        return False, text
    return False, detail


def drives_for(registry):
    """Volume roots (/Volumes/<name>) that hold the registered bundles."""
    drives = []
    for bundle, _ in registry:
        parts = bundle.split("/")
        if len(parts) > 3 and parts[1] == "Volumes":
            root = "/Volumes/" + parts[2]
            if root not in drives:
                drives.append(root)
    return drives


def wait_for_drives(drives, timeout=120):
    """Wait for every drive that holds a pinned bundle, asking diskutil to
    mount it when it is attached but unmounted. After boot an external drive
    can show up late. Returns the drives that are mounted when time runs out."""
    deadline = time.time() + timeout
    pending = list(drives)
    while pending and time.time() < deadline:
        pending = [d for d in pending if not os.path.ismount(d)]
        if not pending:
            break
        try:
            out = subprocess.run(["/usr/sbin/diskutil", "list", "-plist"],
                                 capture_output=True, timeout=30).stdout
            for disk in plistlib.loads(out).get("AllDisksAndPartitions", []):
                for part in disk.get("Partitions", []):
                    name = part.get("VolumeName")
                    if name and "/Volumes/" + name in pending and not part.get("MountPoint"):
                        log("mounting drive %s (%s)" % (name, part.get("DeviceIdentifier")))
                        subprocess.run(["/usr/sbin/diskutil", "mount", part["DeviceIdentifier"]],
                                       capture_output=True, timeout=60)
                        # Verify the mount actually took before moving on.
                        time.sleep(1)
                        pending = [d for d in pending if not os.path.ismount(d)]
        except Exception as exc:
            log("drive check failed: %s" % exc)
        time.sleep(5)
    return [d for d in drives if os.path.ismount(d)]


def bundle_drive_available(bundle, available_drives):
    """True if the bundle's parent drive is mounted, or if it's local."""
    parts = bundle.split("/")
    if len(parts) > 3 and parts[1] == "Volumes":
        root = "/Volumes/" + parts[2]
        return root in available_drives
    return True


def main():
    registry = read_registry()
    if not registry:
        return

    # The agent can fire from RunAtLoad and from WatchPaths at the same time.
    # One run at a time, or two attaches race for the same bundle.
    try:
        os.makedirs(os.path.dirname(LOCK), exist_ok=True)
        handle = open(LOCK, "w")
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            log("skip (already running)")
            return
    except OSError:
        handle = None

    drives = drives_for(registry)
    up = wait_for_drives(drives)
    available_drives = set(up)
    for gone in [d for d in drives if d not in available_drives]:
        log("drive not available, skipping its bundles: %s" % gone)

    # Only attempt bundles on drives that are actually mounted.
    active_registry = [(b, m) for b, m in registry
                       if bundle_drive_available(b, available_drives)]

    table = mount_table()
    for bundle, mount in active_registry:
        if not os.path.isdir(bundle):
            log("skip (missing): %s" % bundle)
            continue

        if is_mounted(table, mount):
            continue

        ok, detail = attach(bundle, mount)
        table = mount_table()

        if ok:
            log("%s: %s" % (detail, bundle))
            continue

        # Fall back to the volume name macOS would have used.
        name = volume_name(bundle)
        if is_mounted(table, "/Volumes/" + name):
            log("attached (reported %s): %s" % (detail, bundle))
        else:
            log("FAILED: %s :: %s" % (bundle, detail))


if __name__ == "__main__":
    main()
