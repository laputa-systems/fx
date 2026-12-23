# FX F2 provider stream diagnosis (2026-12-16)

Audit of the `chat_completions` SSE reducer's `ConflictingIdentity` checks against
OpenAI-compatible wire behavior, deterministic provider-shaped fixtures, and three
bounded tiny live FX jobs on OpenCode Go. No reducer false positive was demonstrated:
the reducer is unchanged, and its checks still reject changed identity, late tool
calls, duplicate in-delta tool indices, and decreasing or changed usage. The only
code change is a typed ACP stream-rejection error for `ConflictingIdentity`.

All commands ran from the lane worktree on `lane/fx-f2-stream-diagnosis` at base
`d09ab5f8d` with `TMPDIR="$PWD/.work/tmp"`. No usage-accounting files (`compaction`
or `session_usage`) were touched.

## Check audit

The OpenCode Go route uses `openai-chat-completions`.
`src/gateway/chat_completions_protocol.zig` emits `ConflictingIdentity` at four
sites: response identity (`accept_identity`), tool-call identity (`accept_tool_id`),
duplicate tool index in one delta (`accept_tools`), and usage monotonicity or
finality (`accept_usage`). The sibling Anthropic and Gemini reducers are not on this
route and are unchanged.

| Check and site | Legitimate-stream risk | Fixture verdict |
| --- | --- | --- |
| Response `id` identity, `accept_identity` at `:1215-1222`, called at `:1059` | Low. Omitted or `null` is ignored, present-then-absent and absent-then-present keep one id, and a changed non-empty id is contradictory. An empty `id` is refused as `InvalidChunk` at `:1217` by an explicit invariant, not as an identity conflict. Captured OpenCode Go streams repeat one constant `gw-...` id on every chunk. | Benign absent/null/late and repeated-id streams accepted; changed id on a later chunk or final trailer rejected as `ConflictingIdentity`; empty id rejected as `InvalidChunk`. |
| Response `model` identity, `:1061-1063` with `accept_identity` | Low. Missing, `null`, and empty-string models carry no identity; a different non-empty model conflicts. Captured streams repeat `deepseek-v4.1-flash` on every chunk. | Benign absent, null, and empty-model cases accepted; changed model on content or final trailer rejected as `ConflictingIdentity`. |
| Tool-call `id` at one index, `accept_tool_id` `:1226-1232`, called at `:1343` | Low. Empty or oversized ids are ignored and a late id is accepted. Captured tool streams carry the id once on the first fragment for an index and omit it on later argument fragments; repeating the same id is accepted. | Parallel and late-id streams accepted; changed id for the same index rejected as `ConflictingIdentity`. |
| Duplicate tool-call index within one delta, `accept_tools` `:1333-1339` | Unproven low risk, kept. Compliant streams give each parallel call its own index; captures use indices `0` and `1`, one per chunk. An aggregator that coalesced two fragments for one index into one delta array would trip this check, but no captured or documented provider emission does that. | Same-delta parallel calls at distinct indices and separate-chunk parallel calls accepted; duplicate index in one delta for two distinct calls rejected as `ConflictingIdentity`. |
| Tool-call index reuse after `finish_reason`, finished-phase check `:1076-1095` | None; a tool delta after the finish is late content. | Late tool call for index `0` after `finish_reason` rejected as `InconsistentFinishReason`; it is not an identity false positive. |
| Usage monotonicity and finality, `accept_usage` `:1382-1439`, conflict at `:1433` | Low for captured OpenCode Go behavior: usage arrives once on the `finish_reason` chunk and includes ignored extra metadata (`cost`, `opencode`, and token details); no progress usage trailer is sent. Cumulative progress usage, null progress usage, zero progress growth, and a final trailer are accepted. A provider that put placeholder usage on the `finish_reason` chunk and then changed it in a later trailer would conflict under the finality invariant; no such emission was observed. | Cumulative, null, zero-growth, finish-chunk, repeated-trailer, and captured usage shapes accepted; decreased `completion_tokens`, changed usage after a final observation, and lower `total_tokens` rejected as `ConflictingIdentity`. |
| Role-only first chunk and identity ordering, `accept` `:1030-1135` | None. A leading chunk with only `role: assistant` or `content: ""` and no id/model is accepted; identity may arrive later. Captures start with `role: assistant, content: ""`. | Leading role-only/null-identity streams accepted, including the captured shape. |
| Empty strings versus missing fields, `non_null`/`string`/`accept` paths | Low. Empty `content`, `reasoning`, `name`, `arguments`, `refusal: null`, empty usage objects, and null detail fields are accepted or ignored; empty model and empty tool id are ignored. Empty response id stays `InvalidChunk` by design. | Mixed empty/null/omitted stream accepted; empty response id rejected as `InvalidChunk` (not `ConflictingIdentity`). |
| `[DONE]` and EOF handling, `accept` `:1040-1044` and `consume_stream` | None. `[DONE]` after a finished choice completes; clean EOF after a finished choice also completes; a stream ending before any finish is incomplete. Captures end with a finished choice carrying usage and then `[DONE]`. | `[DONE]` termination accepted; finished choice followed by EOF without `[DONE]` accepted. |

