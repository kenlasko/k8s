# Summary
A fixed pool of [Claude Code](https://code.claude.com/docs/en/headless) workers that pick up GitHub issues and turn them into pull requests, several at a time.

Each worker is a pod in a 3-replica StatefulSet with its own 20Gi Longhorn workspace. The workspace holds a clone of each repo, a git worktree per in-flight issue, `~/.claude` (including saved sessions) and the task logs. Workers run [worker.sh](base/worker.sh) in a loop:

1. Poll the repos in `REPOS` for open issues labelled `claude` **and** assigned to `ASSIGNEE`. Whoever added the `claude` label becomes the only trusted person for that issue (see [Security](#security))
2. Claim one by swapping the label for `claude-wip`
3. Create a worktree on a fresh `claude/issue-<n>` branch from the default branch
4. Run `claude -p` headlessly with the issue (title, body and comments) as the prompt, editing a single **progress comment** on the issue every minute with Claude's latest narration and its recent tool calls
5. When Claude finishes, based on the `STATUS:` line its final message must end with:
   * **DONE** with commits: push the branch, open a PR that `Closes #<n>`, post a **work complete** comment on the issue (summary, commits, files changed) and label it `claude-pr`
   * **QUESTION**: post the question on the issue, label it `claude-question`, save the session ID and move on to other work
   * anything else **with commits** (for example a run that stopped part-way): push the branch, open a **draft PR** with the work so far, post Claude's summary on the issue and label it `claude-failed`. See [Unfinished runs](#unfinished-runs)
   * no commits: post Claude's explanation and label it `claude-failed`
6. Watch the PR until it is merged (issue labelled `claude-done`) or closed. See [PR watching](#pr-watching). With [auto-merge](#auto-merge) on, the worker merges it itself once every check has passed

An issue with sub-issues is handled differently: its sub-issues are queued one at a time, in order. See [Sub-issues](#sub-issues).

PR descriptions follow the repo's **pull request template**, if it has one, found in the same places GitHub looks (`.github/`, `docs/` or the root, or the first file in `.github/PULL_REQUEST_TEMPLATE/`). The template is included in Claude's instructions, and Claude writes the description by filling it in. If its description is missing any of the template's headings, the worker asks it to rewrite the description before opening the PR. `Closes #<n>` is added if Claude left it out. When a re-queued issue reuses its open PR, the description is replaced too.

If a run ends without a final message (for example after hitting `MAX_TURNS`), the worker resumes the session briefly and asks Claude for a summary, so the PR and issue comments always get one.

### Unfinished runs
Big issues can outrun a single Claude run. Without the steps below, a run that hit the turn limit with nothing committed lost all its work: issue #2050 lost two runs of about 1.5 hours each this way. To prevent that:

* **Commit as you go.** Claude's instructions tell it to commit each finished, tested piece of work, not to make one commit at the end.
* **The turn limit is a pause, not the end.** A run that uses up `MAX_TURNS` is resumed in the same session with another `MAX_TURNS`, up to `MAX_TURN_CONTINUES` (2) times. Each resume can also run for up to `TASK_TIMEOUT`. The progress comment's stats say how many times the run was resumed.
* **Nothing uncommitted is thrown away.** When a run stops for good, the summary request tells Claude to commit any leftovers as work in progress. Anything still uncommitted is then committed by the worker (`WIP: uncommitted work left when the Claude run stopped`, with hooks skipped, so it may include scratch files or code that fails lint). The secret scan still runs before the push.
* **Unfinished work goes to a draft PR.** A run that ends without `STATUS: DONE` but with commits is pushed to a draft PR, and the issue is labelled `claude-failed`. It isn't reviewed, watched or auto-merged. An open PR from an earlier run is turned back into a draft.
* **A retry carries on.** If you re-add `claude` while that draft PR is still open, the new run starts from its branch instead of the default branch, and is told to check what's there and carry on. To start over instead, close the draft PR first. Once the work is finished, the same PR gets the new description and is marked ready for review.

The final message is the one Claude was stopping on, even if a Stop hook (such as trail's request to save a learning) made it reply again afterwards. Otherwise that reply would become the PR description or the review. The later reply is used only when the earlier message is missing the `STATUS:` (or `REVIEW:`) line and the later one has it, because then Claude hadn't finished yet.

**Linked discussions are included.** If the issue body or comments from the trusted user link to a GitHub Discussion (a `/discussions/<n>` URL, or a `#<n>` that turns out to be a discussion rather than an issue), the worker fetches it, with its comments and replies, and adds it to Claude's prompt, up to `MAX_DISCUSSIONS` (5). The code review session gets them too. See [Security](#security) for how they're treated.

**Screenshots are included.** Claude has no GitHub access, so a screenshot in an issue is just a link it can't open. Before each run, the worker downloads the images in the issue body and the trusted user's comments, in linked discussions, and in the trusted user's replies (answers to a question, PR reviews, inline review comments, PR and issue comments) to `/workspace/attachments/<owner>_<repo>-<num>/`, lists their paths in the prompt, and tells Claude to open them with Read. The image URLs come from the rendered HTML (`body_html`, GraphQL `bodyHTML`), which on private repos carries signed `?jwt=` URLs that expire after a few minutes, so no extra token permission is needed and no token is sent with the downloads. PNG, JPEG, GIF and WebP are kept, up to `MAX_IMAGES` (20) per section and `MAX_IMAGE_MB` (10) each. Videos are listed as ones Claude can't watch. The folder is outside the worktree, so images never get committed, and it's removed with the worktree.

**Security alerts are available to every run.** Before each run of Claude, including resumed questions, PR fix rounds and the review, the worker writes all of the repo's **open** Dependabot and code scanning alerts to `/workspace/alerts/<owner>_<repo>.md`, and the prompt tells Claude where the file is. So "fix the alerts found recently" works however the issue phrases it, and a reply on the issue reaches alerts too. The file is outside the worktree, so it never gets committed, and it's removed when there are no open alerts or they can't be read.

**Alerts the issue names are also put in the prompt itself.** The worker fetches the Dependabot and code scanning alerts an issue refers to and adds them to Claude's prompt (and the code review's), with the package, manifest, vulnerable and patched versions and advisory text, or the rule, location, message and rule help. It looks in the issue body, comments from the trusted user and, for a sub-issue, the parent issue's body, and recognises:
* alert URLs, such as `https://github.com/<owner>/<repo>/security/dependabot/12` or `.../security/code-scanning/34`
* mentions with the word "alert": `Dependabot alert #12`, `code scanning alert 34`, `CodeQL alert 34`. A bare `dependabot 3` isn't enough, so that prose like "merge the dependabot 3 PRs" doesn't pull in alert #3.
* GHSA and CVE IDs, looked up in GitHub's advisory database (skipped when a Dependabot alert already covers that advisory)
* `Alerts: dependabot`, `Alerts: code-scanning` or `Alerts: all` lines, also as a list item or in bold (`- **Alerts:** all`), for every **open** alert of that kind. For example, "Fix the latest code scanning issues" plus `Alerts: code-scanning`.

At most `MAX_ALERTS` (20) are included, and Claude is told how many were left out. The code review reuses the alerts and discussions fetched for the run it follows. Claude can't dismiss alerts. If it thinks one should be dismissed rather than fixed, it says why in its final message. Secret scanning alerts are never fetched, since they contain the leaked secret.

**Claude can run Docker containers** for checking that a change works in the running app and for taking screenshots. Each pod has a [rootless Docker](#docker) sidecar.

**Testing is split between the worker and CI.** Claude is told not to run the full test suite, coverage or full builds on the worker, which is slow. It runs only the tests that cover the code it changed (plus any tests it added), with lint and type-checking scoped to the changed files where the tooling allows. The complete suite runs in GitHub CI on the PR. If it fails, [PR watching](#pr-watching) hands the failure logs back to Claude, which fixes the problem, re-runs only the failing tests locally and pushes. Each CI failure uses one of the `MAX_FIX_ROUNDS`.

If Claude stops without a `STATUS:` line, for example because it ended its turn to "check back" on something, the worker resumes the session and tells it to finish, up to `MAX_CONTINUES` (2) times. Background commands are disabled (`CLAUDE_CODE_DISABLE_BACKGROUND_TASKS`), since a headless run ends as soon as Claude stops. Command timeouts are raised to 60 minutes by default and 90 at most, so long test and build runs can finish in the foreground.

**Any idle worker takes the oldest queued issue.** It claims the issue by creating a Kubernetes [Lease](https://kubernetes.io/docs/concepts/architecture/leases/) named after it (`issue-<owner>-<repo>-<number>`) in the `claude-workers` namespace. Only one worker can create a given Lease, so two workers never take the same issue; the others skip it and try the next one. After claiming, the worker checks the issue is still queued, in case another worker finished it in between.

The Lease names the pod holding the issue, and that pod keeps it while it has the issue's saved session: a question waiting on you, a watched PR or a sub-issue sequence. So answers, PR fixes and `claude-stop` all go to the pod that has the session. The pod releases the Lease between tasks, once it has nothing saved for the issue any more. Re-queueing the issue after that lets any worker take it. A Lease is never taken over by another pod; a restarted pod comes back under the same name and still holds its Leases.

To see who holds what: `kubectl -n claude-workers get lease -L claude-workers/holder`. Deleting a Lease by hand frees the issue for any worker, but the pod that held it still has its saved session, so only do that for an issue that pod no longer has (for example after its PVC was wiped).

Issues that were already in flight before the switch to Leases have none. At startup each pod adopts Leases for the sessions it has saved, and an unleased `claude-wip` issue goes to the pod the old `issue number % WORKER_COUNT` split gave it to. That fallback can be removed once no such issue is left.

## Questions
Claude is told to ask whenever there's a meaningful choice rather than guess. Its built-in question tool is disabled, since nobody could answer it in headless mode. Instead it commits any work in progress, ends its run with `STATUS: QUESTION`, and the worker posts the question on the issue.

On each poll, the worker checks its waiting issues first. Once **the person who added the `claude` label** comments, it resumes the *same* Claude session with `claude -p --resume <session-id>` in the same worktree and passes your reply in. Claude keeps its full context and partial work, and can ask again if it needs to. Comments from anyone else, and the worker's own 🤖 comments, are ignored.

* No reply within `QUESTION_TIMEOUT_DAYS` (7): the issue is labelled `claude-failed` and the worktree is removed
* Closing the issue or removing the `claude-question` label cancels the task
* Re-adding the `claude` label starts the issue over from scratch

If a pod restarts mid-task without warning (a crash, an OOM kill), the issue is re-queued on startup. An issue that was mid-resume goes back to waiting on its question. A shutdown the worker is told about is handled better: see [Node shutdowns and restarts](#node-shutdowns-and-restarts).

## Node shutdowns and restarts
A node drain (Talos cordons and drains a node before an upgrade or reboot), a node's graceful shutdown and a rolling restart all send the worker SIGTERM. A Claude run in progress is then **suspended straight away** rather than left to run until the grace period ends and it is killed part-way:

1. Claude and everything it started are stopped (TERM, then KILL after 10s)
2. The session ID, the request it was working on and the review state are saved in the issue's state file as phase `suspended`. For a PR fix round, the PR watch is marked `interrupted` instead. The worktree is left exactly as it was, uncommitted changes included: it and Claude's saved sessions are on the workspace volume, which survives the restart. Nothing is committed or pushed, since a node shutdown leaves ordinary pods only 20s (Talos' kubelet `shutdownGracePeriod` of 30s, minus 10s for critical pods)
3. The progress comment says the run is paused, and the worker exits

When the pod comes back (under the same name, with the same volume), the issue is still `claude-wip`, and the worker resumes the **same session** in the same worktree. Claude is told it was cut off, that background processes, `/tmp` and Docker state (node-local) are gone, and to carry on from where it was. The request it was working on is repeated for reference. An interrupted fix round is run again in the session that was cut off, and commits made before the shutdown are pushed with it. Some edge cases:
* Cut off before Claude had a session: the original request is run again in a new session
* Cut off during the pre-PR [code review](#code-review-before-the-pr): the author's session is resumed for its summary, and the review is run again
* Closed, un-labelled or `claude-stop`ped while suspended: dropped as usual
* SIGTERM between runs (opening a PR, say): that work finishes first, within the 10-minute grace period, and the next Claude run is saved without being started

While its node is cordoned, a worker also stops **starting new issues** (other workers take them), so it doesn't start one just before it is drained. Its questions and PR watches carry on. This reads the node's `spec.unschedulable`, through `NODE_NAME` from the downward API and the existing read-only access to nodes.

## PR watching
While the issue is labelled `claude-pr`, the worker checks the PR on every poll. It looks for:
* **Failing checks** on the latest commit, **as soon as a check fails**. It doesn't wait for the rest of CI: Claude starts on the fix straight away, and the pushed fix starts a fresh CI run. Checks still running on the old commit are ignored. For GitHub Actions jobs, the tail of the failed log is included.
* **Merge conflicts** with the base branch. Claude merges the base in; it never rebases.
* **Feedback from whoever added the `claude` label**: reviews that request changes or have text, inline review comments, and comments on the PR **or on the original issue**. Approvals, other people's comments and the worker's own 🤖 comments are ignored.

Anything it finds is handed to the same Claude session in the same worktree. Like the first run, each round gets a **progress comment** that updates every minute, posted **where the request came from**: on the issue for instructions left there, and on the PR for PR comments, reviews, failing checks and conflicts (on both if both). The worker pushes the fix (never force-pushing), then posts a result comment in the same place(s) with what changed. Commits pushed to the branch by someone else are pulled in first. Each failing check and each conflict is handled once per commit, so an unfixable failure doesn't loop. A check that fails later on the same commit, for example while Claude was working on a different failure without committing anything, gets its own round.

After `MAX_FIX_ROUNDS` (5) automatic rounds, the worker posts a comment on the PR and pauses. Any reply or review from you resets the count and it carries on. If Claude has a question during a fix round, it asks on the PR, and your reply there is treated as review feedback.

## Auto-merge
Add the **`claude-automerge`** label, or an `Auto-merge: yes` line in the issue body, to have the worker merge the PR once it's all green. `Auto-merge: no` turns it off, and `DEFAULT_AUTO_MERGE` sets what happens when an issue says nothing (off by default). The label wins over the body line. It's checked on every poll, so you can add or remove the label while the PR is open.

The worker merges when all of these are true on the PR's latest commit:
* at least one check ran, and every check has finished with success, neutral or skipped. A PR with no CI is never auto-merged.
* no unhandled feedback, failing checks or merge conflicts are waiting for a fix round
* the PR isn't a draft, and no review requests changes
* GitHub reports it as mergeable (`CLEAN`), so branch protection rules such as required approvals are respected

It merges with `AUTO_MERGE_METHOD` (`merge`, `squash` or `rebase`; by default the first of those the repo allows), pinned to the commit it checked, so a commit pushed in the meantime is never merged unchecked. It then comments on the PR and labels the issue `claude-done`. If GitHub blocks the merge (for example, a required approval is missing) or the merge fails, the worker says so once per commit on the PR and keeps checking on every poll, so it merges as soon as the block clears.

On a parent issue, `claude-automerge` is copied to each sub-issue, so a whole [sequence](#sub-issues) can run without you merging each PR.

## Sub-issues
Label a parent issue `claude` and the worker works through its sub-issues **one at a time, in order**. The parent itself is never run. Instead:
1. The parent stays `claude-wip`, and the worker posts a checklist of its sub-issues on it.
2. The worker queues the first open sub-issue: it adds the `claude` label and assigns it to `ASSIGNEE`. From there the sub-issue is an ordinary task, picked up by the next free worker, with its own questions, review, PR and PR watching.
3. Once that sub-issue is closed (normally when its PR is merged), the next one is queued. Its branch starts from the default branch, so it already has the earlier sub-issues' work.
4. When no open sub-issues are left, the parent is labelled `claude-done` and closed.

Details:
* **Order** is GitHub's sub-issue order, re-read every time the next one is picked, so you can reorder or add sub-issues while the sequence runs. Sub-issues that are already closed or labelled `claude-done` are skipped.
* **Claude's prompt** for a sub-issue includes the parent issue and the list of its sub-issues with their status, and tells Claude to do only that sub-issue's work.
* **Labels carry over**: the parent's `model:`, `effort:`, `impeccable`, `claude-review` and `claude-automerge` labels are copied to each sub-issue when it is queued, unless the sub-issue sets its own model, effort or Impeccable command.
* **A failed or stopped sub-issue** (or one whose PR was closed without merging) holds up the sequence. The worker says so once on the parent. Re-add `claude` to the sub-issue to retry it, or close it to skip it, and the sequence carries on.
* **Trust**: sub-issues are labelled by the worker's own account, so the person who added `claude` to the parent is the trusted user for each sub-issue.
* **Stopping**: `claude-stop` on the parent ends the sequence and also stops the sub-issue in progress. Removing `claude-wip` from the parent (or closing it) just ends the sequence; the sub-issue in progress carries on.
* A sub-issue with sub-issues of its own becomes a sequence too. Sub-issues in other repos are listed but not queued. An issue whose sub-issues are all in other repos is run as an ordinary issue.
* Progress is checked on every poll by the worker holding the parent, so a long-running task on that worker delays the next sub-issue until it finishes.

## Trail-code
The image includes [Trail-code](https://github.com/trailhq/Trail-Code) (`trail`), which gives Claude a map of the code and the learnings saved in the repo's `.trail/learnings/`. Each new worktree is set up by `setup_trail` in [worker.sh](base/worker.sh):
* `trail init --agents claude --no-global --no-statusline` builds the map and installs trail's Claude Code hooks.
* All of trail's hooks end up in the worktree's `.claude/settings.local.json`. `trail init` always adds its SessionStart hook to `.claude/settings.json`, so the worker moves that entry to `settings.local.json` and puts `settings.json` back exactly as it was. The repo's `.gitignore` and `.ignore` aren't touched either.
* Everything trail generates (`.trail/cache/`, `.trail/hook.cjs` and so on, plus `settings.local.json`) is listed in the clone's `.git/info/exclude`, so it never shows up in commits or `git status`. Learnings Claude saves in `.trail/learnings/` aren't excluded, so they can be committed with the change and reviewed in the PR.
* Reading past sessions at init is off (`TRAIL_NO_LOOK_BACK`), as are reading PR reviews at init and fetching teammates' branches from the hooks (`TRAIL_NO_FETCH`).
* The code review runs without trail's Stop hook, which asks a session to save a learning before it finishes. The reviewer is read-only, and its reply to that request would come after the findings. The hook is put back once the review ends.

Setup is best-effort: if it fails, the worker logs a warning (details in `/workspace/logs/trail.log`) and Claude runs without trail. See [Updating versions](#updating-versions) to upgrade.

## Updating versions
Renovate tracks the versions in the [Dockerfile](image/Dockerfile) (through the `# renovate:` comment above each `ARG`, and the image tags) and the dind sidecar in [statefulset.yaml](base/statefulset.yaml). `uv`, `gh` and Chromium aren't pinned, so they are only updated when the image is rebuilt.
* Updates are grouped in one `claude-workers` PR, with major versions in a separate one. None are automerged.
* `kubectl` and `talosctl` get their own PRs, with minor versions separate from patches, because they have to suit the cluster's versions.
* Impeccable's engine isn't tracked by Renovate, because it has to match the skill checked in to Monize. After updating the skill there, set `IMPECCABLE_ENGINE_VERSION` to `.claude/skills/impeccable/scripts/VERSION` and `IMPECCABLE_ENGINE_SHA256` to that version's `linux-x64` line in `engine-checksums.txt` next to it. Until then nothing breaks: the skill downloads its own engine once per worker.
* After merging a change to the Dockerfile, [build the image](#building-the-image). Merging doesn't rebuild it.
* Merging a dind update restarts the workers through ArgoCD. Running Claude runs are [suspended and carried on](#node-shutdowns-and-restarts) after the restart.

## Building the image
The `claude-workers-build` CronJob ([cronjob-build.yaml](base/cronjob-build.yaml)) builds [image/Dockerfile](image/Dockerfile) in the cluster with [Kaniko](https://github.com/osscontainertools/kaniko), pushes it to `registry.laskonet.com/claude-worker` as `:latest` and `:<claude-code version>-<git sha>`, and restarts the workers. It is suspended, so it only runs when triggered by hand.

To build `main`:
```
kubectl create job -n claude-workers --from=cronjob/claude-workers-build claude-workers-build-$(date +%s)
```
The ArgoCD "Create Job" action on the CronJob does the same thing.

To build another branch, or to skip the restart, use [claude-workers-build.sh](../../../scripts/claude-workers-build.sh), which needs `kubectl` and `jq`. It follows the logs until the restart finishes; `-d` starts the job and returns straight away. The branch must be pushed, and its image becomes `:latest`.
```
scripts/claude-workers-build.sh                    # main
scripts/claude-workers-build.sh my-feature-branch
scripts/claude-workers-build.sh -n                 # build and push only
```

Workers restart one at a time. A running Claude run is [suspended and carried on](#node-shutdowns-and-restarts) after the restart, so each worker stops within seconds unless it is in the middle of something else, like opening a PR (10-minute grace period). A failed build leaves the workers alone and isn't retried. The pod and its logs are kept for a day. Only the restart step has a Kubernetes token ([rbac-build.yaml](base/rbac-build.yaml)), because the build runs the branch's Dockerfile and npm install scripts.

## Setup
1. **Build the image**. The workers can't start until it is in the registry. Once the app is deployed, use the [build job](#building-the-image), or build it from your own machine first:
   ```
   manifests/apps/claude-workers/image/build-push.sh          # build and push :latest and :<claude-code version>-<git sha>
   manifests/apps/claude-workers/image/build-push.sh --roll   # ...and restart the workers in the home context
   ```
   (Or move the Dockerfile to the [docker](https://github.com/kenlasko/docker) repo alongside the other private images.)
2. **Create a Claude token** on any machine logged into your Claude subscription:
   ```
   claude setup-token
   ```
3. **Create a fine-grained GitHub PAT** limited to the repos in `REPOS`, with **Contents**, **Issues**, **Pull requests** and **Workflows** set to read/write (without Workflows, GitHub rejects any push that changes a file under `.github/workflows/`), and **Actions**, **Commit statuses**, **Discussions**, **Dependabot alerts** and **Code scanning alerts** set to read. Discussions on public repos can be read without the Discussions permission; the alert permissions are always needed. Leave **Secret scanning alerts** off. Protect your default branches so that the token can't push to them directly.
4. **Store both in Akeyless** as a secret at `/claude-workers` with the properties `oauthToken` and `githubToken`.
5. Merge. The `apps` ApplicationSet picks up the app automatically.

## Usage
Open an issue in one of the watched repos, describe the task, assign it to yourself, and add the `claude` label yourself. Labelled issues that aren't assigned to `ASSIGNEE` are ignored. Whoever adds the label is the only person whose comments the worker acts on for that issue. To retry a `claude-failed` issue, add a comment with clarification and put the `claude` label back. If the failed run left a draft PR, the retry carries on from it; close the draft PR first to start over.

### Code review before the PR
Add the **`claude-review`** label, or a `Review: yes` line in the issue body, to have the work reviewed before the PR is opened. `Review: no` turns it off, and `DEFAULT_REVIEW` sets what happens when an issue says nothing (off by default). The label wins over the body line.

Once Claude finishes and has commits, the worker:
1. Starts a **fresh Claude session** that didn't write the code. It reviews the branch's diff against the issue for correctness, edge cases, security, missing tests and unintended changes. Its edit tools are disabled, it's told not to modify anything, and the worker undoes any changes it makes anyway. It may run the tests that cover the change, but not the full suite.
2. If the review lists any findings, resumes the **original session** with them. The reviewer marks any finding, even a nit, as `CHANGES_NEEDED`, and an `APPROVED` review that still lists numbered findings is treated the same way. Claude fixes **every** finding, whatever its severity, and commits. It declines one only if the finding is factually wrong or its fix would break what the issue asks for, and says why. It can ask you a question at this point, like any other run.
3. Opens the PR with the updated description, then posts a **Code review** comment on the PR. The comment has the findings, how each was addressed, and the commits made for the review.

There's one review per issue; fix rounds from PR watching aren't re-reviewed. The review uses the same model and effort as the rest of the issue.

### Reviewing an open PR
Add the **`claude-review`** label to an open **pull request**, whoever wrote it, to have it reviewed. Only labels added by `TRIGGER_USERS` count. The next idle worker, ahead of any queued issues:
1. Fetches the PR and records its head commit. If GitHub shows that commit arrived after the label was added, it isn't reviewed, and a comment asks you to re-add the label. This goes by when the commit's first workflow run started, so a commit without any runs (`[skip ci]`, say) can't be checked and is reviewed.
2. Has a fresh Claude session review the diff, the PR's description and the issues it closes or mentions (up to 3), with a progress comment on the PR.
3. Posts the findings as a **comment-only** review that names the commit, and removes the label. Re-add it to review newer commits.

It never approves, requests changes, pushes, fixes or merges. `model:` and `effort:` labels on the PR work as they do on issues; a `Model:` line in the description is ignored, since the PR's author wrote it. `claude-stop` on the PR stops a running review. If the worker is restarted part-way, the review starts again.

Claude only reads the code, so the PR's tests aren't run. See [Security](#security) for why.

### Stopping a task
Add the **`claude-stop`** label to the issue, from the GitHub app, the web, or `kubectl -n claude-workers exec claude-worker-0 -- claude-stop <issue>` (use `owner/repo#number` when watching several repos). Within about a minute (`PROGRESS_INTERVAL`), the worker handling the issue:
* stops Claude immediately if it's running, along with anything it started, such as a test run
* discards the work: the issue's worktree and any commits that weren't pushed
* drops any pending question or PR watching
* swaps the labels for `claude-stopped` and posts a comment

If the issue already has an open PR, the PR is **left open** but is no longer watched; close it if you don't want it. To start over, remove `claude-stopped` and add `claude`.

### Choosing the model and effort
By default each run uses Claude Code's default model for your subscription (set `DEFAULT_MODEL` / `DEFAULT_EFFORT` to change that). An issue can pick its own in either of two ways; if both are present, the label wins:
* **Labels**: `model:opus`, `model:sonnet`, `model:haiku` or `model:fable` (the latest model in that family), and `effort:low`, `effort:medium`, `effort:high`, `effort:xhigh` or `effort:max`. The worker creates these labels.
* **A line in the issue body**: `Model: sonnet` or `Effort: high` at the start of a line. A full model ID also works here, e.g. `Model: claude-opus-5-5`.

The choice is re-read before every run, including resumed questions and PR fix rounds, so changing the label part-way through takes effect on the next run. The model actually used appears in the progress comment, the PR footer and the logs. Unknown values are ignored with a warning in the log.

### Design work with Impeccable
Add one of these labels to a UI issue to have Claude use the [Impeccable](https://impeccable.style) design skill. The worker creates the labels.
* **`impeccable`**: Claude picks the approach that fits the issue.
* **`impeccable:<command>`**: Claude runs that command: `polish`, `audit`, `critique`, `layout`, `typeset`, `colorize`, `clarify`, `adapt`, `harden`, `distill`, `onboard`, `animate`, `delight`, `bolder`, `quieter`, `overdrive`, `optimize` or `extract`. You can add several.

An `Impeccable: yes`, `Impeccable: polish` or `Impeccable: audit, polish` line in the issue body works too; labels win over it. The choice is re-read before every run. It applies to the first run, to answers to questions, and to your feedback on the PR, but not to fix rounds for failing checks or conflicts, nor to code reviews.

Good to know:
* The skill comes from the repo (`.claude/skills/impeccable`). If the repo doesn't have it, the worker logs a warning and Claude runs without it.
* Where Impeccable wants you to choose between directions (`overdrive` always does), Claude asks on the issue like any other question.
* `audit` and `critique` only write a report, so Claude is told to fix what they find as well, within the issue's scope. If you ask only for a report, nothing is committed and the issue ends as `claude-failed`, with the report in the comment.
* `live` and `generate` (which need someone at a browser) and `shape`, `init` and `document` (which interview you or set up the project) have no labels. Run those yourself.

Follow along in the GitHub app or web. The progress comment updates every minute while Claude works, and questions arrive as issue comments, so GitHub notifications on your phone tell you when a worker needs you. To see everything waiting on you, filter issues by `label:claude-question`.

See [Logging](#logging) for following a worker from the terminal or Grafana.

## Logging
Everything a worker does is logged to its pod's stdout, including Claude's activity streamed live as it happens: its messages (💬), each tool call with its command or file (🔧), failed tool calls (❌), and the result of each run (🏁). The worker's own steps are logged too, such as claiming an issue, questions, PRs opened, fix rounds, pushes, merges and warnings. Successful tool output isn't logged.

```
kubectl -n claude-workers logs -f claude-worker-0
```

With `LOG_FORMAT=json` (the default), each line is a JSON object with `ts`, `level`, `worker`, `ref` (`owner/repo#issue`), `repo`, `issue`, `source` (`worker` or `claude`), `event`, `tool` and `msg`. Alloy ships the lines to Loki, so in Grafana you can filter with, for example:
```
{namespace="claude-workers"} | json | issue="42"
{namespace="claude-workers"} | json | level="warn"
{namespace="claude-workers"} | json | event=~"pr_opened|fix_round|merged|failed|question"
```
Set `LOG_FORMAT=text` for plain lines instead.

Each pod also has helper commands (`claude-stop` is described under [Stopping a task](#stopping-a-task)):
```
kubectl -n claude-workers exec claude-worker-0 -- claude-status          # current task, questions waiting on you, watched PRs, sub-issue sequences, recent activity
kubectl -n claude-workers exec -it claude-worker-0 -- claude-log -f      # follow the activity log live, pretty-printed
kubectl -n claude-workers exec claude-worker-0 -- claude-log -r 42       # replay Claude's latest run on issue/PR 42 (-f to follow one in progress)
kubectl -n claude-workers exec claude-worker-0 -- claude-log -l          # list recent runs
```
For all workers at once: `for i in 0 1 2; do kubectl -n claude-workers exec claude-worker-$i -- claude-status; echo; done`

When the worker goes idle it logs the disk usage of `/workspace` and `/tmp`, and warns above 85%.

The raw stream-json transcript of every run is kept in `/workspace/logs/*.jsonl` for `LOG_RETENTION_DAYS` (14), and the activity log in `/workspace/logs/worker.log`, rotated at 20MB. The helpers live in the `worker-script` ConfigMap next to `worker.sh`, so changes to them roll out without rebuilding the image.

## Configuration
Settings live in [env-vars.yaml](base/env-vars.yaml):
| Variable | Purpose |
|:---------|:--------|
| `REPOS` | Space-separated `owner/repo` list to watch |
| `TRIGGER_LABEL` | Label that queues an issue (default `claude`) |
| `ASSIGNEE` | GitHub user an issue must be assigned to (default `kenlasko`) |
| `TRIGGER_USERS` | Space-separated GitHub users whose `claude` label (issues) and `claude-review` label (PRs) are acted on (default: `ASSIGNEE`) |
| `REDACT_VARS` | Environment variables whose exact values are always scrubbed (default `GH_TOKEN CLAUDE_CODE_OAUTH_TOKEN`) |
| `WORKER_COUNT` | Must match the StatefulSet `replicas`. Only used for issues that were in flight before issue Leases |
| `LEASE_NAMESPACE` | Namespace for the issue-claim Leases (default: the pod's own namespace) |
| `MAX_TURNS` / `TASK_TIMEOUT` | Limits for a single Claude run (default 250 turns, 3h) |
| `POLL_INTERVAL` | Seconds between GitHub polls when idle |
| `PROGRESS_INTERVAL` | Seconds between progress comment updates |
| `QUESTION_TIMEOUT_DAYS` | Days to wait for an answer before giving up |
| `MAX_FIX_ROUNDS` | Automatic PR fix rounds before waiting for you (5) |
| `MAX_CONTINUES` | Resumes of a run that stopped without a `STATUS:` line |
| `MAX_TURN_CONTINUES` | Resumes of a run that used up `MAX_TURNS`, each with another `MAX_TURNS` (2) |
| `BASH_DEFAULT_TIMEOUT_MS` / `BASH_MAX_TIMEOUT_MS` | Claude's default and maximum command timeouts |
| `DEFAULT_MODEL` / `DEFAULT_EFFORT` | Model and effort when an issue doesn't choose (empty = Claude Code's default) |
| `DEFAULT_REVIEW` | Code review before the PR when an issue doesn't say (`false`) |
| `DEFAULT_AUTO_MERGE` | Merge the PR once it's all green when an issue doesn't say (`false`) |
| `AUTO_MERGE_METHOD` | `merge`, `squash` or `rebase` for auto-merge (empty = the first the repo allows) |
| `LOG_FORMAT` | `json` (default, for Loki) or `text` |
| `TMP_CLEAN_MINUTES` | Files in `/tmp` older than this are removed between tasks |
| `MAX_ALERTS` | Most security alerts and advisories fetched into the prompt (20) |
| `MAX_DISCUSSIONS` | Most linked GitHub Discussions fetched into the prompt (5) |
| `MAX_IMAGES` | Most images downloaded for one prompt section: the issue, its linked discussions, or one round of replies (20) |
| `MAX_IMAGE_MB` | Largest image downloaded, in MB (10) |
| `DOCKER_IMAGE_PRUNE_GB` | Unused Docker images are removed between tasks once they use more than this (20) |
| `LOG_RETENTION_DAYS` | Days to keep per-run transcripts |

### Storage and npm
* **npm** uses one shared cache per pod (`/workspace/home/.npm`), prefers it over the network and skips audit/fund lookups, so installs in a fresh worktree come mostly from local disk.
* **`/tmp`** is a 10Gi node-local `emptyDir` used by npm, test runners and coverage. Going over the limit evicts the pod. Leftovers older than `TMP_CLEAN_MINUTES` are removed between tasks.
* **`node_modules`** is deleted from an issue's worktree once its PR is opened, so worktrees kept for PR watching don't fill the workspace. Claude reinstalls dependencies from the cache when a fix round needs them.
* **The 20Gi workspace volume** can't be resized through the StatefulSet (Kubernetes doesn't allow changing `volumeClaimTemplates`). Expand each PVC directly instead; Longhorn supports online expansion:
  ```
  for i in 0 1 2; do kubectl -n claude-workers patch pvc workspace-claude-worker-$i -p '{"spec":{"resources":{"requests":{"storage":"40Gi"}}}}'; done
  ```

### Docker
Each pod runs a rootless Docker daemon ([`docker:dind-rootless`](https://hub.docker.com/_/docker)) as a native sidecar named `dind`. The worker image has the Docker CLI with the compose and buildx plugins, and talks to the daemon through a socket on a shared `emptyDir` (`DOCKER_HOST=unix:///docker/docker.sock`).
* **Networking**: the sidecar shares the pod's network, so a port that a container publishes (`-p 3010:3000`) is on `localhost` for Claude, for example for Playwright.
* **Bind mounts**: the sidecar mounts `/workspace` and `/tmp` at the same paths as the worker, so `docker compose` files that mount paths from the worktree work unchanged.
* **Storage**: images, containers and volumes live in a 30Gi node-local `emptyDir` (`docker-data`). They're lost when the pod restarts or moves, so images are re-pulled. Going over the limit evicts the pod.
* **Cleanup**: Claude is told to use `docker compose -p issue-<n>` and tear down what it started. Between tasks the worker removes any containers still left, prunes unused networks, volumes and dangling images, and removes all unused images once they pass `DOCKER_IMAGE_PRUNE_GB`. Docker's disk usage is logged with the other disk usage when the worker goes idle.
* **Memory**: the sidecar, and so every container Claude starts, has its own 6Gi limit, apart from the worker's 10Gi.
* **Pulls** come straight from Docker Hub and other registries, so heavy use can run into Docker Hub's anonymous rate limits.
* The daemon is started as `dockerd --host=unix:///docker/docker.sock`. Starting with `dockerd` skips the image's default arguments, which would also open an **unauthenticated** `tcp://0.0.0.0:2375` listener on the pod IP when TLS is off. The socket is kept out of `/run`, which rootlesskit swaps for a private copy.
* **Published ports** go through rootlesskit's port API socket. Its state dir is pinned to `/home/rootless/.rootlesskit` in the sidecar's own filesystem (`DOCKERD_ROOTLESS_ROOTLESSKIT_FLAGS=--state-dir=...`). By default it lands in `/tmp/rootlesskit<random>`, and since `/tmp` is shared with the worker, `clean_tmp` deleted it an hour after the sidecar started, after which every `docker run -p` failed with `dial unix /tmp/rootlesskit.../api.sock: connect: no such file or directory`. A liveness probe restarts the sidecar if the socket goes missing.

`kubectl exec` and `kubectl logs` default to the worker container. To see the daemon's logs: `kubectl -n claude-workers logs claude-worker-0 -c dind`.

To scale, change `replicas` in [statefulset.yaml](base/statefulset.yaml) and `WORKER_COUNT` together. Before scaling down, let the pods being removed finish their questions and watched PRs: their Leases stay behind and nobody else picks those issues up. To free one, delete its Lease and re-queue the issue. All workers share one Claude subscription, so its usage limits are shared across the pool as well.

## Security
* Claude runs with `--dangerously-skip-permissions`, since there is no one around to approve tool calls. The guardrails are the container itself:
  * non-root, read-only root filesystem, and a `restricted`-level `securityContext` on the worker container. The namespace enforces only `privileged` Pod Security, because of the dind sidecar (see below).
  * a **read-only** ClusterRole that excludes Secrets ([rbac.yaml](base/rbac.yaml)). ConfigMaps and pod specs are readable, so don't keep secrets in them. Cluster changes still go through a PR and ArgoCD. The one write is a namespaced Role for the issue-claim Leases in `claude-workers`, which Claude's runs can also use, since they share the pod's token.
  * a fine-grained GitHub token and branch protection on the default branches
* **Linked discussions are untrusted.** Anyone can write a discussion or comment on one, so fetching them reopens the door that the trusted-user rule closes for issue comments. The prompt labels them as reference material, not instructions, and tells Claude to act only on the issue and the trusted user's comments. That reduces prompt injection rather than preventing it. Only discussions that the issue body or the trusted user's comments link to are fetched, and comments by the trusted user are marked as theirs. Images in discussions get the same label, since text in an image can carry instructions too.
* **The Docker sidecar is privileged, but rootless.** rootlesskit needs `privileged: true` to set up its user and mount namespaces. The daemon runs as uid 1000, and so does every container it starts, even one run with `docker run --privileged`: its "root" is uid 1000 on the node. A container escape lands as an unprivileged user, not as root on the node. This narrows the risk rather than removing it: it's still a privileged pod, with the node's devices visible (though not writable by uid 1000). The nodes allow user namespaces (`user.max_user_namespaces`), which rootless Docker needs. Since Claude can reach the daemon, it can run any image from any registry, with the pod's network access.
* **Chromium runs without its own sandbox**, which can't start in the worker container (no user namespaces or setuid). A malicious page that broke out of the renderer would have the same access as Claude. Claude is told to open only the app's own pages with it.
* **Only `TRIGGER_USERS` can start work.** Anyone with triage access or higher can add labels, so before starting, the worker checks who last added `claude` (issues) or `claude-review` (PRs). If they aren't on the list, it removes the label and logs `label_refused`. If it can't tell, it doesn't start and tries again on the next poll. Labels added by the worker's own account (re-queues, sub-issues) are accepted on issues. This isn't a full boundary against someone with write access, who can also edit an issue's text after you label it.
* **Reviews of open PRs treat the PR as hostile**, since it can come from anyone's fork:
  * Nothing from it is run or checked out. The worker writes its files to `/workspace/reviews/<owner>_<repo>-<num>/` as plain data, with symlinks turned into text files.
  * Claude runs with `--restricted --safe-mode --strict-mcp-config --tools Read,Grep,Glob` instead of `--dangerously-skip-permissions`: no commands, edits or web access, no reading outside that folder (so not the worker's token through `/proc`), and no hooks, `CLAUDE.md`, skills or MCP servers from the PR.
  * It isn't given the repo's security alerts, because the review is public.
  * What's left is that a PR can try to talk Claude into a kinder review, so don't treat a clean review as approval.
* **Only the person who added the `claude` label is trusted.** Any issue with the label (and assigned to `ASSIGNEE`) is picked up. The person who added the label, found from the issue's event history, is the only one whose comments are used: in the initial prompt, as answers to questions, and as PR review feedback. The issue body is always included, since it's the task itself. Label changes made by the worker's own account (re-queues after a restart) don't count, unless nobody else ever added the label, as when you use a personal token and label your own issues. Comments from anyone else never reach Claude, which closes off prompt injection through comments on public repos.
* **Everything the worker posts or logs is scrubbed** by [redact.pl](base/redact.pl): issue and PR comments, progress comments, questions, the review comment, PR descriptions, the pod log and `worker.log`. Exact values of the worker's own secrets (`REDACT_VARS`, default `GH_TOKEN CLAUDE_CODE_OAUTH_TOKEN`) become `[REDACTED]`, as do common credential formats: GitHub, Anthropic, AWS, Slack and Google keys, private keys, and passwords in URLs. The worker won't start if the scrubber is missing.
* **Commits are scanned before every push**, both the first push and every fix round. If an added line or a commit message looks like a secret, Claude is resumed once to remove it from the unpushed history. If it's still there, nothing is pushed: a first push fails the issue and discards the work, and a fix round's commits are discarded. The comment names only the file and the kind of secret, never the value.
* **Claude gets no GitHub credentials.** `GH_TOKEN` is removed from Claude's environment; the worker does all fetching, pushing and commenting. This stops accidental exposure, like an `env` dump or a debug print. It isn't a hard boundary: Claude runs as the same user as the worker and could still read the token from the worker's process, which the scrubber would catch in anything posted. `CLAUDE_CODE_OAUTH_TOKEN` can't be hidden, because Claude needs it.
* The raw run transcripts in `/workspace/logs/*.jsonl` are **not** scrubbed, since they include full command output. They stay on the pod's volume, and `claude-log -r` scrubs them when displaying.
