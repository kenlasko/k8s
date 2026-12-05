---
title: "Intel GPU operator 0.37.2 hides every GPU, so Plex can't schedule; stay on 0.37.1"
author: Ken
date: 2026-12-02
branch: main
cost: { minutes: 4, tokens: 19166 }
id: l-8b9fcf0d
scope: repo
status: active
src: agent
touches:
  - manifests/system/intel-device-plugins-gpu/base/kustomization.yaml
  - renovate.json
  - scripts/update-renovate-ignores.py
  - docs/RENOVATE-IGNORE.md
---

## Decided
Pinned both Intel device-plugin charts (gpu and operator) to 0.37.1 and excluded them from Renovate with the repo's `# renovate: ignore` annotation, not a hand-written renovate.json rule.

## Tried and ruled out
Editing the plugin DaemonSet directly: the operator rewrites it.

## Watch out
Operator 0.37.2 adds `-prefix=/host` to the GPU plugin args but still mounts /dev/dri and /sys/class/drm at their normal paths. The plugin finds no devices and every node reports 0 gpu.intel.com/i915. Plex keeps the GPU it already holds until it is rescheduled, so this showed up days after Renovate automerged the bump (Nov 27 bump, Plex Pending on Dec 2).
A bare `version:` under kustomize `helmCharts` only has a `repo:` sibling, so the ignore script can't infer the package. Use the explicit form `# renovate: ignore=<chart-name>`.

In the code: manifests/system/intel-device-plugins-gpu/base/kustomization.yaml, scripts/update-renovate-ignores.py, docs/RENOVATE-IGNORE.md
