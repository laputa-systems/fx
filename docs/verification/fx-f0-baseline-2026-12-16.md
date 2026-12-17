# FX F0 baseline and owned toolchain (2026-12-16)

Local baseline for fork revision `b06fe4c67` on upstream base `ac9f0e85b`. The owned Zig
0.17.1 compiler built the host `darwin-arm64` binary and cross-compiled both Linux musl CI
targets with the CPU floors from `.github/workflows/ci.yml`. The host build is local proof,
not a qualification claim. Linux artifacts were cross-compiled and statically linked;
neither Linux target ran on a native Linux host in this lane. The one-shot comparison
against the official upstream Zig 0.17.1 compiler used the host native target.

All commands ran from the worktree root with `TMPDIR=$PWD/.work/tmp`. Build outputs under
`.zig-cache` and `zig-out` remain uncommitted.

## Environment and revisions

| Field | Value |
| --- | --- |
| Date | 2026-12-16 |
| Host | macOS 27.2.1 (build 26B131), Darwin 27.2.0 arm64, Apple M5 Max, 18 logical CPUs, 48 GiB RAM |
| Worktree / branch | `.work/wt/fx-f0-baseline` on `lane/fx-f0-baseline` |
| Fork revision | `b06fe4c673beea29cb27a52c054d5bd2e5cd9688` |
| Upstream base | `ac9f0e85b6c0cfce9530242dcc0ffeb6e9332190` (FX `0.0.20`) |
| Zig pin | `.zig-version` `0.17.1`; `build.zig.zon` `minimum_zig_version = "0.17.1"` |
| Kit / buildlib | `laputa-buildlib` `0.15.0` wheel sha256 `4049f36b469d87b5ab15c9785583177abef5781c47faa81d5c739865c026819e` |
| Owned CPython | `3.15.1` from `laputa-systems/python-build` tag `release-eba18a204a0a33a6470be0469390eb7ff3583eeb` |

### Compiler and tool identities

| Tool | Producer and release | Locked asset | `version` check | Installed binary / identity |
| --- | --- | --- | --- | --- |
| Owned Zig | `laputa-systems/zig-build` tag `release-9572e4f3f4438a9abb2a97fb33c78e8488ad1e25` | `zig-0.17.1-aarch64-apple-darwin.tar.xz`, size 51171660, sha256 `de95c09fc7219f07bd263d99cd4090c29b95c9f141dede6426989949e6a9618d` | `zig version` -> `0.17.1` | `bin/zig` sha256 `f8471d0deafcfceef54c881f4bff66cecd0380bb4e36732ff171d2aeff4c7b44`; matches `share/zig-build/identity.json` `compiler_sha256` and `downstream.revision` `9572e4f3f4438a9abb2a97fb33c78e8488ad1e25`, `dirty: false` |
| Owned Zig `identity.json` | Upstream Zig `0.17.1`, tag object `4fe56ac80cdd98e7cfb267acfebaaf9fc5255279`, revision `be248cc1fdc3cc654f9ec8ba68514bcb93b204fe`, archive sha256 `1e89bf06610b769a8c77676c6c8d54b093a0db60f4891f2f91014829012f0e24` | LLVM `23.1.5` (`79a87118...`), 22 downstream patches, `build_id` `3c8a122ab5b2e028519f2add88b060136036f28b5b2701fca8df66b51d2b212f` | `zig version` -> `0.17.1` | stage2 ReleaseFast, strip, host `aarch64-apple-darwin` |
| Upstream Zig | Official `ziglang.org` release `0.17.1` | `zig-aarch64-macos-0.17.1.tar.xz`, size 54001240, sha256 `75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d` | `zig version` -> `0.17.1` | `bin/zig` sha256 `bb6397b497438ce9e9d0d668fbfb42e777082f2b0af87ab06dec5ec928e19df5` |
| Owned CPython | `laputa-systems/python-build` `3.15.1` | `cpython-3.15.1-aarch64-apple-darwin.tar.xz`, size 7363232, sha256 `1afacadb4e010e824a78cbe6fa289f84ec0ffdffef228d5234a1704cbfc706f1` | `python3 --version` -> `Python 3.15.1` | `python3.15` sha256 `87449fe1798666be83a4ded16247df3692f9a018284af08fe09038ad394cbc39` |

