import { expect, test } from "bun:test";
import { setRenderer } from "../src/diagrams";
import { exportHTML, exportImageSources } from "../src/export";
import { renderMarkdownPreview } from "../src/markdown/finder-preview";

test("preview formats GFM and math without running document HTML", () => {
  const preview = renderMarkdownPreview([
    "---", "title: Front matter", "---", "", "# Heading",
    "", "| A | B |", "| - | - |", "| 1 | 2 |",
    "", "Inline $x^2$.", "", "$$", "\\frac{1}{2}", "$$",
    "", "<script>throw new Error('unsafe')</script>",
    "", "[bad](javascript:alert%281%29)",
  ].join("\n"));

  expect(preview).toContain("<h1>Heading</h1>");
  expect(preview).toContain("<table>");
  expect(preview).toContain('<math xmlns="http://www.w3.org/1998/Math/MathML">');
  expect(preview).toContain('display="block"');
  const page = document.createElement("template");
  page.innerHTML = preview;
  expect(page.content.querySelector("main")?.textContent).not.toContain("Front matter");
  expect(preview).not.toContain("<script>");
  expect(preview).not.toContain("javascript:");
});

test("preview and export color labeled fences while preserving literal code", async () => {
  const source = 'const text = "<script>&lt;</script>";\nconst number = 42;';
  const markdown = [
    "```javascript", source, "```",
    "", "```unknown", source, "```",
    "", "```", source, "```",
  ].join("\n");

  for (const html of [renderMarkdownPreview(markdown), await exportHTML(markdown, {})]) {
    const page = document.createElement("template");
    page.innerHTML = html;
    const [javascript, unknown, plain] = page.content.querySelectorAll("pre > code");
    expect(javascript?.querySelector(".hljs-keyword")?.textContent).toBe("const");
    expect(javascript?.querySelector(".hljs-number")?.textContent).toBe("42");
    expect(javascript?.textContent).toBe(`${source}\n`);
    expect(unknown?.textContent).toBe(`${source}\n`);
    expect(plain?.textContent).toBe(`${source}\n`);
    expect(unknown?.innerHTML).not.toContain("hljs-");
    expect(plain?.innerHTML).not.toContain("hljs-");
    expect(page.content.querySelector("script")).toBeNull();
  }
});

test("export includes heading anchors, local image bytes and Mermaid SVG", async () => {
  setRenderer(async (_id, source) => {
    if (source.includes("invalid")) throw new Error("invalid diagram");
    return '<svg viewBox="0 0 10 10"><text>Diagram</text></svg>';
  });
  try {
    const markdown = [
      "# Heading", "", "![Local](local.png) ![Remote](https://example.test/p.png)",
      "", "```mermaid", "flowchart LR; A --> B", "```",
      "", "```mermaid", "invalid", "```",
    ].join("\n");
    expect(exportImageSources(markdown)).toEqual(["local.png", "https://example.test/p.png"]);
    const html = await exportHTML(markdown, { "local.png": "data:image/png;base64,AA==" });

    expect(html).toContain('<h1 id="heading">Heading</h1>');
    expect(html).toContain('src="data:image/png;base64,AA=="');
    expect(html).not.toContain("example.test");
    expect(html).toContain("<svg");
    expect(html).toContain(">invalid");
  } finally {
    setRenderer(null);
  }
});
