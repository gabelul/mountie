---
name: Volume won't mount or eject
about: A sparsebundle attaches slowly, half-attaches, or won't detach
title: "fix: "
labels: bug
---

## Which bundle

<!-- Name, size, and whether it sits on exFAT, APFS or HFS+ -->

## What happened

<!-- Mount hangs, "no mountable file systems", "Resource busy", orphan dir in /Volumes... -->

## Output of

```
hdiutil info
mount | grep /Volumes
tail -20 ~/Library/Logs/sparse-manager-automount.log
```

## macOS version
