# FX final cache measurement on the released fleet binary (2026-12-16)

Bounded live cache measurement of the released fork fleet binary after the session-affinity fix. Worktree
`/Users/example/repos/laputa-systems/fx/.work/wt/fx-final-cache`, branch `lane/fx-final-cache-measure`, base
`5c344d9a2` (`5c344d9a264d415147260e62868f3bed5cb5f0e3`). Only this record is tracked; scratch inputs and
runner outputs live under the worktree's ignored `.work/tmp` and are disposable. No product code, roadmap,
usr checkout, or main checkout was changed.

## Verdict

**One ACP session, 10 turns, 17 provider requests, 2 processes (main plus clean-EOF resume), 0 compactions,
0 auxiliary/warming calls, 0 quota or auth errors, included Go allowance only.** The session qualifies as a
cache-friendly long session: after the first turn loads 71,353 bytes of scratch repository context, the
remaining 9 turns are append-only small anchored edits and questions over a stable prefix with no rewrites,
no compaction, and no synthetic warming requests. Steady-state cache-read hit rate for provider-request turns
3+ is **median 99.598% (99.60%), min 99.2248%, 15/15 turns >= 99%**; aggregated by ACP prompt turn 3+ it is
median 99.533%, min 99.2248%, 8/8 turns >= 99%. First provider request is 0.00% cold (0 / 3,112) and the
first prompt turn is 53.53% while loading the three fixture files. First resumed provider request is 99.262%
and the first resumed prompt turn is 99.51%, against the recorded pre-fix FX 0% and Pi 96.77%. The >= 99%
steady-state gate is **met** on this qualifying long cache-friendly workload. Accounting reconciles exactly
from session JSONL rows, snapshot deltas, and ACP prompt usage; spend is itemized below. Recorded baselines
(usr short-context FX 97.66% / Pi 97.79%, F2 compaction-heavy fork 73.91%) were not rerun and are compared
with the workload differences stated below.

## Binary identity and asset verification

Release assets were verified against `SHA256SUMS` before extraction:

```sh
(cd /Users/example/repos/laputa-systems/fx/.work/tmp/fx-release-set && shasum -a 256 -c SHA256SUMS)
# exit 0: all six assets OK
```

The Darwin archive was extracted read-only to `.work/tmp/fx-final-cache-tools/` and hash-pinned:

| Field | Value |
| --- | --- |
| Archive | `fx-0.0.20-aarch64-apple-darwin.tar.xz` (sha256 `44df672a8da4929b959f4e3fd71a8138373137e75b4595b75676cbfc2d41a054`, manifest matches) |
| Extracted binary | `.work/tmp/fx-final-cache-tools/fx-0.0.20-aarch64-apple-darwin/bin/fx` |
| Binary bytes | `15255344` |
| Binary sha256 | `088d22ce3fd2491be7087876bdfc80cc41654a188a6e38b1f5562ad873b12d90` (matches release manifest `binary_sha256`) |
| Version | `0.0.20` (`fx --version` exit 0) |
| Manifest source revision | `5c344d9a264d415147260e62868f3bed5cb5f0e3` (`build.profile: fleet`, `optimize: ReleaseSafe`, `build_dirty: false`) |
| Compiler | Owned Zig `0.17.1`, binary sha256 `f8471d0deafcfceef54c881f4bff66cecd0380bb4e36732ff171d2aeff4c7b44` (manifest) |

No rebuild was needed; the live run used the published Darwin release archive extracted under `.work/tmp`.

## Scratch settings, environment, and cache-friendly workload

Scratch `FX_HOME/settings.json` started as a copy of generated `~/usr/tools/sync/fx-settings.json`
(2,184 bytes, sha256 `b50aaf14d3015678dbc677776a25e64d71dd0884b255b2939353651920596a`) and kept the generated
command auth helper byte-for-byte identical (asserted by the setup script). Scratch-only overrides, with final
settings sha256 `91427a4db6fa2a93cdd6f75d9a3081b8c91803c95c598150c234cb1eca2d5127`, mode `600`:

