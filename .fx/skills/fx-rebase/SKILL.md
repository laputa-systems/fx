---
name: fx-rebase
description: Carry selected upstream FX fixes into the Laputa fork without restoring deliberately removed providers, surfaces or tooling.
---

FX is deliberately diverged (see `docs/charter.md`). Upstream is a source of fixes, not a merge target; do not attempt a full rebase.

1. Read AGENTS.md. Fetch `upstream` (vercel-labs/fx) and `origin` main; record both exact tips and the last upstream SHA already reviewed (in the roadmap Status). Start from current fork main in a clean worktree under `.work/wt/`.
2. Review the upstream range by change. Carry only fixes and features inside the charter boundary: the three Chat Completions connections, TUI, CLI and ACP, subagents and worktrees, MCP, hooks, skills, Code Mode, sessions, accounting, permissions and native hosts. Port by hand or `git cherry-pick -x` so each carried commit records its upstream SHA. Never merge or graft the upstream tip.
3. Keep deletions deleted. A carried change must not reintroduce a removed provider, protocol, OAuth flow, SDK, Node-API, WebAssembly, browser host, upgrade, telemetry, mods or vendor path, a `Profile` switch, or tests and tooling that only cover them. Audit entry points (build options, CLI flags, settings keys, slash commands, imports), not just filenames.
4. Verify with the owned Zig pin: `make lint`, `make test`, the retained E2E subset and the release strings gate. Record carried and rejected upstream SHAs with the reason in the PR body, and update the reviewed upstream SHA in the roadmap Status. Verify the exact pushed SHA.
