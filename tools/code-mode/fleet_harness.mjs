import { spawn, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { accessSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync, constants as fsConstants } from "node:fs";
import { createServer } from "node:http";
import { homedir, tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

export const usrCodeMode = resolve(process.env.FX_USR_CODEMODE ?? join(homedir(), "usr/tools/code-mode"));
export const usrRoot = resolve(process.env.FX_USR_ROOT ?? join(homedir(), "usr"));

const usrHarness = await import(pathToFileURL(join(usrCodeMode, "bench/fx_harness.mjs")).href);
const usrPiHarness = await import(pathToFileURL(join(usrCodeMode, "bench/pi_harness.mjs")).href);

export const fixturePath = usrHarness.fixturePath;
export const scriptedSteps = usrHarness.scriptedSteps;
export const shellOutput = usrHarness.shellOutput;
export const toolContentResults = usrHarness.toolContentResults;
export const toolCallSummary = usrHarness.toolCallSummary;
export const installSignalCleanup = usrPiHarness.installSignalCleanup;
export const measureRequests = usrPiHarness.measureRequests;
export const messageText = usrPiHarness.messageText;
export const toolMessages = usrPiHarness.toolMessages;
export const readTree = usrPiHarness.readTree;
export const writeSnapshot = usrPiHarness.writeSnapshot;

const fleetProviderPort = 8000;
const fleetProviderUrl = "http://127.0.0.1:" + fleetProviderPort + "/v1";

export function verifyFleetFxBinary(binary) {
  const path = resolve(binary);
  if (!existsSync(path)) throw new Error("FX binary is missing: " + path);
  const bytes = readFileSync(path);
  const digest = createHash("sha256").update(bytes).digest("hex");
  const ran = spawnSync(path, ["--version"], { encoding: "utf8", timeout: 5000 });
  if (ran.status !== 0) throw new Error("FX binary " + path + " did not report a version: " + (ran.stdout || ran.stderr).trim());
  const version = ran.stdout.trim();
  if (version !== "0.0.20") throw new Error("FX binary " + path + " reported version " + version + ", expected 0.0.20");
  return { binary: path, sha256: digest, bytes: bytes.length, version, provider: "omlx", providerUrl: fleetProviderUrl };
}

function executableOnPath(name) {
  const entries = [...(process.env.PATH ?? "").split(":").filter(Boolean), join(homedir(), ".local/bin")];
  for (const entry of entries) {
    const candidate = join(entry, name);
    try {
      accessSync(candidate, fsConstants.X_OK);
      return candidate;
    } catch {}
  }
  return undefined;
}

function shellPath() {
  const directories = [dirname(process.execPath)];
  const jaq = executableOnPath("jaq");
  if (jaq) directories.push(dirname(jaq));
  for (const entry of (process.env.PATH ?? "").split(":")) {
    if (entry && !directories.includes(entry)) directories.push(entry);
  }
  return { path: directories.length ? directories.join(":") : "/usr/bin:/bin", jaq };
}

function xshCache() {
  if (process.env.SYNC_XSH_CACHE) return process.env.SYNC_XSH_CACHE;
  const candidate = join(process.env.XDG_CACHE_HOME ?? join(homedir(), ".cache"), "usr-xsh");
  return existsSync(candidate) ? candidate : undefined;
}

function readMcpLog(path) {
  if (!existsSync(path)) return [];
  return readFileSync(path, "utf8").split("\n").filter(Boolean).map(line => JSON.parse(line));
}

function writeProfiles(profileRoot, profiles) {
  for (const [name, profile] of Object.entries(profiles ?? {})) {
    const dir = join(profileRoot, "agents", name);
    mkdirSync(dir, { recursive: true });
    const { prompt, ...json } = profile;
    writeFileSync(join(dir, "profile.json"), JSON.stringify(json));
    if (prompt !== undefined) writeFileSync(join(dir, "prompt.md"), String(prompt));
  }
}

function killGroup(child, signal) {
  try { process.kill(-child.pid, signal); } catch (error) { if (error.code !== "ESRCH") throw error; }
}

export async function createFleetFxHarness(binary, { scratchBase = process.env.TMPDIR ?? tmpdir(), providerPort = fleetProviderPort, installSignals = true } = {}) {
  if (providerPort !== fleetProviderPort) throw new Error("fleet omlx admission requires loopback port " + fleetProviderPort);
  const shell = shellPath();
  if (!shell.jaq) throw new Error("jaq is not on PATH");
  const cache = xshCache();
  const root = mkdtempSync(join(scratchBase, "fx-fleet-code-mode-"));
  const releaseSignals = installSignals ? installSignalCleanup("fx-fleet-checks", () => [root]) : () => {};
  const children = new Set();
  let current;
  const server = createServer(async (request, response) => {
    const requestLabel = request.method + " " + request.url;
    if (request.method !== "POST" || !(request.url ?? "").startsWith("/v1/")) {
      response.writeHead(404, { "content-type": "text/plain" });
      response.end("fixture provider serves POST /v1 only");
      return;
    }
    try {
      let raw = "";
      for await (const chunk of request) raw += chunk;
      if (raw.length > 4 * 1024 * 1024) throw new Error("provider request too large");
      let body;
      try {
        body = JSON.parse(raw);
      } catch (error) {
        throw new Error("provider request parse (" + requestLabel + " bytes=" + raw.length + "): " + String(error?.message ?? error));
      }
      if (!current) throw new Error("no FX session is running");
      current.requests.push(body);
      if (current.firstRequestAt === null) current.firstRequestAt = performance.now();
      const next = current.next;
      const step = await next({ body, requests: current.requests, state: current.state, memory: current.memory, lastCallIds: current.lastCallIds,
        turn: current.turn, dir: current.dir, workspace: current.workspace, root: current.root, profile: current.profile, home: current.home });
      if (!step) throw new Error("provider fixture returned no step");
      const turn = ++current.turn;
      const calls = step.calls ?? [];
      if (calls.length) {
        const ids = calls.map((_, index) => "call_" + turn + "_" + index);
        current.lastCallIds = ids;
        streamResponse(response, body, { calls, ids });
      } else {
        current.lastCallIds = null;
        streamResponse(response, body, { text: String(step.text ?? "") });
      }
      if (typeof step.after === "function") await step.after();
    } catch (error) {
      const message = String(error?.message ?? error);
      if (current) current.providerErrors.push(message);
      if (!response.headersSent) response.writeHead(500);
      response.end();
    }
  });
  await new Promise((done, fail) => { server.once("error", fail); server.listen(providerPort, "127.0.0.1", done); });
  const port = server.address().port;

  function streamResponse(response, body, step) {
    response.writeHead(200, { "content-type": "text/event-stream" });
    const send = (delta, finish_reason = null) => response.write("data: " + JSON.stringify({ id: "fixture", object: "chat.completion.chunk", created: 1,
      model: body.model, choices: [{ index: 0, delta, finish_reason }] }) + "\n\n");
    if (step.calls) {
      send({ role: "assistant", tool_calls: step.calls.map((call, index) => ({ index, id: step.ids[index], type: "function",
        function: { name: call.name, arguments: JSON.stringify(call.args ?? {}) } })) });
      send({}, "tool_calls");
    } else {
      send({ role: "assistant", content: step.text });
      send({}, "stop");
    }
    response.end("data: [DONE]\n\n");
  }

  async function runSession(options) {
    const dir = options.reuseDir ?? mkdtempSync(join(root, "session-"));
    const home = join(dir, "home");
    const profile = join(dir, "profile");
    const workspace = join(dir, "workspace");
    for (const directory of [home, profile, workspace]) mkdirSync(directory, { recursive: true });
    const logPath = join(dir, "mcp-log.jsonl");
    if (options.setup) await options.setup({ dir, home, profile, workspace, root: dir });
    const modelMetadata = Object.fromEntries(["fixture-model", "deepseek-v4.1-flash"].map(id => [id, { context_window: 32768, max_output_tokens: 2048,
      supports_tool_use: true, reasoning_efforts: { high: { reasoning_effort: "high" } } }]));
    const baseSettings = {
      cache_warming: false, session_titles: false, max_agent_steps: 30, context: false,
      provider: "omlx", models: { omlx: "fixture-model" },
      providers: { omlx: { protocol: "openai-chat-completions", base_url: fleetProviderUrl, auth: { type: "none" },
        model_metadata: modelMetadata } },
      permission: { "*": "deny", read: "allow", edit: "allow", shell: "allow", toolbox: "allow", capability_search: "allow",
        skill: "allow", mcp_select_tool: "allow", web_fetch: "deny", subagent: "deny" },
      workspaces: { [workspace]: { enableAllProjectMcpServers: false } },
    };
    const extra = typeof options.settings === "function" ? await options.settings({ dir, home, profile, workspace, root: dir }) : (options.settings ?? {});
    const settings = { ...baseSettings, ...extra };
    if (extra.permission) settings.permission = extra.permission;
    writeFileSync(join(profile, "settings.json"), JSON.stringify(settings));
    if (options.mcp !== false) {
      const fixture = { type: "local", command: [process.execPath, fixturePath], enabled: true,
        environment: { FX_FIXTURE_MCP_LOG: logPath, FX_FIXTURE_WORKSPACE: workspace, ...(options.mcpEnv ?? {}) } };
      writeFileSync(join(profile, "mcp.json"), JSON.stringify({ mcp: { fixture } }));
    }
    writeProfiles(profile, options.profiles);
    const env = {
      PATH: shell.path, HOME: home, FX_HOME: profile, FX_AUTO_UPGRADE: "0", FX_DISABLE_KEYCHAIN: "1", FX_HERDR: "0",
      FX_SOUND: "off", SHELL: "/bin/sh", TMPDIR: dir,
      ...(cache ? { SYNC_XSH_CACHE: cache } : {}), ...(options.env ?? {}),
    };
    const args = [...(options.prefixArgs ?? []), "ask", "--json", "--provider", "omlx", "--model", "fixture-model", "--effort", "high",
      ...(options.resume ? ["--resume", options.resume] : []), ...(options.args ?? []), "--", options.prompt];
    const memory = options.memory ?? {};
    const state = { requests: [], state: options.state ?? {}, memory, lastCallIds: null, turn: 0, firstRequestAt: null, providerErrors: [] };
    const session = { dir, home, profile, workspace, logPath, state, memory, turn: 0, firstRequestAt: null, requests: state.requests, providerErrors: state.providerErrors,
      next: options.next, root: dir };
    current = session;
    const started = performance.now();
    const child = spawn(binary, args, { cwd: workspace, env, detached: true, stdio: ["ignore", "pipe", "pipe"] });
    children.add(child);
    let stdout = "";
    let stderr = "";
    let timedOut = false;
    const timer = setTimeout(() => { timedOut = true; killGroup(child, "SIGKILL"); }, options.timeoutMs ?? 30000);
    child.stdout.on("data", chunk => { stdout += chunk; if (stdout.length > 2 * 1024 * 1024) killGroup(child, "SIGKILL"); });
    child.stderr.on("data", chunk => { stderr += chunk; if (stderr.length > 2 * 1024 * 1024) killGroup(child, "SIGKILL"); });
    const closed = new Promise((done, fail) => { child.once("error", fail); child.once("close", (code, signal) => done({ code, signal })); });
    let onSpawnError;
    const onSpawnDone = Promise.resolve().then(() => options.onSpawn?.({ child, closed, dir, home, profile, workspace, root: dir, state, logPath }))
      .catch(error => { onSpawnError = String(error?.message ?? error); });
    let exit;
    try {
      exit = await closed;
    } finally {
      clearTimeout(timer);
      current = undefined;
      children.delete(child);
      if (!options.retainGroup) killGroup(child, "SIGKILL");
    }
    await onSpawnDone;
    if (onSpawnError) state.providerErrors.push(onSpawnError);
    const wallMs = performance.now() - started;
    const setupMs = session.firstRequestAt === null ? null : session.firstRequestAt - started;
    const lines = stdout.trim().split("\n").filter(Boolean);
    let result = null;
    let parseError;
    if (lines.length) {
      try { result = JSON.parse(lines[lines.length - 1]); } catch (error) { parseError = String(error?.message ?? error); }
    }
    if (parseError && !timedOut) state.providerErrors.push("unparsable fx output: " + parseError);
    const requests = state.requests;
    return { pid: child.pid, dir, home, profile, workspace, root: dir, logPath, args, env, exit, stdout, stderr, result, timedOut,
      requests, providerErrors: [...state.providerErrors],
      wallMs, setupMs, metrics: measureRequests(requests), mcpLog: readMcpLog(logPath) };
  }

  async function close() {
    for (const child of children) killGroup(child, "SIGKILL");
    server.closeAllConnections();
    await new Promise(done => server.close(done));
    rmSync(root, { recursive: true, force: true, maxRetries: 5 });
    releaseSignals();
  }

  return { root, port, runSession, close, shell };
}
