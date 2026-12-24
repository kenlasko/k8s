---
title: "Claude workers review any open PR labelled claude-review, by reading its files only, and only when an allowed user added the label"
author: Ken
date: 2026-12-24
branch: feat/claude-workers-pr-review
id: l-02967981
scope: repo
status: active
src: agent
touches:
  - manifests/apps/claude-workers/README.md
  - manifests/apps/claude-workers/base/env-vars.yaml
  - manifests/apps/claude-workers/base/worker.sh
---

## Decided
- A claude-review label on a PR gets one comment-only review. The PR may come from a stranger's fork, so nothing in it is run or checked out: the worker exports its files as plain data and Claude can only read them.
- Only labels added by an allowed list of users start work, for PR reviews and for queued issues. Anyone with triage access can add labels, and the worker used to trust whoever did. If it can't tell who added the label, nothing starts.
- Never an approval: with a personal token it would count as the token owner's.
- The label stays on until the review is finished, so a restart just starts it again and no saved state is needed.

## Tried and ruled out
- Reusing the pre-PR reviewer: it has a shell and skips permissions, so PR code could read the worker's GitHub token through /proc, and a checkout would load the PR's own hooks and CLAUDE.md. It is also given the private security alerts, and these reviews are public.
- git archive for the export: a PR can hide files from it with the export-ignore attribute.
- Commit dates to tell whether a commit came after the label: the author sets them. The first workflow run's start time is GitHub's own.

## Watch out
- A model or effort line in a PR's description must be ignored, since its author wrote it. Only labels count.
- Someone with write access can still edit an issue's text after it is labelled, so the allowed list isn't a full boundary against them.
- The PR can still talk the reviewer into a kinder review. A clean review isn't an approval.

In the code: manifests/apps/claude-workers/base/worker.sh: "Reviews of open PRs" section (review_pr, export_tree, pushed_after_label), label_allowed, RESTRICTED_ARGS (--restricted --safe-mode --strict-mcp-config --tools Read,Grep,Glob); TRIGGER_USERS in base/env-vars.yaml
