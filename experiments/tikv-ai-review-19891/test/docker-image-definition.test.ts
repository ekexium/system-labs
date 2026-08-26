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

test("Maka source, root lock, build outputs, and both final images are immutable inputs", async () => {
  const dockerfile = await text("Dockerfile");
  assert.match(dockerfile, /MAKA_AGENT_COMMIT=6a4b4344319b35411a627e0b0b88f99f21c188f1/);
  assert.match(dockerfile, /MAKA_AGENT_PACKAGE_LOCK_SHA256=39a19e2418149a4358865448ae07670b486c8bb24dc3bfda42763148dc7e83e2/);
  assert.match(dockerfile, /npm prune --omit=dev --ignore-scripts --audit=false --fund=false --package-lock=false/);
  assert.equal(
    dockerfile.match(/echo "\$\{MAKA_AGENT_PACKAGE_LOCK_SHA256\}  package-lock\.json" \| sha256sum -c -/g)?.length,
    2,
  );
  assert.match(dockerfile, /git remote add origin https:\/\/github\.com\/maka-agent\/maka-agent\.git/);
  assert.match(dockerfile, /npm ci --ignore-scripts --audit=false --fund=false/);
  assert.match(dockerfile, /npm prune --omit=dev --ignore-scripts/);
  assert.match(dockerfile, /npm rebuild node-pty --foreground-scripts/);
  assert.equal(dockerfile.match(/COPY --from=maka-agent-builder \/src\/maka-agent \/opt\/maka-agent/g)?.length, 2);
  assert.equal(dockerfile.match(/maka-agent-source-commit\.txt/g)?.length, 2);
  assert.equal(dockerfile.match(/maka-agent-package-lock\.sha256/g)?.length, 2);
  assert.equal(dockerfile.match(/maka-agent-dist\.sha256/g)?.length, 2);
});

test("Prime source, Node and Python locks, runtime outputs, and both final images are immutable inputs", async () => {
  const [dockerfile, requirements, versions] = await Promise.all([
    text("Dockerfile"),
    text("docker/prime-agent-python-requirements.txt"),
    text("docker/tool-versions.env"),
  ]);
  const pythonDigest = createHash("sha256").update(requirements).digest("hex");
  assert.match(dockerfile, /PRIME_AGENT_COMMIT=be9e2fa0714e7cd1c6bd9bdb1b554d2cc6550387/);
  assert.match(dockerfile, /PRIME_AGENT_PACKAGE_LOCK_SHA256=b2ac9fb79434f082d4a4e84fb4671cdd7e1357c7cd0687e987fddcaff1dd9d6e/);
  assert.match(dockerfile, new RegExp(`PRIME_AGENT_PYTHON_LOCK_SHA256=${pythonDigest}`));
  assert.match(versions, new RegExp(`^PRIME_AGENT_PYTHON_LOCK_SHA256=${pythonDigest}$`, "m"));
  assert.match(dockerfile, /git remote add origin https:\/\/github\.com\/PrimeIntellect-ai\/prime-agent\.git/);
  assert.equal(
    dockerfile.match(/echo "\$\{PRIME_AGENT_PACKAGE_LOCK_SHA256\}  package-lock\.json" \| sha256sum -c -/g)?.length,
    2,
  );
  assert.match(dockerfile, /pip install --require-hashes -r \/opt\/prime-agent-python-requirements\.txt/);
  assert.match(dockerfile, /npm rebuild zeromq --foreground-scripts/);
  const primeStage = dockerfile.slice(
    dockerfile.indexOf('FROM system-base AS prime-agent-builder'),
    dockerfile.indexOf('FROM system-base AS benchmark-base'),
  );
  assert.doesNotMatch(primeStage, /npm run build;/);
  assert.doesNotMatch(primeStage, /generate-models/);
  assert.match(primeStage, /npm --workspace @earendil-works\/pi-ai exec -- tsgo -p tsconfig\.build\.json/);
  assert.equal(dockerfile.match(/COPY --from=prime-agent-builder \/src\/prime-agent \/opt\/prime-agent/g)?.length, 2);
  assert.equal(dockerfile.match(/COPY --from=prime-agent-builder \/opt\/prime-kernel \/opt\/prime-kernel/g)?.length, 2);
  assert.equal(dockerfile.match(/prime-agent-source-commit\.txt/g)?.length, 2);
  assert.equal(dockerfile.match(/prime-agent-package-lock\.sha256/g)?.length, 2);
  assert.equal(dockerfile.match(/prime-agent-dist\.sha256/g)?.length, 2);
  assert.equal(dockerfile.match(/prime-agent-python-lock\.sha256/g)?.length, 2);
  assert.doesNotMatch(dockerfile, /curl .*uv\/install\.sh/);
  assert.match(requirements, /^ipykernel==/m);
  assert.match(requirements, /--hash=sha256:/);
});

