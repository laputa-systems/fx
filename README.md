# fx — Laputa fleet fork

Native Zig coding-agent harness, forked from [vercel-labs/fx](https://github.com/vercel-labs/fx). This fork is for the fleet's interactive terminal and ACP/CLI workflows, with `usr` as its primary consumer.

The target distribution is a small native executable built with the owned Zig toolchain, supporting only the approved OpenCode and OpenRouter routes. It is not yet the qualified fleet build: the existing upstream provider code is retained until the compile-time profile and behavioral checks land.

- [Charter](docs/charter.md): scope and non-goals.
- [Roadmap](docs/roadmap.md#status): current work and acceptance.
- [Development](docs/development.md): pinned toolchain and native checks.

No release is qualified yet; keep using the existing verified usr pin until the fork's adoption gate passes. Do not use the upstream installer for this fork. Upstream documentation and historical release behavior are available at [vercel-labs/fx](https://github.com/vercel-labs/fx) and [fx.sh/docs](https://fx.sh/docs); not all upstream features will be in the fleet profile.

Apache-2.0; see [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Original FX and its contributors retain attribution. Interface sounds by [cuelume](https://github.com/Danilaa1/cuelume).