Acquisition used the fleet Buildlib path documented in `stuff/docs/fleet.md` (no distro installs).
The worktree has no vendored `bootstrap/` directory, so the command used the cached wheel
with the same sha256 as the buildlib checkout's `python.lock`:

```sh
PYTHONPATH="$HOME/.cache/laputa-buildlib/4049f36b469d87b5ab15c9785583177abef5781c47faa81d5c739865c026819e/buildlib.whl" \
  python3 -m buildlib tools install zig cpython --lock .github/tools.lock.json \
  --cache .work/tmp/laputa-tools
# exit 0
# .work/tmp/laputa-tools/zig/de95c09.../bin
# .work/tmp/laputa-tools/cpython/1afacadb.../bin
```

The install used a fresh cache directory, so Buildlib verified the locked archive sizes and
sha256 values before extraction. `zig version`, `python3 --version`, and the binary sha256
checks above were then run against the installed paths.

## Per-target owned compiler builds

Each build removed `.zig-cache` and `zig-out` and used a fresh `ZIG_GLOBAL_CACHE_DIR` under
`.work/tmp/gc-<target>`. Wall time and peak RSS are from `/usr/bin/time -l`; peak RSS is the
reported maximum resident set size in bytes (shown with MiB in parentheses).

| Target / CPU | Build command flags | Wall (s) | Peak RSS | Artifact bytes | Artifact sha256 | Static-link verdict | Native execution | Test verdict |
| --- | --- | ---: | ---: | ---: | --- | --- | --- | --- |
| Host `darwin-arm64` native | `make build ZIG=$OWNED` (`-Doptimize=ReleaseSafe`) | 189.29 | 6,532,988,928 (6230.3 MiB) | 16,487,520 | `3558333391aa78a2bc9d62456af835cc5704defa408e7d71f1632779ddd2edc0` | Mach-O host binary; ELF static-link check not applicable | `--version` -> `0.0.20` exit 0; `--help` exit 0 | `make lint` exit 0. `make test` exit 2 with one host PATH-sourced failure; see local gate results. Local proof only, not qualification |
| `x86_64-linux-musl`, `-Dcpu=x86_64_v3+adx+aes+pclmul` | `make build ZIG=$OWNED ZIG_FLAGS='-Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl -Dcpu=x86_64_v3+adx+aes+pclmul'` | 233.66 | 4,033,019,904 (3846.2 MiB) | 19,764,568 | `d78977fdc405d4e5c91b66068c39f3f2cb5fc33be2077cd3f5f652a4a0135aeb` | ELF64 static, stripped, no `PT_INTERP`, no `PT_DYNAMIC`, no `NEEDED` | Not run; no native Linux x86_64 host here. Cross-compile proof only | Not run (no native Linux host) |
| `aarch64-linux-musl`, `-Dcpu=baseline+aes+sha2` | `make build ZIG=$OWNED ZIG_FLAGS='-Doptimize=ReleaseSafe -Dtarget=aarch64-linux-musl -Dcpu=baseline+aes+sha2'` | 267.50 | 5,526,077,440 (5270.1 MiB) | 16,592,904 | `e8bfb4f512665dfe67c5e072b4ad2bd1fb992194f61d2d50442f90e4a6e52dce` | ELF64 static, stripped, no `PT_INTERP`, no `PT_DYNAMIC`, no `NEEDED` | Not run; host is macOS arm64, no native Linux arm64 host, and no container or emulation run | Not run (no native Linux host) |

