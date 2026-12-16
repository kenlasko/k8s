---
title: "To pause ArgoCD on one app, set autoSync to false in its override file and push; changing the Application by hand gets reverted"
author: Ken
date: 2026-12-16
branch: main
cost: { minutes: 9, tokens: 42043 }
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
---

## Decided
- Apps come from an ApplicationSet with no ignoreApplicationDifferences, so a manual change to an Application's syncPolicy (kubectl patch, argocd app set) is overwritten on the next reconcile. The supported pause is `autoSync: false` in the app's overlay argocd-override.yaml, committed and pushed; the appset then renders `automated.enabled: false`. It took effect ~30s after the push.
- Needed whenever live surgery must not be undone by selfHeal (e.g. scaling a StatefulSet to 0, or deleting/recreating a PV whose immutable spec.local.path changes). Set autoSync back to true in the same commit as the real change.

## Watch out
- From a non-interactive shell, kube context `omni-cloud` hangs (Omni OIDC login); context `cloud` (direct API backdoor) works.
- Check `git status -sb` before pushing: Renovate merges land on main constantly, so a local commit is often behind and the push is rejected.

In the code:
- manifests/<group>/<app>/overlays/<cluster>/argocd-override.yaml -> `autoSync: false`
- argocd-appsets/base-appset.yaml templatePatch: `{{- if ne .autoSync false }}` selects automated vs `enabled: false`
- verify: kubectl --context cloud -n argocd get application <app> -o jsonpath='{.spec.syncPolicy.automated}'
