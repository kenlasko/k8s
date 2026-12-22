---
title: "Claude workers suspend a running Claude run on SIGTERM and resume the same session after the restart, instead of re-queueing from scratch"
author: Ken
date: 2026-12-22
branch: main
cost: { minutes: 8, tokens: 165263 }
id: l-cbc623fc
scope: repo
status: active
src: agent
touches:
  - manifests/apps/claude-workers/base/worker.sh
  - README.md
---

## Decided
On SIGTERM (Talos node drain, node graceful shutdown, rolling restart) the worker stops a running Claude run at once, saves the session ID, the prompt and the review state, and exits. After the restart it resumes the same session in the same worktree. Before this, it let the run continue ("exit after the current task") until the 600s grace period ran out. The pod was then killed and the issue re-queued from scratch. Seen live on 2026-12-22: nuc7 was cordoned and drained at 20:10 (Eviction API, DisruptionTarget EvictionByEvictionAPI), and worker-2 got SIGTERM 5 min into monize#3217. The suspend step doesn't commit or push. The worktree and ~/.claude are on the Longhorn PVC, which comes back with the same StatefulSet pod name. Kubelet graceful node shutdown leaves ordinary pods only 20s (Talos shutdownGracePeriod 30s, CriticalPods 10s), so anything slow risks being cut off. A cordoned node also stops the worker from claiming new issues.

## Tried and ruled out
Telling a drain apart from a rolling restart, and suspending only on a drain (pod DisruptionTarget condition / node unschedulable checks in the trap path): a resume loses almost nothing, so finishing in the grace period bought nothing. It also added kubectl calls to a 20s window.

## Watch out
The reviewer session (EXTRA_DISALLOWED set) is not resumed. The author's session is resumed for a summary, and the review is re-run. resume_suspended deletes the state file before running. Otherwise a result that writes no state (fail_publish) would be resumed again on every poll. An interrupted PR fix round uses the saved `before` only if unpushed commits exist. Otherwise a fast-forward to someone else's push would be listed as the round's work. Claude calls made outside run_claude (the parse_result summary request, build_pr_body) aren't suspendable and can run up to 10m. A crash or OOM still re-queues from scratch.

In the code: manifests/apps/claude-workers/base/worker.sh: suspend_run, kill_claude, node_cordoned, resume_suspended, CUR_KIND/CUR_BRANCH/CUR_BASE/CUR_STATE_FILE/CUR_FIX_BEFORE, `.interrupted` in check_pr, phase "suspended" in the startup recovery loop and the main loop. NODE_NAME downward-API env in base/statefulset.yaml. "Node shutdowns and restarts" in README.md.
