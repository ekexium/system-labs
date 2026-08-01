#!/bin/sh
set -eu

real_cargo=/opt/cargo/bin/cargo
probe=$PWD
previous=
for argument in "$@"; do
    if [ "$previous" = "--manifest-path" ]; then
        probe=$(dirname "$argument")
        break
    fi
    case "$argument" in
        --manifest-path=*) probe=$(dirname "${argument#--manifest-path=}"); break ;;
    esac
    previous=$argument
done

if top=$(git -C "$probe" rev-parse --show-toplevel 2>/dev/null) && [ -f "$top/Cargo.lock" ]; then
    common=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
    if [ "$top" = /workspace/tikv ] || [ "$common" = /workspace/tikv/.git ]; then
        lock_digest=$(sha256sum "$top/Cargo.lock" | cut -d' ' -f1)
        cargo_home="/opt/cargo/vendor-homes/$lock_digest"
        if [ ! -f "$cargo_home/config.toml" ]; then
            echo "cargo: no offline vendor set exists for TiKV Cargo.lock sha256:$lock_digest" >&2
            exit 2
        fi
        CARGO_HOME=$cargo_home exec "$real_cargo" "$@"
    fi
fi

exec "$real_cargo" "$@"
