#!/usr/bin/env python3
"""Pinned tools and a disposable loopback-only TiKV/PD runtime."""
import contextlib
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import signal
import socket
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request

from tools.project import ROOT
CACHE = Path(os.environ.get("TXN_SPEC_CACHE", str(Path.home() / ".cache/txn-spec")))
DOWNLOADS = {
    "tikv": ("https://tiup-mirrors.pingcap.com/tikv-v8.5.8-linux-amd64.tar.gz",
             "34eac1f0e794aa72039766174e691af4d4488286d7cabb7c0585766b03ffeed6"),
    "pd": ("https://tiup-mirrors.pingcap.com/pd-v8.5.8-linux-amd64.tar.gz",
           "ab07f7bc2f0285c30c047f933a54b95a6552d8a73e7302e6bf3ddeb567ff5750"),
    "go": ("https://dl.google.com/go/go1.26.8.linux-amd64.tar.gz",
           "d0f743b33e8d8945e6b1f432edd15785c70507121d6e2a723b21285eddf8b57b"),
    "apalache": ("https://github.com/apalache-mc/apalache/releases/download/v0.56.1/apalache.tgz",
                 "91125e5a3646b9c9d3a7d921d3323f321fac5071909f72b3960c66ff2f998ee1"),
}


def process_env(extra=None):
    """Local RPCs bypass proxies; the selected Go executable owns its GOROOT."""
    env = os.environ.copy()
    for key in ("no_proxy", "NO_PROXY", "no_grpc_proxy"):
        hosts = [h for h in env.get(key, "").split(",") if h]
        env[key] = ",".join(dict.fromkeys([*hosts, "localhost", "127.0.0.1", "::1"]))
    env.pop("GOROOT", None)
    if extra:
        env.update(extra)
    return env



@contextlib.contextmanager
def checker_env(extra=None):
    """TLC extracts standard modules by name into java.io.tmpdir.

    A per-invocation directory prevents concurrent JVMs truncating/deleting
    one another's TLC.tla, Integers.tla, etc. Node's generated files join it.
    """
    with tempfile.TemporaryDirectory(prefix="txn-spec-checker-") as directory:
        env = process_env(extra)
        env["TMPDIR"] = directory
        option = '-Djava.io.tmpdir="' + directory + '"'
        env["JAVA_TOOL_OPTIONS"] = (env.get("JAVA_TOOL_OPTIONS", "") + " " + option).strip()
        yield env


def install(name, destination=None):
    url, sha = DOWNLOADS[name]
    CACHE.mkdir(parents=True, exist_ok=True)
    archive = CACHE / (sha + ".tgz")
    dest = destination or CACHE / sha
    if not archive.exists():
        print("Downloading " + name + " ...", flush=True)
        tmp = archive.with_suffix(".part")
        with urllib.request.urlopen(url, timeout=120) as response, tmp.open("wb") as target:
            shutil.copyfileobj(response, target)
        tmp.replace(archive)
    if hashlib.file_digest(archive.open("rb"), "sha256").hexdigest() != sha:
        raise RuntimeError(name + ": archive checksum mismatch")
    if not (dest / ".complete").exists():
        dest.mkdir(parents=True, exist_ok=True)
        with tarfile.open(archive) as tar:
            tar.extractall(dest, filter="data")
        (dest / ".complete").touch()
    return dest


def apalache():
    dest = Path.home() / ".quint/apalache-dist-0.56.1"
    if not (dest / "apalache/lib/apalache.jar").exists():
        install("apalache", dest)


def go():
    existing = shutil.which("go")
    if existing:
        version = subprocess.check_output([existing, "version"], text=True)
        import re
        m = re.search(r"go1\.(\d+)", version)
        if m and int(m[1]) >= 26:
            return existing
    return str(install("go") / "go/bin/go")


def ready(proc, port, name):
    local = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    deadline = time.monotonic() + 45
    while True:
        if proc.poll() is not None:
            raise RuntimeError(name + " exited; inspect artifacts/" + name + ".log")
        try:
            with local.open(f"http://127.0.0.1:{port}/health" if name == "pd"
                                        else f"http://127.0.0.1:{port}/status", timeout=1) as r:
                if r.status == 200:
                    return
        except OSError:
            pass
        if time.monotonic() > deadline:
            raise RuntimeError(name + " readiness timeout")
        time.sleep(0.2)


