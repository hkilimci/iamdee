// Records a demo scenario: serves the editor page from STAGE, drives it in
// headless Chrome over the DevTools protocol, and saves one PNG per state to
// OUT, with how long each is shown in OUT/frames.json.
//
//   bun scripts/demo/drive.ts SCENARIO.ts STAGE OUT
//
// A scenario's default export gets a `Demo` and plays the video with it. It
// may also export `viewport` ({ width, height }) and `theme` ("light" | "dark").

import { mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

export type Author = { id: string; name: string } | null;
/** A CSS selector, optionally narrowed to the element whose text starts with `text`. */
export type Target = { selector: string; text?: string };

export interface Demo {
  /** Replace the window's document. */
  load(markdown: string): Promise<void>;
  /** Merge a new version of the file, as when an agent writes it; null for an unreported change. */
  merge(markdown: string, author: Author): Promise<void>;
  /** Show `text` in the pill at the top, or hide it with "". */
  caption(text: string): Promise<void>;
  /** Hold the current state on screen for `ms`. */
  hold(ms: number): Promise<void>;
  /** Move the pointer to the target's center, over a few frames. */
  point(target: Target): Promise<void>;
  /** Click the target (count 2 for a double-click). */
  click(target: Target, count?: number): Promise<void>;
  caretAfter(text: string): Promise<void>;
  /** Type into whatever has focus, a character per frame. */
  type(text: string, msPerCharacter?: number): Promise<void>;
  key(key: string): Promise<void>;
  /** Run JavaScript in the page and return its value. */
  eval<T = unknown>(expression: string): Promise<T>;
}

const [scenarioPath, stage, out] = process.argv.slice(2);
if (!scenarioPath || !stage || !out) throw new Error("usage: bun drive.ts SCENARIO.ts STAGE OUT");
const scenario = await import(resolve(scenarioPath));
const viewport = { width: 900, height: 680, ...scenario.viewport };
const theme: string = scenario.theme ?? process.env.THEME ?? "light";
mkdirSync(out, { recursive: true });

const server = Bun.serve({
  port: 0,
  hostname: "127.0.0.1",
  async fetch(request) {
    const file = Bun.file(join(stage, new URL(request.url).pathname));
    return (await file.exists()) ? new Response(file) : new Response("Not found", { status: 404 });
  },
});
const profile = mkdtempSync(join(tmpdir(), "iamdee-demo-chrome-"));
const chrome = Bun.spawn([process.env.CHROME ?? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  "--headless=new", "--disable-gpu", "--hide-scrollbars", "--remote-debugging-port=0", `--user-data-dir=${profile}`, "about:blank"],
  { stdout: "ignore", stderr: "ignore" });

try {
  // Chrome writes the port it picked to DevToolsActivePort.
  let port = "";
  for (let i = 0; i < 100 && !port; i++) {
    await Bun.sleep(100);
    port = (await Bun.file(join(profile, "DevToolsActivePort")).text().catch(() => "")).split("\n")[0] ?? "";
  }
  const targets: { type: string; webSocketDebuggerUrl: string }[] = await fetch(`http://127.0.0.1:${port}/json`).then((r) => r.json());
  const socket = new WebSocket(targets.find((t) => t.type === "page")!.webSocketDebuggerUrl);
  await new Promise((r) => (socket.onopen = r));
  let nextId = 1;
  const waiting = new Map<number, (message: any) => void>();
  socket.onmessage = (event) => {
    const message = JSON.parse(String(event.data));
    waiting.get(message.id)?.(message);
  };
  const send = (method: string, params: object = {}) => new Promise<any>((resolve) => {
    const id = nextId++;
    waiting.set(id, resolve);
    socket.send(JSON.stringify({ id, method, params }));
  });
  const evaluate = async (expression: string) => {
    const { result } = await send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description ?? result.exceptionDetails.text);
    return result.result?.value;
  };
  const call = (fn: string, ...args: unknown[]) => evaluate(`${fn}(${args.map((a) => JSON.stringify(a)).join(",")})`);

  await send("Emulation.setDeviceMetricsOverride", { ...viewport, deviceScaleFactor: 2, mobile: false });
  await send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: theme }] });
  await send("Page.navigate", { url: `http://127.0.0.1:${server.port}/demo.html` });
  while (!(await evaluate("!!(window.demo && window.iamdee)").catch(() => false))) await Bun.sleep(50);

  const frames: { file: string; ms: number }[] = [];
  const hold = async (ms: number) => {
    await evaluate("new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))");
    const { result } = await send("Page.captureScreenshot", { format: "png" });
    const file = `${String(frames.length).padStart(4, "0")}.png`;
    await Bun.write(join(out, file), Buffer.from(result.data, "base64"));
    frames.push({ file, ms });
  };
  let pointer = [viewport.width / 2, viewport.height - 80];

  const demo: Demo = {
    load: (markdown) => evaluate(`iamdee.load(${JSON.stringify(markdown)}, null).then(() => document.activeElement?.blur())`),
    merge: (markdown, author) => call("iamdee.merge", markdown, author),
    caption: (text) => call("demo.caption", text),
    hold,
    async point(target) {
      const [x, y] = await call("demo.center", target);
      for (let i = 1; i <= 8; i++) {
        await call("demo.pointer", pointer[0]! + ((x - pointer[0]!) * i) / 8, pointer[1]! + ((y - pointer[1]!) * i) / 8);
        await hold(40);
      }
      pointer = [x, y];
    },
    click: (target, count = 1) => call("demo.click", target, count),
    caretAfter: (text) => call("demo.caretAfter", text),
    async type(text, msPerCharacter = 85) {
      for (const character of text) {
        await call("demo.type", character);
        await hold(msPerCharacter);
      }
    },
    key: (key) => call("demo.key", key),
    eval: (expression) => evaluate(expression),
  };

  await scenario.default(demo);
  await Bun.write(join(out, "frames.json"), JSON.stringify(frames));
  console.log(`${frames.length} frames, ${(frames.reduce((sum, f) => sum + f.ms, 0) / 1000).toFixed(1)}s`);
  socket.close();
} finally {
  chrome.kill();
  await chrome.exited;
  server.stop(true);
  rmSync(profile, { recursive: true, force: true });
}
