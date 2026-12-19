# FX F4 fleet release artifacts (2026-12-16)

Local release production and end-to-end qualification for the fork fleet profile. Worktree
`.work/wt/fx-f4`, branch `lane/fx-f4-release`, base `ecd5263d1`. No product source changed.
Artifacts and scratch evidence stay under the ignored `.work/tmp`; nothing was tagged,
published, pushed to a release channel, or routed by usr.

## Verdict

**Release artifact set produced and qualified for all three supported targets; publication not
performed.** Three immutable fleet-profile `ReleaseSafe` archives, per-target provenance manifests,
and a sorted `SHA256SUMS` are in `/Users/example/repos/laputa-systems/fx/.work/wt/fx-f4/.work/tmp/fx-f4-release/`.
Every target has execution evidence with an explicit label: Darwin arm64 on the native host,
Linux arm64 in an arm64 container, and Linux x86_64 in a QEMU x86_64 system guest under TCG
emulation. The x86_64 target is not claimed native.

## Source, provenance, and pins

| Item | Value |
| --- | --- |
| Source revision (artifacts built from) | `c5d61cadad3e1d0262bc15f40031f2024bda7362` |
| Source branch / base | `lane/fx-f4-release` / `ecd5263d1` |
| Upstream base | `vercel-labs/fx` `ac9f0e85b6c0cfce9530242dcc0ffeb6e9332190` (FX `0.0.20`) |
| Version | `0.0.20` (`src/version.zig`) |
| `sources.lock.json` sha256 | `db8ed16fb9de9c48f68506fd06b4a2cd5f9ed5fddecc9b05439466ab41b51f26` |
| `sources.lock.json` input | `fx-upstream`, url `https://github.com/vercel-labs/fx/archive/ac9f0e85b6c0cfce9530242dcc0ffeb6e9332190.tar.gz`, size `22684713`, sha256 `6a0ebf9a2555940570c2bb81d42c0188342edb01ef4016c899e00802570af8bd`, license `Apache-2.0` |
| Compiler | Owned Zig `0.17.1` from `laputa-systems/zig-build`, tag `release-9572e4f3f4438a9abb2a97fb33c78e8488ad1e25` (`.github/tools.lock.json`) |
| Compiler asset sha256 | `de95c09fc7219f07bd263d99cd4090c29b95c9f141dede6426989949e6a9618d` (`zig-0.17.1-aarch64-apple-darwin.tar.xz`) |
| Compiler binary sha256 | `f8471d0deafcfceef54c881f4bff66cecd0380bb4e36732ff171d2aeff4c7b44` (`zig version` -> `0.17.1`; matches `.zig-version`) |
| Profile / optimize | `-Dprofile=fleet`, `-Doptimize=ReleaseSafe` for every target |
| Target floors | `x86_64_v3+adx+aes+pclmul`; `baseline+aes+sha2`; `apple_m1` with macOS deployment target `27.0` (`-Dtarget=aarch64-macos.27.0`) |
| Host | macOS 27.2.1 (26B131), Darwin 27.2.0 arm64, Apple M5 Max |

The release builder requires a clean tracked worktree and records the full `HEAD` SHA as
`source_revision`; `build_dirty` is `false`. The docs commit that records this evidence follows
the source revision, so the artifact source revision remains `c5d61cadad3e1d0262bc15f40031f2024bda7362`
(an ancestor of the lane tip and any merge commit).

The source SHA is `c5d61cadad3e1d0262bc15f40031f2024bda7362`; that is also the release tag name
component: `release-c5d61cadad3e1d0262bc15f40031f2024bda7362`. The tag is prepared but not created.
It should point at the source commit, which is an ancestor of the merge commit; the merge commit
SHA differs and is not the tag target. If the owner chooses to point the tag at the merge commit
instead, keep the same tag name and update the target SHA in the publish commands.

## Deltas from the requested shape and build-repos conventions

