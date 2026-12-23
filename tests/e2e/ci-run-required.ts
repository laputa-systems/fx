// Runs the required E2E files (ci-required-files.json) in four local workers that
// share one built fx. Each worker is one ci-run-files.sh process with its own
// RUNNER_TEMP, so tmux servers, logs and failure lists stay apart. The whole plan
// is checked before any worker starts.
import { mkdirSync, mkdtempSync, openSync, closeSync, existsSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { buildShardPlan, checkManifestCovers, restrictToFiles } from "./ci-shards";

const WORKERS = 4;

function readJson(name: string): unknown {
  return JSON.parse(readFileSync(join(import.meta.dir, name), "utf8"));
}

function planWorkers(): string[][] {
  const manifest = readJson("ci-shard-weights.json");
  const discovered = readdirSync(import.meta.dir, { withFileTypes: true })
    .filter((entry) => entry.isFile() && entry.name.endsWith(".test.ts"))
    .map((entry) => entry.name);
  checkManifestCovers(discovered, manifest);
  const required = restrictToFiles(discovered, manifest, readJson("ci-required-files.json"));
  return buildShardPlan(required.files, required.manifest, WORKERS).shards;
}

async function runWorkers(plan: string[][]): Promise<number> {
  const root = mkdtempSync(join(process.env.RUNNER_TEMP || tmpdir(), "fx-required-e2e."));
  const running: Bun.Subprocess[] = [];
  // Each worker leads a process group, so a signal also reaches the bun test it runs.
  const stop = (signal: NodeJS.Signals) => {
    for (const child of running) {
      if (child.exitCode === null && child.signalCode === null) process.kill(-child.pid, signal);
    }
  };
  process.on("SIGINT", stop);
  process.on("SIGTERM", stop);
  try {
    const workers = plan.map((units, index) => {
      const dir = join(root, String(index));
      mkdirSync(dir);
      const log = join(dir, "log");
      const failedUnits = join(dir, "failed");
      const output = openSync(log, "w");
      try {
        const child = Bun.spawn(["./ci-run-files.sh", ...units], {
          cwd: import.meta.dir,
          detached: true,
          env: { ...process.env, RUNNER_TEMP: dir, FX_E2E_FAILED_UNITS: failedUnits },
          stdin: "ignore",
          stdout: output,
          stderr: output,
        });
        running.push(child);
        return { child, log, failedUnits };
      } finally {
        closeSync(output);
      }
    });
    let status = 0;
    for (const [index, { child, log, failedUnits }] of workers.entries()) {
      const code = await child.exited;
      console.log(`E2E worker ${index + 1}/${WORKERS}`);
      await Bun.write(Bun.stdout, Bun.file(log));
      if (code === 0) continue;
      status = Math.max(status, code);
      if (existsSync(failedUnits)) await Bun.write(Bun.stdout, Bun.file(failedUnits));
      console.error(`E2E worker ${index + 1} failed with status ${code}`);
    }
    return status;
  } finally {
    stop("SIGTERM");
    await Promise.all(running.map((child) => child.exited));
    process.off("SIGINT", stop);
    process.off("SIGTERM", stop);
    rmSync(root, { recursive: true, force: true });
  }
}

if (import.meta.main) process.exitCode = await runWorkers(planWorkers());
