# syntax=docker/dockerfile:1.7

# dsh 0.2.3 requires Node ^24.22.3 || >=26.13.1. Pin the exact known-good
# build: the require-builtin addon probes V8 internals, so a floating Node
# patch can break startup without any dsh change.
ARG NODE_IMAGE=node:24.22.3-bookworm-slim
FROM ${NODE_IMAGE}

ARG DSH_VERSION=0.2.3-alpha.3
ARG PNPM_VERSION=11.7.0

# Keep a full Python toolchain (interpreter, pip, venv, and a `python`/`pip`
# alias) in the runtime image so agents can run Python inside the
# /workspace tree. Python is always installed during the build
# because node-gyp needs it to compile the native dsh modules; this flag
# controls whether it stays in the final image. Set to 0 to strip it back out.
ARG DSH_WITH_PYTHON=1

ENV DSH_HOME=/home/node/.dsh \
    DSH_WEB_PORT=3080 \
    PNPM_HOME=/home/node/.dsh/pnpm \
    NPM_CONFIG_CACHE=/home/node/.dsh/cache/npm \
    XDG_CACHE_HOME=/home/node/.dsh/cache \
    XDG_CONFIG_HOME=/home/node/.dsh/config \
    PATH=/home/node/.dsh/pnpm:${PATH}

# Load the prebuilt addon in place. Copying it to a /tmp cache adds a runtime
# dependency on an exec-capable /tmp and is unnecessary here.
ENV NARB_DISABLE_NATIVE_CACHE=1

# Python is needed below only so node-gyp can compile the native dsh modules.
# After the npm install we always remove the build-only compiler (g++, make)
# and, when DSH_WITH_PYTHON=0, strip Python back out of the image too. With
# the default DSH_WITH_PYTHON=1 the full toolchain (python3, pip, venv, plus
# the `python`/`pip` aliases) stays available for the agent workspaces.
RUN set -eux; \
    export DEBIAN_FRONTEND=noninteractive; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      bash \
      ca-certificates \
      curl \
      git \
      jq \
      g++ \
      make \
      openssh-client \
      procps \
      python3 \
      python3-pip \
      python3-venv \
      ripgrep \
      tini; \
    npm install --global --no-audit --no-fund \
      --allow-scripts=@deepseek-ai/dsh-subprocess-local,koffi,node-pty,@google/genai,protobufjs \
      "pnpm@${PNPM_VERSION}" \
      "@deepseek-ai/dsh@${DSH_VERSION}"; \
    node -e " \
      const addon = require('/usr/local/lib/node_modules/@deepseek-ai/dsh/node_modules/node-addon-require-builtin'); \
      addon.requireBuiltin('internal/modules/esm/loader'); \
      console.log('verified the native require-builtin addon'); \
    "; \
    npm cache clean --force; \
    apt-get purge -y --auto-remove g++ make; \
    if [ "${DSH_WITH_PYTHON}" != "1" ]; then \
      apt-get purge -y --auto-remove python3 python3-pip python3-venv; \
    else \
      [ -e /usr/bin/python ] || ln -s /usr/bin/python3 /usr/bin/python; \
      [ -e /usr/bin/pip ] || ln -s /usr/bin/pip3 /usr/bin/pip; \
    fi; \
    rm -rf /var/lib/apt/lists/*

# Keep identity-only arguments below the expensive dependency layer so a host
# UID/GID change does not reinstall dsh and its native dependencies.
ARG DSH_UID=1000
ARG DSH_GID=1000

RUN set -eux; \
    test "${DSH_UID}" -gt 0; \
    test "${DSH_GID}" -gt 0; \
    if [ "$(id -g node)" != "${DSH_GID}" ]; then \
      existing_group="$(getent group "${DSH_GID}" | cut -d: -f1 || true)"; \
      if [ -z "${existing_group}" ]; then groupmod --gid "${DSH_GID}" node; fi; \
      usermod --gid "${DSH_GID}" node; \
    fi; \
    if [ "$(id -u node)" != "${DSH_UID}" ]; then \
      existing_user="$(getent passwd "${DSH_UID}" | cut -d: -f1 || true)"; \
      test -z "${existing_user}"; \
      usermod --uid "${DSH_UID}" node; \
    fi; \
    mkdir -p \
      /home/node/.dsh/cache/npm \
      /home/node/.dsh/config \
      /home/node/.dsh/pnpm \
      /workspace; \
    chown -R "${DSH_UID}:${DSH_GID}" /home/node /workspace

COPY --chmod=0755 docker/entrypoint.sh /usr/local/bin/dsh-entrypoint
COPY --chmod=0755 docker/healthcheck.sh /usr/local/bin/dsh-healthcheck

USER ${DSH_UID}:${DSH_GID}
WORKDIR /workspace

EXPOSE 3080

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD ["dsh-healthcheck"]

ARG IMAGE_VERSION=0.2.3-alpha.3-r1

LABEL org.opencontainers.image.title="dsh-docker" \
      org.opencontainers.image.description="Minimal, secure-by-default Docker deployment for DeepSeek Harness" \
      org.opencontainers.image.source="https://github.com/Sovea/dsh-docker" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.version="${IMAGE_VERSION}"

ENTRYPOINT ["tini", "--", "dsh-entrypoint"]
CMD ["web"]