- `max_agent_steps: 8` (per-turn step bound).
- `permission`: allow `read`, `glob`, `grep`, `edit`, `write`, `shell`, `bash`; deny `*`, `subagent`, `toolbox`,
  `web_fetch`, `web_search` (deterministic execution without auto-review provider calls).
- `workspaces`: `{ "<scratch workspace>": { "enableAllProjectMcpServers": false } }` (fixture isolation).

Unchanged generated fields: provider `opencode-go`, model `deepseek-v4.1-flash`, protocol
`openai-chat-completions`, base URL `https://opencode.ai/inference/go/openai/v1`, effort `high`,
`permission_mode: auto`, `context: true`, `session_titles: false`, `auto_upgrade: false`, context window
`1000000`, max output `384000`, reasoning efforts `low/high/max`. `cache_warming` was not overridden (default
true), but FX's warmer skips non-Claude models and the trace recorded zero warming events (`cache_warming`
lines 0, no pings, no auxiliary `model_call` rows); no synthetic warming calls occurred. `auto_compact_percent`
was not overridden (default 80; trace `compact_at_tokens=492800`).

Environment for both ACP processes was constructed explicitly with scratch `HOME`, `FX_HOME`, `TMPDIR`,
`SHELL=/bin/sh`, `FX_AUTO_UPGRADE=0`, `FX_DISABLE_KEYCHAIN=1`, `FX_HERDR=0`, `FX_SOUND=off`, no
`FX_OPENCODE_SESSION`, and trace scopes `session,context_compaction,stream,planner,command_auth,command_helper,config,agent,permission,acp,cache_warming`.
`PATH` put a scratch `opencode` shim first that logs each `opencode auth export opencode` invocation and serves
a scratch token JSON copied from the real export (token never printed or recorded; the scratch token JSON was
removed after the run). No loopback proxy was used; fleet endpoint admission requires the exact `opencode.ai`
base URL.

Scratch repository fixture (git initialized, one commit) and acceptance:

| File | Initial size | Lines | Initial sha256 | Final check |
| --- | ---: | ---: | --- | --- |
| `calc.py` | 16,284 B | 340 | `337b694c8907a2e66b36470b5274a20d8a031d37e6bde347f38b4d481e2a532c` | 16,469 B, sha256 `9d3cc562cc32b7daee17e3b1d965d5d7537ffb3a403ef9b2410b78c97200993c`; appended `f1`..`f6` present |
| `guide.md` | 29,799 B | 247 | `3f1a325be57626c2827c1ef1a10f03c8f4706baca9bcf869f0f97b5afe676603` | unchanged sha256 |
| `reference.txt` | 25,270 B | 257 | `7ad25ca2af2708aebbe5a50a43f9a69cffc7cbac220913ea2b7fe89a982ec00f` | unchanged sha256 |
| `check.py` | 177 B | 9 | `48ddf0a0973bddb9e8c85f0b3d251e5df5cb0ee635005f41fc77faed9bed760e` | `python3 check.py` exit 0, `check passed` |

The single session `TO4zkrogJm_A` ran through `fx acp` in two processes:

1. Process 1: `initialize`, `session/new` on the scratch workspace, then 8 sequential `session/prompt` turns
   (`P1`..`P8`). `P1` read `calc.py`, `guide.md`, and `reference.txt` in full with three parallel `read_file`
   calls and appended `f1`; `P2`, `P4`, `P6`, `P7` used one anchored `edit_file` call each (`old_string "# END"`)
   to append `f2`..`f5`; `P3`, `P5`, `P8` were tool-free questions over the appended functions. All turns
   stopped with `end_turn` and exact expected replies (`TURN1 OK`, `TURN2 OK`, `TURN3: 28`, `TURN4 OK`,
   `TURN5: -1`, `TURN6 OK`, `TURN7 OK`, `TURN8: 105`). Process 1 then received stdin EOF and exited cleanly.
