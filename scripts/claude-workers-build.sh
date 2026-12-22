#!/bin/sh
# Builds the claude-worker image from a branch of this repo and restarts the workers, using the
# suspended claude-workers-build CronJob (manifests/apps/claude-workers/base/cronjob-build.yaml).
# Usage: scripts/claude-workers-build.sh [-d] [-n] [branch]   (default branch: main)
#   -d  detach: start the job and exit instead of following its logs
#   -n  no restart: only build and push the image
# Needs kubectl (pointed at the home cluster) and jq.

set -eu

NAMESPACE=claude-workers
CRONJOB=claude-workers-build
REPO_URL=https://github.com/kenlasko/k8s.git
FOLLOW=1
RESTART=true

usage() {
	echo "Usage: $0 [-d] [-n] [branch]   (default branch: main)" >&2
	exit 1
}

while getopts dn opt; do
	case "$opt" in
		d) FOLLOW=0 ;;
		n) RESTART=false ;;
		*) usage ;;
	esac
done
shift $((OPTIND - 1))
[ $# -le 1 ] || usage
BRANCH=${1:-main}

for cmd in kubectl jq; do
	command -v "$cmd" >/dev/null 2>&1 || { echo "$cmd is required" >&2; exit 1; }
done

# Fail here rather than inside the cluster if the branch doesn't exist.
if command -v git >/dev/null 2>&1; then
	if ! git ls-remote --exit-code --heads "$REPO_URL" "refs/heads/$BRANCH" >/dev/null; then
		echo "Branch '$BRANCH' not found in $REPO_URL" >&2
		exit 1
	fi
fi

# Job names are DNS labels (63 chars max): lowercase the branch, replace anything else with '-', and keep it short.
slug=$(printf '%s' "$BRANCH" | tr 'A-Z' 'a-z' | sed -e 's/[^a-z0-9-]/-/g' | cut -c1-20 | sed -e 's/-*$//')
JOB="$CRONJOB-$slug-$(date +%Y%m%d%H%M%S)"

# "create job --from" can't override env, so set BRANCH and RESTART in the generated job.
kubectl create job -n "$NAMESPACE" "$JOB" --from="cronjob/$CRONJOB" --dry-run=client -o json \
	| jq --arg branch "$BRANCH" --arg restart "$RESTART" '
		(.spec.template.spec.initContainers[] | select(.name == "clone") | .env[] | select(.name == "BRANCH") | .value) = $branch
		| (.spec.template.spec.containers[] | select(.name == "restart") | .env[] | select(.name == "RESTART") | .value) = $restart' \
	| kubectl create -f -

if [ "$FOLLOW" -eq 0 ]; then
	echo "Follow with: kubectl logs -n $NAMESPACE job/$JOB -c build -f"
	exit 0
fi

job_failed() {
	[ -n "$(kubectl get job -n "$NAMESPACE" "$JOB" -o jsonpath='{.status.failed}')" ]
}

pod=""
while [ -z "$pod" ]; do
	sleep 2
	pod=$(kubectl get pods -n "$NAMESPACE" -l "job-name=$JOB" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
done

# Stream each step's log in turn. A container that never starts ends the loop via job_failed.
for container in clone build restart; do
	echo "=== $container"
	while :; do
		state=$(kubectl get pod -n "$NAMESPACE" "$pod" -o jsonpath="{.status.initContainerStatuses[?(@.name==\"$container\")].state}{.status.containerStatuses[?(@.name==\"$container\")].state}")
		case "$state" in
			*running*|*terminated*) break ;;
		esac
		if job_failed; then
			echo "Job $JOB failed before $container started." >&2
			exit 1
		fi
		sleep 3
	done
	kubectl logs -n "$NAMESPACE" "$pod" -c "$container" -f
done

# Wait for the job controller to record the result.
while :; do
	if [ -n "$(kubectl get job -n "$NAMESPACE" "$JOB" -o jsonpath='{.status.succeeded}')" ]; then
		echo "Job $JOB succeeded."
		exit 0
	fi
	if job_failed; then
		echo "Job $JOB failed." >&2
		exit 1
	fi
	sleep 2
done
