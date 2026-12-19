# FX F3 native composition qualification on the fleet binary (2026-12-16)

Local deterministic qualification of the fork `-Dprofile=fleet` binary for native tool composition. Worktree
`/Users/example/repos/laputa-systems/fx/.work/wt/fx-f3`, branch `lane/fx-f3-qualification`, base `8f5051ca3`.
This lane changes no product code. It adds the fork-specific harness adapter under `tools/code-mode/` and this
record. Scratch files stay under the ignored `.work/tmp`.

## Verdict

**Qualified on the measured deterministic oracles for the fleet binary.** All eight upstream composition
oracles pass against the fork fleet artifact using the same loopback workload and assertions, plus the two
fleet-specific additions (web_fetch deny before execution and absent retired-provider toolbox/MCP entries)
and a headless `--profile` narrowing check. The four-arm replay rerun passes 80/80 measured fork FX trials
with Pi baselines carried over as recorded values (Pi was not rerun). Live inference and live oMLX behavior
are unmeasured: 0 live jobs, 0 new spend.

## Environment and pins

| Item | Value |
| --- | --- |
| Date | 2026-12-16 |
| Worktree / branch / base | `.work/wt/fx-f3`, `lane/fx-f3-qualification`, `8f5051ca3` |
| Host | macOS 27.2.1 (26B131), Darwin 27.2.0 arm64, Apple M5 Max, 18 CPUs |
| Owned Zig | `/Users/example/.local/bin/zig`, version `0.17.1`, sha256 `f8471d0deafcfceef54c881f4bff66cecd0380bb4e36732ff171d2aeff4c7b44` |
| Fork build command | `TMPDIR="$PWD/.work/tmp" zig build -Doptimize=ReleaseSafe -Dprofile=fleet` |
| Fork build exit | 0 |
| Fork binary | `zig-out/bin/fx` |
| Fork binary version | `0.0.20` |
| Fork binary bytes | `15255344` |
| Fork binary sha256 | `1bbf2e2e2df74c2a8a110a2b49a743719f47993387488f964b5f57d70ff555b5` |
| Node / jaq | Node `v26.14.0`; `jaq` at `~/.local/bin/jaq` |
| XSH tools | Reused read-only from `~/usr`: `tools/code-mode/capture` and the pinned XSH runtime cache `~/.cache/usr-xsh`; `~/usr` was not edited |
| Upstream comparison | Recorded 0.0.20 binary qualification, `~/usr/docs/verification/fx-code-mode-qualification-2026-12-16.md` (sha256 `76a25949...`, probe 8/8, 160/160 trials) |
| Providers | Loopback scripted fixture on `127.0.0.1:8000/v1`, configured as approved fleet `omlx` (`auth: none`); fixture MCP stdio server; no live provider or model calls |

The fork binary sha differs from the F2 live-proof record because the base includes later commits, including
`ced435aef` (fleet `fx ask` JSON null `fx_search` unwrap). The binary was rebuilt from base `8f5051ca3` and
verified by sha256 and `--version`.

## Harness adaptation

The usr probe harness could not be pointed at the fork artifact unchanged:

- `~/usr/tools/code-mode/bench/fx_harness.mjs` `verifyFxBinary` rejects any binary whose sha256 is not the
  checked-in upstream 0.0.20 pin, so `sh tools/code-mode/probe check --fx`, `fx_checks.mjs` and `fx_bench.mjs`
  all refuse the fork binary before launch.
- `createFxHarness` hardcodes provider `fixture` and a random loopback port. Fleet rejects provider `fixture`
  by design and admits only the exact `omlx` connection `http://127.0.0.1:8000/v1` with `auth: none`.

Because usr could not be edited in this lane, a fork-specific adapter was added under `tools/code-mode/` and
reuses usr's fixture MCP server, workload plans, oracles, stats and harness primitives read-only:

