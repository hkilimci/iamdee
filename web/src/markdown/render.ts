import { micromark } from "micromark";
import { gfm, gfmHtml } from "micromark-extension-gfm";
import { math, mathHtml } from "micromark-extension-math";
import { splitFrontmatter } from "./frontmatter";
import { mathRenderOptions } from "./math-render";
import { highlightCodeHTML } from "./code-tokens";
import codeStyles from "../code-highlight.css" with { type: "text" };

export function renderMarkdownBody(markdown: string): string {
  const { body } = splitFrontmatter(markdown);
  return highlightCodeHTML(micromark(body, {
    extensions: [gfm(), math()],
    htmlExtensions: [gfmHtml(), mathHtml(mathRenderOptions)],
  }));
}

const exportStyles = `
:root { color-scheme: light dark; }
body { font: 16px/1.6 -apple-system, sans-serif; color: CanvasText; background: Canvas; margin: 0; }
main { max-width: 48rem; padding: 32px; margin: auto; overflow-wrap: anywhere; }
h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin-block: 1.4em .5em; }
main > :first-child { margin-top: 0; }
a { color: LinkText; }
blockquote { margin-inline: 0; padding-inline-start: 1rem; border-inline-start: 3px solid GrayText; }
pre, code { font-family: ui-monospace, monospace; background: color-mix(in srgb, CanvasText 8%, Canvas); border-radius: 4px; }
code { padding: .12em .25em; }
pre { white-space: pre-wrap; padding: .8rem; }
pre code { padding: 0; background: transparent; }
table { border-collapse: collapse; }
th, td { border: 1px solid GrayText; padding: .3rem .6rem; }
img, svg { max-width: 100%; height: auto; }
figure { margin: 1em 0; color-scheme: light; background: #fff; }
hr { border: 0; border-top: 1px solid GrayText; }
@media print { :root { color-scheme: light; } main { padding: 0; } h1, h2, h3 { break-after: avoid; } }
${codeStyles}
`;

export function standaloneDocument(content: string, styles: string): string {
  return `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data: cid:; base-uri 'none'; form-action 'none'">
<title>Markdown Preview</title>
<style>${styles}</style>
</head>
<body>${content}</body>
</html>`;
}

export function previewDocument(content: string): string {
  return standaloneDocument(`<main>${content}</main>`, exportStyles);
}
