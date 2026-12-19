// The interactive footer shows the latest cache hit and the session totals with
// default status line settings. Replies come from a loopback server.
import { expect, test } from "bun:test";
import { completion, createConfiguredProviderFixture } from "./fixtures/chat-completions";
import { TmuxSession, tmuxAvailable } from "./tmux-helpers";

test.skipIf(!tmuxAvailable())("cold, warm and unreported cache usage render independently of session totals", async () => {
  const replies = [
    { input: 1000, cached: 0, hit: "CH0.0%", total: "in1.0k", reads: "R0" },
    { input: 2000, cached: 1992, hit: "CH99.6%", total: "in3.0k", reads: "R1.9k" },
    { input: 3000, cached: undefined, hit: "CH?", total: "in6.0k", reads: "R1.9k" },
  ];
  let index = 0;
  const f = createConfiguredProviderFixture(() => {
    const reply = replies[index];
    if (!reply) return new Response("unexpected request", { status: 500 });
    const id = ++index;
    return completion("local-model", "fixture reply " + id, reply.input, reply.cached, "footer-" + id);
  });
  let tui: TmuxSession | null = null;
  try {
    Object.assign(f.settings, {
      provider: "omlx",
      providers: { omlx: f.settings.providers.local },
      models: { omlx: "local-model" },
      session_titles: false,
    });
    f.save();
    tui = await TmuxSession.create({ cwd: f.workspace, env: { ...f.env, AI_GATEWAY_API_KEY: undefined, FX_GATEWAY_CHAT_URL: undefined, FX_GATEWAY_BASE_URL: undefined }, width: 200, height: 40 });
    await tui.waitForComposer(15000);
    for (const [i, reply] of replies.entries()) {
      await tui.sendText("fixture turn " + (i + 1));
      await tui.sendKeys("Enter");
      await tui.waitForReplyAndTurnEnd("fixture reply " + (i + 1), 20000);
      const pane = await tui.waitForPane(text => text.includes(reply.hit) && text.includes(reply.total), 10000);
      const footer = pane.split("\n").find(line => line.includes(reply.hit) && line.includes(reply.total));
      expect(footer).toContain(reply.reads);
      expect(footer).toContain("↓" + 3 * (i + 1));
    }
    expect(index).toBe(replies.length);
    await tui.resizeWindow(40, 24);
    const narrow = await tui.waitForPane(text => text.includes("CH?"), 10000);
    for (const line of narrow.split("\n")) expect(Bun.stringWidth(line)).toBeLessThanOrEqual(40);
  } finally {
    await tui?.kill();
    f.close();
  }
}, 90000);