## Deterministic fixtures

Added `test "chat completions provider stream fixtures separate benign variants from true identity conflicts"`
in `src/gateway/chat_completions_protocol.zig`. It feeds static `data:` SSE wires
through `consume_stream` with the reducer test harness.

- Benign fixtures (10): absent/late identity, null identity fields, empty strings and
  empty usage objects, cumulative progress usage with cached detail and repeated final
  trailer, null progress usage with final-only trailer, usage on the finish chunk with
  EOF and no `[DONE]`, zero progress usage growing to final usage, parallel tool calls
  in one delta with interleaved continuations, late and repeated tool id, and a
  sanitized fixture of the captured OpenCode Go shape (reasoning chunks, extra usage
  metadata, two tool indices, finish-chunk usage).
- Rejected fixtures (10): changed model on content, changed id on the final trailer,
  changed model on the final trailer, changed tool id at one index, duplicate tool
  index in one delta for two calls, late tool call after `finish_reason`
  (`InconsistentFinishReason`), decreased completion count, changed completion count
  after final usage, lower `total_tokens`, and empty response id (`InvalidChunk`).

All fixtures pass. Because every benign fixture was already accepted and every
conflicting fixture was already rejected, there was no before/after reducer change.

## Live capture

Earlier usr experiment artifacts under its no-longer-present `.work/tmp/fx-live*` and
`fx-followup-*` directories were not available, so bounded live capture was attempted
with a disposable recording loopback forwarder under the worktree's `.work/tmp`. Each
job used the fork debug binary, configured provider `opencode-go`, model
`deepseek-v4.1-flash`, effort `high`, the machine's existing OpenCode auth export,
`FX_TRACE_LOG` enabled, a synthetic git repository, and `max_agent_steps=3`. The script
stopped on any quota/429/402 signal; none occurred.

| Job | Prompt shape | Exit | Provider requests | Result |
| --- | --- | ---: | --- | --- |
| `text` | Reply with exactly one word `OK`, no tools | 0 | 1 HTTP 200, 8 events, 1811 bytes | `OK`; usage 1624/15, cache read 0; no conflict |
| `tool` | Call `read_file` on `a.txt` once | 0 | 2 HTTP 200, 32 events (7300 bytes) and 4 events (965 bytes) | Tool call at index `0`; final usage 3419/135, cache read 1536; no conflict |
| `parallel-tools` | Call `read_file` on `a.txt` and `b.txt` with two parallel calls | 0 | 2 HTTP 200, 25 events (5839 bytes) and 4 events (970 bytes) | Tool calls at indices `0` and `1`; final usage 3421/101, cache read 1536; no conflict |

Total: 3 tiny FX jobs, 5 provider requests, all HTTP 200, zero quota signals, zero
`stream_error`/`ConflictingIdentity`/`sse_consume_error` trace lines across the three
`FX_TRACE_LOG` files.

Observed provider wire shape across all five requests:

- Every chunk carries the same `id` (`gw-<hex>-<hex>`) and `model`
  (`deepseek-v4.1-flash`), with `choices[0].index` 0; the first chunk has
  `delta: {role: "assistant", content: ""}`.
- Content and `reasoning_content` stream as ordinary deltas.
- Usage appears on the `finish_reason` chunk itself, not on a separate `choices: []`
  trailer, and carries `prompt_tokens`, `completion_tokens`, `total_tokens`,
  `prompt_tokens_details.cached_tokens`, `completion_tokens_details.reasoning_tokens`,
  `cost`, and an `opencode` metadata object. The reducer ignores the extra fields.
