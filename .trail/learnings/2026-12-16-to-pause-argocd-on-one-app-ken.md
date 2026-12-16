---
title: "To pause ArgoCD on one app, set autoSync to false in its override file and push; changing the Application by hand gets reverted"
author: Ken
date: 2026-12-16
branch: main
cost: { minutes: 15, tokens: 69219 }
id: l-c8c545c3
scope: repo
status: active
src: agent
touches:
  - manifests/monitoring/uptime-kuma/overlays/cloud/argocd-override.yaml
  - manifests/system/pocket-id/base/values.yaml
  - manifests/homeops/esphome/base/values.yaml
  - helm/baseline/templates/volume.yaml
  - argocd-appsets/base-appset.yaml
  - manifests/monitoring/promstack/overlays/cloud/argocd-override.yaml
  - manifests/monitoring/promstack/overlays/cloud/volumes.yaml
  - helm/baseline/values.yaml
  - manifests/monitoring/uptime-kuma/overlays/cloud/restore.yaml
  - manifests/monitoring/uptime-kuma/overlays/cloud/values.yaml
---

## Decided
- Apps come from an ApplicationSet with no ignoreApplicationDifferences, so a manual change to an Application's syncPolicy (kubectl patch, argocd app set) is overwritten on the next reconcile. The supported pause is `autoSync: false` in the app's overlay argocd-override.yaml, committed and pushed; the appset then renders `automated.enabled: false`. It took effect ~30s after the push.
- Needed whenever live surgery must not be undone by selfHeal (e.g. scaling a StatefulSet to 0, or deleting/recreating a PV whose immutable spec.local.path changes). Set autoSync back to true in the same commit as the real change.
- Per-app procedure on cloud (done for uptime-kuma, grafana, alertmanager): pause ArgoCD auto-sync in git, stop the workload, copy /var/<dir> to /var/mnt/local-data/<dir> with a one-shot busybox pod (cp -a, then diff -r), delete the PVC and then the PV (Retain + local never deletes files), and push the new path with autoSync back on. The old /var/<dir> stays as rollback.
- spec.local.path is immutable, so delete-and-recreate is the only way; ArgoCD can't apply it in place.
- Prometheus-operator workloads (alertmanager, prometheus) are stopped through the CR (`spec.replicas: 0`), not the StatefulSet; the operator reverts a direct scale. ArgoCD restores the CR replicas on the re-enabled sync.
- When the PVC doesn't name its PV, pre-bind from the PV side with spec.claimRef. Don't add volumeName to an operator volumeClaimTemplate: StatefulSet volumeClaimTemplates are immutable.

## Watch out
- From a non-interactive shell, kube context `omni-cloud` hangs (Omni OIDC login); context `cloud` (direct API backdoor) works.
- Check `git status -sb` before pushing: Renovate merges land on main constantly, so a local commit is often behind and the push is rejected.

In the code:
- manifests/<group>/<app>/overlays/<cluster>/argocd-override.yaml -> `autoSync: false`
- argocd-appsets/base-appset.yaml templatePatch: `{{- if ne .autoSync false }}` selects automated vs `enabled: false`
- verify: kubectl --context cloud -n argocd get application <app> -o jsonpath='{.spec.syncPolicy.automated}'
- Pausing promstack pauses prometheus too (same ArgoCD app).
- After the push, the ApplicationSet can take ~3 min to pick it up; the app briefly shows Degraded while pods start.
- Kubelet sees /var/mnt/local-data without extraMounts (confirmed on onode1, Talos 1.14.8, contract v1.13).

- copy pod: omni/migration/copy-to-user-volume.yaml (set DIRS; kubectl --context cloud -n <ns> apply -f ...)
- manifests/monitoring/promstack/overlays/cloud/volumes.yaml (claimRef example)
- helm/baseline: persistentVolume.localPath + PVC volumeName for the chart's local-path type
