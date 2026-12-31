# Claude worker image: Claude Code + Trail-code + Impeccable's engine + Chromium + gh + Node/Python toolchains +
# Kubernetes tooling + Docker CLI.
# Build and push to the local registry with ./build-push.sh (--roll to restart the workers too)
FROM node:24-bookworm-slim

# Renovate reads the "# renovate:" comments below to update these versions, so keep each one directly above its ARG
# renovate: datasource=npm depName=@anthropic-ai/claude-code
ARG CLAUDE_CODE_VERSION=2.1.358
# renovate: datasource=npm depName=@trailhq/trail-code
ARG TRAIL_CODE_VERSION=0.34.1
# renovate: datasource=github-releases depName=kubernetes/kubernetes
ARG KUBECTL_VERSION=v1.38.0
# renovate: datasource=github-releases depName=helm/helm
ARG HELM_VERSION=v4.3.3
# renovate: datasource=github-releases depName=kubernetes-sigs/kustomize extractVersion=^kustomize/(?<version>v.+)$
ARG KUSTOMIZE_VERSION=v5.8.3
# renovate: datasource=github-releases depName=mikefarah/yq
ARG YQ_VERSION=v4.55.1
# renovate: datasource=github-releases depName=siderolabs/talos
ARG TALOSCTL_VERSION=v1.15.0
# Impeccable's engine. Not tracked by Renovate: it has to match the skill checked in to the watched repo
# (.claude/skills/impeccable/scripts/VERSION, with the linux-x64 checksum in engine-checksums.txt next to it).
# If they differ, the skill ignores this one and downloads its own.
ARG IMPECCABLE_ENGINE_VERSION=0.1.56
ARG IMPECCABLE_ENGINE_SHA256=b0e021ff30bc3d5d7547c1306a09a7ca20dd8fe4bab3c73b38943167cf98f839

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl git jq less openssh-client procps ripgrep unzip \
      python3 python3-pip python3-venv build-essential \
 && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /usr/share/keyrings/githubcli-archive-keyring.gpg \
 && echo "deb [arch=amd64 signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" > /etc/apt/sources.list.d/github-cli.list \
 && apt-get update && apt-get install -y --no-install-recommends gh \
 && rm -rf /var/lib/apt/lists/*

RUN curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" \
 && curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz" | tar -xz --strip-components=1 -C /usr/local/bin linux-amd64/helm \
 && curl -fsSL "https://github.com/kubernetes-sigs/kustomize/releases/download/kustomize%2F${KUSTOMIZE_VERSION}/kustomize_${KUSTOMIZE_VERSION}_linux_amd64.tar.gz" | tar -xz -C /usr/local/bin kustomize \
 && curl -fsSLo /usr/local/bin/yq "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_amd64" \
 && curl -fsSLo /usr/local/bin/talosctl "https://github.com/siderolabs/talos/releases/download/${TALOSCTL_VERSION}/talosctl-linux-amd64" \
 && chmod +x /usr/local/bin/kubectl /usr/local/bin/yq /usr/local/bin/talosctl

# Chromium for Impeccable's screenshots and page checks. Its own sandbox can't start in the worker container (no user
# namespaces under the RuntimeDefault seccomp profile, no setuid without privilege escalation), so it is turned off;
# the container is the boundary. Debian's chromium launcher reads /etc/chromium.d.
RUN apt-get update \
 && apt-get install -y --no-install-recommends chromium fonts-liberation fonts-noto-color-emoji \
 && rm -rf /var/lib/apt/lists/* \
 && echo 'export CHROMIUM_FLAGS="$CHROMIUM_FLAGS --no-sandbox"' > /etc/chromium.d/no-sandbox

# worker.sh links the engine into the skill's version-pinned cache in $HOME, which is on the workspace volume
RUN dir="/opt/impeccable/bin/${IMPECCABLE_ENGINE_VERSION}" \
 && mkdir -p "${dir}" \
 && curl -fsSLo "${dir}/impeccable" "https://github.com/pbakaus/impeccable/releases/download/engine-v${IMPECCABLE_ENGINE_VERSION}/impeccable-linux-x64" \
 && echo "${IMPECCABLE_ENGINE_SHA256}  ${dir}/impeccable" | sha256sum -c - \
 && chmod 0755 "${dir}/impeccable"
# Nobody is there to answer the telemetry question or act on an update notice
ENV IMPECCABLE_BROWSER=/usr/bin/chromium IMPECCABLE_NO_TELEMETRY=1 IMPECCABLE_NO_UPDATE_CHECK=1

COPY --from=ghcr.io/astral-sh/uv:latest /uv /uvx /usr/local/bin/

# Docker CLI with the compose and buildx plugins (static binaries). The daemon is the dind sidecar in the pod.
COPY --from=docker.io/library/docker:29.10.2-cli /usr/local/bin/docker /usr/local/bin/
COPY --from=docker.io/library/docker:29.10.2-cli /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/

RUN corepack enable pnpm \
 && npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" "@trailhq/trail-code@${TRAIL_CODE_VERSION}" \
 && npm cache clean --force

# The node image already has uid/gid 1000 ("node"). HOME is overridden to the workspace PVC at runtime.
USER 1000:1000
WORKDIR /workspace