2. Process 2: fresh `fx acp` process, `initialize`, `session/resume` on the same session and workspace (no
   history replay), then 2 sequential `session/prompt` turns (`R1` appended `f6` via one `edit_file`; `R2`
   answered `RESUME2: 106`). All turns stopped with `end_turn` and exact expected replies. Process 2 exited
   cleanly on stdin EOF.

The 10 session turns are `P1`..`P8`, `R1`, `R2`; the 17 provider requests include 3 `read_file` calls, 6
`edit_file` calls, and 8 final text/tool replies. The workload qualifies as a cache-friendly long session:
the first turn establishes a stable ~71 KB repository context (~22.8k tokens of prompt by the second request,
~23-25k tokens through the rest of the session) and every later turn appends a small message, edit, tool result,
or answer without rewriting earlier content, changing the tool schema, or compacting. No synthetic
cache-warming calls were made; every provider request belongs to a real task turn. The initial context load is
visible in the first two requests and excluded by the turns 3+ steady-state definition, as recorded below.

## Exact commands and exit codes

| Command (cwd worktree root unless noted) | Exit | Result |
| --- | ---: | --- |
| `(cd /Users/example/repos/laputa-systems/fx/.work/tmp/fx-release-set && shasum -a 256 -c SHA256SUMS)` | 0 | 6/6 assets OK |
| `tar -xJf /Users/example/repos/laputa-systems/fx/.work/tmp/fx-release-set/fx-0.0.20-aarch64-apple-darwin.tar.xz -C .work/tmp/fx-final-cache-tools` | 0 | Extracted verified Darwin asset |
| `shasum -a 256 .work/tmp/fx-final-cache-tools/fx-0.0.20-aarch64-apple-darwin/bin/fx` | 0 | `088d22ce3fd2491be7087876bdfc80cc41654a188a6e38b1f5562ad873b12d90` |
| `.work/tmp/fx-final-cache-tools/fx-0.0.20-aarch64-apple-darwin/bin/fx --version` | 0 | `0.0.20` |
| `node .work/tmp/fx-final-cache-tools/run-live.mjs --setup` | 0 | Scratch fixture, settings, shim, token export prepared; settings auth helper unchanged |
| Offline `fx status --json` with scratch `FX_HOME` (`env -i ...`) | 0 | model `deepseek-v4.1-flash`, effort `high`, auth `configured provider`, permission_mode `auto`, endpoint `https://opencode.ai/inference/go/openai/v1`, `mcp.servers=[]`, `hooks.enabled=false` |
| Offline `fx config list --json` with scratch `FX_HOME` | 0 | 37 entries; one unknown key `auto_upgrade` from generated settings shape (no effect on run) |
| Deterministic generated-helper preflight (inline Node script, two separate helper processes plus env override) | 0 | Both invocations returned same session `852A8FE3-3981-4872-BD0F-E4B21250A7C8`; file mode 600, 37 B; override wins and leaves file unchanged |
| `node .work/tmp/fx-final-cache-tools/run-live.mjs --live` | 0 | One ACP session + clean-EOF resume; 17 provider requests; both processes exit 0; no quota/auth error; fixture check passed |
| `(cd .work/tmp/fx-final-cache-live/workspace && /usr/bin/python3 check.py)` | 0 | `check passed` |
| Offline analysis of `report.json` / session JSONL (inline Node script; wrote `analysis.json`) | 0 | 17/17 snapshot deltas match model_call rows; 10/10 prompt aggregates match ACP usage; all deltas 0 |

Scratch runner, report, analysis, traces, and session log are under `.work/tmp/fx-final-cache-tools/` and
`.work/tmp/fx-final-cache-live/` (disposable). The session log is
`.work/tmp/fx-final-cache-live/fx-home/sessions/v2/TO4zkrogJm_A/log.jsonl` (79,969 bytes, sha256
`bf0e0063a6a730b85441a1b01fdc39710cb7db9c205f14534f2878b7a2c094f8`).

## Measurement method and accounting