test("OMP, Bun, native runtime, and both final images are immutable inputs", async () => {
  const [dockerfile, runtimePackageText, runtimeLockText, versions, overlay] = await Promise.all([
    text("Dockerfile"),
    text("docker/omp-runtime/package.json"),
    text("docker/omp-runtime/package-lock.json"),
    text("docker/tool-versions.env"),
    text("src/worker/omp-benchmark-config.yml"),
  ]);
  const runtimePackage = JSON.parse(runtimePackageText);
  const runtimeLock = JSON.parse(runtimeLockText);
  assert.match(dockerfile, /FROM system-base AS omp-runtime-builder/);
  assert.match(dockerfile, /BUN_VERSION=1\.3\.14/);
  assert.match(dockerfile, /BUN_LINUX_X64_SHA256=951ee2aee855f08595aeec6225226a298d3fea83a3dcd6465c09cbccdf7e848f/);
  assert.match(dockerfile, /OMP_VERSION=17\.2\.12/);
  assert.match(dockerfile, /OMP_SOURCE_COMMIT=45e12e5bb758198a920c6070e7e64cb33b21beac/);
  assert.match(dockerfile, /npm ci --omit=dev --omit=optional --ignore-scripts/);
  assert.equal(runtimePackage.engines.bun, "1.3.14");
  assert.equal(runtimePackage.dependencies["@oh-my-pi/pi-coding-agent"], "17.2.12");
  assert.equal(runtimePackage.dependencies["@oh-my-pi/pi-natives-linux-x64"], "17.2.12");
  assert.equal(runtimeLock.packages["node_modules/@oh-my-pi/pi-coding-agent"].version, "17.2.12");
  assert.equal(runtimeLock.packages["node_modules/@oh-my-pi/pi-coding-agent"].integrity,
    "sha512-+q+W4fyNQQ7xAKiN0mmOisWDDtKO0R/ZctTSsKqR4ulN3K1zfQ9HwiTxtg7HJHn5fwCy+X3BmUG72FatNUN8IA==");
  assert.equal(runtimeLock.packages["node_modules/@oh-my-pi/pi-natives-linux-x64"].version, "17.2.12");
  assert.equal(dockerfile.match(/COPY --from=omp-runtime-builder \/opt\/omp-runtime \/opt\/omp-runtime/g)?.length, 2);
  assert.equal(dockerfile.match(/omp-source-commit\.txt/g)?.length, 2);
  assert.equal(dockerfile.match(/omp-package-lock\.sha256/g)?.length, 2);
  assert.equal(dockerfile.match(/omp-dist\.sha256/g)?.length, 2);
  assert.match(versions, /^OMP_VERSION=17\.2\.12$/m);
  assert.match(versions, /^OMP_SOURCE_COMMIT=45e12e5bb758198a920c6070e7e64cb33b21beac$/m);
  assert.match(versions, /^OMP_PACKAGE_INTEGRITY=sha512-\+q\+W4fyNQQ7xAKiN0mmOisWDDtKO0R\/ZctTSsKqR4ulN3K1zfQ9HwiTxtg7HJHn5fwCy\+X3BmUG72FatNUN8IA==$/m);
  for (const surface of ["fetch", "web_search", "browser", "computer", "github", "ask", "autolearn"]) {
    assert.match(overlay, new RegExp(`^${surface}:\\n  enabled: false$`, "m"));
  }
  assert.match(overlay, /^memory:\n  backend: "off"$/m);
});

test("Grok Build binary and both final images are immutable inputs", async () => {
  const [dockerfile, versions] = await Promise.all([text("Dockerfile"), text("docker/tool-versions.env")]);
  assert.match(dockerfile, /FROM system-base AS grok-build-runtime/);
  assert.match(dockerfile, /GROK_BUILD_VERSION=1\.0\.3/);
  assert.match(dockerfile, /GROK_BUILD_BUILD_ID=1a29d5bc12/);
  assert.match(dockerfile, /GROK_BUILD_LINUX_X86_64_SHA256=2a7d46dea3fbed067e4072258b835d401e017d6848dc996279f0fb3d668a0961/);
  assert.match(dockerfile, /https:\/\/x\.ai\/cli\/grok-\$\{GROK_BUILD_VERSION\}-linux-x86_64/);
  assert.equal(dockerfile.match(/COPY --from=grok-build-runtime \/opt\/grok-build \/opt\/grok-build/g)?.length, 2);
  assert.equal(dockerfile.match(/grok-build-binary\.sha256/g)?.length, 2);
  assert.match(versions, /^GROK_BUILD_VERSION=1\.0\.3$/m);
  assert.match(versions, /^GROK_BUILD_BUILD_ID=1a29d5bc12$/m);
  assert.match(versions, /^GROK_BUILD_LINUX_X86_64_SHA256=2a7d46dea3fbed067e4072258b835d401e017d6848dc996279f0fb3d668a0961$/m);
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

  for (const excluded of ["AGENTS.md", "EXPERIMENT.md", "judge/", "prompts/", "skills/", "src/control/", "test/"]) {
    assert.match(ignore, new RegExp(`^${excluded.replace(/[.*+?^${}()|[\\]\\]/g, "\\$&")}$`, "m"));
  }
});
