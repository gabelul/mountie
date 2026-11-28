#!/bin/bash
# Organizes MyEXT sparsebundles into /Volumes/MyEXT/SparseVolumes/
# For each bundle: record mountpoint -> detach -> move (rename) -> re-attach at same mountpoint.
# Renames inside the same filesystem are atomic metadata ops; band files are untouched.

set -u
DEST="/Volumes/MyEXT/SparseVolumes"
mkdir -p "$DEST"

migrate() {
  local src="$1" name
  name=$(basename "$src")
  local mp=""
  if hdiutil info | grep -q "image-path      : $src"; then
    mp=$(hdiutil info | awk -v p="image-path      : $src" '
      $0 ~ p { found=1 } found && /mount-point/ { print $NF; exit }')
  fi

  echo "=== $name"
  if [ -n "$mp" ]; then
    echo "    mounted at $mp -> detaching"
    hdiutil detach "$mp" >/dev/null 2>&1
    sleep 1
  fi

  if [ -e "$DEST/$name" ]; then
    echo "    SKIP: destination already exists"
    return
  fi

  mv "$src" "$DEST/" && echo "    moved to $DEST/$name" || { echo "    MOVE FAILED"; return 1; }

  if [ -n "$mp" ]; then
    if [ -d "$mp" ]; then
      echo "    WARN: $mp still exists, not re-attaching"
    else
      hdiutil attach "$DEST/$name" -mountpoint "$mp" >/dev/null 2>&1 \
        && echo "    re-attached at $mp" \
        || echo "    RE-ATTACH FAILED for $name"
      sleep 1
    fi
  fi
}

# Volumes with active processes get the plain-rename treatment (no detach).
for b in OpenGame; do
  src="/Volumes/MyEXT/$b.sparsebundle"
  [ -d "$src" ] || continue
  echo "=== $b (live session - rename only, no detach)"
  mv "$src" "$DEST/" && echo "    moved to $DEST/$b.sparsebundle"
done

# The rest: clean detach -> move -> re-attach
migrate "/Volumes/MyEXT/audio.sparsebundle"
migrate "/Volumes/MyEXT/kokoro-work.sparsebundle"
migrate "/Volumes/MyEXT/OMLX.sparsebundle"
migrate "/Volumes/MyEXT/remiqora.sparsebundle"
migrate "/Volumes/MyEXT/DevCache/keycrew-dev.sparsebundle"
migrate "/Volumes/MyEXT/Volumes/AssetFurnaceLab.sparsebundle"

echo
echo "=== final layout:"
ls -1 "$DEST"
