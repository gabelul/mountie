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


def helper_pids_for(bundle):
    """PIDs of diskimages-helper processes holding this bundle open.

    After a detach the helper lingers for a while and keeps the band files
    open, which makes the next attach fail with "Resource temporarily
    unavailable". The helper is found by its open files, since hdiutil info
    no longer lists the detached image.
    """
    try:
        out = subprocess.run(["/bin/ps", "-axo", "pid=,command="],
                             capture_output=True, timeout=30).stdout.decode("utf-8", "replace")
    except Exception:
        return []
    candidates = []
    for line in out.splitlines():
        line = line.strip()
        if "diskimages-helper" not in line:
            continue
        pid = line.split(None, 1)[0]
        if pid.isdigit():
            candidates.append(int(pid))
    if not candidates:
        return []

    hits = []
    for pid in candidates:
        try:
            files = subprocess.run(["/usr/sbin/lsof", "-p", str(pid)],
                                   capture_output=True, timeout=60).stdout.decode("utf-8", "replace")
        except Exception:
            continue
        if bundle in files:
            hits.append(pid)
    return hits


def kill_helpers(pids):
    """Stop lingering helpers. SIGTERM is ignored by them, so SIGKILL."""
    for pid in pids:
        subprocess.run(["/bin/kill", "-TERM", str(pid)], capture_output=True, timeout=30)
    time.sleep(1)
    for pid in pids:
        subprocess.run(["/bin/kill", "-KILL", str(pid)], capture_output=True, timeout=30)
    time.sleep(2)


def image_devices(bundle):
    """Device nodes of the image attached from this bundle path."""
    try:
        info = subprocess.run(["/usr/bin/hdiutil", "info", "-plist"],
                              capture_output=True, timeout=60)
        images = plistlib.loads(info.stdout).get("images", [])
    except Exception:
        return []
    devices = []
    for image in images:
        if image.get("image-path") != bundle and image.get("image-alias") != bundle:
            continue
        for entity in image.get("system-entities") or []:
            dev = entity.get("dev-entry")
            if dev:
                devices.append(dev)
    return devices


def detach_image(bundle):
    """Detach an image that is attached but whose volume never mounted.

    A half-attached image makes the next attach fail with "no mountable
    file systems", because hdiutil refuses to attach a bundle twice.
    """
    devices = image_devices(bundle)
    whole = devices[0] if devices else None
    if not whole:
        return False
    result = subprocess.run(["/usr/bin/hdiutil", "detach", whole],
                            capture_output=True, timeout=300)
    return result.returncode == 0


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

    detail = ""
    before = mounted_volumes(mount_table())
    for attempt in range(5):
        if attempt:
            time.sleep(4 * attempt)
            if up(mount_table()):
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

        if up(table):
            return True, "attached"

        # The volume name inside the bundle does not have to match the file
        # name (keycrew-dev.sparsebundle mounts as KeyCrewDev), so a new
        # mount point is the reliable signal that the attach worked.
        fresh = [p for p in mounted_volumes(table) if p not in before]
        if fresh:
            return True, "attached"

        if "already attached" in low or "in use" in low:
            # The image is up but its volume is not mounted yet.
            return True, "already attached"

        if result.returncode == 0:
            return True, "attached"

        if "resource temporarily unavailable" in low or "no mountable file systems" in low \
                or "no child processes" in low:
            # A stale diskimages-helper still holds the bundle, or the image
            # is attached with its volume never mounted. Give the helper a
            # moment to exit; if it lingers, ask it to go away.
            # Only safe when the volume is not mounted: killing the helper of
            # a live volume would pull the data out from under it.
            if any(is_mounted(table, c) for c in candidates):
                return False, text
            pids = helper_pids_for(bundle)
            if pids:
                kill_helpers(pids)
                continue
            if detach_image(bundle):
                continue
            continue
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
        except Exception as exc:
            log("drive check failed: %s" % exc)
        time.sleep(5)
    return [d for d in drives if os.path.ismount(d)]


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
    for gone in [d for d in drives if d not in up]:
        log("drive not available, skipping its bundles: %s" % gone)

    table = mount_table()
    for bundle, mount in registry:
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
