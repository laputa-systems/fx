// Vercel AI Gateway with an API key, end to end: the built fx sends its model
// and catalog requests to a fake gateway on loopback with the key it was given,
// and sends nothing without one.

import { afterEach, describe, expect, test } from "bun:test";
import { chmodSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { cleanupIsolatedTestHome, createIsolatedTestHome, runFx } from "../evals/eval-helpers";
import { fakeGatewayFinalText } from "./tmux-helpers";

const TIMEOUT = 30_000;
const MODEL = "openai/gpt-5.5";
const ENV_KEY = "vck_env_key_e2e";
const FILE_KEY = "vck_file_key_e2e";
const ANSWER = "ANSWER_FROM_FAKE_GATEWAY";
const MODELS = "GET /coding-agent/v1/models";
const CHAT = "POST /v4/ai/language-model";

type Seen = { route: string; authorization: string | null; body: string };
type Fixture = { home: string; seen: Seen[]; baseUrl: string; stop: () => void };
const fixtures: Fixture[] = [];

afterEach(() => {
  for (const fixture of fixtures.splice(0)) {
    fixture.stop();
    cleanupIsolatedTestHome(fixture.home);
  }
});

function setUp(
  settings: (baseUrl: string) => Record<string, unknown>,
  chatResponse = () => fakeGatewayFinalText(ANSWER),
): Fixture {
  const seen: Seen[] = [];
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    idleTimeout: 0,
    fetch: async (req) => {
      const route = `${req.method} ${new URL(req.url).pathname}`;
      seen.push({ route, authorization: req.headers.get("authorization"), body: await req.text() });
      if (route === MODELS) return Response.json({ data: [{ id: MODEL, type: "language", tags: ["tool-use"] }] });
      if (route === CHAT) return chatResponse();
      return new Response("unplanned request", { status: 418 });
    },
  });
  const baseUrl = `http://127.0.0.1:${server.port}`;
  const home = createIsolatedTestHome();
  mkdirSync(join(home, ".fx"), { recursive: true, mode: 0o700 });
  chmodSync(join(home, ".fx"), 0o700);
  writeFileSync(join(home, ".fx", "settings.json"), JSON.stringify(settings(baseUrl)), { mode: 0o600 });
  const fixture = { home, seen, baseUrl, stop: () => server.stop(true) };
  fixtures.push(fixture);
  return fixture;
}

const gatewaySettings = () => ({
  provider: "gateway",
  credential_source: "ai_gateway_api_key",
  models: { gateway: MODEL },
});

function fx(fixture: Fixture, args: string[], env: Record<string, string | undefined> = {}) {
  return runFx(args, {
    cwd: fixture.home,
    timeoutMs: 20_000,
    env: {
      HOME: fixture.home,
      AI_GATEWAY_API_KEY: ENV_KEY,
      FX_GATEWAY_BASE_URL: fixture.baseUrl,
      FX_GATEWAY_CHAT_URL: `${fixture.baseUrl}/v4/ai/language-model`,
      FX_DISABLE_KEYCHAIN: "1",
      FX_HERDR: "0",
      HTTPS_PROXY: "http://127.0.0.1:1",
      ...env,
    },
  });
}

