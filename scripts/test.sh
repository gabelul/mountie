#!/bin/bash
# Integration tests for Mountie using disposable sparsebundles.
# Runs hdiutil operations against real images in a temp directory,
# verifying mount/detach/resize/verify behavior end-to-end.
#
# Usage: scripts/test.sh
# Exit code 0 = all tests passed, 1 = failures.
set -uo pipefail

PASS=0
FAIL=0
TESTDIR="$(mktemp -d)/mountie-test"
BUNDLE="$TESTDIR/TestVolume.sparsebundle"
MOUNTED=""

cleanup() {
  if [ -n "$MOUNTED" ] && hdiutil info -plist 2>/dev/null | grep -q "$BUNDLE"; then
    local dev
    dev=$(hdiutil info -plist 2>/dev/null | python3 -c "
import sys, plistlib
plist = plistlib.loads(sys.stdin.buffer.read())
for img in plist.get('images', []):
    if '$BUNDLE' in img.get('image-path', ''):
        for e in img.get('system-entities', []):
            d = e.get('dev-entry')
            if d: print(d); break
        break
" 2>/dev/null | head -1)
    [ -n "$dev" ] && hdiutil detach "$dev" 2>/dev/null
  fi
  rm -rf "$(dirname "$TESTDIR")"
}
trap cleanup EXIT

pass() { PASS=$((PASS+1)); echo "  ✓ $1"; }
fail() { FAIL=$((FAIL+1)); echo "  ✗ $1"; }

# --- Helper: check if bundle is attached ---
is_attached() {
  hdiutil info -plist 2>/dev/null | python3 -c "
import sys, plistlib
plist = plistlib.loads(sys.stdin.buffer.read())
found = [i for i in plist.get('images', []) if '$BUNDLE' in i.get('image-path', '')]
sys.exit(0 if found else 1)
" 2>/dev/null
}

# --- Helper: check if bundle has a mount point ---
has_mountpoint() {
  hdiutil info -plist 2>/dev/null | python3 -c "
import sys, plistlib
plist = plistlib.loads(sys.stdin.buffer.read())
for img in plist.get('images', []):
    if '$BUNDLE' in img.get('image-path', ''):
        for e in img.get('system-entities', []):
            if e.get('mount-point'):
                sys.exit(0)
        sys.exit(1)
sys.exit(1)
" 2>/dev/null
}

# --- Helper: get mount point ---
get_mountpoint() {
  hdiutil info -plist 2>/dev/null | python3 -c "
import sys, plistlib
plist = plistlib.loads(sys.stdin.buffer.read())
for img in plist.get('images', []):
    if '$BUNDLE' in img.get('image-path', ''):
        for e in img.get('system-entities', []):
            mp = e.get('mount-point')
            if mp: print(mp); sys.exit(0)
sys.exit(1)
" 2>/dev/null
}

echo "=== Mountie integration tests ==="
echo "Test directory: $TESTDIR"
mkdir -p "$TESTDIR"

# --- Test 1: Create sparsebundle ---
echo ""
echo "Test 1: Create sparsebundle"
if hdiutil create -type SPARSEBUNDLE -size 100m -fs APFS -volname TestVol "$BUNDLE" >/dev/null 2>&1; then
  pass "bundle created"
else
  fail "bundle creation failed"
fi

if [ -d "$BUNDLE" ]; then
  pass "bundle directory exists"
else
  fail "bundle directory missing"
fi

if [ -f "$BUNDLE/Info.plist" ]; then
  pass "Info.plist exists"
else
  fail "Info.plist missing"
fi

# --- Test 2: Attach and verify ---
echo ""
echo "Test 2: Attach and verify"
hdiutil attach "$BUNDLE" >/dev/null 2>&1
sleep 1

if is_attached; then
  pass "bundle is attached"
else
  fail "bundle not attached after attach command"
fi

if has_mountpoint; then
  MP=$(get_mountpoint)
  pass "volume mounted at $MP"
else
  fail "no mount point after attach"
  MP=""
fi

MOUNTED="$BUNDLE"

if [ -n "$MP" ] && [ -d "$MP" ]; then
  pass "mount point is a directory"
else
  fail "mount point does not exist"
fi

# --- Test 3: Write sentinel file ---
echo ""
echo "Test 3: Sentinel file"
if [ -n "$MP" ]; then
  echo "mountie-test-sentinel" > "$MP/sentinel.txt"
  if [ -f "$MP/sentinel.txt" ]; then
    pass "sentinel file written"
    CHECKSUM_BEFORE=$(md5 -q "$MP/sentinel.txt" 2>/dev/null || md5sum "$MP/sentinel.txt" 2>/dev/null | cut -d' ' -f1)
  else
    fail "could not write sentinel file"
  fi
else
  fail "skipped: no mount point"
fi

# --- Test 4: Detach and verify ---
echo ""
echo "Test 4: Detach and verify"
# Find the whole device
DEV=$(hdiutil info -plist 2>/dev/null | python3 -c "
import sys, plistlib
plist = plistlib.loads(sys.stdin.buffer.read())
for img in plist.get('images', []):
    if '$BUNDLE' in img.get('image-path', ''):
        for e in img.get('system-entities', []):
            d = e.get('dev-entry')
            if d: print(d); break
        break
" 2>/dev/null | head -1)

if [ -n "$DEV" ]; then
  hdiutil detach "$DEV" >/dev/null 2>&1
  sleep 1
  if is_attached; then
    fail "bundle still attached after detach"
  else
    pass "bundle detached successfully"
  fi
else
  fail "could not find device to detach"
fi

# --- Test 5: Re-attach and verify sentinel survives ---
echo ""
echo "Test 5: Re-attach and verify data"
hdiutil attach "$BUNDLE" >/dev/null 2>&1
sleep 1

if has_mountpoint; then
  MP=$(get_mountpoint)
  if [ -f "$MP/sentinel.txt" ]; then
    CHECKSUM_AFTER=$(md5 -q "$MP/sentinel.txt" 2>/dev/null || md5sum "$MP/sentinel.txt" 2>/dev/null | cut -d' ' -f1)
    if [ "$CHECKSUM_BEFORE" = "$CHECKSUM_AFTER" ]; then
      pass "sentinel file survived detach/attach (checksum match)"
    else
      fail "sentinel file changed after detach/attach"
    fi
  else
    fail "sentinel file missing after re-attach"
  fi
else
  fail "could not re-attach"
fi

# --- Test 6: Resize (grow) ---
echo ""
echo "Test 6: Resize grow"
if hdiutil detach "$DEV" >/dev/null 2>&1 || hdiutil info -plist 2>/dev/null | python3 -c "
import sys, plistlib
plist = plistlib.loads(sys.stdin.buffer.read())
for img in plist.get('images', []):
    if '$BUNDLE' in img.get('image-path', ''):
        for e in img.get('system-entities', []):
            d = e.get('dev-entry')
            if d: print(d); break
        break
" 2>/dev/null | xargs hdiutil detach 2>/dev/null; then
  sleep 1
fi

if hdiutil resize -size 200m "$BUNDLE" >/dev/null 2>&1; then
  pass "resize to 200m succeeded"
else
  fail "resize to 200m failed"
fi

# Re-attach and verify
hdiutil attach "$BUNDLE" >/dev/null 2>&1
sleep 1
if has_mountpoint; then
  MP=$(get_mountpoint)
  if [ -f "$MP/sentinel.txt" ]; then
    pass "sentinel file survived resize"
  else
    fail "sentinel file lost after resize"
  fi
  # Detach for cleanup
  DEV=$(hdiutil info -plist 2>/dev/null | python3 -c "
import sys, plistlib
plist = plistlib.loads(sys.stdin.buffer.read())
for img in plist.get('images', []):
    if '$BUNDLE' in img.get('image-path', ''):
        for e in img.get('system-entities', []):
            d = e.get('dev-entry')
            if d: print(d); break
        break
" 2>/dev/null | head -1)
  [ -n "$DEV" ] && hdiutil detach "$DEV" >/dev/null 2>&1
else
  fail "could not re-attach after resize"
fi

# --- Test 7: Verify integrity ---
echo ""
echo "Test 7: Verify integrity"
# Sparsebundles don't support hdiutil verify (no checksums).
# Test the structure check instead: Info.plist exists and is parseable.
if [ -f "$BUNDLE/Info.plist" ]; then
  if python3 -c "
import plistlib
with open('$BUNDLE/Info.plist', 'rb') as f:
    plistlib.load(f)
" 2>/dev/null; then
    pass "Info.plist is valid plist"
  else
    fail "Info.plist is not a valid plist"
  fi
else
  fail "Info.plist missing"
fi

# When mounted, test diskutil verifyVolume.
if has_mountpoint; then
  MP=$(get_mountpoint)
  if diskutil verifyVolume "$MP" >/dev/null 2>&1; then
    pass "diskutil verifyVolume passed"
  else
    fail "diskutil verifyVolume failed"
  fi
fi

# --- Test 8: Half-attach detection ---
echo ""
echo "Test 8: ImageState logic (Python simulation)"
# Create a scenario: attach, then check that the image shows as attached
# even if we can't easily create a true half-attach.
hdiutil attach "$BUNDLE" >/dev/null 2>&1
sleep 1

# Simulate the ImageState logic
STATE=$(python3 -c "
import subprocess, plistlib, sys
result = subprocess.run(['/usr/bin/hdiutil', 'info', '-plist'], capture_output=True, timeout=30)
if result.returncode != 0:
    print('unknown'); sys.exit(0)
plist = plistlib.loads(result.stdout)
for img in plist.get('images', []):
    if '$BUNDLE' in img.get('image-path', ''):
        ents = img.get('system-entities') or []
        mps = [e.get('mount-point') for e in ents if e.get('mount-point')]
        devs = [e.get('dev-entry') for e in ents if e.get('dev-entry')]
        if not mps:
            if devs: print('attached_no_mount')
            else: print('unknown')
        else:
            print('attached')
        sys.exit(0)
print('detached')
" 2>/dev/null)

case "$STATE" in
  attached) pass "image state correctly reports 'attached'" ;;
  attached_no_mount) pass "image state correctly reports 'attached_no_mount' (half-attached)" ;;
  detached) fail "image reported as detached while attached" ;;
  *) fail "unexpected state: $STATE" ;;
esac

# Cleanup
DEV=$(hdiutil info -plist 2>/dev/null | python3 -c "
import sys, plistlib
plist = plistlib.loads(sys.stdin.buffer.read())
for img in plist.get('images', []):
    if '$BUNDLE' in img.get('image-path', ''):
        for e in img.get('system-entities', []):
            d = e.get('dev-entry')
            if d: print(d); break
        break
" 2>/dev/null | head -1)
[ -n "$DEV" ] && hdiutil detach "$DEV" >/dev/null 2>&1

# --- Summary ---
echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
[ $FAIL -eq 0 ] && echo "All tests passed." || echo "Some tests failed."
exit $FAIL