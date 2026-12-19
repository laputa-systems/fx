# FX F2 accounting live proof on fleet binary (2026-12-16)

Live proof of F2 inclusive accounting on the fork-built `-Dprofile=fleet`
binary, not upstream 0.0.20. Worktree
`/Users/example/repos/laputa-systems/fx/.work/wt/fx-f2-live`, branch
`lane/fx-f2-live-proof`, base `ac0f3abfb15d3f427bba82ce4ecdebbadffebdad`.
The only tracked change is this record. Scratch inputs and outputs are under
the worktree's ignored `.work/tmp` and are disposable.

## Binary identity and build

Host: macOS 27.2.1 (26B131), Darwin 27.2.0 arm64. Owned Zig:
`/Users/example/.local/bin/zig`, version `0.17.1`, sha256
`f8471d0deafcfceef54c881f4bff66cecd0380bb4e36732ff171d2aeff4c7b44`.

Command run from the worktree root:

```sh
TMPDIR="$PWD/.work/tmp" zig build -Doptimize=ReleaseSafe -Dprofile=fleet \
  --prefix "$PWD/.work/tmp/fx-fleet-release" --summary all
# EXIT:0; Build Summary: 8/8 steps succeeded; compile exe fx safe native 2m
```

Artifact used by the live run:

| Field | Value |
| --- | --- |
| Path | `.work/tmp/fx-fleet-release/bin/fx` (same bytes copied to `zig-out/bin/fx` after tests) |
| Version | `0.0.20` |
| Bytes | `15255344` |
| sha256 | `1aba50ddaa502cdb833fbf2943171efa7948980fafbf26fc34488305f290f9e4` |
| Fleet check | `strings -a` matches for `Vercel AI Gateway`: 0; `FleetProviderUnavailable`: 1 |

The live runner asserted this sha256 before starting and read `fx --version`
from the same path. A local unit-test build had overwritten `zig-out/bin/fx`
with a debug build earlier; the live binary was rebuilt to the dedicated
prefix above after that and hash-pinned. No earlier scratch attempt sent a
provider request: one attempt with ambient project/global rules failed locally
with `ContextCapacityExceeded` before auth helper execution or any network
call, and a local fail-auth preflight also sent nothing. No provider quota or
Extra Usage was consumed by either.

## Route, settings, environment, and fixture

Settings started from the generated `~/usr/tools/sync/fx-settings.json`
(sha256 `b50aaf14d3015678dbc677776a25e64d71dd0884b255b2939353651920596a`);
scratch copy sha256
`09e1c762226334ba0974803080c87cdb2e69d46065fc312ab275ebe5e127ab16`,
mode `0600` under `$FX_HOME/settings.json`. Provider `opencode-go`, model
`deepseek-v4.1-flash`, effort `high`, protocol `openai-chat-completions`,
`base_url` unchanged `https://opencode.ai/inference/go/openai/v1`, and the
generated command auth helper unchanged. No token was printed or recorded.

Scratch-only setting changes:

| Key | Value | Reason |
| --- | --- | --- |
| `providers.opencode-go.model_metadata.deepseek-v4.1-flash.context_window` | `20000` | Compaction trigger window |
| `providers.opencode-go.model_metadata.deepseek-v4.1-flash.max_output_tokens` | `4096` | Compaction trigger reserve |
| `auto_compact_percent` | `10` | Trigger threshold (1590 tokens; usable input 15904) |
| `max_agent_steps` | `12` | Let the multi-step task finish |
| `cache_warming` | `false` | No auxiliary ping spend |
| `session_titles` | `false` | No title auxiliary spend |
| `experimental.provider_usage` | `true` | Persist per-provider request ledger |
| `context` | `false` | Exclude ambient parent/global `AGENTS.md` (53,352 bytes / 14,173 tokens alone) that exceeded the 20k window before any request |
| `max_tool_result_bytes` | `16384` | Bound the `read_file` inline preview so the read turn fits and crosses the compaction point |
| `permission` | allow `read`, `glob`, `grep`, `edit`, `write`, `shell`, `bash`; deny `*`, `subagent`, `toolbox`, `web_fetch`, `web_search` | Deterministic tool execution without auto-review provider calls |
| `workspaces` | `{ "<scratch workspace>": { "enableAllProjectMcpServers": false } }` | Keep fixture workspace isolated |