| File | Purpose |
| --- | --- |
| `tools/code-mode/fleet_harness.mjs` | Verifies the fork binary (sha256, bytes, `--version` 0.0.20), launches sessions through the approved fleet `omlx` connection on `127.0.0.1:8000/v1`, and returns 404 for non-`POST /v1/` requests (an external host probe observed `GET /health` on port 8000 during benchmark runs; it is not an FX request). |
| `tools/code-mode/fleet_checks.mjs` | Same 8 oracle sessions and assertions as usr `fx_checks.mjs` with the fleet harness, plus `fleet-web-fetch-denied`, `fleet-retired-toolbox-absent` and `headless-profile-narrowing`. |
| `tools/code-mode/fleet_bench.mjs` | Runs the two FX arms of the usr four-arm workload/oracle with the fork binary and embeds the recorded Pi baseline rows from the usr qualification doc. |

No product source, settings, or `~/usr` file was changed. The adapter files are the only repository addition
besides this evidence record.

## Commands and exit codes

| Command | Exit | Result |
| --- | --- | --- |
| `TMPDIR="$PWD/.work/tmp" zig build -Doptimize=ReleaseSafe -Dprofile=fleet` | 0 | Built `zig-out/bin/fx`, 15,255,344 B, sha256 `1bbf2e2e...` |
| `TMPDIR="$PWD/.work/tmp" node tools/code-mode/fleet_checks.mjs "$PWD/zig-out/bin/fx"` | 0 | `11/11` checks passed (8 upstream oracles + 3 fleet checks); run twice with exit 0 |
| `TMPDIR="$PWD/.work/tmp" node tools/code-mode/fleet_bench.mjs "$PWD/zig-out/bin/fx" --reps 8` | 0 | Four-arm workload on fork FX arms: 80/80 trials valid, all oracles pass |
| `./zig-out/bin/fx ask --help` | 0 | Usage line contains `fx ask [--profile <name>] ...` |
| `./zig-out/bin/fx --help` | 0 | Top-level flag `--profile <name>` documented |
| `HOME=... FX_HOME=... ./zig-out/bin/fx --profile missing ask hi` | 1 | `fx ask: no profile named 'missing'. Profiles: agent, main` |
| `HOME=... FX_HOME=... ./zig-out/bin/fx --profile missing models` | 2 | `fx: --profile applies to interactive sessions and fx ask` |
| `TMPDIR="$PWD/.work/tmp" zig build test-fx -Dprofile=fleet -Doptimize=ReleaseSafe -Dtest-filter="a profile that lists a tool the run keeps behind toolbox keeps toolbox to reach it" --summary all` | 0 | `Build Summary: 13/13 steps succeeded; 42/42 tests passed` |

The probe equivalent was run as the direct Node adapter command above because `sh tools/code-mode/probe check --fx`
is hard-wired to the upstream pin check in usr; the adapter runs the same checks and records the same evidence
shape.

## Per-oracle verdict table