- Used the build-repos standard names: `fx-0.0.20-<target>.tar.xz` and
  `fx-0.0.20-<target>.manifest.json`, with Rust target triples `aarch64-apple-darwin`,
  `aarch64-unknown-linux-musl`, and `x86_64-unknown-linux-musl` instead of short Zig target names.
  Each archive's top directory is the archive stem and contains `bin/fx`, `LICENSE`, and
  `THIRD_PARTY_NOTICES.md`.
- Added `sources.lock.json` because the build-repos manifest requires `sources_lock_sha256` of
  `sources.lock.json` at the source commit. It pins the upstream source tarball with verified URL,
  size, and sha256.
- Fleet profile only. No upstream-profile comparison artifact is shipped: F4 is the fleet
  distribution, build-repos releases only the supported target set, upstream comparison was
  qualified in F1, and there is no consumer for an upstream artifact.
- No `.github/workflows/release.yml` was added. Local production uses `make release` over the
  XSH script `scripts/release.xsh`; the owner publishes the prepared assets with the commands
  below. This repo's workflow lock stays unchanged.
- Archive normalization: `ustar` tar, explicit sorted entry order
  (`LICENSE`, `THIRD_PARTY_NOTICES.md`, `bin`, `bin/fx`), uid/gid 0 with empty names, mtime epoch
  0, and `xz -6 -T1`. The manifest records `"deterministic": true`; rebuilding the same source
  commit reproduced both the binary and archive bytes exactly (below).
- `.work/` is excluded by `/Users/example/repos/laputa-systems/fx/.git/info/exclude` line 10
  (`git check-ignore -v .work/tmp/fx-f4-release .work/tmp/fx-f4-release.log` matches `.work/`).
  The repository `.gitignore` does not list `.work/`; it was left unchanged. Artifacts are not
  committed.

## Release artifacts

Directory: `.work/tmp/fx-f4-release/` (not committed).

| Target | Archive | Size | Archive sha256 | Binary size | Binary sha256 | Manifest sha256 |
| --- | --- | ---: | --- | ---: | --- | --- |
| `aarch64-apple-darwin` | `fx-0.0.20-aarch64-apple-darwin.tar.xz` | 5407656 | `30aca5732c1b944e208e9f5b0bf779aabd17769ca2195e0e227202d43f438e16` | 15255344 | `84dd56de1348d78363cfd9bf38327c5b05cd65e28d693052fa4d9e964073826b` | `3e1990b463576340f9a1cffcfb64070bf77154af7b19a239a2e86092fd1a8f2d` |
| `aarch64-unknown-linux-musl` | `fx-0.0.20-aarch64-unknown-linux-musl.tar.xz` | 5759184 | `6086a21894f021b43e3afb93bb817857ae4374b19a3f17aab43053bf76ceeb49` | 15371992 | `01936f32fc2b9a7b86c64904e6c7bf76d1d04ebd2b5d4de842707fc1a932da7f` | `b323e24abddfe6cface7412a417483e5bd093e7b4ad445d8f9c96354883878b7` |
| `x86_64-unknown-linux-musl` | `fx-0.0.20-x86_64-unknown-linux-musl.tar.xz` | 6187736 | `cc974551e86218709e515145c04d5659e0f5b0cd44e87860a052f06d1b02af9c` | 18325080 | `7d717bc5b50f6b33934749851be10f2e40fed7cf684a2b957debb1e8ffaa55d1` | `e93e86acb9348567de7ee23dfd05eef906f235ce51f57de692fb222b743684ab` |

`SHA256SUMS` sha256: `9f69fb1662910cb241d1fa5bafc7c52b5c1906b904afc3e6b160fabd02dbbe5d`.
`shasum -a 256 -c SHA256SUMS` exits 0 with all six assets OK.

## Provenance manifest contents

Each `fx-0.0.20-<target>.manifest.json` has the build-repos required fields and these provenance
fields:

- Required: `schema_version` (`1`), `product` (`fx`), `version` (`0.0.20`), `target`,
  `source_revision` (`c5d61cadad3e1d0262bc15f40031f2024bda7362`),
  `sources_lock_sha256` (`db8ed16fb9de9c48f68506fd06b4a2cd5f9ed5fddecc9b05439466ab41b51f26`).
