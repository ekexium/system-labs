#!/usr/bin/env python3
"""Exercise every bounded Quint profile and require its reachability witnesses."""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
QUINT = ROOT / "node_modules" / ".bin" / "quint"


@dataclass(frozen=True)
class Simulation:
    name: str
    steps: int
    samples: int
    seed: str
    witnesses: tuple[str, ...]
    file_stem: str | None = None
    module_name: str | None = None

    @property
    def path(self) -> Path:
        stem = self.file_stem if self.file_stem is not None else f"check{self.name}"
        return ROOT / "quint" / "profiles" / f"{stem}.qnt"

    @property
    def module(self) -> str:
        return self.module_name if self.module_name is not None else f"check{self.name}"


SIMULATIONS = (
    Simulation("Core", 2, 1, "0xc0ae", (), "smoke", "smoke"),
    Simulation(
        "Generated",
        3,
        200,
        "0xc0de",
        (
            "normalModeReached",
            "onePhaseModeReached",
            "asyncModeReached",
            "rollbackReached",
            "putMutationReached",
            "deleteMutationReached",
            "lockMutationReached",
            "insertMutationReached",
            "checkNotExistsMutationReached",
        ),
    ),
    Simulation(
        "Commit",
        12,
        400,
        "0xc01117",
        (
            "committedReached",
            "onePhaseCommitReached",
            "asyncCommitReached",
            "onePhaseUncertaintyReached",
            "onePhaseFallbackReached",
            "asyncFallbackReached",
            "commitTsExpiredRetryReached",
            "asyncBackgroundCommitReached",
            "asyncBackgroundSecondaryReached",
            "normalCommitReached",
            "normalBackgroundSecondaryReached",
            "committedPutMutationReached",
            "committedDeleteMutationReached",
            "committedLockMutationReached",
            "committedInsertMutationReached",
            "committedCheckNotExistsMutationReached",
        ),
    ),
    Simulation(
        "Read",
        5,
        400,
        "0x5ead",
        (
            "pointReadReached",
            "batchReadReached",
            "forwardScanReached",
            "reverseScanReached",
            "lockConflictReached",
            "resolvedLockReadReached",
            "committedLockReadReached",
            "readRetryReached",
        ),
    ),
    Simulation(
        "Pessimistic",
        12,
        3000,
        "0x10cc",
        (
            "lockAcquiredReached",
            "waitReached",
            "timeoutReached",
            "fairWakeReached",
            "lockRetryReached",
            "deadlockReached",
            "sharedLockReached",
            "fairWaitReached",
            "returnedValueReached",
            "aggressiveLockReached",
            "pessimisticPrewriteReached",
            "stalePessimisticPrewriteRejectedReached",
            "onlyIfExistsSkippedReached",
        ),
    ),
    Simulation(
        "Faults",
        8,
        2000,
        "0xfa017",
        (
            "retryReached",
            "duplicateReached",
            "crashReached",
            "prewriteReached",
            "duplicateExecutedReached",
        ),
    ),
    Simulation(
        "SemanticRepairs",
        3,
        400,
        "0x5e6a",
        (
            "configuredRecoveryScanReached",
            "storageDrivenPrewriteReached",
            "missingLockCommitRejectedReached",
            "storageDrivenResolveRollbackReached",
            "settledBlockerWaitReached",
            "uniqueStartTimestampsReached",
            "immutableIntentDetectorReached",
            "missingMutationDetectorReached",
        ),
    ),
    Simulation(
        "Recovery",
        7,
        1100,
        "0x5ec0",
        (
            "heartbeatReached",
            "statusAliveReached",
            "ttlExpiredReached",
            "zeroTtlResolutionReached",
            "minCommitTSPushedReached",
            "statusNotFoundReached",
            "secondaryStatusReached",
            "committedResolutionReached",
            "rolledBackResolutionReached",
            "liteResolutionReached",
            "pessimisticResolutionReached",
            "asyncResolutionReached",
            "prewriteRetryReached",
        ),
    ),
    Simulation(
        "Pipelined",
        20,
        1000,
        "0xf105",
        (
            "flushReached",
            "partialFlushReached",
            "crossRegionFlushReached",
            "flushFailureReached",
            "checkOnlyCommitReached",
            "minCommitBroadcastReached",
            "committedReached",
        ),
    ),
    Simulation(
        "Lifetime",
        6,
        500,
        "0x11fe",
        (
            "heartbeatReached",
            "ttlExtendedReached",
            "lifetimeExpiredReached",
        ),
    ),
)


def select_simulations(selected_name: str | None) -> tuple[Simulation, ...]:
    if selected_name is None:
        return SIMULATIONS
    matches = tuple(
        simulation
        for simulation in SIMULATIONS
        if simulation.name.lower() == selected_name.lower()
    )
    if not matches:
        available = ", ".join(simulation.name for simulation in SIMULATIONS)
        raise ValueError(f"unknown profile {selected_name!r}; choose one of: {available}")
    return matches


def simulate(simulation: Simulation) -> None:
    command = [
        str(QUINT),
        "run",
        str(simulation.path.relative_to(ROOT)),
        "--main",
        simulation.module,
        "--invariants",
        "invariant",
    ]
    if simulation.witnesses:
        command.extend(("--witnesses", *simulation.witnesses))
    command.extend(
        (
            "--max-steps",
            str(simulation.steps),
            "--max-samples",
            str(simulation.samples),
            "--seed",
            simulation.seed,
            "--verbosity",
            "1",
        )
    )
    print(
        f"simulating {simulation.module}: "
        f"{simulation.samples} samples x {simulation.steps} steps",
        flush=True,
    )
    result = subprocess.run(
        command,
        cwd=ROOT,
        check=False,
        capture_output=True,
        text=True,
    )
    output = result.stdout + result.stderr
    print(output, end="")
    if result.returncode != 0:
        raise subprocess.CalledProcessError(result.returncode, command)
    missing = tuple(
        witness
        for witness in simulation.witnesses
        if re.search(
            rf"^{re.escape(witness)} was witnessed in ([1-9][0-9]*) trace\(s\)",
            output,
            flags=re.MULTILINE,
        )
        is None
    )
    if missing:
        raise RuntimeError(
            f"{simulation.module} did not reach witnesses: {', '.join(missing)}"
        )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", help="simulate one named profile")
    arguments = parser.parse_args()

    if not QUINT.is_file():
        print("local Quint executable is missing; run npm install", file=sys.stderr)
        return 1

    try:
        simulations = select_simulations(arguments.profile)
        for simulation in simulations:
            simulate(simulation)
    except (OSError, RuntimeError, ValueError, subprocess.CalledProcessError) as error:
        print(f"profile simulation failed: {error}", file=sys.stderr)
        return 1

    print(f"simulated {len(simulations)} bounded profile(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