Environment for the ACP process: `FX_HOME=<run>/fx-home`,
`TMPDIR=<run>/tmp`, `FX_SOUND=off`, `FX_AUTO_UPGRADE=0`,
`FX_DISABLE_KEYCHAIN=1`, `FX_HERDR=0`, `SHELL=/bin/sh`,
`FX_TRACE_LOG=<run>/trace.log`, `FX_TRACE_SCOPES` =
`session,context_compaction,stream,planner,command_auth,command_helper,config,agent,permission,acp`.
`FX_OPENCODE_SESSION`, `FX_MODEL`, `FX_PROVIDER`, `FX_EFFORT`,
`FX_AUTO_COMPACT_PERCENT`, `FX_MAX_AGENT_STEPS`, `FX_PERMISSION_MODE`,
`FX_TRACE`, `FX_TRACE_STDERR` were removed. Trace scope `gateway` is
neutralized to `planner` in fleet. Trace log: 54,132 bytes.

Fixture workspace (git initialized, one commit of `notes.txt` and
`check.py`): `notes.txt` 420 synthetic lines, 57,540 bytes, sha256
`e41a6076a3add284659d2809001ef43d973c5e92435d3aed419033382eb90b48`;
`check.py` sha256
`4ba7c80cc22590eaed1113db707befb141c550782ee91926484450c755ba595a`,
asserting `out/step1.txt`=`one`, `step2.txt`=`two`, `step3.txt`=`three`,
`step4.txt`=`four` and printing `check passed`. `out/` started empty.

Prompt (one ACP `session/prompt`, strict sequential instruction):

```text
Complete these steps in strict order. Use exactly one tool call per assistant turn and never batch or parallelize tool calls:
1. Read notes.txt completely with the read_file tool.
2. Write out/step1.txt containing exactly one line: one
3. Write out/step2.txt containing exactly one line: two
4. Write out/step3.txt containing exactly one line: three
5. Write out/step4.txt containing exactly one line: four
6. Run the command `python3 check.py` with the shell tool.
7. Reply with exactly: PROOF: f2 live proof complete
Do not modify notes.txt or check.py, and do not write any other files.
```

## Blocking product defect found: fleet `fx ask` aborts

The live proof ran through `fx acp` because `fx ask --json` on the same
fleet ReleaseSafe binary aborts deterministically before any model request:

```sh
# Scratch FX_HOME with generated settings shape, auth command replaced by
# `exit 1` for offline reproduction; cwd is an empty scratch directory.
FX_HOME="$PWD/.work/tmp/fx-f2-cli-ask-repro/fx-home" TMPDIR="$PWD/.work/tmp" \
  .work/tmp/fx-fleet-release/bin/fx ask --json -- hello
```

Result: process killed by SIGABRT (`returncode -6`; shell exit `134`), empty
stdout, stderr:

```text
thread 21579330 panic: attempt to use null value
Cannot print stack trace: stack tracing is disabled
```

Root cause (reported only; not fixed in this proof lane, since product fixes
beyond accounting reconciliation are out of scope): fleet builds select
`provider_set.Set{ .configured_fn = configuredBundle }` with an empty
`.gateway` bundle (`src/builtins/providers.zig:26-28`), while
`AskContext.init` in `src/core/cli/cli_ask.zig:1080-1082` unconditionally
unwraps `cfg.provider_set.gateway.fx_search.?`. The ACP server uses
`cfg.provider_set.gateway.fx_search` as an optional field
(`src/acp/server.zig:1534`) and therefore works on fleet. CLI-reported
`fx ask --json` usage was therefore not obtainable; ACP-reported usage is the
protocol surface reconciled below. This is a real fleet ask-path defect for
follow-up, not an accounting-reconciliation defect.

## Protocol result vs task acceptance