- Artifact: `sha256` (archive), `size` (archive), `binary_sha256`, `binary_size`, `build_dirty`
  (`false`).
- `compiler`: `product` `zig`, `version` `0.17.1`, `repository` `laputa-systems/zig-build`,
  `release_tag` `release-9572e4f3f4438a9abb2a97fb33c78e8488ad1e25`, `darwin_asset_sha256`
  `de95c09fc7219f07bd263d99cd4090c29b95c9f141dede6426989949e6a9618d`, `binary_sha256`
  `f8471d0deafcfceef54c881f4bff66cecd0380bb4e36732ff171d2aeff4c7b44`.
- `source`: `repository` `laputa-systems/fx`, `revision` (source commit), `upstream_base`
  `ac9f0e85b6c0cfce9530242dcc0ffeb6e9332190`, `dirty` `false`.
- `upstream`: `repository` `vercel-labs/fx`, `base_revision`
  `ac9f0e85b6c0cfce9530242dcc0ffeb6e9332190`.
- `archive`: `format` `tar.xz`, `tar_format` `ustar`, `prefix` (archive stem), `members`
  `["LICENSE","THIRD_PARTY_NOTICES.md","bin/fx"]`, `mtime_epoch` `0`, `ordering`
  `explicit sorted path order`, `ownership` `uid 0, gid 0, empty names`, `compression`
  `xz -6 -T1`, `deterministic` `true`.
- `build`: `profile` `fleet`, `optimize` `ReleaseSafe`, `target` (Zig target), `cpu`, `flags`.

| Target | Zig target | CPU | Build flags |
| --- | --- | --- | --- |
| `aarch64-apple-darwin` | `aarch64-macos.27.0` | `apple_m1` | `-Doptimize=ReleaseSafe -Dprofile=fleet -Dtarget=aarch64-macos.27.0 -Dcpu=apple_m1` |
| `aarch64-unknown-linux-musl` | `aarch64-linux-musl` | `baseline+aes+sha2` | `-Doptimize=ReleaseSafe -Dprofile=fleet -Dtarget=aarch64-linux-musl -Dcpu=baseline+aes+sha2` |
| `x86_64-unknown-linux-musl` | `x86_64-linux-musl` | `x86_64_v3+adx+aes+pclmul` | `-Doptimize=ReleaseSafe -Dprofile=fleet -Dtarget=x86_64-linux-musl -Dcpu=x86_64_v3+adx+aes+pclmul` |

Buildlib verification check:

```sh
PYTHONPATH=/Users/example/repos/laputa-systems/buildlib/src python3 - <<'PY'
from pathlib import Path
import json
from buildlib import release, locks
lock = locks.load_sources('sources.lock.json')
release.verify_sha256sums('.work/tmp/fx-f4-release')
for p in sorted(Path('.work/tmp/fx-f4-release').glob('*.manifest.json')):
    m = json.loads(p.read_text())
    assert not [f for f in release.REQUIRED_MANIFEST_FIELDS if f not in m]
    assert m['schema_version'] == 1
PY
```

Result: `sources.lock` loaded (`fx-upstream`), `SHA256SUMS` verified, and all three manifests have
the required fields.

## Build and reproduction commands

```sh
cd /Users/example/repos/laputa-systems/fx/.work/wt/fx-f4
make release OUT_DIR="$PWD/.work/tmp/fx-f4-release"
# exit 0; runs xsh scripts/release.xsh "$PWD" "$PWD/.work/tmp/fx-f4-release"
```

The script builds each target in an isolated cache/prefix under `.work/tmp` with the fixed flags
above, stages `LICENSE`, `THIRD_PARTY_NOTICES.md`, and `bin/fx`, writes the manifest, and writes
and verifies `SHA256SUMS`.

Reproducibility attempt for `aarch64-apple-darwin`: a second independent clean build from the same
source commit `c5d61cadad3e1d0262bc15f40031f2024bda7362` used a fresh prefix, local cache, and
global cache under `.work/tmp/fx-f4-repro`:

