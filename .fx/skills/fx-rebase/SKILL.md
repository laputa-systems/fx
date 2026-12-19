---
name: fx-rebase
description: Carry selected upstream FX fixes into the Laputa fork without restoring deliberately removed providers, surfaces or tooling.
---

FX is deliberately diverged (see `docs/charter.md`). Upstream is a source of fixes, not a merge target; do not attempt a full rebase.

1. Read AGENTS.md. Fetch `upstream` (vercel-labs/fx) and `origin` main; record both exact tips and the last upstream SHA already reviewed (in the roadmap Status). Check active worktrees and PRs. Use current fork main or the agreed divergence integration head in an isolated worktree; prove the latter includes main or explicitly reconcile its unique changes without rewriting either branch.
2. Review the upstream range by change. Carry only fixes and features inside the charter boundary: the three Chat Completions connections and explicitly selected Vercel AI Gateway, TUI, CLI and ACP, subagents and worktrees, MCP, hooks, skills, Code Mode, sessions, accounting, permissions and native hosts. Port by hand or `git cherry-pick -x` so each carried commit records its upstream SHA. Never merge or graft the upstream tip. A Token Pass-scoped Gateway API key uses the existing native key input. Do not add shim, browser sign-in, account setup or fallback; keep usr in charge of provider and credential policy.
3. Keep deletions deleted. A carried change must not reintroduce a removed provider, protocol, OAuth flow, SDK, Node-API, WebAssembly, browser host, upgrade, telemetry, mods or vendor path, a `Profile` switch, or tests and tooling that only cover them. Audit entry points (build options, CLI flags, settings keys, slash commands, imports), not just filenames.
4. Verify with the owned Zig pin: `make lint`, `make test`, the retained E2E subset and the release strings gate. Classify the complete pinned range as carried, superseded, out of scope or concretely deferred; group a multi-commit change under one disposition, retaining its exact SHAs. Update the reviewed upstream SHA only after coverage, include qualification evidence by target, and verify the exact pushed SHA. Ship only verified immutable assets; update consumer pins only once the release is independently verified.
