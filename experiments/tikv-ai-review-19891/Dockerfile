# syntax=docker/dockerfile:1.7

FROM --platform=linux/amd64 node:24.15.0-bookworm@sha256:da81deb96d49fc84c9813bc4f16dfdb1d4d7e3671b74cd54fd944428f1444afe AS system-base

ARG DEBIAN_SNAPSHOT=20260518T000000Z
ARG RUSTUP_VERSION=1.28.2
ARG RUSTUP_SHA256=20a06e644b0d9bd2fbdbfd52d42540bdde820ea7df86e92e533c073da0cdd43c
ARG RUST_TOOLCHAIN=nightly-2023-12-28
ARG RUST_STD_LOCK_SHA256=ec8984c239dbb7b3156a8039ccdcf8f92e26dcdef260dc6394c03dbb4ae02172
ARG GO_PRIMARY_VERSION=1.25.8
ARG GO_PRIMARY_SHA256=ceb5e041bbc3893846bd1614d76cb4681c91dadee579426cf21a63f2d7e03be6
ARG GO_LEGACY_VERSION=1.23.6
ARG GO_LEGACY_SHA256=9379441ea310de000f33a4dc767bd966e72ab2826270e038e78b2c53c2e7802d
ARG PROTOC_VERSION=3.15.8
ARG PROTOC_SHA256=b9ff821d2a4f9e9943dc2a13e6a76d99c7472dac46ddd3718a3a4c3b877c044a

ENV DEBIAN_FRONTEND=noninteractive \
    RUSTUP_HOME=/opt/rustup \
    CARGO_HOME=/opt/cargo \
    GOMODCACHE=/opt/gomodcache \
    GOCACHE=/opt/go-build-cache \
    GOTOOLCHAIN=local \
    RUSTUP_MAX_RETRIES=10 \
    PATH=/usr/local/go/bin:/opt/cargo/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