Static-link verification: GNU `readelf` is not installed on this macOS host. The equivalent
inspection used the installed `llvm-readobj --program-headers --dynamic-table` and a direct
ELF64 program-header parse with the owned CPython. Both Linux artifacts reported only
`PT_PHDR`, `PT_LOAD`, `PT_TLS`, `PT_GNU_RELRO`, and `PT_GNU_STACK`; `has_PT_INTERP False`,
`has_PT_DYNAMIC False`, and `llvm-readobj` found zero `INTERP` and zero `NEEDED` lines.
`file` reports `ELF 64-bit LSB executable, ... statically linked, stripped`. The CI
workflow's `readelf` step remains unexecuted locally and must run on Linux.

## Local CI gate results

| Check | Command | Exit | Result |
| --- | --- | ---: | --- |
| Compiler version | `test "$($OWNED version)" = "$(cat .zig-version)"` | 0 | `0.17.1` matches `.zig-version` |
| Unit imports inventory | `$CPY -m scripts.unit_test_shards imports > .work/tmp/fx-unit-imports.zig && cmp src/unit_test_files.zig .work/tmp/fx-unit-imports.zig` | 0 | No differences |
| Unit shard inventory | `$CPY -m scripts.unit_test_shards check 3` | 1 | `FileNotFoundError: .../.github/workflows/macos.yml`. `scripts/unit_test_shards.py:662` unconditionally reads `ci.yml`, `macos.yml`, and `tsan.yml`; the scaffold deleted `macos.yml` and `tsan.yml`. A direct `timeout_problems({'.github/workflows/ci.yml': text})` call also returns `ci.yml runs no unit test command`, because `ci.yml` runs `make test` rather than a direct `zig build test` command with `--test-timeout` |
| Static test compile | `make lint ZIG=$OWNED` | 0 | `zig build test-compile -Doptimize=ReleaseSafe --summary all` passed (51.84 s wall, 2,714,271,744 B peak RSS; local cache fresh, global cache warm from the host build) |
| Unit tests, ambient PATH | `make test ZIG=$OWNED` | 2 | 25,556 pass, 76 skip, 1 fail of 25,633. Failed `core.shared.darwin_process_spawn.test.Darwin spawn resolves argv through parent PATH and replaces the child environment`: expected 0, found 127. The host parent PATH resolves `sh` to `~/.local/bin/sh`, a wrapper that needs the child PATH to locate the real shell; the test sets child PATH to `/not/a/search/path`. Targeted rerun with PATH `/usr/bin:/bin:/usr/sbin:/sbin` passed 42/42 exit 0. Full suite not rerun to green |
| Unit tests, `/bin:/usr/bin` prepended | `PATH=/bin:/usr/bin:$PATH make test ZIG=$OWNED` | 2 | Same totals 25,556 pass, 76 skip, 1 fail. Failed `core.execution.process_tree.test.a real session is empty once its last member is gone`: child `python3` resolved to `/usr/bin/python3` 3.9.6 instead of pinned 3.15.1 and ended before printing `ended`. Targeted rerun with a temporary `sh -> /bin/sh` shim first on the normal PATH passed 42/42 exit 0. Full suite not rerun to green |
| Native host execution | `./zig-out/bin/fx --version`; `./zig-out/bin/fx --help` | 0 | `0.0.20`; help exited 0 |

The two `make test` failures were reproduced individually and both pass in isolated reruns
when the host PATH shims are avoided. They are host environment artifacts, not weakened tests.
No Linux test run was possible on this host.

## Upstream Zig 0.17.1 comparison (one shot)

The official tarball was downloaded from
`https://ziglang.org/download/0.17.1/zig-aarch64-macos-0.17.1.tar.xz`, matched the official
`index.json` shasum and the size above, then extracted. The same host native build command
was run once from clean `.zig-cache` and `zig-out` with a fresh upstream global cache:

```sh
rm -rf .zig-cache zig-out .work/tmp/gc-upstream-darwin-arm64
TMPDIR=$PWD/.work/tmp ZIG_GLOBAL_CACHE_DIR=$PWD/.work/tmp/gc-upstream-darwin-arm64 \
  /usr/bin/time -l make build ZIG=$UP
# exit 0
```

