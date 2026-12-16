# Development

The fork targets the native CLI and ACP; see [charter](charter.md) and [roadmap](roadmap.md). Upstream's reference instructions at [the fork base](https://github.com/vercel-labs/fx/tree/ac9f0e85b6c0cfce9530242dcc0ffeb6e9332190) remain useful for code ownership and tests, not for fleet publishing or setup.

Install the compiler from the exact [tools lock](../.github/tools.lock.json) using the fleet [owned-tools acquisition](https://github.com/laputa-systems/stuff/blob/main/docs/fleet.md#acquiring-owned-tools) path. Verify `zig version` and the producer identity, not just the version string. No upstream installer, distro package setup, or host-global modifications in CI.

```sh
make lint
make build
make test
./zig-out/bin/fx --version
```

Make forwards `ZIG_FLAGS` to Zig; CI names a native musl target and fixed CPU floor explicitly. The Makefile is a thin entrypoint, not a second build graph. No formatting command or gate. The initial gate builds and runs Zig tests and checks the committed unit-test inventory using the legacy upstream script with pinned CPython. New automation is XSH-first. No new Python scripts.

Linux amd64/arm64 are the ordinary CI gate; native Apple silicon tests are separate and required before publishing that target. The initial workflow is a scaffold, not a replacement for retained ACP, MCP, session, E2E, permission, fuzz and state-machine qualification; restore applicable gates in F0. No fork release is currently qualified. Known failures: none established for the fork at this revision; an unrun test is not a pass. Record exact failures and reasons here rather than broad skips.

Use a scratch home/worktree and loopback fixtures. Live checks must be bounded, explicitly authorized and limited to the approved provider route. The upstream release, CDN, SDK/npm and vendor publishing workflows are not active on this fork. Their source definitions are preserved in Git history at the recorded upstream base. No automated release or upgrade path should be enabled until F4.
