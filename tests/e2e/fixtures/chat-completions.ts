import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { connect, createServer, type AddressInfo, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { cleanupIsolatedTestHome, createIsolatedTestHome, runTeardownSync } from "../../evals/eval-helpers";
import { endPending, untilStopped } from "./held-replies";
import { makePrivateCa } from "./private-ca";

/// `cachedTokens` adds the detail a server that caches prompts reports, as
/// `fixtures/custom-endpoint-captures/chat-text.sse` shows it.
export function completion(model: string, text = "local reply", inputTokens = 12, cachedTokens?: number, requestId = "chat-local") {
  const details = cachedTokens === undefined ? {} : { prompt_tokens_details: { cached_tokens: cachedTokens } };
  const chunks = [
    { id: requestId, model, choices: [{ index: 0, delta: { role: "assistant", content: text }, finish_reason: null }] },
    { id: requestId, model, choices: [{ index: 0, delta: {}, finish_reason: "stop" }] },
    { id: requestId, model, choices: [], usage: { prompt_tokens: inputTokens, ...details, completion_tokens: 3, total_tokens: inputTokens + 3 } },
  ];
  return new Response(chunks.map(value => `data: ${JSON.stringify(value)}\n\n`).join("") + "data: [DONE]\n\n", { headers: { "content-type": "text/event-stream" } });
}

export function toolCompletion(model: string, name: string, args: unknown, callId = "call-local") {
  const chunks = [
    { id: "chat-tool", model, choices: [{ index: 0, delta: { tool_calls: [{ index: 0, id: callId, type: "function", function: { name, arguments: JSON.stringify(args) } }] }, finish_reason: null }] },
    { id: "chat-tool", model, choices: [{ index: 0, delta: {}, finish_reason: "tool_calls" }] },
  ];
  return new Response(chunks.map(value => `data: ${JSON.stringify(value)}\n\n`).join("") + "data: [DONE]\n\n", { headers: { "content-type": "text/event-stream" } });
}

/// A response whose headers never arrive, for a server that accepts a request
/// and then says nothing. The fixture's `close()` ends it.
export function neverAnswers(): Promise<Response> {
  return new Promise(() => {});
}

/// A streamed reply that sends one empty assistant chunk and then stops
/// sending, without closing.
export function stallsAfterFirstChunk(model: string): Response {
  const first = { id: "chat-stall", model, choices: [{ index: 0, delta: { role: "assistant", content: "" }, finish_reason: null }] };
  const body = new ReadableStream({
    start(controller) {
      controller.enqueue(new TextEncoder().encode(`data: ${JSON.stringify(first)}\n\n`));
    },
  });
  return new Response(body, { headers: { "content-type": "text/event-stream" } });
}

type Reply = Response | Promise<Response>;

/// The approved https connections, each by its host and the path before `/v1`.
const REMOTE_PREFIXES: Record<string, string> = { "opencode.ai": "/inference/go/openai", "openrouter.ai": "/api" };

let remotePki: { ca: string; cert: string; key: string } | undefined;

function remoteCertificate() {
  if (remotePki) return remotePki;
  const dir = mkdtempSync(join(tmpdir(), "fx-remote-ca-"));
  try {
    const { caPath, cert, key } = makePrivateCa(dir, Object.keys(REMOTE_PREFIXES).map(host => `DNS:${host}`).join(","));
    remotePki = { ca: readFileSync(caPath, "utf8"), cert, key };
    return remotePki;
  } finally { rmSync(dir, { recursive: true, force: true }); }
}

/// A CONNECT proxy that tunnels the approved https hosts to `target` and refuses every
/// other host, so nothing under a fixture's environment reaches the network.
function startRemoteTunnel(target: number) {
  const sockets = new Set<Socket>();
  const track = (socket: Socket) => {
    sockets.add(socket);
    socket.on("close", () => sockets.delete(socket));
  };
  const server = createServer(client => {
    track(client);
    client.on("error", () => client.destroy());
    let received = Buffer.alloc(0);
    const onHead = (chunk: Buffer) => {
      received = Buffer.concat([received, chunk]);
      const end = received.indexOf("\r\n\r\n");
      if (end < 0) return;
      client.off("data", onHead);
      const host = /^CONNECT ([^ :]+):443 /.exec(received.toString("latin1"))?.[1];
      if (host === undefined || !(host in REMOTE_PREFIXES)) {
        client.end("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return;
      }
      const early = received.subarray(end + 4);
      const upstream = connect(target, "127.0.0.1", () => {
        client.write("HTTP/1.1 200 Connection established\r\n\r\n");
        if (early.length > 0) upstream.write(early);
        client.pipe(upstream);
        upstream.pipe(client);
      });
      track(upstream);
      upstream.on("error", () => client.destroy());
      upstream.on("close", () => client.destroy());
      client.on("close", () => upstream.destroy());
    };
    client.on("data", onHead);
  });
  server.listen(0, "127.0.0.1");
  return {
    url: `http://127.0.0.1:${(server.address() as AddressInfo).port}`,
    close() {
      for (const socket of sockets) socket.destroy();
      server.close();
    },
  };
}

/// Two approved connections that one handler answers: `omlx`, the default, on
/// loopback without credentials, and `opencode-go` at its own https address with
/// a bearer token, reached through `HTTPS_PROXY` and a private CA. A test can add
/// `openrouter` at its address too. Requests to any of them are recorded with
/// `/v1/...` paths.
///
/// `routes` answers paths other than `/v1/chat/completions`, such as
/// `/v1/models`; a path with no route answers 500, so a request fx should not
/// make fails loudly.
export function createConfiguredProviderFixture(respond?: (body: any) => Reply, routes: Record<string, (body: any) => Reply> = {}) {
  const home = realpathSync(createIsolatedTestHome());
  let server: ReturnType<typeof Bun.serve> | undefined;
  let remoteServer: ReturnType<typeof Bun.serve> | undefined;
  let tunnel: ReturnType<typeof startRemoteTunnel> | undefined;
  try {
    const workspace = join(home, "workspace");
    mkdirSync(workspace);
    mkdirSync(join(home, ".fx"), { mode: 0o700 });
    const requests: Array<{ path: string; method: string; authorization: string | null; headers: Record<string, string>; at: number; body: any }> = [];
    // The replies still out; `close()` ends them, so a held reply ends with the server.
    const pending = new Set<() => void>();
    const handle = async (request: Request, prefix = ""): Promise<Response> => {
      const { pathname } = new URL(request.url);
      const path = pathname.startsWith(`${prefix}/v1/`) ? pathname.slice(prefix.length) : pathname;
      const body = request.method === "POST" ? await request.json() : null;
      requests.push({ path, method: request.method, authorization: request.headers.get("authorization"), headers: Object.fromEntries(request.headers), at: performance.now(), body });
      if (routes[path]) return routes[path](body);
      if (path !== "/v1/chat/completions") return new Response("unexpected endpoint", { status: 500 });
      return respond ? respond(body) : completion((body as any).model);
    };
    const activeServer = Bun.serve({
      hostname: "127.0.0.1", port: 0, idleTimeout: 0,
      fetch: (request) => untilStopped(pending, handle(request), "fixture closed"),
    });
    server = activeServer;
    const pki = remoteCertificate();
    const caPath = join(home, "remote-ca.pem");
    writeFileSync(caPath, pki.ca);
    const activeRemoteServer = Bun.serve({
      hostname: "127.0.0.1", port: 0, idleTimeout: 0, tls: { cert: pki.cert, key: pki.key },
      fetch: (request) => untilStopped(pending, handle(request, REMOTE_PREFIXES[new URL(request.url).hostname]), "fixture closed"),
    });
    remoteServer = activeRemoteServer;
    const activeTunnel = startRemoteTunnel(activeRemoteServer.port!);
    tunnel = activeTunnel;
    const settingsPath = join(home, ".fx", "settings.json");
    const settings = {
      provider: "omlx", auto_upgrade: false, permission_mode: "ask",
      providers: {
        omlx: { protocol: "openai-chat-completions", base_url: `http://127.0.0.1:${activeServer.port}/v1`, auth: { type: "none" }, model_metadata: { "local-model": { context_window: 262144, max_output_tokens: 8192, supports_tool_use: true } } },
        "opencode-go": { protocol: "openai-chat-completions", base_url: "https://opencode.ai/inference/go/openai/v1", auth: { type: "bearer", env: "FX_TEST_PROVIDER_TOKEN" }, model_metadata: { "remote-model": { context_window: 262144, max_output_tokens: 8192, supports_tool_use: true } } },
      },
      models: { omlx: "local-model", "opencode-go": "remote-model" },
    };
    const save = () => writeFileSync(settingsPath, JSON.stringify(settings), { mode: 0o600 });
    save();
    const env = {
      HOME: home, FX_PROVIDER: undefined, FX_MODEL: undefined, FX_AUTH_MODE: undefined,
      AI_GATEWAY_API_KEY: "unrelated-gateway-token", VERCEL_OIDC_TOKEN: undefined,
      FX_GATEWAY_CHAT_URL: `http://127.0.0.1:${activeServer.port}/unexpected-gateway`,
      FX_GATEWAY_BASE_URL: `http://127.0.0.1:${activeServer.port}/unexpected-gateway`,
      FX_TEST_PROVIDER_TOKEN: "own-provider-token",
      HTTPS_PROXY: activeTunnel.url, https_proxy: undefined, ALL_PROXY: undefined, all_proxy: undefined, NO_PROXY: undefined, no_proxy: undefined,
      SSL_CERT_FILE: caPath, FX_AUTO_UPGRADE: "0", FX_SOUND: "0", NO_COLOR: "1",
    };
    return {
      home,
      workspace,
      requests,
      env,
      settings,
      settingsPath,
      save,
      // How many replies are still out: held by a test, or not sent yet.
      heldReplyCount() {
        return pending.size;
      },
      close() {
        runTeardownSync([
          ["server.stop", () => activeServer.stop(true)],
          ["remoteServer.stop", () => activeRemoteServer.stop(true)],
          ["tunnel.close", () => activeTunnel.close()],
          ["end held replies", () => endPending(pending)],
          ["cleanupIsolatedTestHome", () => cleanupIsolatedTestHome(home)],
        ]);
      },
    };
  } catch (err) {
    runTeardownSync(
      [
        ["server.stop", () => server?.stop(true)],
        ["remoteServer.stop", () => remoteServer?.stop(true)],
        ["tunnel.close", () => tunnel?.close()],
        ["cleanupIsolatedTestHome", () => cleanupIsolatedTestHome(home)],
      ],
      true,
    );
    throw err;
  }
}
