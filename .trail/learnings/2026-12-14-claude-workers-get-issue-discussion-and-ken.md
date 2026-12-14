---
title: "Claude workers get issue, discussion and reply screenshots downloaded by the worker, from the signed URLs in the rendered HTML"
author: Ken
date: 2026-12-14
branch: main
cost: { minutes: 9, tokens: 121501 }
id: l-e5f63c8e
scope: repo
status: active
src: agent
touches:
  - manifests/apps/claude-workers/base/worker.sh
---

## Decided
- The worker, not Claude, downloads images and lists local paths in the prompt; Claude opens them with Read. A worker on a monize issue couldn't see the screenshot (only a github.com/user-attachments link in markdown) and fixed from the text alone, skipping docs it might have needed.
- URLs are taken from rendered HTML: REST with `Accept: application/vnd.github.full+json` (body_html) and GraphQL `bodyHTML`. On private repos these are `private-user-images.githubusercontent.com/...?jwt=` signed URLs that need no token, so no PAT permission change and no token sent to image hosts.
- Covered: issue body + trusted user's comments, linked discussions (labelled untrusted, images too), the trusted user's answers to questions, and PR feedback rounds (reviews, inline, PR and issue comments).

## Tried and ruled out
- Letting Claude curl the asset URLs itself: works on public repos only (monize is public, so it would mislead), and contradicts the "no GitHub access" rule.
- Raw user-attachments URLs with the PAT: unnecessary once body_html is used, and sends the token to a redirect target.

## Watch out
- The jwt in signed URLs expires after ~5 min: download right after fetching the HTML, never cache the URLs.
- The image and the link around it point to the same file; dedupe by path without the query string.
- Videos (mp4/mov) can't be viewed by Claude; they're listed as such, not downloaded.

In the code:
- manifests/apps/claude-workers/base/worker.sh: fetch_images, issue_images, reply_images; ATTACH_ROOT=/workspace/attachments/<key>/{issue,discussions,reply-<ts>}, removed in cleanup(); MAX_IMAGES, MAX_IMAGE_MB in env-vars.yaml
