// Bundles the editor page into ../build/web for the app to load.
import { cp, mkdir, rm } from "node:fs/promises";

const out = new URL("../build/web/", import.meta.url).pathname;
await rm(out, { recursive: true, force: true });
await mkdir(out, { recursive: true });
const result = await Bun.build({
  entrypoints: ["./src/main.ts"],
  outdir: out,
  minify: true,
  target: "browser",
  format: "esm",
  // Mermaid lands in its own chunks and loads only when a diagram appears.
  splitting: true,
  naming: { entry: "[name].[ext]", chunk: "chunk-[hash].[ext]", asset: "[name].[ext]" },
});
if (!result.success) {
  for (const log of result.logs) console.error(log);
  process.exit(1);
}
await cp("./src/index.html", out + "index.html");
const size = (bytes: number) => `${(bytes / 1024).toFixed(0)}K`;
const chunks = result.outputs.filter((o) => o.kind === "chunk");
for (const o of result.outputs.filter((o) => o.kind !== "chunk")) console.log(`${o.path.replace(out, "")} ${size(o.size)}`);
console.log(`${chunks.length} lazy chunks ${size(chunks.reduce((sum, o) => sum + o.size, 0))}`);

// Quick Look runs independently of the editor and uses JavaScriptCore without a DOM.
const preview = await Bun.build({
  entrypoints: ["./src/preview.ts"],
  outdir: new URL("../build/quick-look/", import.meta.url).pathname,
  minify: true,
  target: "browser",
  format: "iife",
  plugins: [{
    name: "dom-free-character-references",
    setup(build) {
      // The browser entry point decodes entities using document.createElement.
      build.onResolve({ filter: /^decode-named-character-reference$/ }, () => ({
        path: Bun.resolveSync("decode-named-character-reference", import.meta.dir),
      }));
    },
  }],
});
if (!preview.success) {
  for (const log of preview.logs) console.error(log);
  process.exit(1);
}

// Load the layout engine in the extension's WebKit view only for Mermaid documents.
const previewDiagrams = await Bun.build({
  entrypoints: ["./src/preview-diagrams.ts"],
  outdir: new URL("../build/quick-look/", import.meta.url).pathname,
  minify: true,
  target: "browser",
  format: "iife",
});
if (!previewDiagrams.success) {
  for (const log of previewDiagrams.logs) console.error(log);
  process.exit(1);
}