ACP initialize returned `protocolVersion: 1`, `agentInfo` name `fx`, title
`fx`, version `0.0.20`, `authMethods: []`. `session/new` returned session
`3QU0O5568CBo` with config options provider `opencode-go`, model
`deepseek-v4.1-flash`, mode `auto`, effort `high`. `session/prompt` returned:

| Item | Result |
| --- | --- |
| JSON-RPC error | `null` |
| `stopReason` | `end_turn` |
| `usage` | `{"totalTokens":127263,"inputTokens":114595,"outputTokens":12668,"cachedReadTokens":59520,"thoughtTokens":7351}` |
| Prompt elapsed | 132,107 ms |
| ACP child process exit | code `0`, signal `null` |
| Stderr | 0 bytes |
| ACP updates | 877 events recorded (`events.jsonl`) |
| Quota / Extra Usage | no quota signal; not killed; no Extra Usage enabled |

Task/file-effect check, run independently after the ACP process exited:

| Check | Result |
| --- | --- |
| `out/step1.txt` | `one\n` (exact expected) |
| `out/step2.txt` | `two\n` (exact expected) |
| `out/step3.txt` | `three\n` (exact expected) |
| `out/step4.txt` | `four\n` (exact expected) |
| `out/` entries | exactly `step1.txt`, `step2.txt`, `step3.txt`, `step4.txt` |
| `/usr/bin/python3 check.py` in workspace | exit `0`, stdout `check passed` |
| `notes.txt` / `check.py` | sha256 unchanged; inputs unchanged |
| Session `turn_end` / tool calls | 10 tool calls all `success`: 5 `read_file`, 4 `write_file`, 1 `shell` (`python3 check.py` exit 0) |
| Final assistant turn text | exact `PROOF: f2 live proof complete` |

Strict prompt-compliance caveat: the concatenated ACP `agent_message_chunk`
stream also contains startup skill-catalog notices and two earlier assistant
preambles (`I'll start by reading notes.txt.` and `Continuing step 1: reading
the remaining lines of notes.txt so the file is fully covered.`), and the
model made five `read_file` calls rather than one because the 16 KiB preview
elided middle lines. Thus file-effect acceptance is met and the final
assistant turn is exact, but a strict "no other assistant text / one read
call" reading of the prompt is not clean. Protocol acceptance is separate and
passed.

## Per-request provider usage

