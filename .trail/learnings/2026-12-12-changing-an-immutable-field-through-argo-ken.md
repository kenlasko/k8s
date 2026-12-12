---
title: Changing an immutable field through Argo CD needs Replace=true together with Force=true
author: Ken
date: 2026-12-12
branch: main
cost: { minutes: 7, tokens: 9740 }
id: l-3f68d1a0
scope: repo
status: active
src: agent
touches:
  - manifests/system/csi-drivers/base/storageclass.yaml
  - manifests/system/kite/overlays/home/kustomization.yaml
  - manifests/apps/mealie/base/values.yaml
---

## Decided
Resources whose fields can't be changed in place (StorageClass parameters, for example) carry the sync option `Replace=true,Force=true`, so Argo CD deletes and recreates the object when it changes.

## Tried and ruled out
`Replace=true` alone: Argo runs `kubectl replace`, which the API server also refuses ("parameters: Invalid value: null: field is immutable"), and the sync keeps retrying.

## Watch out
Force deletes the object before recreating it. For a StorageClass that's harmless (existing PVs keep working), but don't add Force to objects whose deletion cascades to their contents.

In the code: manifests/system/csi-drivers/base/storageclass.yaml (nfs-csi-dynamic-backup annotations), commit e6c475769.
