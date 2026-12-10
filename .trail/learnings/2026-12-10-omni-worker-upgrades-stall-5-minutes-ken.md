---
title: "Omni worker upgrades stall 5 minutes per node because Longhorn holds the last healthy replica while the previous node's replicas are still rebuilding"
author: Ken
date: 2026-12-10
branch: main
cost: { minutes: 6, tokens: 74522 }
id: l-d10fa50b
scope: repo
status: active
src: agent
touches:
  - manifests/system/longhorn/base/values.yaml
  - manifests/database/cnpg/overlays/home/cluster-standby.yaml
---

## Decided
Nothing changed yet. This is the diagnosis of the slow worker upgrades on 2026-12-09 (Talos 1.14.8), taken from Loki logs and the Talos source.

## Tried and ruled out
- Single-replica Longhorn volumes: every volume has 3 replicas and was healthy before the upgrade.
- Kubelet graceful shutdown settings: Talos already sets shutdownGracePeriod to 30s and shutdownGracePeriodCriticalPods to 10s by default, and the shutdown phase was not where the time went.

## Watch out
- Talos drains a node itself before an upgrade. It evicts pods with a 60s grace period, retries every 5s while a PDB refuses, and gives up after a hard-coded 5 minutes (DrainTimeout in pkg/kubernetes). Then it reboots anyway, so a blocking PDB only adds 5 minutes; it never prevents the reboot.
- Omni starts on the next worker as soon as the previous one is Ready, before Longhorn has finished rebuilding that node's replicas. On the next node, Longhorn's default node-drain-policy (block-if-contains-last-replica) keeps the instance-manager PDB in place, logging "replica X has no pdb on another node", until the Talos timeout runs out. nuc7 took 7.1 min and nuc5 8.8 min, compared with 2–3 min for the first nodes.
- concurrent-replica-rebuild-per-node-limit is 2 (the default is 5), and the 51Gi plex volume uses one of those slots, so rebuilds fall behind Omni.
- The CNPG "standby" cluster has 1 instance with the PDB enabled, so its primary PDB never allows an eviction ("no valid candidates" for switchover). That alone costs 5 minutes on whichever node it runs on (nuc7). The 3-instance "home" cluster switched over in about 26s and did not block.

In the code: manifests/system/longhorn/base/values.yaml (defaultSettings), manifests/database/cnpg/overlays/home/cluster-standby.yaml; Omni patches in ~/omni/patches.
