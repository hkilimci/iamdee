import codeStyles from "../code-highlight.css" with { type: "text" };
import editorStyles from "../style.css" with { type: "text" };
import { renderMarkdownBody, standaloneDocument } from "./render";

const finderStyles = `
${editorStyles}
${codeStyles}
#editor { padding-bottom: 3rem; }
.markdown-body .diagram { cursor: default; }
`;

export function renderFinderBody(markdown: string): string {
  // Micromark has already escaped these class values. The editor's code block
  // styles use the same values as data attributes for the language labels.
  return renderMarkdownBody(markdown).replace(/<pre><code class="language-([^"]+)">/g,
    '<pre data-language="$1"><code class="language-$1">');
}

export function finderPreviewDocument(content: string): string {
  return standaloneDocument(`<main id="editor" class="markdown-body">${content}</main>`, finderStyles);
}

export function renderMarkdownPreview(markdown: string): string {
  return finderPreviewDocument(renderFinderBody(markdown));
}
