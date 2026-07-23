#!/usr/bin/env python3
"""Typecheck all executable Quint entry points."""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
QUINT = ROOT / "node_modules" / ".bin" / "quint"
TARGETS = (
    "quint/core.qnt",
    "quint/foundationTests.qnt",
    "quint/mvccTests.qnt",
    "quint/coordinatorTests.qnt",
    "quint/workloadTests.qnt",
    "quint/profiles/smoke.qnt",
    "quint/profiles/generated.qnt",
    "quint/profiles/checkGenerated.qnt",
    "quint/profiles/checkCommit.qnt",
    "quint/profiles/checkRead.qnt",
    "quint/profiles/checkPessimistic.qnt",
    "quint/profiles/checkFaults.qnt",
    "quint/profiles/checkSemanticRepairs.qnt",
    "quint/profiles/checkRecovery.qnt",
    "quint/profiles/checkPipelined.qnt",
    "quint/profiles/checkLifetime.qnt",
    "quint/profiles/formalSupport.qnt",
    "quint/profiles/formalGenerated.qnt",
    "quint/profiles/formalPrewrite.qnt",
    "quint/profiles/formalCommit.qnt",
    "quint/profiles/formalRead.qnt",
    "quint/profiles/formalPessimistic.qnt",
    "quint/profiles/formalFaults.qnt",
    "quint/profiles/formalStatus.qnt",
    "quint/profiles/formalRecovery.qnt",
    "quint/profiles/formalPipelined.qnt",
    "quint/profiles/formalLifetime.qnt",
)


def main() -> int:
    if not QUINT.is_file():
        print("local Quint executable is missing; run npm install", file=sys.stderr)
        return 1
    try:
        for target in TARGETS:
            print(f"typechecking {target}", flush=True)
            subprocess.run(
                (str(QUINT), "typecheck", target),
                cwd=ROOT,
                check=True,
            )
    except (OSError, subprocess.CalledProcessError) as error:
        print(f"model typecheck failed: {error}", file=sys.stderr)
        return 1
    print(f"typechecked {len(TARGETS)} Quint entry point(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
