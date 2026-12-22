---
title: "Claude workers suspend a running Claude run on SIGTERM and resume the same session after the restart, instead of re-queueing from scratch"
author: Ken
date: 2026-12-22
branch: main
cost: { minutes: 3, tokens: 15948 }
id: l-fd0e2055
scope: repo
status: active
replaces: l-cbc623fc
src: agent
touches:
  - manifests/apps/claude-workers/README.md
  - manifests/apps/claude-workers/base/statefulset.yaml
  - manifests/apps/claude-workers/base/worker.sh
  - README.md
---

## Decided
On SIGTERM (Talos node drain, node graceful shutdown, rolling restart), the worker stops a running Claude run at once and saves the session ID, the prompt and the review state. Then it exits. After the restart, it resumes the same session in the same worktree. Before this, it let the run finish until the 600s grace ran out, and the pod was then killed and the issue re-queued from scratch. This was seen live on 2026-12-22, when nuc7 was drained and worker-2 got SIGTERM 5 min into monize#3217. No commit or push happens on the way down: the worktree and ~/.claude are on the PVC. Kubelet graceful node shutdown also leaves ordinary pods only 20s (Talos shutdownGracePeriod 30s, CriticalPods 10s). A cordoned node stops claiming new issues.

## Tried and ruled out
Suspending only on a drain (DisruptionTarget / unschedulable checks): a resume loses almost nothing, and the checks add kubectl calls to a 20s window.

## Watch out
A re-run of an interrupted PR fix round starts the secret scan (and the round's `before`) at merge-base(origin/<branch>, HEAD), never at the commit saved at the shutdown. Claude may have rewritten commits (reset --soft) before it, and then the saved commit leaves pushed commits unscanned (flagged by the security review). The reviewer session isn't resumed: the author's is, and the review re-runs. resume_suspended deletes the state file before running, so that fail_publish doesn't loop. Claude calls outside run_claude (the summary request, build_pr_body) can't be suspended. A crash or OOM still re-queues.

In the code: manifests/apps/claude-workers/base/worker.sh: suspend_run, kill_claude, node_cordoned, resume_suspended, CUR_KIND and friends, `.interrupted` in check_pr, phase "suspended" in startup recovery and the main loop. NODE_NAME in base/statefulset.yaml. "Node shutdowns and restarts" in README.md.
