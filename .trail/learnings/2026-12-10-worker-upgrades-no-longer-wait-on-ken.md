---
title: "Worker upgrades no longer wait on Longhorn's last-replica PDB or the single-instance CNPG standby"
author: Ken
date: 2026-12-10
branch: main
cost: { minutes: 3, tokens: 40506 }
id: l-fa1dfe74
scope: repo
status: active
replaces: l-d10fa50b
src: agent
touches:
  - manifests/system/longhorn/base/values.yaml
  - manifests/database/cnpg/overlays/home/cluster-standby.yaml
  - manifests/database/cnpg/overlays/cloud/kustomization.yaml
  - manifests/database/cnpg/overlays/home/kustomization.yaml
---

## Decided
Longhorn's node-drain-policy is allow-if-replica-is-stopped, and the CNPG standby cluster has its PDB turned off. Before this, Omni worker upgrades on 2026-12-09 took 7–9 minutes on nuc7 and nuc5, compared with 2–3 minutes on the other nodes.
Both home and cloud run CNPG operator 1.31.0 (chart 0.30.0), which was upgraded on 2026-12-10.

## Watch out
- Talos drains a node itself before an upgrade. It retries evictions that a PDB refuses for a hard-coded 5 minutes, then reboots anyway. A blocking PDB therefore only adds 5 minutes; it never prevents the reboot.
- Omni starts on the next worker as soon as the previous one is Ready, while Longhorn is still rebuilding that node's replicas. Under the old block-if-contains-last-replica policy, the next node held the last healthy replica ("has no pdb on another node") until the Talos timeout ran out. Don't switch back to that policy without slowing the rollout down.
- With one instance, the standby cluster's primary PDB can never allow an eviction, and the data is on local storage so the pod can't move anyway.
- Rebuilds were throttled by concurrent-replica-rebuild-per-node-limit=2, now 5 (the Longhorn default).

In the code: manifests/system/longhorn/base/values.yaml (defaultSettings), manifests/database/cnpg/overlays/home/cluster-standby.yaml (enablePDB).
- Since 1.31, the operator revokes CONNECT from PUBLIC on every database it creates from a Database resource from now on. A role that neither owns the database nor has been granted CONNECT can't log in. Existing databases kept their privileges. When adding an app, make its role the database owner, or grant CONNECT with the Database resource's .spec.permissions.
- Instance pods no longer get the ServiceAccount token automatically. The operator mounts a projected token into the postgres container and the barman-cloud sidecar, but any other sidecar that needs the Kubernetes API must mount its own.
- Upgrading the operator across a minor version can roll every cluster. The single-instance cloud and monize clusters have a short outage, because there is no replica to switch over to.

In the code: chart version in manifests/database/cnpg/overlays/{home,cloud}/kustomization.yaml; per-app Database resources in manifests/*/*/base/database.yaml.
