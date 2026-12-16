# FX fork charter

[The Fleet Creed](https://github.com/laputa-systems/stuff/blob/main/docs/charter.md) governs this fork.

Own a lean native coding-agent runtime for actual fleet use: interactive terminal, headless CLI and ACP, durable sessions, predictable tool execution, and efficient inference on OpenCode and OpenRouter. The primary consumer is [usr](https://github.com/joshuarli/usr), whose typed policy owns provider/model/effort selection, delegation and account constraints. FX is an alternative to Pi, not a mandate to retire it.

Build the executable with the owned Zig toolchain and verified Buildlib inputs; ship only fleet-supported native artifacts. Make the fleet build exclude unused provider implementations and distribution surfaces at compile time wherever this keeps upstream merges simple. Do not maintain a separate agent loop, reimplement a working upstream feature, or turn FX into a general SDK platform.

Preserve upstream's license, attribution, useful architecture and behavioral tests. Keep generic correctness fixes upstreamable. No upstream release credentials, embedded OAuth client identities, automatic upgrades, vendor telemetry or unapproved inference routes in the distributed fleet profile. Preserve permission, scope, session and recovery contracts while reducing the build and operational surface. A smaller binary that loses useful behavior is not an improvement.

After qualification and adoption, maintain this fork on demand: reviewed upstream integration, consumer defects, performance regressions and necessary security fixes.
