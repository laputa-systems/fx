// No prompt is submitted, and no live model provider is needed.
import { expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { TmuxSession, tmuxAvailable } from "./tmux-helpers";

const settings = {
  provider: "omlx",
  auto_upgrade: false,
  providers: {
    omlx: { protocol: "openai-chat-completions", base_url: "http://127.0.0.1:8000/v1", auth: { type: "none" }, model_metadata: { "local-model": { context_window: 131072, max_output_tokens: 8192 } } },
  },
  models: { omlx: "local-model" },
};

function editorEnv(home: string, editor: string) {
  return {
    HOME: home, FX_HOME: undefined, EDITOR: editor, VISUAL: undefined,
    AI_GATEWAY_API_KEY: undefined, VERCEL_OIDC_TOKEN: undefined,
    FX_TEST_SKIP_ONBOARDING: "1", FX_AUTO_UPGRADE: "0", FX_SOUND: "0",
  };
}

test.skipIf(!tmuxAvailable())("Ctrl+G edits a draft and returns to the composer without submitting", async () => {
  const home = mkdtempSync(join(tmpdir(), "fx-editor-"));
  const editor = join(home, "editor");
  const seen = join(home, "seed");
  let session: TmuxSession | null = null;
  try {
    mkdirSync(join(home, ".fx"));
    writeFileSync(join(home, ".fx", "settings.json"), JSON.stringify(settings));
    writeFileSync(editor, '#!/bin/sh\ncat "$1" > "$HOME/seed"\nprintf "edited draft\\nsecond line\\n" > "$1"\n');
    chmodSync(editor, 0o700);
    session = await TmuxSession.create({ cwd: home, width: 120, height: 30, env: editorEnv(home, editor) });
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

test.skipIf(!tmuxAvailable())("Ctrl+G keeps Unicode text across a resize and leaves an open menu alone", async () => {
  const home = mkdtempSync(join(tmpdir(), "fx-editor-"));
  const editor = join(home, "editor");
  const seen = join(home, "seed");
  const runs = join(home, "runs");
  let session: TmuxSession | null = null;
  try {
    mkdirSync(join(home, ".fx"));
    writeFileSync(join(home, ".fx", "settings.json"), JSON.stringify(settings));
    writeFileSync(editor, '#!/bin/sh\necho run >> "$HOME/runs"\ncat "$1" > "$HOME/seed.part" && mv "$HOME/seed.part" "$HOME/seed"\nwhile [ ! -e "$HOME/go" ]; do sleep 0.05; done\nprintf "héllo 世界 🎉\\n" > "$1"\n');
    chmodSync(editor, 0o700);
    session = await TmuxSession.create({ cwd: home, width: 120, height: 30, env: editorEnv(home, editor) });
    await session.waitForComposer(15000);
    await session.sendLiteralText("naïve ✓");
    await session.sendKeys("C-g");
    const deadline = Date.now() + 15000;
    while (!existsSync(seen) && Date.now() < deadline) await Bun.sleep(50);
    expect(readFileSync(seen, "utf8")).toBe("naïve ✓");
    await session.resizeWindow(90, 24);
    writeFileSync(join(home, "go"), "");
    await session.waitForPane(text => text.includes("héllo 世界 🎉"), 15000);
    await session.sendKeys("C-u");
    await session.waitForPane(text => !text.includes("héllo"), 5000);
    await session.sendText("/settings");
    await session.sendKeys("Enter");
    await session.waitForPane(text => text.includes("esc close"), 5000);
    await session.sendKeys("C-g");
    await session.sendKeys("Escape");
    await session.waitForPane(text => !text.includes("esc close"), 5000);
    expect(readFileSync(runs, "utf8")).toBe("run\n");
  } finally {
    await session?.kill();
    rmSync(home, { recursive: true, force: true });
  }
}, 60000);
