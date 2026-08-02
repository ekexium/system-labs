import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import test from "node:test";
import assert from "node:assert/strict";

const COMMIT = "5a4166e29d2fae21cefe645d2bd7dcf1226c9d41";
const V856 = "74a92daaed2c91b11c6253593e471cd725a7b3d4";
const BASE_DIGEST = "sha256:da81deb96d49fc84c9813bc4f16dfdb1d4d7e3671b74cd54fd944428f1444afe";

async function text(path: string): Promise<string> {
  return readFile(path, "utf8");
}

test("Dockerfile pins the platform inputs and fixed final targets", async () => {
  const dockerfile = await text("Dockerfile");

  assert.match(dockerfile, new RegExp(`FROM --platform=linux/amd64 node:24\\.15\\.0-bookworm@${BASE_DIGEST} AS system-base`));
  assert.match(dockerfile, /ARG DEBIAN_SNAPSHOT=20260518T000000Z/);
  assert.match(dockerfile, /snapshot\.debian\.org\/archive\/debian\/\$\{DEBIAN_SNAPSHOT\}/);
  assert.match(dockerfile, /apt-indexes\.sha256/);
  assert.match(dockerfile, /FROM commit-prewarm AS commit-review/);
  assert.match(dockerfile, /FROM range-prewarm AS range-review/);
  assert.match(dockerfile, new RegExp(`test "\\$\\(git rev-parse HEAD\\)" = ${COMMIT}`));
  assert.match(dockerfile, /git checkout v8\.5\.2/);
  assert.match(dockerfile, new RegExp(`test "\\$\\(git rev-parse HEAD\\)" = ${V856}`));
});

test("Kimi SDK source and runtime dependencies are immutable inputs", async () => {
  const [dockerfile, runtimePackage, runtimeLock] = await Promise.all([
    text("Dockerfile"),
    text("docker/kimi-sdk-runtime-package.json"),
    text("docker/kimi-sdk-runtime-package-lock.json"),
  ]);
  assert.match(dockerfile, /KIMI_CODE_SDK_COMMIT=6b56c11697771fe596099b38bafae539820309a4/);
  assert.match(dockerfile, /npm ci --omit=dev --ignore-scripts/);
  assert.match(dockerfile, /kimi-sdk-runtime-package-lock\.sha256/);
  assert.equal(JSON.parse(runtimePackage).dependencies.zod, "4.3.6");
  assert.equal(JSON.parse(runtimeLock).packages["node_modules/zod"].version, "4.3.6");
});

test("final images default all package managers to offline operation", async () => {
  const dockerfile = await text("Dockerfile");

  assert.match(dockerfile, /CARGO_NET_OFFLINE=true/);
  assert.match(dockerfile, /GOPROXY=off/);
  assert.match(dockerfile, /GOSUMDB=off/);
  assert.match(dockerfile, /npm_config_offline=true/);
  assert.match(dockerfile, /ENV CXXFLAGS="-Wno-maybe-uninitialized -Wno-uninitialized"/);
  assert.equal(dockerfile.match(/go test -mod=readonly -run '\^\$' \.\/\.\.\./g)?.length, 4);
});

test("the pinned Rust sysroot lock hash agrees across tracked inputs", async () => {
  const [lock, dockerfile, versions] = await Promise.all([
    readFile("docker/rust-std-Cargo.lock"),
    text("Dockerfile"),
    text("docker/tool-versions.env"),
  ]);
  const digest = createHash("sha256").update(lock).digest("hex");

  assert.match(dockerfile, new RegExp(`ARG RUST_STD_LOCK_SHA256=${digest}`));
  assert.match(versions, new RegExp(`^RUST_STD_LOCK_SHA256=${digest}$`, "m"));
});

test("Docker build context excludes benchmark controls and answers", async () => {
  const ignore = await text(".dockerignore");

  for (const excluded of ["AGENTS.md", "EXPERIMENT.md", "judge/", "prompts/", "src/control/", "test/"]) {
    assert.match(ignore, new RegExp(`^${excluded.replace(/[.*+?^${}()|[\\]\\]/g, "\\$&")}$`, "m"));
  }
});
