---
title: NFS backup volumes pile up on the NAS because the CSI driver retains folders on delete
author: Ken
date: 2026-12-12
branch: fix/nfs-backup-ondelete
cost: { minutes: 30, tokens: 171216 }
id: l-a2b81e87
scope: repo
status: active
src: agent
touches:
  - manifests/system/csi-drivers/base/storageclass.yaml
  - manifests/system/csi-drivers/base/values.yaml
---

## Decided
The nfs-csi-dynamic-backup storage class sets `onDelete: delete` (Dec 12 2026, PR #267). The driver-wide default stays `retain` so app volume classes keep a safety net for app data.

## Tried and ruled out
Deleting the folders under /appdata/pv-backup by hand: this also removed the live restic cache folders, and every mover then hung in ContainerCreating ("mount failed ... No such file or directory"). The fix was deleting each `volsync-src-<app>-cache` PVC while idle, so VolSync recreates it.

## Watch out
- The onDelete policy is stored in each volume handle (`...##retain`) when the volume is created. Changing the storage class only affects new volumes.
- Clone-based ReplicationSources create and delete a full-data clone PVC in pv-backup on every run, so under retain they left one data copy per run.
- StorageClass parameters are immutable; the class carries the Argo `Replace=true` sync option.
- Separate issue found the same day: the homeassist backup hung because the NAS blocks on reading `.venv/.../holidays/locale/pt_PT` in /appdata/vol/homeassist (it hangs from every node, so it's a NAS-side problem). Restic stalls in D state at 2060 files, and the mover pod can't be killed.

In the code: manifests/system/csi-drivers/base/values.yaml (`defaultOnDeletePolicy: retain`), manifests/system/csi-drivers/base/storageclass.yaml. Check with: `kubectl -n kube-system logs deploy/csi-nfs-controller -c nfs | grep DeleteVolume`.
