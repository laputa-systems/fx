# fx — Laputa fleet fork

Native Zig coding-agent harness, forked from [vercel-labs/fx](https://github.com/vercel-labs/fx). This fork is for the fleet's interactive terminal and ACP/CLI workflows, with `usr` as its primary consumer.

FX is a small native executable built with the owned Zig toolchain. It supports only the approved inference connections: OpenCode Go, OpenRouter, the Vercel AI Gateway with an API key, and loopback oMLX. The [charter](docs/charter.md) defines each one.

- [Charter](docs/charter.md): scope and non-goals.
- [Roadmap](docs/roadmap.md#status): current work and acceptance.
- [Development](docs/development.md): pinned toolchain and native checks.

Install a fork release through the pin in `usr`. Do not use the upstream installer for this fork. Upstream documentation and historical release behavior are available at [vercel-labs/fx](https://github.com/vercel-labs/fx) and [fx.sh/docs](https://fx.sh/docs); this fork removes the upstream features outside its charter.

Apache-2.0; see [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Original FX and its contributors retain attribution. Interface sounds by [cuelume](https://github.com/Danilaa1/cuelume).