Session JSONL v2 contains 17 `item:model_call` rows (all `purpose=turn`, all `outcome=completed`, provider
`opencode-go`, model `deepseek-v4.1-flash`, 17 unique `generation_id`s, 8 `start` and 9 `tool_calls` finishes),
17 cumulative `set usage` snapshots, 10 `turn_committed` events, 2 `closed` events, 9 `tool_call`/`tool_result`
pairs (3 reads + 6 edits), 6 `file_review` items, and 0 `compaction` rows. At this base the `model_call` row
schema persists `input_tokens` and `output_tokens` but not cache or reasoning fields (the known FX session-log
accounting gap). `cache_read_tokens` and `reasoning_tokens` per provider request were therefore recovered from
the same session JSONL's 17 cumulative `set usage` snapshots as consecutive deltas: each snapshot's
`input_tokens`/`output_tokens` delta matched the corresponding `model_call` row's values exactly (17/17
matches), pairing deltas to rows unambiguously. Per-turn `ACP session/prompt` result usage (`inputTokens`,
`cachedReadTokens`, `outputTokens`, `thoughtTokens`) matched the grouped JSONL rows exactly for all 10 turns
(10/10), and the aggregate across prompts equals the session final snapshot totals. `cache_write_tokens` was
`null` everywhere (provider unreported). Hit rate is `cache_read_tokens / input_tokens`; uncached input is
`input_tokens - cache_read_tokens`; cached input is included in input.

**Accounting one-line reconciliation:** sum of all 17 session JSONL `model_call` rows input/output
`378,455 / 1,237` = final `set usage` snapshot totals `378,455 / 1,237` (deltas 0) = sum of ACP prompt usage
`inputTokens 378,455 / outputTokens 1,237` (deltas 0), with per-request snapshot deltas matching rows 17/17,
cache-read deltas `354,432` = final snapshot cache-read `354,432` = ACP `cachedReadTokens 354,432`,
reasoning deltas `503` = final snapshot reasoning `503` = ACP `thoughtTokens 503`, and `totalTokens 379,692 =
378,455 + 1,237`.

## Per-request ("turn row") measurement

All 17 rows are `purpose=turn`, `outcome=completed`, provider `opencode-go`, model `deepseek-v4.1-flash`;
`step` is `after_tool_step_count`. Hit rates are shown to 2 decimals; medians use unrounded values.

| # | JSONL seq | Turn / prompt | Step | Finish | Input | Cache read | Uncached | Hit rate | Output | Reasoning |
| --: | --: | --- | --: | --- | --: | --: | --: | --: | --: | --: |
| 1 | 11 | 1 / P1 | 0 | tool_calls | 3,112 | 0 | 3,112 | 0.00% | 193 | 60 |
| 2 | 26 | 1 / P1 | 1 | tool_calls | 22,616 | 3,200 | 19,416 | 14.15% | 182 | 94 |
| 3 | 35 | 1 / P1 | 2 | stop | 22,816 | 22,784 | 32 | 99.86% | 31 | 25 |
| 4 | 46 | 2 / P2 | 0 | tool_calls | 22,908 | 22,784 | 124 | 99.46% | 158 | 70 |
| 5 | 55 | 2 / P2 | 1 | stop | 23,084 | 23,040 | 44 | 99.81% | 6 | 0 |
| 6 | 64 | 3 / P3 | 0 | stop | 23,133 | 23,040 | 93 | 99.60% | 47 | 39 |
| 7 | 73 | 4 / P4 | 0 | tool_calls | 23,241 | 23,168 | 73 | 99.69% | 112 | 24 |
| 8 | 82 | 4 / P4 | 1 | stop | 23,371 | 23,296 | 75 | 99.68% | 6 | 0 |
| 9 | 91 | 5 / P5 | 0 | stop | 23,415 | 23,296 | 119 | 99.49% | 29 | 21 |
| 10 | 100 | 6 / P6 | 0 | tool_calls | 23,507 | 23,424 | 83 | 99.65% | 96 | 6 |
| 11 | 109 | 6 / P6 | 1 | stop | 23,621 | 23,552 | 69 | 99.71% | 6 | 0 |
| 12 | 118 | 7 / P7 | 0 | tool_calls | 23,688 | 23,552 | 136 | 99.43% | 93 | 5 |
| 13 | 127 | 7 / P7 | 1 | stop | 23,799 | 23,680 | 119 | 99.50% | 6 | 0 |
| 14 | 137 | 8 / P8 | 0 | stop | 23,865 | 23,680 | 185 | 99.22% | 50 | 42 |
| 15 | 147 | 9 / R1 | 0 | tool_calls | 23,985 | 23,808 | 177 | 99.26% | 120 | 29 |
| 16 | 156 | 9 / R1 | 1 | stop | 24,123 | 24,064 | 59 | 99.76% | 6 | 0 |
| 17 | 165 | 10 / R2 | 0 | stop | 24,171 | 24,064 | 107 | 99.56% | 96 | 88 |