| Metric | Owned Zig 0.17.1 | Upstream Zig 0.17.1 | Difference |
| --- | ---: | ---: | --- |
| Build wall time (s) | 189.29 | 219.09 | Owned 29.80 s faster (13.6% less wall) |
| Peak RSS (bytes / MiB) | 6,532,988,928 / 6230.3 | 6,383,255,552 / 6087.5 | Owned 149,733,376 B higher (2.3%) |
| Artifact bytes | 16,487,520 | 16,602,352 | Owned 114,832 B smaller (0.69%) |
| Artifact sha256 | `3558333391aa78a2bc9d62456af835cc5704defa408e7d71f1632779ddd2edc0` | `3d40955105038fa0d2d0d7a270b8a86f9f9eeb8a3d8b6d85dfe71c704d03c0fb` | Different build identity |
| Version output | `0.0.20` exit 0 | `0.0.20` exit 0 | Same |

Both values are single-run samples on the same host and build options; no variance estimate
was made. No owned-compiler defect was established, so no defect report or minimal
reproduction was produced.

## CI scaffold and fleet lint

`gh actions-lock` v0.5.1 ran successfully. It generated `.github/workflows/actions.lock` and
normalized the two workflow action references from bare SHAs to release tags, which is the
fleet release-tag lock policy used by the current usr workflows:

- `actions/checkout@v7.0.1` -> commit `3d3c42e5aac5ba805825da76410c181273ba90b1`
- `laputa-systems/buildlib@v0.15.0` -> commit `251b059ba139c87f4e0b7c41ada8b852d32357c4`
- transitively `actions/cache@55cc8345863c7cc4c66a329aec7e433d2d1c52a9` (`v6.1.0`)

I also applied the one scaffold-level `.github/workflows/ci.yml` settings fix flagged by
repomod lint: the concurrency group is now
`${{ github.workflow }}-${{ github.head_ref || github.run_id }}` (previously `G001`). No
retained gates were added and no upstream CI jobs were restored.

| Check | Command | Exit | Result |
| --- | --- | ---: | --- |
| Regenerate lockfile | `gh actions-lock` | 0 | `Scanning 1 workflow`, `All 1 workflow valid` |
| Offline lockfile coverage | `gh actions-lock --verify-local --fail-on-warning` | 0 | `All 1 workflow valid`; complete lockfile coverage |
| Frozen online verification | `gh actions-lock --verify --fail-on-warning` | 0 | `All 1 workflow valid` |
| Workflow syntax lint | `workflow-lint .github/workflows/ci.yml` | 0 | Clean; strict profile also exit 0 |
| Fleet policy lint | `cd ~/repos/laputa-systems/stuff && uv run --offline repomod lint --repo laputa-systems/fx --checkout <worktree>` | 1 | 532 findings remain (below); the previous `G001`, bare action references, and `topics` finding are gone |

Remaining `repomod lint` findings after the scaffold fixes: 524 `platform-support`
(inherited upstream code and scripts naming excluded platforms), 2 `shell-portability`,
1 `gha-lint-workflow` (`.github/workflows/lint.yml` missing), 1 `make-lint-target`
(`Makefile` lint target does not run oxlint for TypeScript sources), 1
`owned-tool-substitution` (`scripts/pgso/README.md` llvm@22 brew note), 1 `owned-tool-support`
(stuff policy file), 1 `test-network-isolation` (`ci.yml` linux job runs tests without an OS
network denial), and 1 `topics` catalog suggestion. No formatter was run and the inherited
findings were not rewritten in F0.

### Candidate gates and scaffold follow-ups

- `.github/workflows/lint.yml` (`gha-lint-workflow`): add a fork-owned lint workflow that
  runs `make lint`; the fleet template also expects uv/pnpm setup for Python and TypeScript
  languages, so its shape needs a deliberate follow-up rather than a copy of upstream CI.
- `Makefile` (`make-lint-target`): decide whether retained TypeScript sources still need an
  oxlint gate or an explicit fork exemption; `make lint` currently remains the Zig static
  compile.