@contextlib.contextmanager
def cluster(tikv_binary=None, tikv_commit=None):
    if platform.system() != "Linux" or platform.machine() not in ("x86_64", "amd64"):
        raise RuntimeError("Pinned runtime is Linux amd64; run the full gate in CI/Linux.")
    binaries = {"pd": install("pd") / "pd-server"}
    if tikv_binary is not None:
        if not tikv_commit or not re.fullmatch(r"[0-9a-f]{40}", tikv_commit):
            raise ValueError("A custom TiKV binary requires its exact --tikv-commit")
        binaries["tikv"] = Path(tikv_binary).resolve()
    else:
        binaries["tikv"] = install("tikv") / "tikv-server"
    for b in binaries.values():
        b.chmod(0o755)
    versions = {n: subprocess.check_output([str(b), "--version"], text=True) for n, b in binaries.items()}
    expected_commit = tikv_commit or "a1fdd6a59bb9c8a282c15677e1894501a52425cf"
    reported = re.search(r"^Git Commit Hash:\s+([0-9a-f]{40})$", versions["tikv"], re.MULTILINE)
    if not reported or reported.group(1) != expected_commit:
        raise RuntimeError("TiKV binary does not report the requested commit")
    assert "4ecadf2f59e4fa04fe0e611c6d7808e8b1806ce7" in versions["pd"]
    out = ROOT / "artifacts"
    out.mkdir(exist_ok=True)
    env = process_env()
    compatibility = None
    probe = subprocess.check_output([sys.executable, "-c", "import os; print(int("
        "not os.path.isdir('/proc/'+str(os.getpid())+'/task') and os.path.isdir('/proc/self/task')))"], text=True).strip()
    if probe == "1":
        shim = out / "proc_self.so"
        subprocess.run(["gcc", "-shared", "-fPIC", "-Wall", "-Werror", "-o", str(shim),
                        str(ROOT / "tools/support/proc_self.c"), "-ldl"], check=True)
        env["LD_PRELOAD"] = str(shim)
        compatibility = "Own-PID task directory alias -> /proc/self/task (monitoring only)"
    identity = {name: {"path": str(binary), "sha256": hashlib.file_digest(binary.open("rb"), "sha256").hexdigest()}
                for name, binary in binaries.items()}
    (out / "runtime.json").write_text(json.dumps({"versions": versions, "downloads": DOWNLOADS,
        "executed_binaries": identity, "tikv_commit": expected_commit, "custom_tikv": tikv_binary is not None,
        "procfs_compatibility": compatibility}, indent=2) + "\n")
    # Reserve an unused port set before starting; never attach to a user's cluster.
    reservations = [socket.socket() for _ in range(4)]
    for sock in reservations:
        sock.bind(("127.0.0.1", 0))
    ports = [s.getsockname()[1] for s in reservations]
    for sock in reservations:
        sock.close()
    client, peer, kv, status = ports
    processes, files = [], []
    with tempfile.TemporaryDirectory(prefix="txn-spec-") as data:
        try:
            config = Path(data) / "tikv.toml"
            config.write_text('''[raftstore]
store-pool-size = 1
apply-pool-size = 1
[storage]
reserve-space = "0MB"
[storage.block-cache]
capacity = "64MB"
[rocksdb]
max-open-files = 256
[raftdb]
max-open-files = 256
''')
            commands = [
                ("pd", [str(binaries["pd"]), "--name=spec", f"--data-dir={data}/pd",
                        f"--client-urls=http://127.0.0.1:{client}", f"--peer-urls=http://127.0.0.1:{peer}",
                        "--log-level=warn"]),
                ("tikv", [str(binaries["tikv"]), f"--addr=127.0.0.1:{kv}", f"--status-addr=127.0.0.1:{status}",
                          f"--pd=127.0.0.1:{client}", f"--data-dir={data}/tikv", f"--config={config}", "--log-level=warn"]),
            ]
            for name, command in commands:
                f = (out / (name + ".log")).open("w"); files.append(f)
                proc = subprocess.Popen(command, stdout=f, stderr=subprocess.STDOUT, start_new_session=True, env=env)
                processes.append(proc)
                port = client if name == "pd" else status
                ready(proc, port, name)
            def crash_and_restart():
                # Only the process created above; preserve its data directory.
                old = processes[-1]
                if old.poll() is not None:
                    raise RuntimeError("TiKV died before the scheduled crash")
                os.killpg(old.pid, signal.SIGKILL); old.wait()
                proc = subprocess.Popen(commands[-1][1], stdout=files[-1], stderr=subprocess.STDOUT,
                                        start_new_session=True, env=env)
                processes.append(proc)
                ready(proc, status, "tikv")
            yield {"pd": f"127.0.0.1:{client}", "crash_and_restart": crash_and_restart}
        finally:
            for p in reversed(processes):
                if p.poll() is None:
                    os.killpg(p.pid, signal.SIGTERM)
                    try:
                        p.wait(timeout=10)
                    except subprocess.TimeoutExpired:
                        os.killpg(p.pid, signal.SIGKILL); p.wait()
            for f in files:
                f.close()
