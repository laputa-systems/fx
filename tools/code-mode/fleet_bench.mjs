#!/usr/bin/env node
import { cpus, loadavg, tmpdir } from "node:os";
import { mkdirSync, rmSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { createFleetFxHarness, readTree, scriptedSteps, toolCallSummary, usrCodeMode, usrRoot, verifyFleetFxBinary, writeSnapshot } from "./fleet_harness.mjs";

const { WORKLOADS, evaluate } = await import(pathToFileURL(join(usrCodeMode, "bench/pi_workloads.mjs")).href);
const { createFxBench } = await import(pathToFileURL(join(usrCodeMode, "bench/fx_workloads.mjs")).href);
const { round, scheduleFor, spread } = await import(pathToFileURL(join(usrCodeMode, "bench/pi_stats.mjs")).href);

const FX_ARMS = ["fx-conventional", "fx-shell-composed"];
const METRICS = ["requests", "toolResultBytes", "replayedToolBytes", "requestBytes", "declBytes", "underlyingOps", "wallMs", "setupMs", "localOverheadMs"];

const RECORDED_PI_BASELINES = {
  source: "~/usr/docs/verification/fx-code-mode-qualification-2026-12-16.md (2026-12-16, FX 0.0.20 upstream qualification, 8 reps)",
  label: "recorded, not rerun in this lane",
  rows: {
    explore: { "pi-conventional": { requests: 2, toolResultBytes: 2813 }, "pi-hybrid": { requests: 2, toolResultBytes: 107 } },
    "edit-test": { "pi-conventional": { requests: 4, toolResultBytes: 351 }, "pi-hybrid": { requests: 2, toolResultBytes: 65 } },
    "multi-edit": { "pi-conventional": { requests: 4, toolResultBytes: 857 }, "pi-hybrid": { requests: 2, toolResultBytes: 61 } },
    diagnose: { "pi-conventional": { requests: 3, toolResultBytes: 2219 }, "pi-hybrid": { requests: 2, toolResultBytes: 95 } },
    control: { "pi-conventional": { requests: 2, toolResultBytes: 18 }, "pi-hybrid": { requests: 2, toolResultBytes: 79 } },
  },
};

async function runFxTrial(fx, plans, workload, arm) {
  const remaining = [...plans.plan(workload.id, arm)];
  const outcome = await fx.runSession({
    setup: ({ workspace }) => writeSnapshot(workspace),
    settings: { permission: plans.permission },
    next: scriptedSteps(remaining),
    prompt: workload.prompt,
    timeoutMs: 30000,
  });
  const problems = [];
  if (outcome.timedOut) problems.push("session: timed out");
  if (outcome.exit?.code !== 0) problems.push("session: fx exited " + JSON.stringify(outcome.exit));
  if (outcome.providerErrors.length) problems.push(...outcome.providerErrors.map(message => "provider: " + message));
  if (remaining.length) problems.push("provider: the agent did not consume every planned response");
  if (!outcome.result) problems.push("session: fx produced no JSON result");
  const operations = toolCallSummary(outcome.result);
  const answerText = String(outcome.result?.final_output ?? outcome.result?.output ?? "");
  const tree = readTree(outcome.workspace);
  const reasons = [...problems, ...evaluate(workload, { tree, answerText, ops: operations.ops, errors: operations.errors })];
  const offered = (outcome.requests[0]?.body?.tools ?? []).map(tool => tool.function?.name ?? tool.name).sort();
  rmSync(outcome.dir, { recursive: true, force: true, maxRetries: 5 });
  return {
    workload: workload.id, arm, valid: reasons.length === 0, reasons,
    wallMs: outcome.wallMs, setupMs: outcome.setupMs ?? outcome.wallMs, localOverheadMs: outcome.wallMs,
    ...outcome.metrics, tokens: null, underlyingOps: Object.values(operations.ops).reduce((sum, count) => sum + count, 0),
    outerCalls: 0, opsByTool: operations.ops, errors: operations.errors, offered, answerText,
  };
}

export async function runFleetBench(binary, { reps = 8, scratchBase = process.env.TMPDIR ?? tmpdir() } = {}) {
  const workloads = WORKLOADS;
  const fxInfo = verifyFleetFxBinary(binary);
  mkdirSync(scratchBase, { recursive: true });
  const plans = createFxBench({ binary: fxInfo.binary, repoRoot: usrRoot });
  const fx = await createFleetFxHarness(fxInfo.binary, { scratchBase, installSignals: false });
  const trials = [];
  const hostBefore = loadavg();
  const control = workloads.find(workload => workload.id === "control");
  try {
    for (const arm of FX_ARMS) {
      const warm = await runFxTrial(fx, plans, control, arm);
      if (!warm.valid) return { ok: false, rejected: { phase: "warm-up", workload: warm.workload, arm, reasons: warm.reasons } };
    }
    for (const { rep, workload, arms } of scheduleFor(reps, workloads, FX_ARMS)) {
      for (const arm of arms) {
        const trial = await runFxTrial(fx, plans, workload, arm);
        if (!trial.valid) return { ok: false, rejected: { rep, workload: workload.id, arm, reasons: trial.reasons } };
        trials.push({ rep, ...trial });
      }
    }
  } finally {
    await fx.close();
  }
  const cells = {};
  const medians = {};
  for (const workload of workloads) {
    cells[workload.id] = {};
    medians[workload.id] = {};
    for (const arm of FX_ARMS) {
      const own = trials.filter(trial => trial.workload === workload.id && trial.arm === arm);
      cells[workload.id][arm] = {
        n: own.length,
        label: "measured fork fleet replay",
        ...Object.fromEntries(METRICS.map(metric => [metric, spread(own.map(trial => trial[metric]))])),
        tokens: null,
        opsByTool: own[0]?.opsByTool ?? {},
        offered: own[0]?.offered ?? [],
      };
      medians[workload.id][arm] = {
        label: "measured fork fleet replay",
        requests: cells[workload.id][arm].requests.median,
        toolResultBytes: cells[workload.id][arm].toolResultBytes.median,
        tokens: null,
        wallMs: cells[workload.id][arm].wallMs.median,
        setupMs: cells[workload.id][arm].setupMs.median,
        localOverheadMs: cells[workload.id][arm].localOverheadMs.median,
      };
    }
  }
  return {
    ok: true,
    benchmark: "fx-fleet-four-arm-replay-fx-arms",
    notes: [
      "FX arms measured on fork -Dprofile=fleet binary with deterministic loopback omlx-configured fixture provider on 127.0.0.1:8000",
      "Pi arms are recorded baselines from the upstream FX 0.0.20 qualification; Pi was not rerun",
      "tokens and live inference are unmeasured; scripted replay reports tokens null",
    ],
    fx: fxInfo,
    node: process.version,
    platform: process.platform + "-" + process.arch,
    reps,
    meetsMinimumReps: reps >= 5,
    trials: trials.length,
    host: { cpus: cpus().length, loadavgBefore: hostBefore.map(round), loadavgAfter: loadavg().map(round) },
    workloads: workloads.map(workload => ({ id: workload.id, title: workload.title })),
    cells,
    medians,
    recordedPiBaselines: RECORDED_PI_BASELINES,
  };
}

function parse(argv) {
  const options = { reps: 8 };
  const positional = [];
  for (let index = 0; index < argv.length; index++) {
    const item = argv[index];
    if (item === "--reps") {
      if (index + 1 >= argv.length) return { error: "--reps needs a value" };
      options.reps = Number(argv[++index]);
    } else if (item.startsWith("--")) return { error: "unknown option " + item };
    else positional.push(item);
  }
  if (positional.length !== 1) return { error: "exactly one FX_BINARY is required" };
  if (!Number.isInteger(options.reps) || options.reps < 1 || options.reps % FX_ARMS.length !== 0) return { error: "--reps must be a positive multiple of 2" };
  options.binary = positional[0];
  return options;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const options = parse(process.argv.slice(2));
  if (options.error) {
    process.stderr.write("fleet_bench: " + options.error + "\n");
    process.exitCode = 2;
  } else {
    try {
      const outcome = await runFleetBench(options.binary, { reps: options.reps });
      console.log(JSON.stringify(outcome));
      process.exitCode = outcome.ok ? 0 : 1;
    } catch (error) {
      process.stderr.write("fleet_bench: " + String(error?.message ?? error) + "\n");
      process.exitCode = 1;
    }
  }
}
