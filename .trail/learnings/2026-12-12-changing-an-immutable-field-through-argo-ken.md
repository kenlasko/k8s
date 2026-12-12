---
title: Changing an immutable field through Argo CD needs Replace=true together with Force=true
author: Ken
date: 2026-12-12
branch: main
cost: { minutes: 8, tokens: 16610 }
id: l-3f68d1a0
scope: repo
status: active
src: agent
touches:
  - manifests/system/csi-drivers/base/storageclass.yaml
  - manifests/system/kite/overlays/home/kustomization.yaml
  - manifests/apps/mealie/base/values.yaml
  - manifests/system/csi-drivers/overlays/home/configmap-backup-apps-script.yaml
  - manifests/system/csi-drivers/overlays/home/deploy-backup-apps.yaml
---

## Decided
Resources whose fields can't be changed in place (StorageClass parameters, for example) carry the sync option `Replace=true,Force=true`, so Argo CD deletes and recreates the object when it changes.
backup-apps uses `concurrencyPolicy: Forbid` (Dec 12 2026). With Allow, every daily run started another job that hung at the same NAS path, piling up stuck pods. Home Assistant's .venv is excluded from the tar: it only holds packages Home Assistant reinstalls, and the NAS hangs on reads inside it.

## Tried and ruled out
`Replace=true` alone: Argo runs `kubectl replace`, which the API server also refuses ("parameters: Invalid value: null: field is immutable"), and the sync keeps retrying.

## Watch out
Force deletes the object before recreating it. For a StorageClass that's harmless (existing PVs keep working), but don't add Force to objects whose deletion cascades to their contents.

In the code: manifests/system/csi-drivers/base/storageclass.yaml (nfs-csi-dynamic-backup annotations), commit e6c475769.
- Under Forbid, a hung job still counts as active, so later scheduled runs are silently skipped until that Job is deleted. Deleting the Job is enough; its pod may stay Terminating (tar in D state on a hard NFS mount) until the NAS recovers or the node reboots.
- A KubeJobNotCompleted alert on backup-apps usually means a NAS read hang. Find the path with `kubectl logs` (last file printed by tar -v) and check the process state in /proc.

In the code: manifests/system/csi-drivers/overlays/home/deploy-backup-apps.yaml, manifests/system/csi-drivers/overlays/home/configmap-backup-apps-script.yaml, commit fffec6177.