```sh
TMPDIR="$PWD/.work/tmp/fx-f4-repro/tmp" FX_SOUND=0 \
  ZIG_GLOBAL_CACHE_DIR="$PWD/.work/tmp/fx-f4-repro/global" \
  zig build -Doptimize=ReleaseSafe -Dprofile=fleet -Dtarget=aarch64-macos.27.0 -Dcpu=apple_m1 \
  --prefix "$PWD/.work/tmp/fx-f4-repro/prefix" --cache-dir "$PWD/.work/tmp/fx-f4-repro/cache"
```

Exit 0. The rebuilt binary is byte-identical: both binaries are 15,255,344 bytes with sha256
`84dd56de1348d78363cfd9bf38327c5b05cd65e28d693052fa4d9e964073826b`. Re-running the normalized
archive steps on the rebuilt binary produced the same archive sha256
`30aca5732c1b944e208e9f5b0bf779aabd17769ca2195e0e227202d43f438e16`. The binary embeds
`git rev-parse --short=12 HEAD` (`c5d61cadad3e`) and the first-parent commit count, so a rebuild
from a different commit is expected to differ; this comparison matched because both builds used
the same clean source commit.

## Execution evidence by target

| Target | Evidence label | Environment | Commands and results |
| --- | --- | --- | --- |
| `aarch64-apple-darwin` | **Native host** (macOS arm64) | macOS 27.2.1, Darwin 27.2.0 arm64, Apple M5 Max; extracted release archive | `bin/fx --version` -> `0.0.20`, exit 0; `bin/fx --help` -> exit 0, 5,629 bytes; `bin/fx status --json` with a scratch `FX_HOME` omlx settings fixture -> exit 0, `model_source`: `omlx`; `file` -> Mach-O 64-bit arm64; `otool -L` -> only `/usr/lib/libSystem.B.dylib` |
| `aarch64-unknown-linux-musl` | **Linux arm64 container execution** (Docker `--platform linux/arm64` on the Apple Silicon host; Linux arm64 guest/kernel, not bare-metal host) | `alpine:edge` container, kernel `7.3.7`, `uname -m` `aarch64`; extracted release archive mounted read-only | `--version` -> `0.0.20`, exit 0; `--help` -> exit 0, 5,629 bytes; `status --json` with scratch omlx settings -> exit 0; `fx acp` JSON-RPC `initialize` -> result `protocolVersion: 1`, `agentInfo.version: 0.0.20`, `authMethods: []`, exit 0 |
| `x86_64-unknown-linux-musl` | **Emulated (QEMU system TCG guest)**; cross-compiled on Darwin; not native | `qemu-system-x86_64` 11.1.4, `-M q35 -accel tcg,thread=multi -cpu max,+invtsc -m 4096 -smp 4`, Alpine `alpine-virt-3.25.1-x86_64.iso`, kernel `7.3.9-0-virt` x86_64, CPU flags include `adx`; extracted release binary shared read-only through a vfat drive | `--version` -> `0.0.20`, exit 0; `--help` -> exit 0, 5,629 bytes; `status --json` with scratch omlx settings -> exit 0; `fx acp` `initialize` -> result `protocolVersion: 1`, `authMethods: []`, exit 0 |

Container/Rosetta note: the first x86_64 check under Docker `--platform linux/amd64` failed
before the binary ran with `rosetta error: bss_size overflow` (exit 133); Docker on this host uses
Rosetta, so the x86_64 evidence above is the QEMU system guest instead.

## Artifact gates

### Hard strings gate (`strings -a`, case-insensitive line counts)

| Target | `gateway` | `spark` | `grok` | `api.vercel.com` | `googleapis.com` | `accounts.google.com` | `apps.googleusercontent.com` | `google_oauth_client_secret` | `4117256784` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `aarch64-apple-darwin` | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `aarch64-unknown-linux-musl` | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `x86_64-unknown-linux-musl` | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |

