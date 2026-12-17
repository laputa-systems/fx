# FX F2 usage accounting (2026-12-16)

Lane evidence for branch `lane/fx-f2-accounting` on base `d09ab5f8daabb1f184bda180aca6ce6f4b62edb7`.
This lane changes only FX source and this record; it does not edit `~/usr`, provider
gating/profile files, or the host checkout.

## Behavior

- `session_usage.Sink` is the single typed seam for model calls outside the agent
  turn loop. It takes `session_usage.Reply`, so the existing `recordReply` path
  records the provider ledger row, the D92 session totals, billing mode, price, and
  request id exactly as a turn reply does. Unknown usage stays null; nothing
  substitutes zero.
- Automatic compaction and both manual compaction surfaces record every completed
  compaction summary request through that sink with the provider label and
  billing source from the request. Automatic compaction adds its usage to
  `agent.turn_usage`; ACP and CLI prompt totals include it. ACP manual compaction
  no longer has a totals-only defer: each summary request is recorded at
  completion, and `compact_usage`/`usage_total` still include it.
- Auxiliary inference outside those loops now records with source: cache warming
  pings, permission auto-review, title generation (ACP async and synchronous
  `/rename`, CLI, and App), and vision provider calls. Child/subagent tool contexts
  override the parent sink with the child's own log/ledger recorder.
- No receipt type in `gateway/client.zig` changed. `Receipt` propagation was limited
  to existing completion receipts and `CompactorCaller`/title/vision results.

## Per-path classification

| Path | Classification | What happens now |
| --- | --- | --- |
| Main turn completions and response-language retry | Recorded with source | Each completed attempt reaches `recordReply` once with provider/billing and generation id; the retry regression records two attempts with distinct request ids and sums both in `agent.turn_usage`. |
| Automatic compaction summary | Recorded with source and prompt/turn total | `CompactorCaller.usage_sink` records each completion immediately (before parse/cancel outcome checks); `usage_total` points at `agent.turn_usage`; no separate totals-only path. Provider compaction and 401 replay record the completed attempt once. |
| Manual compaction, ACP | Recorded with source and prompt total | `handleManualCompact` sets `usage_sink` from `deps.record_usage`/`deps.ctx`, keeps `usage_total.add(compact_usage)`, and removes `SessionCallbacks.replyUsage(.{ .usage = compact_usage })` totals-only recording. The integration regression checks both prompt `usage_total` and the saved provider ledger row/generation id. |
| Manual compaction, App | Recorded with source | `app_agent_runtime.Runtime.compactWithActivity` sets `usage_sink` from its deps; there is no separate totals-only path. The App UI lifetime counters are not fed by this surface (listed below). |
| Cache warming pings | Recorded with provider source | `ArmInput`/`Warmer` retain the armed request's provider and billing; `takeReply()` returns a `Reply` with provider and billing but no request id, aggregated per disarm. `disarmCacheWarming` records it through `deps.record_usage`. A ping summary test now asserts provider `gateway`, billing `metered`, and `request_id == null`. |
| Permission auto-review | Recorded with source | `recordReviewUsage` runs immediately on every completed review response in `Reviewer.decide` (including read rounds and malformed answers) with reviewer provider label, credential-source billing, and completion receipt. `Classifier.withProvider` carries owner/sign-in into the routed request; ACP/CLI/App tool contexts pass their session sink, while subagents override with the child sink. Review retries that fail with no completion have no usage to record; completed retries are recorded individually and deduped by request id in the ledger. |
| Title generation, ACP/CLI/App | Recorded with source | Title requests retain their completion receipt. ACP async titles record under the session write mutex before the title early return (including failures/cancellation after completion); synchronous `/rename` records in a defer. CLI and App record the task reply when the active session id matches; missing or changed sessions trace `title_usage_not_saved` instead of silently dropping. The title regression covers cancellation after completion. |
| Vision provider calls | Recorded with source | `vision_executor` passes provider and usage sink to `image_provider.inspect`, which records a completed provider result before cancel/error checks. Search-tool `ToolUsage` remains separate (next row). |
| Provider/web-search inner tool usage | Separate counters, not session request ledger | Provider-hosted search results carry `ToolUsage` (`web_search_requests`, and token counts when the provider reports them) through `report_inner_tool_usage`. App counts search requests; ACP/CLI do not wire that callback. It is not converted into a `session_usage.Reply` because it has no portable per-request receipt/provider identity. |
| Subagent/child calls | Recorded with source | Each child completion reaches the child's `recordUsage` path and child log; `agent_adapter.Context.toolContext` replaces the inherited parent sink with the child recorder, so child permission/vision calls do not land in the parent's session. |
| Cache warmer close (`Warmer.free`) | Dropped, named residual | Closing a live warmer with uncollected pings still traces `cache_warming event=usage_dropped`; teardown has no session writer target. Normal request boundaries collect through `takeReply()`. |
| Direct TypeSafe Jev permission review | Named residual | The reviewer transport does not return a provider/source distinct from the session route, so attribution uses the owning session provider/credential source. |

