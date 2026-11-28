# syntax=docker/dockerfile:1

FROM node:24-bookworm-slim AS node

FROM ubuntu:24.04

ARG OPENCODE_VERSION
ARG TARGETARCH
ARG USER_UID=1000
ARG USER_GID=1000

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8

SHELL ["/bin/bash", "-c"]

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      bash \
      ca-certificates \
      curl \
      wget \
      git \
      openssh-client \
      ripgrep \
      jq \
      less \
      nano \
      vim-tiny \
      unzip \
      xz-utils \
      tar \
      procps \
      libstdc++6 \
      build-essential \
      python3 \
      python3-pip \
      python3-venv \
      python3-dev \
 && rm -rf /var/lib/apt/lists/*

# Node 24 from the official image, so the container has a current Node/npm.
COPY --from=node /usr/local/bin/ /usr/local/bin/
COPY --from=node /usr/local/lib/node_modules/ /usr/local/lib/node_modules/
COPY --from=node /usr/local/include/ /usr/local/include/
COPY --from=node /opt/ /opt/

# Install the standalone OpenCode binary for the target architecture.
RUN set -eux; \
    : "${OPENCODE_VERSION:?OPENCODE_VERSION build arg is required; use ./build.sh}"; \
    arch="${TARGETARCH:-$(dpkg --print-architecture)}"; \
    case "$arch" in \
      amd64) oc_arch="x64" ;; \
      arm64) oc_arch="arm64" ;; \
      *) echo "Unsupported architecture: $arch" >&2; exit 1 ;; \
    esac; \
    url="https://registry.npmjs.org/@opencode/cli-linux-${oc_arch}/-/cli-linux-${oc_arch}-${OPENCODE_VERSION}.tgz"; \
    curl -fsSL "$url" -o /tmp/opencode.tgz; \
    mkdir -p /tmp/opencode-pkg; \
    tar -xzf /tmp/opencode.tgz -C /tmp/opencode-pkg; \
    install -m 0755 /tmp/opencode-pkg/package/bin/opencode /usr/local/bin/opencode; \
    rm -rf /tmp/opencode.tgz /tmp/opencode-pkg; \
    opencode --version

# Ubuntu ships an "ubuntu" user/group at UID/GID 1000, so reuse or rename it
# instead of assuming the IDs are free.
RUN set -eux; \
    if [ "${USER_UID}" = "0" ] || [ "${USER_GID}" = "0" ]; then \
      echo "USER_UID and USER_GID must not be 0" >&2; exit 1; \
    fi; \
    if getent group "${USER_GID}" >/dev/null; then \
      group_name="$(getent group "${USER_GID}" | cut -d: -f1)"; \
      if [ "$group_name" != "opencode" ]; then \
        groupmod --new-name opencode "$group_name"; \
      fi; \
    else \
      groupadd --gid "${USER_GID}" opencode; \
    fi; \
    if getent passwd "${USER_UID}" >/dev/null; then \
      user_name="$(getent passwd "${USER_UID}" | cut -d: -f1)"; \
      if [ "$user_name" != "opencode" ]; then \
        usermod --login opencode --home /home/opencode --move-home "$user_name"; \
      else \
        usermod --home /home/opencode --move-home opencode; \
      fi; \
    else \
      useradd --uid "${USER_UID}" --gid "${USER_GID}" --create-home --shell /bin/bash opencode; \
    fi; \
    usermod --gid "${USER_GID}" --shell /bin/bash opencode; \
    mkdir -p /home/opencode/.config/opencode \
             /home/opencode/.local/share/opencode \
             /home/opencode/.local/state/opencode \
             /home/opencode/.cache/opencode \
             /workspace; \
    chown -R opencode:opencode /home/opencode /workspace; \
    chmod 0777 /home/opencode

ENV HOME=/home/opencode

COPY entrypoint.sh /usr/local/bin/opencode-entrypoint
RUN chmod 0755 /usr/local/bin/opencode-entrypoint

RUN cat >> /home/opencode/.bashrc <<'EOF'

# OpenCode container shell
export PS1='\[\e[1;32m\]opencode@ubuntu\[\e[0m\]:\[\e[1;34m\]\w\[\e[0m\]\$ '
if [[ $- == *i* ]]; then
  echo "OpenCode Ubuntu container - type 'opencode' to start."
fi
EOF

WORKDIR /workspace

USER opencode

ENTRYPOINT ["/usr/local/bin/opencode-entrypoint"]
CMD ["/bin/bash", "-l"]
