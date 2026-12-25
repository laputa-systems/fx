# Development

The fork targets the native CLI and ACP; see [charter](charter.md) and [roadmap](roadmap.md). Upstream's reference instructions at [the fork base](https://github.com/vercel-labs/fx/tree/ac9f0e85b6c0cfce9530242dcc0ffeb6e9332190) remain useful for code ownership and tests, not for fleet publishing or setup.

Install the compiler from the exact [tools lock](../.github/tools.lock.json) using the fleet [owned-tools acquisition](https://github.com/laputa-systems/stuff/blob/main/docs/fleet.md#acquiring-owned-tools) path. Verify `zig version` and the producer identity, not just the version string. No upstream installer, distro package setup, or host-global modifications in CI.

```sh
make lint
make build
make test
./zig-out/bin/fx --version
```

Make forwards `ZIG_FLAGS` to Zig; CI names a native musl target and fixed CPU floor explicitly. The Makefile is a thin entrypoint, not a second build graph. No formatting command or gate. CI runs the retained gate set in one `.github/workflows/ci.yml`: unit inventory and `scripts/unit_test_shards check`, `make lint`, public-surface and retained boundary checks, native amd64/arm64 unit shards and static musl builds (the shards and `other builds` together run what `make test` runs, so no job runs it whole), and the deterministic ACP/MCP/session/permission E2E subset with pinned Zig, CPython and Bun from `.github/tools.lock.json`. The unit-shard registry reads only the retained workflow (`UNIT_TEST_WORKFLOWS = (ci.yml,)`). New automation is XSH-first. No new Python scripts. The required E2E roster is `tests/e2e/ci-required-files.json`; `tests/e2e/ci-run-required.ts` runs it in four workers. The build job makes the static fx binary once for each architecture; the E2E job and the unit shards launch that binary (`-Dproduct-exe`), so no shard compiles fx itself.

Linux amd64/arm64 are the ordinary CI gate; native Apple silicon tests are separate and required before publishing that target. No macOS PR gating. No fork release is currently qualified. An unrun test is not a pass. Record exact failures and reasons here rather than broad skips.

### Packaging a qualified source

Run `make release XSH=/path/to/verified/xsh OUT_DIR=/path/to/new/output` from a clean checkout. The bootstrap accepts the owned XSH runtime pinned in `scripts/release-bootstrap.xsh`, verifies the locked Buildlib module archive and installs Zig from the exact host asset in `.github/tools.lock.json`, not from an existing PATH compiler. For offline assembly set `FX_RELEASE_BUILDLIB_ARCHIVE` and `FX_RELEASE_ZIG_ARCHIVE` to those pinned archives; the same length/digest checks still apply.

The command stages the three target artifacts, normalized tar.xz archives, per-target ABI/compiler provenance, and verified checksums. Building or packaging a target does not qualify it. Execute the appropriate native tests and retain per-target evidence before publication; notably, cross-compiled Apple silicon or Linux arm64 is not a native test. The entrypoint does not tag, publish, or update a consumer.

### Known failures

Known failures at revision `d09ab5f8d` (owned Zig 0.17.1 / CPython 3.15.1 / Bun 1.4.6-dev.eb788fcf, local macOS arm64 host and recorded in [the F0 gates record](verification/fx-f0-gates-2026-12-16.md)):

- E2E ACP timeouts on macOS; all three pass in hosted Linux CI: `acp: model-independent > ACP session/load of the active session keeps a working subagent, whose report arrives once it ends`; `acp: model-independent > ACP session/resume of the active session keeps a working subagent, whose report arrives once it ends`; `acp: model-independent > ACP session/load of the active session leaves an idle subagent usable with its conversation, and the turn's list names it`.
- E2E MCP on macOS; passes in hosted Linux CI: `fx mcp call > a shell's startup files never get the fx mcp call access an outer fx's command gave this fx` (`startup-seen.txt` ENOENT on host).
- E2E MCP HTTP (not in the restored subset): `modern MCP Streamable HTTP > fixed-length sse responses complete without waiting for the connection to close` (ECONNRESET).
- E2E CLI (not in the restored subset): `cli: help > fx ask help renders documented options through both aliases`; `cli: launch flags > --profile says it applies only to interactive sessions`; `cli: error handling > fx ask explains no-save resume conflicts before a model turn`.
- E2E files that still use the removed `local`/`remote` provider names (not in the restored subset): `configured-providers`, `mods`, `config-persistence`, `tui-custom-connection-errors`, `tui-effort-menu`, one case each in `tui-resume`, `gateway-stream-lifecycle` and `tmux-helpers`, and the TLA `configured_provider` drivers.
- `scripts.check_cli_shape`: `src/core/subagent/tool_host.zig:617: [env] FX_MAX_CONCURRENT_SUBAGENTS is not in scripts/cli_shape_registry.json`.
- `scripts/check_deprecated.py`: `std.fmt.allocPrint` at `src/core/subagent/tool_host.zig:13282`, `:13286`, `:13323`.
- `scripts/check-process-door-boundary.sh`: `src/core/subagent/tool_host.zig:13257` calls `std.process.run` outside `src/core/shared/process_group.zig`.
- `scripts.tests.test_check_public_surface`: `test_an_extract_folder_with_a_space_and_glob_characters_is_cut_as_text` fails under the local host bash warning environment.
- Full `make test`: local host run timed out after 1500s without a final summary; targeted `zig build test-other` (844/886 passed, 42 skipped) and `zig build test-fx -Dtest-filter=profile` (313/315 passed, 2 skipped) passed with sanitized PATH.
- Blocked retained gates: TLA+ models and drivers need a pinned JRE and offline `tla2tools.jar` v1.7.4 (sha256 `936a2620...`, not in Buildlib); MCP conformance needs pinned Node/npm and the isolated conformance package; session compatibility needs a pinned historical release binary (no external release download); real-path corpus and full E2E shards need pinned tmux/zsh/fish; Shellcheck needs a source-directive-compatible pinned tool (Buildlib `shuck` 0.2.8 exits 1 with `SC1091` on `scripts/check-public-surface.sh`); TSan nightly needs a scheduled/opt-in runner budget; live evals and live ACP need credentials.

Use a scratch home/worktree and loopback fixtures. Live checks must be bounded, explicitly authorized and limited to the approved provider route. The upstream release, CDN, SDK/npm and vendor publishing workflows are not active on this fork. Their source definitions are preserved in Git history at the recorded upstream base. No automated release or upgrade path should be enabled until F4.
