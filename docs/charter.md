# FX fork charter

[The Fleet Creed](https://github.com/laputa-systems/stuff/blob/main/docs/charter.md) governs this fork.

FX is a deliberately diverged fork (`fork-diverged`), following the [Forge](https://github.com/laputa-systems/forge/blob/main/docs/charter.md) precedent. Optimize for source simplicity, build speed and iteration velocity, not for a small diff against upstream. Upstream is a source of fixes and ideas, carried by reviewed integration (see the `fx-rebase` skill), never a merge target that constrains the design.

Own a lean native coding-agent runtime for actual fleet use. The product boundary is permanent:

- Exactly four inference connections. Three use OpenAI Chat Completions: OpenCode Go, OpenRouter (zero data retention; the policy is owned by usr) and loopback oMLX. The fourth is the Vercel AI Gateway, with its own protocol, model catalog and permission reviewer, authenticated only by `AI_GATEWAY_API_KEY` or a `gateway_endpoint` key file. It is used only when explicitly selected; FX never retries the request through a different connection. A Vercel-issued **Token Pass-scoped Gateway API key** works through those same native inputs, without a shim, browser login or account tooling in FX. Only the Gateway can enforce the scope and prevent fallback to paid credits; FX does not infer key scope or promise that an ordinary key cannot bill. No unrelated provider, protocol, vendor sign-in or OAuth flow is in scope (MCP authentication is a separate retained contract).
- Retained: the interactive TUI (improving toward Pi parity), headless CLI and ACP, native subagents and worktrees, MCP, hooks, skills and `AGENTS.md`, Code Mode, sessions, resume and compaction, usage accounting, permissions and cancellation, images and clipboard.
- One build: native Linux x86_64 and aarch64 musl and macOS arm64, from the owned Zig toolchain and verified Buildlib inputs, shipped as immutable releases. There is no upstream build profile, SDK, Node-API, WebAssembly, browser host, npm distribution, automatic upgrade, vendor telemetry or feedback path.

[usr](https://github.com/joshuarli/usr) and [qwen4](https://github.com/joshuarli/qwen4) are the authoritative consumers. usr's typed policy owns provider, model, effort, tier and delegation selection and account constraints; FX enforces the admitted connections and does not duplicate that policy. FX is an alternative to Pi, not a mandate to retire it.

Preserve upstream's license and attribution. Preserve permission, scope, session and recovery contracts and the behavioral tests that cover retained surfaces. Delete code, tests, specs and tooling that only serve removed surfaces. A smaller tree that loses retained behavior or performance is not an improvement.

After the divergence campaign, maintain the fork on demand: consumer defects, performance regressions, necessary security fixes and selectively carried upstream fixes.
