// Run with the fleet build: zig build -Dprofile=fleet, then
// cd tests/e2e && bun test tui-external-editor.test.ts.
// No prompt is submitted, and no live model provider is needed.
import { expect, test } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { TmuxSession, tmuxAvailable } from "./tmux-helpers";

test.skipIf(!tmuxAvailable())("fleet Ctrl+G edits a draft and returns to the composer without submitting", async () => {
  const home = mkdtempSync(join(tmpdir(), "fx-editor-"));
  const editor = join(home, "editor");
  const seen = join(home, "seed");
  let session: TmuxSession | null = null;
  try {
    mkdirSync(join(home, ".fx"));
    writeFileSync(join(home, ".fx", "settings.json"), JSON.stringify({
      provider: "omlx",
      auto_upgrade: false,
      providers: {
        omlx: { protocol: "openai-chat-completions", base_url: "http://127.0.0.1:8000/v1", auth: { type: "none" }, model_metadata: { "local-model": { context_window: 131072, max_output_tokens: 8192 } } },
      },
      models: { omlx: "local-model" },
    }));
    writeFileSync(editor, '#!/bin/sh\ncat "$1" > "$HOME/seed"\nprintf "edited draft\\nsecond line\\n" > "$1"\n');
    chmodSync(editor, 0o700);
    session = await TmuxSession.create({ cwd: home, width: 120, height: 30, env: {
      HOME: home, FX_HOME: undefined, EDITOR: editor, VISUAL: undefined,
      AI_GATEWAY_API_KEY: undefined, VERCEL_OIDC_TOKEN: undefined,
      FX_TEST_SKIP_ONBOARDING: "1", FX_AUTO_UPGRADE: "0", FX_SOUND: "0",
    } });
    await session.waitForComposer(15000);
    await session.sendLiteralText("original draft");
    await session.sendKeys("C-g");
    const pane = await session.waitForPane(text => text.includes("edited draft") && text.includes("second line"), 15000);
    expect(pane).toContain("edited draft");
    expect(readFileSync(seen, "utf8")).toBe("original draft");
    await session.sendLiteralText("!");
    await session.waitForPane(text => text.includes("second line!"), 5000);
    // Cancellation preserves the edited draft.
    writeFileSync(editor, "#!/bin/sh\nexit 7\n");
    await session.sendKeys("C-g");
    await session.waitForPane(text => text.includes("second line!"), 5000);
    await session.sendLiteralText("?");
    await session.waitForPane(text => text.includes("second line!?"), 5000);
  } finally {
    await session?.kill();
    rmSync(home, { recursive: true, force: true });
  }
}, 60000);
