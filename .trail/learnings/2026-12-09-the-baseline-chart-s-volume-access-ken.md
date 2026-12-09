---
title: "The baseline chart's volume access mode is one value that applies to whichever volume type is chosen"
author: Ken
date: 2026-12-09
branch: main
cost: { minutes: 5, tokens: 50893 }
id: l-49395602
scope: repo
status: active
src: agent
touches:
  - helm/baseline/values.yaml
  - manifests/apps/monize/overlays/home/values-backend.yaml
  - helm/baseline/templates/volume.yaml
---

## Decided
`persistentVolume.accessMode` is a single string (ReadWriteOnce or ReadWriteMany, default ReadWriteOnce) and applies to the volume type the release picks. A release only ever has one `persistentVolume.type`, so that already lets Longhorn and NFS apps use different modes.

## Tried and ruled out
A per-type map (`accessMode: {longhorn: ..., nfs: ...}`): Ken rejected it as redundant, since `type` already says which one applies. The template now fails on a map with a "must be ReadWriteOnce or ReadWriteMany" error.

## Watch out
local-path volumes are pinned to one node (onode1) and must stay ReadWriteOnce; the template fails if ReadWriteMany is set with type local-path.
A claim's access mode can't be changed after creation, so switching an existing release (monize-backend was the first, Dec 2026) means recreating its claim. The nfs claim's dataSourceRef points at the volsync ReplicationDestination, so a recreated claim may restore from backup instead of binding to the retained volume.

In the code: helm/baseline/templates/volume.yaml (top of file: $accessMode and the two fail checks), helm/baseline/values.yaml (commented persistentVolume example).
