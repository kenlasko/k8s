#!/usr/bin/env bash
# Builds the claude-worker image and pushes it to registry.laskonet.com, tagged :latest and
# :<claude-code version>-<git sha> (so an older build can be pinned or rolled back to).
#
#   ./build-push.sh            build and push only
#   ./build-push.sh --roll     also restart the claude-worker StatefulSet so the pods pull the new :latest
#
# Env: REGISTRY (registry.laskonet.com), IMAGE (claude-worker), PLATFORM (linux/amd64),
#      CONTEXT (home: the kubectl context --roll uses, never the current one), NAMESPACE (claude-workers)
set -euo pipefail

REGISTRY="${REGISTRY:-registry.laskonet.com}"
IMAGE="${IMAGE:-claude-worker}"
PLATFORM="${PLATFORM:-linux/amd64}"
CONTEXT="${CONTEXT:-home}"
NAMESPACE="${NAMESPACE:-claude-workers}"

roll=false
for arg in "$@"; do
  case "${arg}" in
    --roll) roll=true ;;
    -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown argument: ${arg}" >&2; exit 2 ;;
  esac
done

cd "$(dirname "$(readlink -f "$0")")"

cc_version=$(sed -n 's/^ARG CLAUDE_CODE_VERSION=//p' Dockerfile)
sha=$(git rev-parse --short HEAD)
git diff --quiet HEAD -- . || sha+="-dirty"
repo="${REGISTRY}/${IMAGE}"
version_tag="${cc_version:-unknown}-${sha}"

echo "Building ${repo}:latest and ${repo}:${version_tag} for ${PLATFORM}"
docker buildx build --platform "${PLATFORM}" \
  -t "${repo}:latest" -t "${repo}:${version_tag}" \
  --push .

digest=$(docker buildx imagetools inspect "${repo}:${version_tag}" --format '{{json .Manifest.Digest}}' 2>/dev/null | tr -d '"' || true)
echo "Pushed ${repo}:${version_tag}${digest:+ (${digest})}"

if [[ "${roll}" == "true" ]]; then
  # Workers finish their current task after SIGTERM, but only within the pod's 10-minute grace period, so a longer run is cut short
  echo "Restarting statefulset/claude-worker in ${CONTEXT}/${NAMESPACE}"
  kubectl --context "${CONTEXT}" -n "${NAMESPACE}" rollout restart statefulset/claude-worker
  kubectl --context "${CONTEXT}" -n "${NAMESPACE}" rollout status statefulset/claude-worker --timeout=30m
else
  echo "Not restarting the workers; pods pick up :latest on their next restart (or run with --roll)."
fi