Values below are provider usage recorded for each request in the FX provider
ledger (`providers.open` entries across the 20 `set usage` snapshots, joined
to each `model_call` row's `generation_id`). All 20 calls matched one ledger
request exactly on input and output (0 mismatches, 20 unique ids). Raw wire
SSE capture was not used: the fleet profile requires the exact
`opencode.ai` base URL and rejects a loopback recording proxy with
`FleetEndpointNotApproved`. Session JSONL `model_call` rows contain only
`input_tokens` and `output_tokens`; they do not carry cache or reasoning
fields. Per-request cache/reasoning therefore come from the provider ledger
snapshot mapping, not from `model_call` rows. Cache hit rate is
`cache_read_tokens / input_tokens` (cached input is included in input).

| # | purpose | after_tool_step / step | generation_id | input | output | cache_read | reasoning | hit rate | elapsed ms | finish |
| --: | --- | ---: | --- | --: | --: | --: | --: | --: | --: | --- |
| 1 | turn | 0 | `gw-c816208afe30-33fc6a` | 3511 | 47 | 0 | 0 | 0.00% | 2532 | tool_calls |
| 2 | compaction | 1 | `gw-cb45b64dc76d-326b3a` | 8961 | 670 | 3456 | 8 | 38.57% | 5587 | stop |
| 3 | turn | 1 | `gw-c9a1a943d2a6-2e4353` | 4297 | 2133 | 3328 | 2040 | 77.45% | 18004 | tool_calls |
| 4 | compaction | 2 | `gw-cb45b64dc76d-326f60` | 11310 | 3251 | 4224 | 2768 | 37.35% | 26534 | stop |
| 5 | turn | 2 | `gw-c8162566d004-350f6f` | 4534 | 194 | 3328 | 120 | 73.40% | 2409 | tool_calls |
| 6 | compaction | 3 | `gw-cb45b64dc76d-3274c8` | 9477 | 1160 | 4480 | 736 | 47.27% | 9979 | stop |
| 7 | turn | 3 | `gw-c8ac676a4680-3196e2` | 4170 | 331 | 0 | 257 | 0.00% | 3912 | tool_calls |
| 8 | compaction | 4 | `gw-cb45b64dc76d-3277ae` | 8743 | 1200 | 4096 | 744 | 46.85% | 11025 | stop |
| 9 | turn | 4 | `gw-c816208afe30-340b51` | 4499 | 234 | 0 | 160 | 0.00% | 2898 | tool_calls |
| 10 | compaction | 5 | `gw-cb45b64dc76d-327a25` | 6362 | 724 | 4480 | 155 | 70.42% | 5957 | stop |
| 11 | turn | 5 | `gw-c816208afe30-340ce0` | 4572 | 88 | 0 | 28 | 0.00% | 1888 | tool_calls |
| 12 | compaction | 6 | `gw-ca5458d9534b-2ae002` | 5490 | 513 | 4480 | 0 | 81.60% | 4680 | stop |
| 13 | turn | 6 | `gw-c9a1a943d2a6-2e5432` | 4429 | 78 | 3328 | 18 | 75.14% | 1537 | tool_calls |
| 14 | turn | 7 | `gw-c816208afe30-340e34` | 4528 | 60 | 4352 | 0 | 96.11% | 4227 | tool_calls |
| 15 | compaction | 8 | `gw-c8ac676a4680-319d59` | 5434 | 580 | 4480 | 0 | 82.44% | 4646 | stop |
| 16 | turn | 8 | `gw-cb45b64dc76d-327e32` | 4524 | 87 | 0 | 27 | 0.00% | 1991 | tool_calls |
| 17 | compaction | 9 | `gw-cb45b64dc76d-327eae` | 5441 | 502 | 4480 | 0 | 82.34% | 4304 | stop |
| 18 | turn | 9 | `gw-cb45b64dc76d-328229` | 4472 | 41 | 3328 | 0 | 74.42% | 12435 | tool_calls |
| 19 | compaction | 10 | `gw-c8ac676a4680-31a227` | 5370 | 748 | 4352 | 273 | 81.04% | 6107 | stop |
| 20 | turn | 10 | `gw-cb45b64dc76d-3283bd` | 4471 | 27 | 3328 | 17 | 74.44% | 1241 | stop |

## Reconciliation

Sum of all 20 session JSONL `model_call` rows (input/output), separated by
purpose; turn-only and compaction-only cache/reasoning are attributed from the
same ledger mapping:

| View | Requests | input | output | cache_read | reasoning |
| --- | --: | --: | --: | --: | --: |
| JSONL `model_call` rows, all (turn + compaction) | 20 | 114595 | 12668 | absent in row schema | absent in row schema |
| JSONL rows, turn only | 11 | 48007 | 3320 | 20992 (ledger attribution) | 2667 (ledger attribution) |
| JSONL rows, compaction only | 9 | 66588 | 9348 | 38528 (ledger attribution) | 4684 (ledger attribution) |
| FX provider ledger total (settled 4 + open 16) | 20 | 114595 | 12668 | 59520 | 7351 |
| Session top-level `set usage`/D92 totals | — | 114595 | 12668 | 59520 | 7351 |
| ACP `usage` mapped (`inputTokens`, `outputTokens`, `cachedReadTokens`, `thoughtTokens`) | — | 114595 | 12668 | 59520 | 7351 |

Exact deltas:

- JSONL rows all vs FX ledger totals: input delta `0`, output delta `0`.
  JSONL `model_call` rows have no `cache_read_tokens`/`reasoning_tokens`
  fields, so those row columns are unavailable rather than zero.
- FX ledger total vs session top-level totals: deltas `0` on all five fields
  (`cache_write_tokens` is `null` everywhere, unreported by the provider).
- ACP reported usage vs FX ledger totals: deltas `0` on input, output,
  cache_read (`cachedReadTokens`), reasoning (`thoughtTokens`);
  `totalTokens 127263 = 114595 + 12668`.
- Ledger requests: 20 unique requests = 4 settled (`input 28079`, `output
  6101`, `cache_read 11008`, `reasoning 4816`) + 16 open (`input 86516`,
  `output 6567`, `cache_read 48512`, `reasoning 2535`). All 20 generation ids
  appear once; compaction rows are not double-counted in the ledger or ACP
  usage.
- Compaction trace sums for its 9 `compaction model call` lines: input `66588`,
  output `9348`, cache_read `38528`, exactly equal to the 9 compaction ledger
  rows (deltas 0). Trace `cache_read_tokens` values were 3456, 4224, 4480,
  4096, 4480, 4480, 4480, 4480, 4352; sum 38528.
- CLI-reported usage (`fx ask --json`): not measured; the fleet binary aborts
  in `AskContext.init` before sending (see blocker section). ACP usage is the
  protocol-reported surface and reconciles exactly.

## Compaction verdict

**Live automatic compaction ran: 9 committed compactions** on the fork fleet
binary (`origin=automatic`, `turn_id=1`, steps 2, 3, 4, 5, 6, 7, 9, 10, 11).
Trace records 20 `context_compaction event=decision` lines: 9 `decision=compact`
and 11 `no_op` (step 1 preflight, step 8 no compaction, plus post-compaction
no_op checks). Each `decision=compact` has matching `provider_start`,
`compaction model call`, `provider_completed`, `committed`, and `installed`
events; committed summary counts reached 9.

All 9 compaction calls entered the session ledger as provider-attributed rows:
9 `model_call` rows with `purpose=compaction`, provider `opencode-go`, distinct
`generation_id`s, input/output matching the provider ledger open snapshots and
trace sums exactly; cache_read/reasoning are present in the provider ledger
snapshots (per-request) and totals. Session totals and ACP usage equal the sum
of all rows including the 9 compaction rows, once each: compaction adds
`input 66588`, `output 9348`, `cache_read 38528`, `reasoning 4684`; turn rows
add `input 48007`, `output 3320`, `cache_read 20992`, `reasoning 2667`; sums
equal ledger and ACP totals exactly. No double count and no omitted compaction
usage.

## Cache statistics

From the per-request provider ledger attribution above:

| Statistic | Value |
| --- | --- |
| First turn (request #1) | `cache_read 0 / input 3511 = 0.00%` |
| Turn requests (11 total, including zeros) | rates 0.00%, 77.45%, 73.40%, 0.00%, 0.00%, 0.00%, 75.14%, 96.11%, 0.00%, 74.42%, 74.44% |
| Median across all turn requests | 73.40% |
| Steady-state turn requests (turn requests excluding the first; 10 total) | 77.45%, 73.40%, 0.00%, 0.00%, 0.00%, 75.14%, 96.11%, 0.00%, 74.42%, 74.44% |
| **Median steady-state turn cache hit** | **73.91%** (zero-hit turns included; mean 47.10%; nonzero turn hits 73.40%–96.11%, median 74.79%) |
| Compaction requests (9) | 38.57%, 37.35%, 47.27%, 46.85%, 70.42%, 81.60%, 82.44%, 82.34%, 81.04%; **median 70.42%** |
| All 20 requests median hit | 71.91% |
| Aggregate cache hit (total cache_read / total input) | `59520 / 114595 = 51.94%` |
| Resume / first resumed turn | not run; unmeasured |

Pattern: turn requests generally reused ~3.3k–4.4k cached input tokens after
the first call and after compaction summaries, but 5 of 11 turn requests
(#1 before any cache, and #7, #9, #11, #16 immediately after certain
compactions) reported `cache_read_tokens=0`; compaction requests themselves
reported partial prefix hits. Cache write tokens were not reported (`null`).

Session-affinity header observation: the generated auth helper writes
`$FX_HOME/.opencode-session`; it was absent before the prompt, created once
during the first request (`mtime 1797488175393`, length 37 bytes, sha256
`c0f22fa5bdb0e85f0143e3694b80f1688fb52cb1d9d5b90a267b82f5959fb9d1`), and
unchanged after the run. Trace has exactly one `command_auth event=run_started`
and one `event=token_delivered conn=7ecc68c3 gen=1` for all 20 requests
(credential lease reused in-process). The actual `x-opencode-session` header
value is not logged by the trace, so wire-level header stability is
unmeasured directly; persistence of one helper-generated session value for
the run is recorded.

## usr `fx-acp-supervisor.ts` double-count analysis (document only; `~/usr` not edited)

Inspected `/Users/example/usr/tools/pi-subagent-bridge/src/fx-acp-supervisor.ts`:

- Lines 30–38: `ModelCallPurpose = "turn" | "auxiliary"`; `TOKEN_KEYS`
  accepts `inputTokens`/`input_tokens`, `outputTokens`/`output_tokens`,
  `cacheReadTokens`/`cache_read_tokens`, `cacheWriteTokens`/
  `cache_write_tokens`, `reasoningTokens`/`reasoning_tokens`.
- Lines 86–88: `modelCallPurpose(value)` returns `"turn"` only for undefined
  or `"turn"`, so `purpose="compaction"` is classified `"auxiliary"`.
- Lines 127–137: `inclusiveUsage()` with ACP usage present sums all
  `purpose === "auxiliary"` session `model_call` rows and adds them to ACP
  usage (`usage_source: "acp+events"`).

Actual numbers from this live run:

| Quantity | input | output | cache_read | reasoning |
| --- | --: | --: | --: | --: |
| Fork ledger total (= ACP `usage` mapped, all 20 requests) | 114595 | 12668 | 59520 | 7351 |
| All 20 `model_call` rows sum | 114595 | 12668 | absent | absent |
| Turn-only rows (rows minus compaction) | 48007 | 3320 | absent | absent |
| Compaction rows (9, `purpose=compaction`) | 66588 | 9348 | absent | absent |
| usr `acp+events` inclusive usage | 181183 | 22016 | null | null |

Verdict: usr **double-counts compaction** on this fork once F2 makes ACP usage
inclusive. Since F2 ACP usage already equals all rows including compaction,
usr's addition of the 9 non-turn (`compaction`) `model_call` rows counts them
again: delta vs fork ledger is **+66,588 input** and **+9,348 output**
(+58.1% input, +73.8% output relative to the true 114,595/12,668 totals).
In addition, usr loses ACP cache/reasoning fields in normalization: ACP emits
`cachedReadTokens` and `thoughtTokens`, which are not in `TOKEN_KEYS`, so
`inclusive_usage` reports cache_read `null` and reasoning `null` even though
the fork ledger has 59,520 cached read and 7,351 reasoning tokens; the
session `model_call` rows cannot supply them because their schema has only
input/output. If ACP usage were absent and usr took its `events` fallback, it
would sum all 20 rows to 114,595/12,668 (matching fork input/output, no
double count), but cache/reasoning would still be null. Fixing the
compaction double count and ACP field aliases belongs to the usr follow-up;
nothing in `~/usr` was changed here.

## Spend itemized

One provider-backed ACP prompt was run (plus zero-cost local preflight/failure
checks). It produced 20 completed provider requests (`opencode-go` /
`deepseek-v4.1-flash` excluded model / high effort), zero failed/retried rows,
zero quota signals, zero `Extra Usage`; the run stayed on the included Go
allowance. Pricing is unavailable in the FX ledger for this configured
connection (`billing:null`, `price:{"unavailable":{}}` on all 20 entries;
USD/credits not reported), so monetary spend is unmeasured and token spend is
itemized below.

| Purpose | Requests | input | output | cache_read (subset of input) | reasoning (subset of output) |
| --- | --: | --: | --: | --: | --: |
| Turn | 11 | 48007 | 3320 | 20992 | 2667 |
| Automatic compaction | 9 | 66588 | 9348 | 38528 | 4684 |
| **Total** | **20** | **114595** | **12668** | **59520** | **7351** |

Total provider tokens `127263 = 114595 input + 12668 output`; cache_write
`null` (not reported). Per-request itemization is the table above. Hard cap
usage: **1 of 2 interactive prompts** consumed by a provider-backed prompt;
no second/resume prompt was sent.

## Exact commands and exit codes

| Command (cwd worktree root unless noted) | Exit | Result |
| --- | --: | --- |
| `TMPDIR="$PWD/.work/tmp" zig build -Doptimize=ReleaseSafe -Dprofile=fleet --prefix "$PWD/.work/tmp/fx-fleet-release" --summary all` | 0 | 8/8 steps; artifact sha256 `1aba50dd...` size 15,255,344 |
| `TMPDIR="$PWD/.work/tmp" node .work/tmp/fx-f2-live-acp.mjs` | 0 | Live run root `.work/tmp/fx-f2-live-acp-L1u6ch`; session `3QU0O5568CBo`; protocol `end_turn`; quota false; task files pass |
| `/usr/bin/python3 check.py` (cwd `<run>/workspace`) | 0 | `check passed` (also verified independently from the runner) |
| `FX_HOME="$PWD/.work/tmp/fx-f2-cli-ask-repro/fx-home" TMPDIR="$PWD/.work/tmp" .work/tmp/fx-fleet-release/bin/fx ask --json -- hello` | -6 (`SIGABRT`, shell `134`) | Fleet `fx ask` panic/null unwrap (scratch fail-auth settings); blocking defect documented above |
| `TMPDIR="$PWD/.work/tmp" zig build test-fx -Dtest-filter='session_usage' --summary all` | 0 | 67/67 tests passed |
| `TMPDIR="$PWD/.work/tmp" zig build test-fx -Dtest-filter='compaction' --summary all` | 0 | 316 passed, 2 skipped (318 total) |
| `/usr/bin/python3 .work/tmp/fx-f2-analyze.py .work/tmp/fx-f2-live-acp-L1u6ch` | 0 | Wrote `analysis.json`; 20 rows mapped, 0 ledger mismatches, 9 compactions, all deltas 0 |

Local deterministic F2 tests passed after the live run (the test build
recompiles a debug binary; the fleet artifact used live was hash-pinned to the
dedicated prefix and copied back to `zig-out/bin/fx` afterwards). Scratch
runner/analyzer details: `.work/tmp/fx-f2-live-acp.mjs`,
`.work/tmp/fx-f2-analyze.py`, `.work/tmp/fx-f2-live-acp-L1u6ch/` (all
ignored/disposable).

## Measured vs recorded vs unmeasured

- **Measured:** 20 provider-reported per-request usage records
  (`input_tokens`, `output_tokens`, `cache_read_tokens`, `reasoning_tokens`)
  recovered by joining `model_call.generation_id` to provider-ledger open
  snapshots; ledger totals and ACP `usage`; trace compaction decisions,
  commits, provider-start/completed and compaction request counts; file
  contents/hashes; `check.py` exit 0; ACP stop reason and child exit.
- **Recorded:** Session JSONL `model_call` rows (input/output only, 20 rows);
  20 `set usage` ledger snapshots (final 4 settled + 16 open); session totals;
  trace log (54,132 bytes); `events.jsonl` (877 updates); auth session file
  metadata/hash. No raw wire SSE or HTTP header values were recorded; loopback
  proxy capture is blocked by fleet endpoint admission (`FleetEndpointNotApproved`).
- **Unmeasured:** CLI `fx ask --json` usage (fleet ask abort); USD/credits
  spend and `billing` mode (`null`/unavailable in ledger); `cache_write_tokens`
  (provider returned null); exact wire `x-opencode-session` header value and
  HTTP status/response headers; resume/first-resumed-turn cache; remaining Go
  quota balance; strict "no other assistant text / single read call" prompt
  cleanliness (see caveat).

## Acceptance

| Item | Verdict | Evidence |
| --- | --- | --- |
| Accounting reconciled | Y | JSONL all-rows input/output 114595/12668 = FX ledger totals = ACP usage; ledger/ACP cache_read 59520, reasoning 7351 exact deltas 0; 20 unique requests, 4 settled + 16 open; no double count |
| Compaction live | Y | 9 automatic compactions committed and recorded as 9 provider-attributed compaction `model_call` rows; trace sums equal ledger compaction sums; included once in ledger and ACP totals |
| Cache measured | Y | Per-request provider cache_read/reasoning for all 20 requests from ledger snapshots; steady-state turn median 73.91% (0% first turn), compaction median 70.42%, aggregate 51.94%; resume skipped/unmeasured |

ACCEPTANCE: met — accounting reconciled Y; compaction live Y; cache measured Y

## Follow-up fix (2026-12-16): fleet `fx ask --json` without `fx_search`

Branch `lane/fx-f2-ask-fix`, base `52cc33ae9`, worktree
`.work/wt/fx-f2-askfix` under the repository. No live inference was used for
this fix.

Root cause: `AskContext.init` in `src/core/cli/cli_ask.zig` unconditionally
unwrapped `cfg.provider_set.gateway.fx_search.?`. Fleet's native provider set
has an empty `.gateway` bundle (`src/builtins/providers.zig`), so that field
is null. The ACP server already initializes its search runtime from the same
optional field (`src/acp/server.zig`), and the interactive app already passes
null in fleet (`src/main.zig`); the CLI ask init was the remaining unwrap.
Only one non-test unwrap of `fx_search` existed in `src/` (the cli_ask init;
the `src/acp/prompt.zig` one is inside a test helper).

Fix: `AskContext.init` now passes `cfg.provider_set.gateway.fx_search` itself
to `web_search_runtime.Runtime.init`, matching ACP. On fleet the configured
provider bundle reports `capabilities.fx_search = false`, so the search tool
stays absent (`web_search_backend == null`) and the run degrades to normal
JSON output instead of panicking. Upstream's gateway bundle still supplies
the provider and capability, so its ask path is unchanged. No profile gating
or accounting code changed.

Regression test: `fleet-profile fx ask JSON keeps well-formed output when
fx_search is absent` in `src/core/cli/cli_ask.zig`. It runs `runWithDeps`
with `--json --no-save hello` using a host-managed test credential. The
absent case clears the gateway bundle and asserts `web_search_runtime.provider ==
null`, `web_search_backend == null`, and a valid JSON result with exit code 0.
On upstream it also runs a present case asserting the provider and search
backend remain present and produces the same valid JSON. Under
`-Dprofile=fleet` the test aborted with SIGABRT before the fix and passes
after; it also passes under `-Dprofile=upstream`.

Deterministic before/after repro (no live request; scratch `FX_HOME` copied
from the generated settings shape with the provider command auth replaced by
`exit 1`, empty scratch cwd, built with `-Doptimize=ReleaseSafe -Dprofile=fleet`):

```sh
ROOT="$PWD"
mkdir -p .work/tmp/fx-f2-cli-ask-repro/fx-home .work/tmp/fx-f2-cli-ask-repro/work
jaq '.providers["opencode-go"].auth.command = ["/bin/sh", "-c", "exit 1"]' \
  ~/usr/tools/sync/fx-settings.json > .work/tmp/fx-f2-cli-ask-repro/fx-home/settings.json
chmod 600 .work/tmp/fx-f2-cli-ask-repro/fx-home/settings.json
(cd .work/tmp/fx-f2-cli-ask-repro/work && \
  FX_HOME="$ROOT/.work/tmp/fx-f2-cli-ask-repro/fx-home" TMPDIR="$ROOT/.work/tmp" \
  "$ROOT/.work/tmp/fx-fleet-after/bin/fx" ask --json -- hello)
```

| Build | Exit | Stdout | Stderr |
| --- | ---: | --- | --- |
| Fleet ReleaseSafe at base `52cc33ae9` (`fx-fleet-before`) | 134 (SIGABRT) | empty (0 bytes) | `panic: attempt to use null value`; stack tracing disabled |
| Fleet ReleaseSafe with fix (`fx-fleet-after`) | 1 | 384 bytes, one JSON object with `"exit_code":1` and `"error":"ConfiguredCommandAuthFailed"` | one skill-catalog notice line |

The fixed fleet binary now reports the offline auth failure as well-formed
JSON instead of aborting. Verification run: fleet and upstream `zig build`
exit 0; the regression test passes under both `-Dprofile=fleet` and
`-Dprofile=upstream`; `make lint` passes.
