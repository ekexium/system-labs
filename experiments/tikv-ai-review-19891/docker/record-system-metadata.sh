#!/bin/sh
set -eu

output=/opt/benchmark-metadata
mkdir -p "$output"

dpkg-query -W -f='${binary:Package}\t${Version}\n' | LC_ALL=C sort > "$output/dpkg-packages.tsv"
{
  printf 'node\t%s\n' "$(node --version)"
  printf 'npm\t%s\n' "$(npm --version)"
  printf 'pi\t%s\n' "$(pi --version)"
  printf 'codex\t%s\n' "$(codex --version)"
  printf 'kimi\t%s\n' "$(kimi --version)"
  printf 'rustc\t%s\n' "$(rustc --version)"
  printf 'cargo\t%s\n' "$(cargo --version)"
  printf 'go-primary\t%s\n' "$(go version)"
  printf 'go-legacy\t%s\n' "$(/opt/go/1.23.6/bin/go version)"
  printf 'protoc\t%s\n' "$(protoc --version)"
  printf 'git\t%s\n' "$(git --version)"
  printf 'cmake\t%s\n' "$(cmake --version | head -n 1)"
  printf 'clang\t%s\n' "$(clang --version | head -n 1)"
} > "$output/tool-versions.tsv"

sha256sum \
  /usr/local/bin/protoc \
  /usr/local/go/bin/go \
  /opt/go/1.23.6/bin/go \
  /opt/cargo/bin/rustup \
  /opt/agent-runtime/package-lock.json \
  > "$output/installed-inputs.sha256"
