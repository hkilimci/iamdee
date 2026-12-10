import { common, createLowlight } from "lowlight";

const lowlight = createLowlight(common);
// Highlighting runs synchronously in the editor and in Finder previews.
const maxHighlightLength = 50_000;

export type CodeToken = { from: number; to: number; className: string };
type HighlightNodes = ReturnType<typeof lowlight.highlight>["children"];

export function codeTokens(source: string, language: string): CodeToken[] {
  const name = language.trim().split(/\s+/, 1)[0]?.toLowerCase();
  if (!name || !source || source.length > maxHighlightLength || !lowlight.registered(name)) return [];

  const tokens: CodeToken[] = [];
  let offset = 0;
  function collect(children: HighlightNodes, classes: string[]): void {
    for (const child of children) {
      if (child.type === "text") {
        const end = offset + child.value.length;
        if (end > offset && classes.length) tokens.push({ from: offset, to: end, className: classes.join(" ") });
        offset = end;
      } else if (child.type === "element") {
        const names = child.properties.className;
        const namesInSpan = Array.isArray(names) ? names.filter((name): name is string =>
          typeof name === "string" && /^[\w-]+$/.test(name)) : [];
        collect(child.children, [...classes, ...namesInSpan]);
      }
    }
  }
  try {
    collect(lowlight.highlight(name, source).children, []);
  } catch {
    return [];
  }
  return offset === source.length ? tokens : [];
}

const entities = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' } as const;
const characters = { '&amp;': '&', '&lt;': '<', '&gt;': '>', '&quot;': '"' } as const;
const encode = (text: string): string => text.replace(/[&<>"]/g, (value) => entities[value as keyof typeof entities]);
const decode = (text: string): string => text.replace(/&(amp|lt|gt|quot);/g, (value) => characters[value as keyof typeof characters]);

/** Highlights the escaped, text-only code blocks emitted by the Markdown compiler. */
export function highlightCodeHTML(html: string): string {
  return html.replace(/(<pre><code class="language-([^"]+)">)([^<]*)(<\/code><\/pre>)/g,
    (original: string, start: string, language: string, escapedCode: string, end: string) => {
      const source = decode(escapedCode);
      const tokens = codeTokens(source, decode(language));
      if (!tokens.length) return original;

      const parts = [start];
      let offset = 0;
      for (const token of tokens) {
        parts.push(encode(source.slice(offset, token.from)),
          `<span class="${token.className}">${encode(source.slice(token.from, token.to))}</span>`);
        offset = token.to;
      }
      parts.push(encode(source.slice(offset)), end);
      return parts.join("");
    });
}