Totals: input `378,455`, cache read `354,432`, uncached input `24,023`, output `1,237`, reasoning `503`;
aggregate cache hit `354,432 / 378,455 = 93.6523%` (dragged by the two context-load requests in P1).

## Per-ACP-prompt-turn aggregate (secondary view)

| Prompt | Phase | Turn | Kind | Requests | Input | Cache read | Uncached | Hit rate | Output | Reasoning | Matches ACP usage |
| --- | --- | --: | --- | --: | --: | --: | --: | --: | --: | --: | --- |
| P1 | main | 1 | read+edit | 3 | 48,544 | 25,984 | 22,560 | 53.53% | 406 | 179 | yes |
| P2 | main | 2 | edit | 2 | 45,992 | 45,824 | 168 | 99.63% | 164 | 70 | yes |
| P3 | main | 3 | qa | 1 | 23,133 | 23,040 | 93 | 99.60% | 47 | 39 | yes |
| P4 | main | 4 | edit | 2 | 46,612 | 46,464 | 148 | 99.68% | 118 | 24 | yes |
| P5 | main | 5 | qa | 1 | 23,415 | 23,296 | 119 | 99.49% | 29 | 21 | yes |
| P6 | main | 6 | edit | 2 | 47,128 | 46,976 | 152 | 99.68% | 102 | 6 | yes |
| P7 | main | 7 | edit | 2 | 47,487 | 47,232 | 255 | 99.46% | 99 | 5 | yes |
| P8 | main | 8 | qa | 1 | 23,865 | 23,680 | 185 | 99.22% | 50 | 42 | yes |
| R1 | resume | 9 | edit | 2 | 48,108 | 47,872 | 236 | 99.51% | 126 | 29 | yes |
| R2 | resume | 10 | qa | 1 | 24,171 | 24,064 | 107 | 99.56% | 96 | 88 | yes |

All 10 turns matched the expected proof replies exactly and all prompt usage aggregates matched the grouped
JSONL rows and snapshot deltas exactly.

## Statistics, compaction, warming, and verdicts against recorded baselines

| Statistic | Measured value |
| --- | --- |
| First provider request (row 1) | cache read 0 / input 3,112 = **0.00%** (cold) |
| First ACP prompt turn (P1, 3 requests incl. 71,353 B reads) | 25,984 / 48,544 = **53.53%** |
| Second provider request (row 2, read results loaded) | 3,200 / 22,616 = **14.15%** |
| Third provider request (row 3, context-loaded) | 22,784 / 22,816 = **99.86%** |
| Requests 1-2 context-load uncached input | 22,528 tokens of the 24,023 total |
| Steady-state provider-request turns 3+ (15 turns, primary) | **median 99.598% (99.60%)**, min 99.2248%, max 99.8597%, 15/15 >= 99% |
| Steady-state ACP prompt turns 3+ (8 turns) | **median 99.533%**, min 99.2248%, 8/8 >= 99% |
| Total uncached input | **24,023** (input 378,455 - cache read 354,432) |
| Request count | **17** (17 turn; 0 failed/retried; 0 auxiliary; 0 compaction) |
| Compaction count | **0**; trace `context_compaction event=decision` 17 `no_op` (14 process 1 + 3 process 2), 0 `compact`; threshold 492,800 tokens, max request estimate ~25.4k tokens |
| Post-compaction turn hit rate | n/a (no compaction occurred) |
| Cache warmer | 0 `cache_warming` trace lines, 0 pings, 0 warmer rows; non-Claude model skipped natively; no synthetic warming activity |
| Tool work | 3 `read_file` (P1), 6 `edit_file` (P1/P2/P4/P6/P7/R1); all `tool_call` items success; `guide.md`/`reference.txt` unchanged |