| Required oracle | Upstream 0.0.20 (recorded) | Fork fleet (measured) | Measured evidence |
| --- | --- | --- | --- |
| Toolbox progressive discovery | Pass | **Pass** | Initial request offered `edit_file, read_file, shell, toolbox, web_fetch, write_file`; `mcpToolsInInitialDeclarations: []`; initial declaration bytes `6426`, system prompt bytes `5157`, `<toolbox>` menu `481` bytes listing fixture server; search `308` bytes found `mcp_fixture_echo`; open `851` bytes listed it; run `121` bytes returned `toolbox-ok`; 3 toolbox calls all `success`; 4 provider requests; final `DONE`. |
| Shell-composed MCP via `fx mcp call` + shell filtering | Pass | **Pass** | Raw fixture `data` result `7646` bytes to model tool-result message `196` bytes (`output_delta` `120` bytes), filtered output `{"total":50,"kept":8}`; requests `2`; server calls `["data"]`; raw row payload absent. |
| XSH/CLI composition in one model round trip | Pass | **Pass** | Shell pipeline ran `~/usr/tools/code-mode/capture` with Node fixture piped to `jaq`; shell `success`; requests `2`; tool-result bytes `114`; output and final answer `{"exit_code":0,"total":50,"kept":8}`. |
| Nested permissions: direct-denied | Pass | **Pass** | Denied `mcp_fixture_touch` not offered; direct call returned `tool_permission_denied`; shell `fx mcp call mcp_fixture_touch ...` returned shell `error`, envelope `exit_code: 5`, message `fx mcp call: mcp_fixture_touch did not run. No MCP tool named mcp_fixture_touch is available to this agent.`; server `tools/call` count for `touch`: `0`; marker absent; requests `3`; both statuses `error`. |
| Nested permissions: toolbox-hidden | Pass | **Pass** | Same deny rule with `context_limits.mcp_selected_schema_bytes: 1`; toolbox returned `No tool named mcp_fixture_touch is in the toolbox. Use toolbox search to find it.`; shell `fx mcp call` refused with `exit_code: 5`; server `tools/call` for `touch`: `0`; marker absent. |
| Read-only scout profile gets no shell | Pass | **Pass** | Actual `~/usr/dotfiles/base/.fx/agents/scout/profile.json` tools `["toolbox","read_file","grep_files","glob_files","subagent"]`, `mcp_servers: []`; child offered only `read_file, toolbox`; shell and MCP not offered; both child shell attempts returned `Not executed`; child marker absent; server MCP calls `0`; parent saw report; final `PARENT_DONE SCOUT_OK`. |
| Cancellation during nested shell-composed long call | Pass | **Pass** | Shell `node slow_tree.mjs \| cat` recorded root/child/grandchild PIDs (7-process tree snapshot); SIGINT sent to FX PID only; FX exited `signal: SIGINT` (`code: null`), `timedOut: false`; survivors `[]`; delayed `after-cancel` file absent; requests `1`. |
| Session resume after composed call | Pass | **Pass** | First session `QSH15ZlZYY69` final `{"total":50,"kept":8}`; resumed session kept id `QSH15ZlZYY69`, requests `2`, history had prior prompt and composed result, MCP server call order `data` then `echo`, final `resume-ok`, exit 0. |
| Fleet web_fetch deny before execution | not in upstream probe | **Pass** | `web_fetch` offered; permission `web_fetch: deny`; direct call returned `tool_permission_denied` with status `error`; requests `2`; final `DONE`. No fetch executed. |
| Fleet retired-provider MCP/toolbox entries absent | not in upstream probe | **Pass** | Offered tools same 6, no `mcp_*`, no `web_search`; toolbox menu `481` bytes lists fixture server and retained skills; `retiredInMenu: []`, `retiredInDeclarations: []` checked against `gateway`, `grok`, `spark`, `google`, `codex`, `exa_search`, `fx_search`, `web_search`; toolbox open succeeded (`851` bytes); requests `2`; final `DONE`. |

Fleet-specific observations:

- A first `web_fetch` deny attempt used a loopback URL and returned the URL-policy message
  `web_fetch only fetches known public HTTP(S) URLs` before permission evaluation. The oracle was then run
  with public `https://example.com/denied` under `web_fetch: deny`, which returned `tool_permission_denied`
  before execution, proving the deny regression gate holds on the fleet binary.
- The toolbox menu in the fork run is `481` bytes versus upstream `125` because the scratch workspace sits
  under the fork worktree and discovers the fork repository skills (`fx-cli-shape`, `technical-writer`, `zig`)
  and `install_skill`. No retired-provider entry appears in the menu or declarations.
- Headless profile narrowing (`fx --profile scout ask`) was also measured deterministically against the
  loopback fixture: offered only `read_file, toolbox`, shell and MCP not offered; direct `shell` returned
  `Unsupported tool: shell`; toolbox `run shell` returned `No tool named shell is in the toolbox. Use toolbox
  search to find it.`; marker absent; requests `2`; final `DONE`. This exercises headless profile narrowing
  without a live oMLX endpoint.

## Four-arm replay benchmark

All fork FX rows are measured loopback replay on the same `pi_workloads.mjs` snapshot, prompts and oracles
via one interleaved schedule, 8 reps × 5 workloads × 2 FX arms = 80 trials, all valid. Pi rows are the
recorded baselines from the usr 0.0.20 qualification doc and were not rerun in this lane. Tokens are null for
every replay cell; no live inference was run.