Darwin `nm -a` hard-gate symbol scan: 374 symbols, 0 matching forbidden provider/retired names.

### Static linkage

| Target | `file` result | Linkage proof |
| --- | --- | --- |
| `aarch64-apple-darwin` | `Mach-O 64-bit executable arm64` | `otool -L`: only `/usr/lib/libSystem.B.dylib` |
| `aarch64-unknown-linux-musl` | `ELF 64-bit LSB executable, ARM aarch64, statically linked, stripped` | `PT_INTERP` none, `PT_DYNAMIC` none, `DT_NEEDED` 0; `python3 -m scripts.check_static_tls` -> 65,940 bytes of static TLS (budget 69,632) |
| `x86_64-unknown-linux-musl` | `ELF 64-bit LSB executable, x86-64, statically linked, stripped` | `PT_INTERP` none, `PT_DYNAMIC` none, `DT_NEEDED` 0; `python3 -m scripts.check_static_tls` -> 65,924 bytes of static TLS (budget 69,632) |

### Fleet oracle checks and targeted tests

- `TMPDIR="$PWD/.work/tmp/fx-f4-darwin-checks" node tools/code-mode/fleet_checks.mjs "$PWD/.work/tmp/fx-f4-extracted/aarch64-apple-darwin/fx-0.0.20-aarch64-apple-darwin/bin/fx"` -> exit 0, **11/11** checks passed against the extracted Darwin release artifact (verified binary sha256 `84dd56de...`): `toolbox-discovery`, `shell-mcp-filter`, `xsh-cli-composition`, `nested-permission-direct`, `nested-permission-toolbox-hidden`, `scout-no-shell`, `cancellation-nested-tree`, `session-resume-composed`, `fleet-web-fetch-denied`, `fleet-retired-toolbox-absent`, `headless-profile-narrowing`; `mode: deterministic-loopback`, `live: false`, 0 live jobs.
- `zig build test-fx -Dprofile=fleet -Doptimize=ReleaseSafe -Dtest-filter="fleet profile" --summary all` -> exit 0, `Build Summary: 13/13 steps succeeded; 54/54 tests passed`. This ran on source commit `c5d61cadad3e1d0262bc15f40031f2024bda7362`.
- `make lint` -> exit 0.

## Publish-ready commands (not executed)

The parent/owner runs these after moving or referencing the local artifact directory; no release
or tag exists yet. `SHA256SUMS` must verify before upload.

```sh
cd /Users/example/repos/laputa-systems/fx
artifacts=/Users/example/repos/laputa-systems/fx/.work/wt/fx-f4/.work/tmp/fx-f4-release
source=c5d61cadad3e1d0262bc15f40031f2024bda7362
tag="release-$source"
(cd "$artifacts" && shasum -a 256 -c SHA256SUMS)

# refuse a reused tag, then create it at the source commit (ancestor of the merge commit)
gh api "repos/laputa-systems/fx/git/ref/tags/$tag" >/dev/null 2>&1 && { echo "tag $tag exists"; exit 1; }
gh api repos/laputa-systems/fx/git/refs -f "ref=refs/tags/$tag" -f "sha=$source"

gh release create "$tag" \
  "$artifacts/fx-0.0.20-aarch64-apple-darwin.tar.xz" \
  "$artifacts/fx-0.0.20-aarch64-apple-darwin.manifest.json" \
  "$artifacts/fx-0.0.20-aarch64-unknown-linux-musl.tar.xz" \
  "$artifacts/fx-0.0.20-aarch64-unknown-linux-musl.manifest.json" \
  "$artifacts/fx-0.0.20-x86_64-unknown-linux-musl.tar.xz" \
  "$artifacts/fx-0.0.20-x86_64-unknown-linux-musl.manifest.json" \
  "$artifacts/SHA256SUMS" \
  --repo laputa-systems/fx \
  --target "$source" \
  --prerelease --verify-tag \
  --title "$tag" \
  --notes-file /path/to/release-notes.md
```

No usr production routing or pins were changed; F4 adoption in usr remains the parent step.