**Workload qualification and >= 99% verdict.** Yes, this session qualifies as a cache-friendly long workload:
one persistent session with 10 user turns and 17 provider requests, a stable ~23-25k-token prefix after the P1
repository read, append-only edits/questions, no rewrites or compaction, and no warming calls. The steady-state
median **meets** the >= 99% gate: 99.598% across provider-request turns 3+ (15/15 >= 99%, min 99.22%) and
99.533% across ACP prompt turns 3+ (8/8 >= 99%). The only low-hit requests are the first two in P1 while the
initial repository context is fetched and cached (0.00% and 14.15%, aggregate P1 53.53%); from row 3 onward
every request reuses the previous prefix at >= 99.22%. Without the P1 context-load allowance, aggregate
session hit is 93.65% (24,023 uncached of 378,455 input).

Recorded baselines (not rerun; Pi was not rerun):

| Source | Recorded baseline | Workload caveat |
| --- | --- | --- |
| usr cache qualification 2026-12-16 (recorded) | FX **97.66%** median, Pi **97.79%** median (short-context; Pi first resumed turn 96.77%) | 7-turn FX main + 3-turn resume, max FX prompt 6,880 tokens, no FX compaction; neither harness reached 99% on every steady turn |
| FX F2 live proof 2026-12-16 (recorded) | Fork steady turn median **73.91%** in a compaction-heavy 20-request run (9 automatic compactions; first turn 0%, five turn requests 0% after compactions) | 20k context window forced 9 compactions; post-compaction cold hits dragged the median |
| This measurement (live) | **99.598%** median provider-request turns 3+, **99.533%** median prompt turns 3+, min 99.2248%, 0 compactions | Long stable context after P1 reads 71,353 B; append-only 10-turn session; 2 initial context-load requests low |

The comparison to the recorded baselines is directional, not an apples-to-apples benchmark: this run is a
long stable-context workload with no compaction, whereas usr's baseline was short-context and F2's was
compaction-heavy under a 20k window. Under the stated gate only for long cache-friendly workloads, this run
meets >= 99%; it does not show that every short-context or compaction-heavy workload reaches 99%.

## Session-affinity stability and resume verdict

Deterministic generated-helper preflight (separate scratch `FX_HOME`, stub token shim, no provider calls):
invoking the generated auth command twice in separate helper processes returned the same session id
`852A8FE3-3981-4872-BD0F-E4B21250A7C8` both times, matching `$FX_HOME/.opencode-session` (mode 600, 37 bytes
with trailing newline, UUID shape), and setting `FX_OPENCODE_SESSION=override-session-id` emitted that override
while leaving the persisted file unchanged (3 shim invocations total). The helper honored the generated
command's persisted-id behavior verified in usr `0c8a82f9`.

Live session-affinity evidence on the fork fleet binary:

- Before the live run, `$FX_HOME/.opencode-session` was absent (`exists: false`).
- During process 1's first provider request the generated helper created it: content
  `63F28181-05FE-4F04-9347-499532D77229`, 37 bytes with trailing newline, mode `600`, mtime
  `1797496046199.6536`, sha256 `29583d01bd737f17e732c5693fc24ecf12fb3ff697c90461385f5952bf1ce514`.
  It was byte-for-byte identical after process 1's 14 main requests, before the resume, and after process 2's
  3 resumed requests (same mtime, unchanged across every turn and across the process boundary).
- Helper invocation count from the `opencode` shim invocation log: 2 total lines, one per process (process 1
  PID `98675`, process 2 PID `99682`); process 1 invoked it once, process 2 invoked it once, and 0 invocations
  occurred between processes. Trace `command_auth` confirms one `run_started` and one `token_delivered` per
  process (1/1 in each trace). `FX_OPENCODE_SESSION` was unset, so both processes used the same persisted id
  from `$FX_HOME/.opencode-session`.