- `ci.yml` (`test-network-isolation`): wrap the test step in an OS network denial while
  keeping loopback fixtures usable; not changed in this lane.
- Unit inventory (`scripts/unit_test_shards.py`): fix the hardcoded deleted workflow paths
  (`macos.yml`, `tsan.yml`) and the mismatch between `make test` and the script's direct
  `zig build test` `--test-timeout` expectation. The current CI verify step fails at
  `check 3`.
- Retained upstream gate candidates from deleted workflows: deterministic E2E shards, MCP
  conformance, and ACP suites (upstream `ci.yml`, `macos-e2e.yml`, `session-compat.yml`);
  fuzz (`fuzz.yml`, `fuzz-debug-search.yml`); TLA models and drivers
  (`tla-configured-provider.yml`, `tla-mcp-call.yml`, `tla-mods.yml`, plus the upstream ci TLA
  jobs for request recovery, MCP engine/host, transcript window, login per team, subagent and
  turn-cancel/session, managed execution, and ACP); TSan (`tsan.yml`); native Apple silicon
  tests (`macos.yml`) on demand; and upstream script/shell checks. Release, publishing,
  PGSO, and SDK distribution jobs are not candidates without a charter change.

## Unmeasured items and limits

- Native Linux execution and the CI `readelf` step were not run: this host is macOS arm64
  with no native Linux host and no GNU `readelf`. The Linux artifacts are cross-compile and
  static-link proofs only; no container or emulation execution is claimed.
- Linux unit tests, ACP/MCP/E2E/session/permission/fuzz/TLA gates, and native Apple silicon
  qualification metrics (startup, agent RSS, real task acceptance) were not measured in this
  lane. The host native build is local proof only and is not a qualification claim.
- The `make test` suite did not run green on this host because of the two PATH-sourced
  failures recorded above; targeted reruns clear both, but the full suite was not rerun to
  green. The unit shard inventory check also fails as recorded.
- Build time, peak RSS, and artifact size are single samples from `/usr/bin/time -l`; no
  repeated timing variance study or host-load gate was performed. The upstream compiler
  comparison covers only the host native target.
- The remaining `repomod lint` findings and the deleted upstream gates listed above are
  open F0 follow-up work, not accepted fixes.

## Outcome proof record

| Outcome | Verdict | Evidence |
| --- | --- | --- |
| Owned toolchain builds and static-link proof | Y | Buildlib install exit 0; owned Zig sha256 `f8471d0d...`, version `0.17.1`; host `darwin-arm64` 16,487,520 B sha256 `35583333...`; `x86_64-linux-musl` 19,764,568 B sha256 `d78977fd...`; `aarch64-linux-musl` 16,592,904 B sha256 `e8bfb4f5...`; both Linux artifacts have no `PT_INTERP`, `PT_DYNAMIC`, or `NEEDED`. Local host proof only, not qualification |
| Upstream Zig 0.17.1 comparison | Y | Official tarball sha256 `75f1bc7a...`; single host build: owned 189.29 s / 6,532,988,928 B RSS / 16,487,520 B artifact vs upstream 219.09 s / 6,383,255,552 B RSS / 16,602,352 B artifact. No owned-compiler defect established |
| CI lock scaffold | Y | `gh actions-lock` exit 0; `gh actions-lock --verify-local --fail-on-warning` exit 0; `gh actions-lock --verify --fail-on-warning` exit 0; `.github/workflows/actions.lock` generated; minimal `ci.yml` scaffold fix applied for tag refs and `G001`. `make lint` exit 0; `make test` exact host PATH failures recorded; `unit_test_shards check 3` exit 1 blocked by deleted workflow paths |
| Fleet repomod lint | Y (run, findings recorded) | `cd <stuff checkout> && uv run --offline repomod lint --repo laputa-systems/fx --checkout <worktree>` exit 1; 532 findings recorded by rule, including remaining scaffold candidate gates and inherited upstream platform findings |