- Tool calls carry `index`, `id`, `type`, and `function.name` on the first fragment for
  that index, then argument-only fragments with the same index. Parallel calls use
  distinct indices `0` and `1`; the stream ends with `[DONE]`.

The original 0.0.20 pilot's first conflicting field was not captured and these three
tiny live jobs did not reproduce the intermittent conflict. Capturing the original
field is therefore unproven within this budget: it remains unknown whether the original
stream emitted a genuinely conflicting id/model/tool/usage field or another
provider-side variation.

## Typed ACP stream-rejection classification

Contract change at the ACP boundary:

- `src/acp/jsonrpc.zig`: added `ErrorCode.conflicting_identity = -32002` in the
  implementation-defined server-error range, with a test that it is distinct from
  `internal_error`, `crash_loop`, `authentication_required`, and `invalid_params`.
- `src/acp/prompt.zig`: added `streamRejectionRpcError(err)` mapping
  `error.ConflictingIdentity` to `{ code: -32002, message: "ConflictingIdentity",
  data: { code: "conflicting_identity" } }`, used by `promptExecutionFailure` so turn
  failures are typed. The message remains `ConflictingIdentity`.
- `src/acp/server.zig`: the `promptWorkerMain` fallback catch checks
  `prompt_handler.streamRejectionRpcError(err)` so a raw error escaping prompt handling
  receives the same typed rejection; other unexpected errors keep the existing
  `internal_error` path and storage-fault message.

The reducer invariants, bounded retries, and stop-reason behavior are unchanged. A
conflicting stream still ends as a JSON-RPC error with no stop reason; a clean stream
still completes with `end_turn`, so protocol failure remains distinct from task
acceptance. Consumer note: a client matching the old `-32603` code for
`ConflictingIdentity` should match `-32002` and/or `data.code == "conflicting_identity"`
when adopting this fork; the message string is preserved.

Correction, 2026-12-23: the code is now `-32003`, because ACP v1 defines `-32002` as
"Resource not found". Match `-32003` or `data.code`; the results below predate the change.

Loopback ACP fixture (changed response model on chunk 2) before and after:

| Binary | Conflicting stream `session/prompt` response | Clean stream response |
| --- | --- | --- |
| 0.0.20 release pin (`sha256 76a25949...`) | `{"code":-32603,"message":"ConflictingIdentity"}`, `stopReason: null` | `error: null`, `stopReason: "end_turn"` |
| Fork worktree binary | `{"code":-32002,"message":"ConflictingIdentity","data":{"code":"conflicting_identity"}}`, `stopReason: null` | `error: null`, `stopReason: "end_turn"` |

Both loopback checks exited 0. New tests:

- `ACP classifies a provider stream identity conflict as a typed stream rejection`
  in `src/acp/prompt.zig`.
- `the conflicting-identity error code is a typed server error, not generic internal_error`
  in `src/acp/jsonrpc.zig`.

## Verification

| Command | Exit | Result |
| --- | ---: | --- |
| `TMPDIR="$PWD/.work/tmp" zig build test-fx -Dtest-filter='chat completions provider stream fixtures separate' --summary all` | 0 | 42/42 tests passed (41 import-anchor tests plus the named fixture test) |
| `TMPDIR="$PWD/.work/tmp" zig build test-fx -Dtest-filter='typed stream rejection' --summary all` | 0 | 42/42 tests passed |
| `TMPDIR="$PWD/.work/tmp" zig build test-fx -Dtest-filter='conflicting-identity error code' --summary all` | 0 | 42/42 tests passed |
| `TMPDIR="$PWD/.work/tmp" zig build test-fx -Dtest-filter='crash-loop' --summary all` | 0 | 48/48 tests passed (existing ACP and JSON-RPC error mapping tests) |
| `TMPDIR="$PWD/.work/tmp" make lint` | 0 | ReleaseSafe test-compile and watcher check passed |
| `node .work/tmp/fx-acp-conflict-check.mjs "$FX20_BIN"` (0.0.20 release pin) | 0 | Old `-32603` error recorded |
| `node .work/tmp/fx-acp-conflict-check.mjs "$PWD/zig-out/bin/fx"` | 0 | New `-32002` error and clean `end_turn` recorded |
| Live capture script invocations (jobs above) | 0 | 3 tiny jobs, 5 HTTP 200 provider requests, no quota or conflict |