- Exact wire `x-opencode-session` header values were not captured: fleet endpoint admission rejects loopback
  recording proxies (`FleetEndpointNotApproved`), and FX's trace logs auth lifecycle but not header values.
  Stability evidence is therefore the persisted-file content/mtime across all turns and resume, one helper
  invocation per process, deterministic helper preflight, and the resumed cache hit below rather than a raw
  wire capture.

Resume (clean EOF exit, fresh process, same session):

| Item | Result |
| --- | --- |
| Process 1 exit | code `0`, signal `null` after stdin EOF (14 provider requests, 8 prompt turns `end_turn`) |
| Process 2 initialize | protocol `1`, agent info `fx` `0.0.20`, no error |
| Process 2 `session/resume` | error `null`, same session `TO4zkrogJm_A`, workspace unchanged, no history replay |
| Process 2 prompt turns | `R1` (`RESUME1 OK`) and `R2` (`RESUME2: 106`), both `end_turn`, exact replies |
| Process 2 exit | code `0`, signal `null` after stdin EOF (3 provider requests, 2 prompt turns) |
| First resumed provider request (row 15, `R1` step 0) | 23,808 / 23,985 = **99.262%** |
| First resumed ACP prompt turn (`R1`, 2 requests) | 47,872 / 48,108 = **99.51%** |
| Second resumed turn (`R2`) | 24,064 / 24,171 = **99.557%** |
| Recorded regression baseline | Pre-fix FX first resumed turn **0%** (fresh per-process header), Pi **96.77%** (recorded usr cache qualification, not rerun) |
| Verdict | **Resume cache recovered**: first resumed request/turn preserves the cache with no 0% cold read, matching the expected persisted helper-id fix |

## Spend itemized

One session, 17 provider inference requests on `opencode-go` / `deepseek-v4.1-flash` / effort `high`, all on
the included Go allowance; no Extra Usage purchases, no quota/auth error (`stopped_by_quota: false`,
`stopped_reason: null`), no failed/retried/auxiliary rows. Budget cap: 17 of 30 provider requests used (13
headroom unused; hard stop would have been 30 or first quota signal).

| Purpose | Requests | Input | Cache read (subset) | Uncached input | Output | Reasoning (subset) |
| --- | --: | --: | --: | --: | --: | --: |
| Task turns (`purpose=turn`) | 17 | 378,455 | 354,432 | 24,023 | 1,237 | 503 |
| Automatic compaction (`purpose=compaction`) | 0 | 0 | 0 | 0 | 0 | 0 |
| Auxiliary / cache warming / title / review | 0 | 0 | 0 | 0 | 0 | 0 |
| **Total** | **17** | **378,455** | **354,432** | **24,023** | **1,237** | **503** |

Total provider tokens `totalTokens = 379,692 = 378,455 input + 1,237 output`; `cache_write_tokens = null`
(provider unreported in every snapshot). Monetary allowance/list cost is **unmeasured**: ACP usage carries
only token fields, the generated session log does not persist provider price rows without the experimental
provider-usage ledger, and raw SSE trailers were not captured because fleet endpoint admission blocks a
local recording proxy. No token, credential, or secret value is recorded in this document or committed; the
scratch token cache was removed after the run.

## Scope, named gaps, and unmeasured items

- **Scope:** only this evidence document was added on `lane/fx-final-cache-measure`; no product source,
  settings, roadmap, usr checkout, or main checkout edits. All scratch work is under ignored `.work/tmp`.
- **Unmeasured:** exact wire `x-opencode-session` header value and raw HTTP/SSE response headers (fleet blocks
  loopback recording proxies); monetary allowance/USD spend and provider price evidence (tokens itemized
  instead); live compaction cache behavior (not triggered: 0 compactions; the F2 recorded compaction-heavy
  baseline remains the only compaction evidence); Claude-model cache-warming behavior (non-Claude model has
  no warmer events; zero synthetic warming calls); resume after unclean kill (only clean-EOF exit + resume was
  run).