describe("AI Gateway API key", () => {
  test("fx ask answers through the gateway with AI_GATEWAY_API_KEY", async () => {
    const fixture = setUp(gatewaySettings);
    const ask = await fx(fixture, ["ask", "--auto", "Say the answer."]);
    expect(ask.code, ask.stderr).toBe(0);
    expect(ask.stdout).toContain(ANSWER);
    const chats = fixture.seen.filter((request) => request.route === CHAT);
    expect(chats.length).toBeGreaterThan(0);
    const tools = JSON.parse(chats[0]!.body).tools as { name: string }[];
    expect(tools.map((tool) => tool.name)).toContain("exa_search");
    for (const request of fixture.seen) {
      expect([MODELS, CHAT]).toContain(request.route);
      expect(request.authorization).toBe(`Bearer ${ENV_KEY}`);
    }
    expect(ask.stdout + ask.stderr).not.toContain(ENV_KEY);
  }, TIMEOUT);

  test("fx models lists the gateway catalog", async () => {
    const fixture = setUp(gatewaySettings);
    const models = await fx(fixture, ["models"]);
    expect(models.code, models.stderr).toBe(0);
    expect(models.stdout).toContain(MODEL);
  }, TIMEOUT);

  test("fx ask without a key fails and sends no model request", async () => {
    const fixture = setUp(gatewaySettings);
    const ask = await fx(fixture, ["ask", "--auto", "Say the answer."], { AI_GATEWAY_API_KEY: undefined });
    expect(ask.code).not.toBe(0);
    expect(ask.stdout + ask.stderr).toContain("AI_GATEWAY_API_KEY");
    expect(fixture.seen.filter((request) => request.route === CHAT)).toEqual([]);
  }, TIMEOUT);

  test("the gateway_endpoint key file wins over AI_GATEWAY_API_KEY", async () => {
    const fixture = setUp((baseUrl) => ({ ...gatewaySettings(), gateway_endpoint: { base_url: baseUrl, key_file: "local.key" } }));
    writeFileSync(join(fixture.home, ".fx", "local.key"), `${FILE_KEY}\n`, { mode: 0o600 });
    const ask = await fx(fixture, ["ask", "--auto", "Say the answer."], {
      FX_GATEWAY_BASE_URL: undefined,
      FX_GATEWAY_CHAT_URL: undefined,
    });
    expect(ask.code, ask.stderr).toBe(0);
    expect(ask.stdout).toContain(ANSWER);
    for (const request of fixture.seen) expect(request.authorization).toBe(`Bearer ${FILE_KEY}`);
  }, TIMEOUT);

  const tokenPassRefusals = [
    {
      status: 403,
      type: "no_providers_available",
      message: "Your Vercel Token Pass credits are used up until your next billing cycle.",
    },
    {
      status: 429,
      type: "rate_limit_exceeded",
      message: "Your Vercel Token Pass 5-hour limit is used up. It resets in 1m.",
    },
  ] as const;

  for (const { status, type, message } of tokenPassRefusals) {
    test(`an explicit Gateway ask surfaces a Token Pass-shaped ${status}`, async () => {
      const fixture = setUp(gatewaySettings, () =>
        Response.json({ error: { type, message } }, { status, headers: { "retry-after": "10" } }));
      // Bound normal rate-limit recovery without claiming the client knows the key's scope.
      const ask = await fx(fixture, ["ask", "--auto", "--no-save", "Say the answer."], {
        FX_TEST_RECOVERY_RETRY_BUDGET_MS: "100",
      });
      expect(ask.code).toBe(1);
      expect(ask.stdout + ask.stderr).toContain(message);
      expect(ask.stdout + ask.stderr).not.toContain(ENV_KEY);
      expect(fixture.seen.filter((request) => request.route === CHAT)).toHaveLength(1);
      for (const request of fixture.seen) {
        expect([MODELS, CHAT]).toContain(request.route);
        expect(request.authorization).toBe(`Bearer ${ENV_KEY}`);
      }
    }, TIMEOUT);
  }

  test("fx provider selects gateway and still refuses a retired provider", async () => {
    const fixture = setUp(() => ({ models: { gateway: MODEL } }));
    const chosen = await fx(fixture, ["provider", "gateway"]);
    expect(chosen.code, chosen.stderr).toBe(0);
    const saved = () => JSON.parse(readFileSync(join(fixture.home, ".fx", "settings.json"), "utf8")).provider;
    expect(saved()).toBe("gateway");
    const retired = await fx(fixture, ["provider", "codex"]);
    expect(retired.code).not.toBe(0);
    expect(saved()).toBe("gateway");
    expect(fixture.seen).toEqual([]);
  }, TIMEOUT);
});