RUN sed -i \
      -e "s|URIs: http://deb.debian.org/debian-security|URIs: http://snapshot.debian.org/archive/debian-security/${DEBIAN_SNAPSHOT}|" \
      -e "s|URIs: http://deb.debian.org/debian|URIs: http://snapshot.debian.org/archive/debian/${DEBIAN_SNAPSHOT}|" \
      /etc/apt/sources.list.d/debian.sources \
    && printf '%s\n' \
      'Acquire::Check-Valid-Until "false";' \
      'Acquire::Retries "8";' \
      > /etc/apt/apt.conf.d/99benchmark-snapshot \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        bash-completion \
        bc \
        ca-certificates \
        clang \
        cmake \
        curl \
        dnsutils \
        fd-find \
        gdb \
        git \
        iproute2 \
        jq \
        less \
        libaio-dev \
        libcap2-bin \
        libclang-dev \
        libdw-dev \
        libelf-dev \
        liblz4-dev \
        libsnappy-dev \
        libssl-dev \
        libunwind-dev \
        libzstd-dev \
        lldb \
        lsof \
        netcat-openbsd \
        ninja-build \
        openssh-client \
        patch \
        patchelf \
        perl \
        pkg-config \
        procps \
        psmisc \
        python3 \
        python3-venv \
        ripgrep \
        rsync \
        strace \
        tini \
        tshark \
        unzip \
        xxd \
        zlib1g-dev \
    && mkdir -p /opt/benchmark-metadata \
    && cp /etc/apt/sources.list.d/debian.sources /opt/benchmark-metadata/apt-sources.sources \
    && printf '%s\n' "${DEBIAN_SNAPSHOT}" > /opt/benchmark-metadata/debian-snapshot.txt \
    && find /var/lib/apt/lists -maxdepth 1 -type f -print0 \
      | sort -z \
      | xargs -0 sha256sum \
      > /opt/benchmark-metadata/apt-indexes.sha256 \
    && rm -rf /var/lib/apt/lists/* \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd

RUN set -eux; \
    curl --retry 8 --retry-all-errors --connect-timeout 30 -fsSLo /tmp/go-primary.tar.gz "https://go.dev/dl/go${GO_PRIMARY_VERSION}.linux-amd64.tar.gz"; \
    echo "${GO_PRIMARY_SHA256}  /tmp/go-primary.tar.gz" | sha256sum -c -; \
    mkdir -p /opt/go; \
    tar -C /opt/go -xzf /tmp/go-primary.tar.gz; \
    mv /opt/go/go "/opt/go/${GO_PRIMARY_VERSION}"; \
    curl --retry 8 --retry-all-errors --connect-timeout 30 -fsSLo /tmp/go-legacy.tar.gz "https://go.dev/dl/go${GO_LEGACY_VERSION}.linux-amd64.tar.gz"; \
    echo "${GO_LEGACY_SHA256}  /tmp/go-legacy.tar.gz" | sha256sum -c -; \
    tar -C /opt/go -xzf /tmp/go-legacy.tar.gz; \
    mv /opt/go/go "/opt/go/${GO_LEGACY_VERSION}"; \
    ln -s "/opt/go/${GO_PRIMARY_VERSION}" /usr/local/go; \
    rm /tmp/go-primary.tar.gz /tmp/go-legacy.tar.gz; \
    go version; \
    "/opt/go/${GO_LEGACY_VERSION}/bin/go" version

RUN set -eux; \
    curl --retry 8 --retry-all-errors --connect-timeout 30 -fsSLo /tmp/protoc.zip \
      "https://github.com/protocolbuffers/protobuf/releases/download/v${PROTOC_VERSION}/protoc-${PROTOC_VERSION}-linux-x86_64.zip"; \
    echo "${PROTOC_SHA256}  /tmp/protoc.zip" | sha256sum -c -; \
    unzip -q /tmp/protoc.zip -d /usr/local; \
    chmod 0755 /usr/local/bin/protoc; \
    chmod -R a+rX /usr/local/include/google/protobuf; \
    rm /tmp/protoc.zip; \
    protoc --version

RUN set -eux; \
    curl --retry 8 --retry-all-errors --connect-timeout 30 -fsSLo /tmp/rustup-init \
      "https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/x86_64-unknown-linux-gnu/rustup-init"; \
    echo "${RUSTUP_SHA256}  /tmp/rustup-init" | sha256sum -c -; \
    chmod +x /tmp/rustup-init; \
    /tmp/rustup-init -y --no-modify-path --default-toolchain none --profile minimal; \
    rm /tmp/rustup-init; \
    rustup set auto-self-update disable; \
    installed=0; \
    for attempt in 1 2 3 4 5 6 7 8; do \
      if rustup toolchain install "${RUST_TOOLCHAIN}" --profile minimal \
        --component rustfmt --component clippy --component rust-src --component rust-analyzer; then \
        installed=1; break; \
      fi; \
      sleep "$((attempt * 2))"; \
    done; \
    test "${installed}" = 1; \
    rustup default "${RUST_TOOLCHAIN}"; \
    rustc --version; \
    cargo --version; \
    for tool in cargo cargo-clippy cargo-fmt clippy-driver rust-analyzer rustc rustdoc rustfmt rustup; do \
      ln -s "/opt/cargo/bin/${tool}" "/usr/local/bin/${tool}"; \
    done; \
    ln -s /usr/local/go/bin/go /usr/local/bin/go; \
    ln -s /usr/local/go/bin/gofmt /usr/local/bin/gofmt

FROM system-base AS kimi-sdk-builder
ARG KIMI_CODE_SDK_COMMIT=6b56c11697771fe596099b38bafae539820309a4
COPY docker/kimi-sdk-runtime-package.json /opt/kimi-sdk-runtime/package.json
COPY docker/kimi-sdk-runtime-package-lock.json /opt/kimi-sdk-runtime/package-lock.json
RUN corepack enable \
    && corepack prepare pnpm@10.33.0 --activate \
    && mkdir -p /src/kimi-code \
    && cd /src/kimi-code \
    && git init \
    && git remote add origin https://github.com/MoonshotAI/kimi-code.git \
    && git fetch --depth=1 origin "${KIMI_CODE_SDK_COMMIT}" \
    && git checkout --detach FETCH_HEAD \
    && test "$(git rev-parse HEAD)" = "${KIMI_CODE_SDK_COMMIT}" \
    && pnpm install --frozen-lockfile --ignore-scripts --filter @moonshot-ai/kimi-code-sdk... \
    && pnpm --filter @moonshot-ai/kimi-code-sdk run build \
    && cd /opt/kimi-sdk-runtime \
    && npm ci --omit=dev --ignore-scripts --audit=false --fund=false \
    && mkdir -p /opt/kimi-sdk \
    && cp -a /src/kimi-code/packages/node-sdk/dist /src/kimi-code/packages/node-sdk/README.md /src/kimi-code/packages/node-sdk/package.json /opt/kimi-sdk/ \
    && mv /opt/kimi-sdk-runtime/node_modules /opt/kimi-sdk/node_modules \
    && test -r /opt/kimi-sdk/dist/index.mjs \
    && printf '%s\n' "${KIMI_CODE_SDK_COMMIT}" > /opt/kimi-sdk/SOURCE_COMMIT \
    && sha256sum /src/kimi-code/pnpm-lock.yaml > /opt/kimi-sdk/PNPM_LOCK_SHA256 \
    && sha256sum /opt/kimi-sdk-runtime/package-lock.json > /opt/kimi-sdk/RUNTIME_PACKAGE_LOCK_SHA256 \
    && find /opt/kimi-sdk/dist -type f -print0 | sort -z | xargs -0 sha256sum > /opt/kimi-sdk/DIST_SHA256SUMS

FROM system-base AS maka-agent-builder
ARG MAKA_AGENT_COMMIT=6a4b4344319b35411a627e0b0b88f99f21c188f1
ARG MAKA_AGENT_PACKAGE_LOCK_SHA256=39a19e2418149a4358865448ae07670b486c8bb24dc3bfda42763148dc7e83e2
RUN set -eux; \
    mkdir -p /src/maka-agent; \
    cd /src/maka-agent; \
    git init; \
    git remote add origin https://github.com/maka-agent/maka-agent.git; \
    git fetch --depth=1 origin "${MAKA_AGENT_COMMIT}"; \
    git checkout --detach FETCH_HEAD; \
    test "$(git rev-parse HEAD)" = "${MAKA_AGENT_COMMIT}"; \
    echo "${MAKA_AGENT_PACKAGE_LOCK_SHA256}  package-lock.json" | sha256sum -c -; \
    npm ci --ignore-scripts --audit=false --fund=false; \
    npm --workspace @maka/core run build; \
    npm --workspace @maka/storage run build; \
    npm --workspace @maka/mcp run build; \
    npm --workspace @maka/runtime run build; \
    npm --workspace @maka/runtime-host run build; \
    npm --workspace @maka/computer-use run build; \
    npm --workspace @maka/headless run build; \
    npm --workspace maka-agent run build; \
    npm prune --omit=dev --ignore-scripts --audit=false --fund=false --package-lock=false; \
    npm rebuild node-pty --foreground-scripts; \
    node -e "Promise.all([import('./packages/cli/dist/run-command.js'), import('./packages/cli/dist/runtime-bootstrap.js'), import('./packages/core/dist/model-thinking.js')])"; \
    echo "${MAKA_AGENT_PACKAGE_LOCK_SHA256}  package-lock.json" | sha256sum -c -; \
    printf '%s\n' "${MAKA_AGENT_COMMIT}" > SOURCE_COMMIT; \
    sha256sum package-lock.json > PACKAGE_LOCK_SHA256; \
    find packages/core/dist packages/storage/dist packages/runtime/dist packages/cli/dist \
      -type f -print0 | sort -z | xargs -0 sha256sum > DIST_SHA256SUMS; \
    rm -rf .git apps docs; \
    find . -name tsconfig.tsbuildinfo -delete

FROM system-base AS prime-agent-builder
ARG PRIME_AGENT_COMMIT=be9e2fa0714e7cd1c6bd9bdb1b554d2cc6550387
ARG PRIME_AGENT_PACKAGE_LOCK_SHA256=b2ac9fb79434f082d4a4e84fb4671cdd7e1357c7cd0687e987fddcaff1dd9d6e
ARG PRIME_AGENT_PYTHON_LOCK_SHA256=cf0cce371573f3c33afd91e385252e2e3de925554a408563e6f14f4f63530b11
COPY docker/prime-agent-python-requirements.txt /opt/prime-agent-python-requirements.txt
RUN set -eux; \
    echo "${PRIME_AGENT_PYTHON_LOCK_SHA256}  /opt/prime-agent-python-requirements.txt" | sha256sum -c -; \
    mkdir -p /src/prime-agent; \
    cd /src/prime-agent; \
    git init; \
    git remote add origin https://github.com/PrimeIntellect-ai/prime-agent.git; \
    git fetch --depth=1 origin "${PRIME_AGENT_COMMIT}"; \
    git checkout --detach FETCH_HEAD; \
    test "$(git rev-parse HEAD)" = "${PRIME_AGENT_COMMIT}"; \
    echo "${PRIME_AGENT_PACKAGE_LOCK_SHA256}  package-lock.json" | sha256sum -c -; \
    npm ci --ignore-scripts --audit=false --fund=false; \
    npm --workspace @earendil-works/pi-tui run build; \
    npm --workspace @earendil-works/pi-ai exec -- tsgo -p tsconfig.build.json; \
    npm --workspace @earendil-works/pi-agent-core run build; \
    npm --workspace @earendil-works/pi-coding-agent run build; \
    npm prune --omit=dev --ignore-scripts --audit=false --fund=false --package-lock=false; \
    npm rebuild zeromq --foreground-scripts; \
    node packages/coding-agent/dist/bundle/cli.js --version; \
    echo "${PRIME_AGENT_PACKAGE_LOCK_SHA256}  package-lock.json" | sha256sum -c -; \
    python3 -m venv /opt/prime-kernel; \
    /opt/prime-kernel/bin/pip install --require-hashes -r /opt/prime-agent-python-requirements.txt; \
    /opt/prime-kernel/bin/pip install --no-deps --no-build-isolation ./prime-agent-runtime; \
    for skill in agent-message agent-observe attach-image compact edit goal refine rlm-heartbeat; do \
      /opt/prime-kernel/bin/pip install --no-deps --no-build-isolation "./packages/coding-agent/skills/${skill}"; \
    done; \
    PRIME_AGENT_KERNEL_PYTHON=/opt/prime-kernel/bin/python \
      node packages/coding-agent/dist/bundle/cli.js --version; \
    /opt/prime-kernel/bin/python -c "import ipykernel, rlm, agent_message, agent_observe, attach_image, compact, edit, goal, refine, rlm_heartbeat"; \
    printf '%s\n' "${PRIME_AGENT_COMMIT}" > SOURCE_COMMIT; \
    sha256sum package-lock.json > PACKAGE_LOCK_SHA256; \
    sha256sum /opt/prime-agent-python-requirements.txt > PYTHON_LOCK_SHA256; \
    /opt/prime-kernel/bin/pip freeze --all > PYTHON_FREEZE; \
    find packages/coding-agent/dist -type f -print0 | sort -z | xargs -0 sha256sum > DIST_SHA256SUMS; \
    rm -rf .git apps docs; \
    find . -name tsconfig.tsbuildinfo -delete

FROM system-base AS omp-runtime-builder
ARG BUN_VERSION=1.3.14
ARG BUN_LINUX_X64_SHA256=951ee2aee855f08595aeec6225226a298d3fea83a3dcd6465c09cbccdf7e848f
ARG OMP_VERSION=17.2.12
ARG OMP_SOURCE_COMMIT=45e12e5bb758198a920c6070e7e64cb33b21beac
COPY docker/omp-runtime/package.json docker/omp-runtime/package-lock.json /opt/omp-runtime/
RUN set -eux; \
    curl --retry 8 --retry-all-errors --connect-timeout 30 -fsSLo /tmp/bun.zip \
      "https://github.com/oven-sh/bun/releases/download/bun-v${BUN_VERSION}/bun-linux-x64.zip"; \
    echo "${BUN_LINUX_X64_SHA256}  /tmp/bun.zip" | sha256sum -c -; \
    unzip -q /tmp/bun.zip -d /tmp/bun; \
    install -m 0755 /tmp/bun/bun-linux-x64/bun /opt/omp-runtime/bun; \
    rm -rf /tmp/bun /tmp/bun.zip; \
    cd /opt/omp-runtime; \
    npm ci --omit=dev --omit=optional --ignore-scripts --audit=false --fund=false; \
    test "$(./bun node_modules/@oh-my-pi/pi-coding-agent/dist/cli.js --version)" = "omp/${OMP_VERSION}"; \
    test -r node_modules/@oh-my-pi/pi-natives-linux-x64/pi_natives.linux-x64-baseline.node; \
    test -r node_modules/@oh-my-pi/pi-natives-linux-x64/pi_natives.linux-x64-modern.node; \
    printf '%s\n' "${OMP_SOURCE_COMMIT}" > SOURCE_COMMIT; \
    sha256sum package-lock.json > PACKAGE_LOCK_SHA256; \
    find node_modules/@oh-my-pi -type f -print0 | sort -z | xargs -0 sha256sum > DIST_SHA256SUMS

FROM system-base AS grok-build-runtime
ARG GROK_BUILD_VERSION=1.0.3
ARG GROK_BUILD_BUILD_ID=1a29d5bc12
ARG GROK_BUILD_LINUX_X86_64_SHA256=2a7d46dea3fbed067e4072258b835d401e017d6848dc996279f0fb3d668a0961
RUN set -eux; \
    mkdir -p /opt/grok-build; \
    curl --retry 8 --retry-all-errors --connect-timeout 30 -fsSLo /opt/grok-build/grok \
      "https://x.ai/cli/grok-${GROK_BUILD_VERSION}-linux-x86_64"; \
    echo "${GROK_BUILD_LINUX_X86_64_SHA256}  /opt/grok-build/grok" | sha256sum -c -; \
    chmod 0755 /opt/grok-build/grok; \
    test "$(/opt/grok-build/grok --version)" = "grok ${GROK_BUILD_VERSION} (${GROK_BUILD_BUILD_ID})"; \
    printf '%s\n' "${GROK_BUILD_VERSION}" > /opt/grok-build/VERSION; \
    printf '%s\n' "${GROK_BUILD_BUILD_ID}" > /opt/grok-build/BUILD_ID; \
    sha256sum /opt/grok-build/grok > /opt/grok-build/BINARY_SHA256

FROM system-base AS benchmark-base

COPY docker/.npmrc docker/package.json docker/package-lock.json /opt/agent-runtime/
RUN cd /opt/agent-runtime \
    && npm ci --omit=dev --ignore-scripts \
    && /opt/agent-runtime/node_modules/.bin/pi --version \
    && /opt/agent-runtime/node_modules/.bin/codex --version \
    && /opt/agent-runtime/node_modules/.bin/kimi --version \
    && ln -s /opt/agent-runtime/node_modules/.bin/pi /usr/local/bin/pi \
    && ln -s /opt/agent-runtime/node_modules/.bin/codex /usr/local/bin/codex \
    && ln -s /opt/agent-runtime/node_modules/.bin/kimi /usr/local/bin/kimi

COPY docker/record-system-metadata.sh /usr/local/libexec/record-system-metadata.sh

ENV PATH=/opt/agent-runtime/node_modules/.bin:/usr/local/bin:/usr/local/go/bin:/opt/cargo/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin \
    PI_OFFLINE=1 \
    PI_TELEMETRY=0 \
    PI_SKIP_VERSION_CHECK=1 \
    CARGO_NET_OFFLINE=true \
    GOPROXY=off \
    GOSUMDB=off \
    npm_config_offline=true \
    GIT_TERMINAL_PROMPT=0

RUN sh /usr/local/libexec/record-system-metadata.sh \
    && chmod -R a+rX /opt/benchmark-metadata \
    && mkdir -p /opt/gomodcache /opt/go-build-cache /workspace \
    && chown -R node:node /opt/cargo /opt/rustup /opt/gomodcache /opt/go-build-cache /workspace

FROM benchmark-base AS commit-corpus
USER root
COPY scripts/corpus/materialize.py /opt/corpus/materialize.py
COPY cases/commit-review.corpus.json /opt/corpus/manifest.json
RUN CARGO_NET_OFFLINE=false GOPROXY=https://proxy.golang.org,direct npm_config_offline=false \
    python3 /opt/corpus/materialize.py \
      --manifest /opt/corpus/manifest.json \
      --workspace /workspace \
      --jobs 4 \
    && chown -R node:node /workspace

FROM benchmark-base AS range-corpus
USER root
COPY scripts/corpus/materialize.py /opt/corpus/materialize.py
COPY cases/range-review.corpus.json /opt/corpus/manifest.json
RUN CARGO_NET_OFFLINE=false GOPROXY=https://proxy.golang.org,direct npm_config_offline=false \
    python3 /opt/corpus/materialize.py \
      --manifest /opt/corpus/manifest.json \
      --workspace /workspace \
      --jobs 4 \
    && chown -R node:node /workspace

FROM commit-corpus AS commit-offline-dependencies
RUN mkdir -p /opt/cargo-vendor && chown node:node /opt/cargo-vendor
USER node
COPY --chown=node:node scripts/corpus/prepare-offline-dependencies.py /opt/corpus/prepare-offline-dependencies.py
COPY --chown=node:node docker/cargo-dispatch.sh /opt/corpus/cargo-dispatch.sh
COPY --chown=node:node docker/rust-std-Cargo.lock /opt/corpus/rust-std-Cargo.lock
RUN --mount=type=cache,id=tikv-19891-commit-cargo-download,target=/var/cache/cargo-download,uid=1000,gid=1000 \
    --mount=type=cache,id=tikv-19891-commit-go-download,target=/var/cache/go-download,uid=1000,gid=1000 \
    CARGO_NET_OFFLINE=false GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org \
    sh -c 'echo "$RUST_STD_LOCK_SHA256  /opt/corpus/rust-std-Cargo.lock" | sha256sum -c -' \
    && python3 /opt/corpus/prepare-offline-dependencies.py \
      --manifest /opt/corpus/manifest.json \
      --workspace /workspace \
      --cargo-vendor /opt/cargo-vendor \
      --cargo-config /opt/cargo/config.toml \
      --rust-std-lock /opt/corpus/rust-std-Cargo.lock \
      --cargo-download-home /var/cache/cargo-download \
      --go-download-cache /var/cache/go-download \
      --go-module-cache /opt/gomodcache
USER root
RUN rm /usr/local/bin/cargo \
    && install -m 0755 /opt/corpus/cargo-dispatch.sh /usr/local/bin/cargo \
    && rm -rf /opt/corpus

FROM range-corpus AS range-offline-dependencies
RUN mkdir -p /opt/cargo-vendor && chown node:node /opt/cargo-vendor
USER node
COPY --chown=node:node scripts/corpus/prepare-offline-dependencies.py /opt/corpus/prepare-offline-dependencies.py
COPY --chown=node:node docker/cargo-dispatch.sh /opt/corpus/cargo-dispatch.sh
COPY --chown=node:node docker/rust-std-Cargo.lock /opt/corpus/rust-std-Cargo.lock
RUN --mount=type=cache,id=tikv-19891-range-cargo-download,target=/var/cache/cargo-download,uid=1000,gid=1000 \
    --mount=type=cache,id=tikv-19891-range-go-download,target=/var/cache/go-download,uid=1000,gid=1000 \
    CARGO_NET_OFFLINE=false GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org \
    sh -c 'echo "$RUST_STD_LOCK_SHA256  /opt/corpus/rust-std-Cargo.lock" | sha256sum -c -' \
    && python3 /opt/corpus/prepare-offline-dependencies.py \
      --manifest /opt/corpus/manifest.json \
      --workspace /workspace \
      --cargo-vendor /opt/cargo-vendor \
      --cargo-config /opt/cargo/config.toml \
      --rust-std-lock /opt/corpus/rust-std-Cargo.lock \
      --cargo-download-home /var/cache/cargo-download \
      --go-download-cache /var/cache/go-download \
      --go-module-cache /opt/gomodcache
USER root
RUN rm /usr/local/bin/cargo \
    && install -m 0755 /opt/corpus/cargo-dispatch.sh /usr/local/bin/cargo \
    && rm -rf /opt/corpus

FROM commit-offline-dependencies AS commit-prewarm
ENV CXXFLAGS="-Wno-maybe-uninitialized -Wno-uninitialized"
USER node
WORKDIR /workspace/tikv
RUN make build
RUN COMMAND="./scripts/test --no-run" make run
RUN cd /workspace/client-go && go test -mod=readonly -run '^$' ./...
RUN git reflog expire --expire=now --expire-unreachable=now --all \
    && git worktree prune --expire=now \
    && test "$(git rev-parse HEAD)" = 5a4166e29d2fae21cefe645d2bd7dcf1226c9d41 \
    && test -z "$(git status --porcelain=v1)"
USER root
RUN printf '%s\n' \
      'CXXFLAGS=-Wno-maybe-uninitialized -Wno-uninitialized' \
      'make build' \
      'COMMAND="./scripts/test --no-run" make run' \
      "(cd /workspace/client-go && go test -mod=readonly -run '^$' ./...)" \
      > /opt/benchmark-metadata/prewarm-commands.txt

FROM range-offline-dependencies AS range-prewarm
ENV CXXFLAGS="-Wno-maybe-uninitialized -Wno-uninitialized"
USER node
WORKDIR /workspace/tikv
RUN git checkout --quiet v8.5.2 && make build
RUN COMMAND="./scripts/test --no-run" make run
RUN git checkout --quiet v8.5.6 && make build
RUN COMMAND="./scripts/test --no-run" make run
RUN cd /workspace/client-go && go test -mod=readonly -run '^$' ./...
RUN git reflog expire --expire=now --expire-unreachable=now --all \
    && git worktree prune --expire=now \
    && test "$(git rev-parse HEAD)" = 74a92daaed2c91b11c6253593e471cd725a7b3d4 \
    && test -z "$(git status --porcelain=v1)"
USER root
RUN printf '%s\n' \
      'CXXFLAGS=-Wno-maybe-uninitialized -Wno-uninitialized' \
      'git checkout v8.5.2 && make build' \
      'COMMAND="./scripts/test --no-run" make run' \
      'git checkout v8.5.6 && make build' \
      'COMMAND="./scripts/test --no-run" make run' \
      "(cd /workspace/client-go && go test -mod=readonly -run '^$' ./...)" \
      > /opt/benchmark-metadata/prewarm-commands.txt

FROM commit-prewarm AS commit-review
COPY --from=kimi-sdk-builder /opt/kimi-sdk /opt/kimi-sdk
COPY --from=maka-agent-builder /src/maka-agent /opt/maka-agent
COPY --from=prime-agent-builder /src/prime-agent /opt/prime-agent
COPY --from=prime-agent-builder /opt/prime-kernel /opt/prime-kernel
COPY --from=omp-runtime-builder /opt/omp-runtime /opt/omp-runtime
COPY --from=grok-build-runtime /opt/grok-build /opt/grok-build
COPY src/worker /opt/benchmark-worker
RUN chmod -R a+rX /opt/kimi-sdk /opt/maka-agent /opt/prime-agent /opt/prime-kernel /opt/omp-runtime /opt/grok-build /opt/benchmark-worker \
    && ln -s /opt/omp-runtime/bun /usr/local/bin/bun \
    && ln -s /opt/omp-runtime/node_modules/.bin/omp /usr/local/bin/omp \
    && ln -s /opt/grok-build/grok /usr/local/bin/grok \
    && cp /opt/kimi-sdk/SOURCE_COMMIT /opt/benchmark-metadata/kimi-sdk-source-commit.txt \
    && cp /opt/kimi-sdk/PNPM_LOCK_SHA256 /opt/benchmark-metadata/kimi-sdk-pnpm-lock.sha256 \
    && cp /opt/kimi-sdk/RUNTIME_PACKAGE_LOCK_SHA256 /opt/benchmark-metadata/kimi-sdk-runtime-package-lock.sha256 \
    && cp /opt/maka-agent/SOURCE_COMMIT /opt/benchmark-metadata/maka-agent-source-commit.txt \
    && cp /opt/maka-agent/PACKAGE_LOCK_SHA256 /opt/benchmark-metadata/maka-agent-package-lock.sha256 \
    && cp /opt/maka-agent/DIST_SHA256SUMS /opt/benchmark-metadata/maka-agent-dist.sha256 \
    && cp /opt/prime-agent/SOURCE_COMMIT /opt/benchmark-metadata/prime-agent-source-commit.txt \
    && cp /opt/prime-agent/PACKAGE_LOCK_SHA256 /opt/benchmark-metadata/prime-agent-package-lock.sha256 \
    && cp /opt/prime-agent/DIST_SHA256SUMS /opt/benchmark-metadata/prime-agent-dist.sha256 \
    && cp /opt/prime-agent/PYTHON_LOCK_SHA256 /opt/benchmark-metadata/prime-agent-python-lock.sha256 \
    && cp /opt/prime-agent/PYTHON_FREEZE /opt/benchmark-metadata/prime-agent-python-freeze.txt \
    && cp /opt/omp-runtime/SOURCE_COMMIT /opt/benchmark-metadata/omp-source-commit.txt \
    && cp /opt/omp-runtime/PACKAGE_LOCK_SHA256 /opt/benchmark-metadata/omp-package-lock.sha256 \
    && cp /opt/omp-runtime/DIST_SHA256SUMS /opt/benchmark-metadata/omp-dist.sha256 \
    && cp /opt/grok-build/VERSION /opt/benchmark-metadata/grok-build-version.txt \
    && cp /opt/grok-build/BUILD_ID /opt/benchmark-metadata/grok-build-build-id.txt \
    && cp /opt/grok-build/BINARY_SHA256 /opt/benchmark-metadata/grok-build-binary.sha256 \
    && printf 'kimi-sdk\t0.15.0\nmaka-agent\t0.1.0\nprime-agent\t0.7.0\nomp\t17.2.12\nbun\t1.3.14\ngrok-build\t1.0.3\nprime-kernel-python\t' >> /opt/benchmark-metadata/tool-versions.tsv \
    && /opt/prime-kernel/bin/python --version 2>&1 | cut -d' ' -f2 >> /opt/benchmark-metadata/tool-versions.tsv
USER node
WORKDIR /workspace/tikv
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["bash"]

FROM range-prewarm AS range-review
COPY --from=kimi-sdk-builder /opt/kimi-sdk /opt/kimi-sdk
COPY --from=maka-agent-builder /src/maka-agent /opt/maka-agent
COPY --from=prime-agent-builder /src/prime-agent /opt/prime-agent
COPY --from=prime-agent-builder /opt/prime-kernel /opt/prime-kernel
COPY --from=omp-runtime-builder /opt/omp-runtime /opt/omp-runtime
COPY --from=grok-build-runtime /opt/grok-build /opt/grok-build
COPY src/worker /opt/benchmark-worker
RUN chmod -R a+rX /opt/kimi-sdk /opt/maka-agent /opt/prime-agent /opt/prime-kernel /opt/omp-runtime /opt/grok-build /opt/benchmark-worker \
    && ln -s /opt/omp-runtime/bun /usr/local/bin/bun \
    && ln -s /opt/omp-runtime/node_modules/.bin/omp /usr/local/bin/omp \
    && ln -s /opt/grok-build/grok /usr/local/bin/grok \
    && cp /opt/kimi-sdk/SOURCE_COMMIT /opt/benchmark-metadata/kimi-sdk-source-commit.txt \
    && cp /opt/kimi-sdk/PNPM_LOCK_SHA256 /opt/benchmark-metadata/kimi-sdk-pnpm-lock.sha256 \
    && cp /opt/kimi-sdk/RUNTIME_PACKAGE_LOCK_SHA256 /opt/benchmark-metadata/kimi-sdk-runtime-package-lock.sha256 \
    && cp /opt/maka-agent/SOURCE_COMMIT /opt/benchmark-metadata/maka-agent-source-commit.txt \
    && cp /opt/maka-agent/PACKAGE_LOCK_SHA256 /opt/benchmark-metadata/maka-agent-package-lock.sha256 \
    && cp /opt/maka-agent/DIST_SHA256SUMS /opt/benchmark-metadata/maka-agent-dist.sha256 \
    && cp /opt/prime-agent/SOURCE_COMMIT /opt/benchmark-metadata/prime-agent-source-commit.txt \
    && cp /opt/prime-agent/PACKAGE_LOCK_SHA256 /opt/benchmark-metadata/prime-agent-package-lock.sha256 \
    && cp /opt/prime-agent/DIST_SHA256SUMS /opt/benchmark-metadata/prime-agent-dist.sha256 \
    && cp /opt/prime-agent/PYTHON_LOCK_SHA256 /opt/benchmark-metadata/prime-agent-python-lock.sha256 \
    && cp /opt/prime-agent/PYTHON_FREEZE /opt/benchmark-metadata/prime-agent-python-freeze.txt \
    && cp /opt/omp-runtime/SOURCE_COMMIT /opt/benchmark-metadata/omp-source-commit.txt \
    && cp /opt/omp-runtime/PACKAGE_LOCK_SHA256 /opt/benchmark-metadata/omp-package-lock.sha256 \
    && cp /opt/omp-runtime/DIST_SHA256SUMS /opt/benchmark-metadata/omp-dist.sha256 \
    && cp /opt/grok-build/VERSION /opt/benchmark-metadata/grok-build-version.txt \
    && cp /opt/grok-build/BUILD_ID /opt/benchmark-metadata/grok-build-build-id.txt \
    && cp /opt/grok-build/BINARY_SHA256 /opt/benchmark-metadata/grok-build-binary.sha256 \
    && printf 'kimi-sdk\t0.15.0\nmaka-agent\t0.1.0\nprime-agent\t0.7.0\nomp\t17.2.12\nbun\t1.3.14\ngrok-build\t1.0.3\nprime-kernel-python\t' >> /opt/benchmark-metadata/tool-versions.tsv \
    && /opt/prime-kernel/bin/python --version 2>&1 | cut -d' ' -f2 >> /opt/benchmark-metadata/tool-versions.tsv
USER node
WORKDIR /workspace/tikv
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["bash"]