## Native to ACP/CLI to usr reconciliation

### Native

- `session_usage` keeps two views in the same saved record: D92 session totals and
  the providers ledger. A reply with `Source { provider, billing, request_id, price }`
  adds or replaces a request in the ledger and moves totals by the same delta.
  Same provider + request id replaces the earlier counts; a reply without a request
  id (for example an aggregated cache-warming batch) settles directly into the
  provider/billing row. Missing counts remain null.
- `deps.record_usage` is wired by ACP (when the session sink keeps usage), CLI (when
  a v2 session exists), App (`session_persistence` v2), and children. Unsaved
  sessions have no ledger sink; they still keep turn totals where the host reports
  them.

### ACP prompt result

- `writePromptResponseWithUsage` (`src/acp/types.zig`) emits `usage` only when both
  `inputTokens` and `outputTokens` are known; otherwise it omits `usage` rather than
  inventing zero. Known fields are `totalTokens` (input + output), `inputTokens`,
  `outputTokens`, and optional `cachedReadTokens`, `cachedWriteTokens`,
  `thoughtTokens`.
- ACP `usage_total` is the sum of `session_rt.agent.turn_usage` for each main/report
  turn (which now includes automatic compaction and retries) plus manual
  `/compact` usage. Title, permission-review, vision, and cache-warming usage are
  recorded in the session provider ledger but are not part of this per-prompt
  `usage` object. `usage_update` carries only context window `used`/`size`.
- ACP `PromptProtocol.libfx` has camelCase fields
  (`inputTokens`, `outputTokens`, `cacheReadTokens`, `cacheWriteTokens`,
  `reasoningTokens`) and keeps `{}` when empty.

### CLI result

- `fx ask --json` `writeUsageJson` emits snake_case `input_tokens`,
  `output_tokens`, optional `cache_read_tokens`, and optional `cache_write_tokens`.
  It omits `reasoning_tokens` even when the provider reported it. Subagents have the
  same shape.
- CLI `usage_total` is fed by `takeTurnUsage` (main turn usage including automatic
  compaction). There is no CLI manual `/compact` path; title and tool auxiliary
  calls record to the session ledger when a v2 session exists.

### usr normalization (not edited in this lane)

- `~/usr/tools/pi-subagent-bridge/src/fx-acp-supervisor.ts` reads ACP `usage` with
  `TOKEN_KEYS` accepting `inputTokens`/`input_tokens`, `outputTokens`/`output_tokens`,
  `cacheReadTokens`/`cache_read_tokens`, `cacheWriteTokens`/`cache_write_tokens`,
  and `reasoningTokens`/`reasoning_tokens`. ACP emits `cachedReadTokens`,
  `cachedWriteTokens`, and `thoughtTokens`, so those three ACP fields are lost
  during supervisor normalization. The `totalTokens` field is not one of the
  supervisor keys either.