- **Measurement method note:** `model_call` rows at this base do not persist cache/reasoning fields; this
  record uses same-session cumulative `set usage` snapshot deltas matched 17/17 to `model_call` row
  input/output and cross-checked 10/10 against ACP prompt usage, not an experimental provider-usage ledger or
  raw wire capture. Per-row cache values are therefore exact given the session JSONL's sequential snapshot
  stream, with the pairing validated by exact input/output delta matches.

## Acceptance

| Item | Verdict | Evidence |
| --- | --- | --- |
| Released fleet binary verified and used live | met | `SHA256SUMS` 6/6 OK; darwin archive extracted; binary sha256 `088d22ce...` matches manifest; version `0.0.20`; live ACP initialize version `0.0.20` |
| One cache-friendly long session, >= 6 turns append-only | met | Single session `TO4zkrogJm_A`; 10 ACP prompt turns / 17 provider requests; 8 main + 2 resumed; read+append-only edits/Q&A; fixture `check.py` exit 0; 6 functions appended; guide/reference unchanged |
| Request cap / quota behaviour | met | 17 of 30 requests used; 0 quota/auth errors; no Extra Usage; included Go allowance only |
| Per-turn input/cacheRead/hit rate, steady-state, first turn, uncached total, request and compaction counts | met | 17-row table and 10-turn aggregate table; steady turns 3+ median 99.598% (provider requests) / 99.533% (prompt turns); first request 0.00%; uncached 24,023; 17 requests; 0 compactions; post-compaction n/a |
| Verdict vs >= 99% target with workload qualification | met | Qualifies as cache-friendly long session; meets >= 99% (15/15 steady request turns >= 99%, min 99.22%); no warming tricks; recorded baselines compared with caveats |
| Session affinity/helper persistence and resume verdict | met | `.opencode-session` created once mode 600, unchanged content/mtime across all turns and resume; 1 helper invocation per process; deterministic helper preflight same id and override; clean-EOF exit + resume same session; first resumed request 99.262%, first resumed turn 99.51% vs pre-fix 0% / Pi 96.77% recorded |
| Accounting one-line reconciliation | met | JSONL rows `378,455/1,237` = snapshot totals = ACP prompt sums; cache `354,432` and reasoning `503` exact; snapshot deltas match rows 17/17; prompt aggregates match 10/10 |
| Spend itemized | met | 17 requests, input 378,455 (cached 354,432, uncached 24,023), output 1,237 (reasoning 503), total 379,692; monetary unmeasured noted; token never recorded |
| Exact commands and exit codes | met | Command/exit table above; all commands exit 0 |
| Scope: only evidence doc on lane branch, commit/push | met | No product code; only `docs/verification/fx-final-cache-measurement-2026-12-16.md`; branch `lane/fx-final-cache-measure` pushed before handoff; roadmap not edited |

Appendix: workload prompts were synthetic and reproducible: P1 read `calc.py`, `guide.md`, `reference.txt`
completely and append `def f1(x): return x + 11` via `edit_file` (`old_string "# END"`, `new_string` with
`# END` retained), reply `TURN1 OK`; P2/P4/P6/P7 append `f2(x): x * 3`, `f3(x): x - 7`, `f4(x): x * x + 1`,
`f5(x): 100 - x` the same way and reply `TURN2 OK`/`TURN4 OK`/`TURN6 OK`/`TURN7 OK`; P3/P5/P8 reply
`TURN3: 28`, `TURN5: -1`, `TURN8: 105` for `f1(5)+f2(4)`, `f3(f2(2))`, and
`f1(0)+f2(0)+f3(0)+f4(0)+f5(0)`; after clean EOF exit, fresh `fx acp` with `session/resume` sends R1 append
`f6(x): x * 2 + 5` reply `RESUME1 OK`, then R2 reply `RESUME2: 106` for `f4(3)+f5(4)`.

ACCEPTANCE: met
