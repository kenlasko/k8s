---
title: "Claude workers fix every code review finding, nits included, not just the serious ones"
author: Ken
date: 2026-12-13
branch: main
cost: { minutes: 1, tokens: 48489 }
id: l-afc60cc8
scope: repo
status: active
src: agent
touches:
  - manifests/apps/claude-workers/base/worker.sh
---

## Decided
Ken wants the author session to apply every finding from the pre-PR code review, whatever its severity. A finding may be declined only if it is factually wrong or its fix would break what the issue asks for.

## Tried and ruled out
Before this, only blockers/majors got fixed in practice, for two reasons: the reviewer often ended with REVIEW: APPROVED while still listing minor findings and nits, which skipped the fix phase entirely; and the fix prompt said "fix the ones you agree with", so the author dropped minor ones.

## Watch out
The fix phase is now skipped only when the verdict is APPROVED and the review text has no numbered list items. A reviewer that writes findings as bullets instead of a numbered list under APPROVED would still skip it.

In the code:
- manifests/apps/claude-workers/base/worker.sh run_review(): reviewer prompt ("any finding at all, even a nit, means CHANGES_NEEDED"), the APPROVED gate (grep '^[[:space:]]*[0-9]+[.)][[:space:]]'), and the "Fix every finding" author prompt