- The supervisor builds `inclusive_usage` by adding session-log `model_call` rows
  whose `purpose` is not `turn` (any non-turn purpose is mapped to `auxiliary`) to
  the ACP usage. Compaction calls now appear in ACP usage and still have
  `purpose: "compaction"` rows, so `usage_source: "acp+events"` double-counts
  compaction. Title, permission-review, vision, and cache-warming calls do not emit
  session `model_call` rows, so usr's `acp+events` total does not include those
  auxiliary calls even though FX's provider ledger does. If ACP usage is absent,
  usr sums all `model_call` rows as `events`.
- `~/usr/tools/pi-subagent-bridge/src/fx.ts` `fxUsage` spreads the selected usage
  object and adds `acp_usage` and `usage_source`; it does not remap field names.
- `~/usr/tools/pi-subagent-bridge/src/usage-record.ts` accepts snake_case and
  camelCase aliases plus `totalTokens`/`total_tokens`, and preserves unknown fields
  as null. It recognizes `cacheReadTokens`/`cacheWriteTokens`/`reasoningTokens` but
  not ACP's `cachedReadTokens`/`cachedWriteTokens`/`thoughtTokens`. CLI snake_case
  cache fields are recognized, while CLI `reasoning_tokens` is absent from FX
  output. Fixing these usr-side aliases and the compaction double count belongs to
  the usr normalization follow-up named in the roadmap.

## Verification

Commands ran from the worktree root with `TMPDIR="$PWD/.work/tmp"`.

- `zig build test-fx -Dtest-filter='session_usage' --summary all` — pass, 67/67 tests.
- `zig build test-fx -Dtest-filter='session_callbacks' --summary all` — pass, 50/50 tests.
- `zig build test-fx -Dtest-filter='compaction' --summary all` — pass, 316 passed, 2 skipped (318 total).
- `zig build test-fx -Dtest-filter='a compactor records each completed request' --summary all` — pass, exit 0.
- `zig build test-fx -Dtest-filter='ACP manual compaction records' --summary all` — pass, exit 0.
- `zig build test-fx -Dtest-filter='a language-mismatch retry records' --summary all` — pass, exit 0.
- `zig build test-fx -Dtest-filter='unknown usage keeps every count null' --summary all` — pass, exit 0.
- `zig build test-fx -Dtest-filter='a reply's usage reaches the session' --summary all` — pass, exit 0.
- `zig build test-fx -Dtest-filter='review records its usage' --summary all` — pass, exit 0.
- `zig build test-fx -Dtest-filter='title request retains' --summary all` — pass, exit 0.
- `make lint` — exit 0.
- `zig build` — exit 0.

The automatic compaction regression (`automatic compaction records its usage with
provider source and counts it in the turn total`) was observed failing before the
implementation with one recorded request instead of two (compaction was not
recorded/added), and passes after. The other new regressions cover the added
seams and pass; they were not all replayed against a clean base checkout.

## Named residuals

1. `Warmer.free` can still drop uncollected ping usage on session teardown and
   traces `cache_warming event=usage_dropped`.
2. Cache warming aggregates pings between disarms into one provider/billing reply
   with no request id; per-ping request ids are not preserved.
3. ACP/CLI/App title usage is not saved when no persisted v2 session exists or the
   active session changed before completion; each path traces
   `title_usage_not_saved`.
4. Direct TypeSafe Jev permission review uses the session route's provider and
   credential source for attribution.
5. Provider/web-search `ToolUsage` stays in tool counters, not the session usage
   ledger, and ACP/CLI do not surface it through `report_inner_tool_usage`.
6. App lifetime token counters (`total_input_tokens`/`total_output_tokens`) are
   updated from main-turn `report_usage`, not from ledger rows for manual
   compaction or auxiliary calls.
7. usr's `fx-acp-supervisor.ts` / `usage-record.ts` field aliases and compaction
   double counting are documented above and not changed in this FX worktree.
