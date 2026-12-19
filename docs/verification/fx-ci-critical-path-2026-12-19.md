# FX CI critical path: December 19, 2026

The fleet target is a default-branch bottleneck job at about eight minutes at
p90, with warm serial setup at about 90 seconds. That is not the same as the
default-branch trigger-to-green time or the sum of runner minutes.

## Historical push receipts

All three rows are failed first attempts, not a matched green acceptance
baseline. Runner wait is separate from the durations each runner performed.
The workflow run's created-to-start field was zero on these runs, although
individual runner jobs did not start for hours.

| Run | E2E job | E2E build | E2E deterministic step | Created to last job | Total runner minutes |
| --- | ---: | ---: | ---: | ---: | ---: |
| [50012287216](https://github.com/laputa-systems/fx/actions/runs/50012287216) | 28:07 | 7:12 | 20:01 | 3:50:09 | 152.0 |
| [50011525576](https://github.com/laputa-systems/fx/actions/runs/50011525576) | 29:06 | 7:12 | 20:42 | 3:30:33 | 143.3 |
| [50002852596](https://github.com/laputa-systems/fx/actions/runs/50002852596) | 27:35 | see receipt | see receipt | 3:21:57 | 152.1 |

The E2E step ran ACP, MCP stdio and sessions serially. Their first attempts
occupied 245–263, 561–581 and 347–368 seconds respectively. The targeted
retries in these jobs took less than a second each; retries do not account
for the long pole. The old E2E workload predates three files in today's
required subset. The replay of old per-case timings is screening only.

The unit jobs are a separate limiter. In run 50012287216 the cited
[x86-64](https://github.com/laputa-systems/fx/actions/runs/50012287216/job/154164652168)
and [ARM64](https://github.com/laputa-systems/fx/actions/runs/50012287216/job/154164652277)
jobs spent about 10 and 13 minutes compiling their filtered test binaries and
also built the product in the same graph. The release-shaped ARM64 job's
build and native probes took about 9–10 minutes in these observations.

## First experiment: retain the E2E check, overlap its work

The E2E job still builds the same ReleaseSafe baseline binary, once. Four
workers on that runner use the existing planner, file-part registration and
per-unit retry runner. Each gets separate tmux and failure/log paths. The
same nine files remain required. The release-shaped native builds, Zig
unit jobs and gate job names are unchanged.

The pinned Bun registration oracle matched the complete sorted identity
multiset for each split file: ACP 705 = 222 + 249 + 234, MCP stdio 344 =
171 + 173, sessions 224 = 84 + 70 + 70. These are registrations, not runtime
passes. The runner contract test runs the actual workflow shell step with a
disposable worker; four successes pass it, and a failed child still waits for
all workers, names the failure and returns nonzero.

Bottleneck timing, production E2E runtime equality and runner-minute
improvement remain unverified until comparable hosted runs exist. The
baseline build itself was over seven minutes before testing, so parallel E2E
execution alone is not proof of an eight-minute whole job.

## Next experiments

1. Capture exact, comparable green receipts on the reenabled workflow. Check
   runner wait, checkout and Buildlib time, build time, per-worker execution,
   artifact identity, complete test IDs and aggregate runner minutes.
2. Separate E2E artifact production from execution only if needed. Preserving
   the E2E binary's current flags with a same-run artifact avoids changing
   that test contract. Before using the tuned native musl binary instead,
   qualify all nine files against both binaries, including retained native
   checks. Count the dependency in trigger-to-green rather than claiming it
   disappeared.
3. For Zig unit shards, first separate reuse of the product from reuse of
   compiled tests. Today's compile-time name filters generate distinct
   binaries. Pilot a runtime-sharded build on one architecture without
   changing the default: compare executing exactly the same IDs, expected
   skips and failure propagation to the current filtered jobs. Measure the one
   compile, artifact restore, per-shard execution and peak memory. Do not add
   hosted shards until repeated setup and compile costs are measured.