### Per-workload medians (replay; tokens unmeasured)

| Workload | Arm | Source | Requests | Tool-result bytes | Delta requests vs 0.0.20 | Delta bytes vs 0.0.20 |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| explore | pi-conventional | recorded baseline | 2 | 2813 | 0 | 0 |
| explore | pi-hybrid | recorded baseline | 2 | 107 | 0 | 0 |
| explore | fx-conventional | measured fork fleet | 2 | 3001 | 0 | 0 |
| explore | fx-shell-composed | measured fork fleet | 2 | 221 | 0 | -1 |
| edit-test | pi-conventional | recorded baseline | 4 | 351 | 0 | 0 |
| edit-test | pi-hybrid | recorded baseline | 2 | 65 | 0 | 0 |
| edit-test | fx-conventional | measured fork fleet | 4 | 325 | 0 | 0 |
| edit-test | fx-shell-composed | measured fork fleet | 4 | 328 | 0 | 0 |
| multi-edit | pi-conventional | recorded baseline | 4 | 857 | 0 | 0 |
| multi-edit | pi-hybrid | recorded baseline | 2 | 61 | 0 | 0 |
| multi-edit | fx-conventional | measured fork fleet | 4 | 1158 | 0 | 0 |
| multi-edit | fx-shell-composed | measured fork fleet | 4 | 978 | 0 | 0 |
| diagnose | pi-conventional | recorded baseline | 3 | 2219 | 0 | 0 |
| diagnose | pi-hybrid | recorded baseline | 2 | 95 | 0 | 0 |
| diagnose | fx-conventional | measured fork fleet | 3 | 2407 | 0 | 0 |
| diagnose | fx-shell-composed | measured fork fleet | 3 | 351 | 0 | 0 |
| control | pi-conventional | recorded baseline | 2 | 18 | 0 | 0 |
| control | pi-hybrid | recorded baseline | 2 | 79 | 0 | 0 |
| control | fx-conventional | measured fork fleet | 2 | 61 | 0 | 0 |
| control | fx-shell-composed | measured fork fleet | 2 | 61 | 0 | 0 |

Measured fork wall/setup medians (local replay; final run, loadavg before `[3.513, 3.95, 4.31]`, after
`[4.333, 4.113, 4.362]`): explore conventional 161.177/19.669 ms, shell 166.921/19.506 ms; edit-test
144.683/20.163 and 211.65/19.538; multi-edit 233.462/19.873 and 271.329/21.145; diagnose 153.034/19.971 and
152.314/19.512; control 21.123/18.15 and 22.071/19.12. These are not directly comparable to the upstream
wall samples because host load differed; requests and tool-result bytes are the stable comparison.

Interpretation: the fleet binary reproduces the upstream FX request counts and tool-result byte medians on
every workload for both FX arms within the single-byte `duration_ms` envelope variance already noted in the
usr record (explore shell-composed 221 vs 222). The 0.0.20 shell-composition byte reduction holds on fleet:
explore 3001 to 221 bytes, diagnose 2407 to 351, multi-edit 1158 to 978. All workload tree/answer/oracle
checks pass with zero failed calls.

## Qwen4 contract spot-check (live oMLX unmeasured)

Observable without a live oMLX endpoint on the fleet binary:

| Surface | Result | Evidence |
| --- | --- | --- |
| Headless ask help | Present | `./zig-out/bin/fx ask --help` exit 0; usage starts `fx ask [--profile <name>] [--permission-mode ...` |
| Top-level help | Present | `./zig-out/bin/fx --help` exit 0; `--profile <name> Run an interactive session or fx ask in an agent profile from ~/.fx/agents or the repository's ...` |
| Missing profile in headless ask | Present and fails before model | `fx --profile missing ask hi` exit 1, two-line stderr `fx ask: no profile named 'missing'. Profiles: agent, main` |
| Flag scope for non-ask command | Enforced | `fx --profile missing models` exit 2, stderr `fx: --profile applies to interactive sessions and fx ask` |
| Headless profile narrowing with settings allowing shell | Pass | `headless-profile-narrowing` oracle: `--profile scout ask` offered only `read_file, toolbox`; both shell attempts refused; marker absent |
| Fixture test names in fleet test inventory | Present; targeted run passes | `profiles.zig`: `a profile that lists a tool the run keeps behind toolbox keeps toolbox to reach it` (targeted fleet test exit 0, 42/42 passed); `profiles.zig`: `the user's own profile sets the mode, and a profile without one inherits its parent's`; `tool_host.zig`: `a new subagent starts in the main profile unless its message names one, and the list says which` |

**Live oMLX is unmeasured:** no omlx server ran. Request contract fields (temperature 1.0, top_p 0.95, top_k
20, preserve_thinking true), 131072 context, 16384 max output, 900 s timeouts, live model/effort behavior and
qwen4 setup/install flows were not exercised in this lane. The loopback `omlx` fixture proves admission and
headless profile narrowing only.

## Gaps and unmeasured items

- Live inference, token usage, model quality and latency are unmeasured; all replay cells report `tokens: null`.
  No new provider spend was incurred: 0 live jobs run (allowance unused).
- Pi arms were not rerun, per lane instruction; their numbers are recorded baselines from the usr doc.
- Live oMLX endpoint behavior and qwen4 `setup.sh` install flow are unmeasured; see spot-check table.
- Linux native execution was not tested on this macOS host; the qualification is macOS arm64 native only.
- Full fork `make test` / `make lint` was not run; no product code changed. Only the targeted fleet profile
  fixture test and the qualification commands above were run.
- The adapter is a lane-local measurement aid under `tools/code-mode/`; usr's existing probe remains pinned
  to upstream 0.0.20 and was not modified.

## Roadmap Status paragraph

2026-12-16 F3 native composition qualification: the fork `-Dprofile=fleet` ReleaseSafe binary (base `8f5051ca3`, 15,255,344 B, sha256 `1bbf2e2e...`) passed all eight upstream composition oracles plus fleet web_fetch deny and absent retired-provider toolbox/MCP entries (11/11 checks, exit 0) using a loopback fixture configured as the approved `omlx` connection, and passed 80/80 four-arm replay trials on the two FX arms with request and tool-result medians matching the recorded upstream 0.0.20 rows (explore shell-composed 221 vs 222 bytes; others equal), while Pi arms remain recorded baselines from the usr qualification. Headless `--profile` narrowing is observable in fleet help, error surfaces and a deterministic scripted omlx profile session; live oMLX behavior, qwen4 setup, live inference and token metrics remain unmeasured (0 live jobs). Evidence and reproduction commands are in [the F3 qualification record](verification/fx-f3-qualification-2026-12-16.md).

## Outcome proof record

- **Deterministic fork qualification:** met: build exit 0, 11/11 checks exit 0 including all 8 required
  oracles and 2 fleet additions; recorded upstream comparison per oracle.
- **Four-arm replay:** met: `fleet_bench.mjs` exit 0 with 80/80 valid fork FX trials; Pi rows explicitly
  recorded, not measured; zero live spend.
- **Qwen4 contract spot-check:** met for observable headless surfaces without a live omlx endpoint; live
  omlx explicitly unmeasured.
- **Scope and constraints:** met: only this evidence doc and `tools/code-mode/fleet_{harness,checks,bench}.mjs`
  added; no product code or `~/usr` changes; lane branch only.
- **Gaps:** live inference/tokens/live oMLX/Linux and full test suite unmeasured, as listed above.

ACCEPTANCE: met with 11/11 deterministic oracle checks passing (8/8 upstream oracles: toolbox discovery,
shell-MCP bytes-to-model, XSH pipeline, nested permission direct, nested permission toolbox-hidden, scout
no-shell, cancellation kill-tree, resume identity; 2/2 fleet additions: web_fetch deny before execution,
retired-provider toolbox/MCP entries absent; 1/1 headless profile narrowing), 80/80 replay trials on fork
FX arms, and 0 live jobs.
