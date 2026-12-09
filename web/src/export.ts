import { headingSlugs } from "./anchors";
import { renderDiagram } from "./diagrams";
import { previewDocument, renderMarkdownBody } from "./markdown/render";

function contentOf(markdown: string): HTMLTemplateElement {
  const template = document.createElement("template");
  template.innerHTML = renderMarkdownBody(markdown);
  return template;
}

export function exportImageSources(markdown: string): string[] {
  return [...new Set(Array.from(contentOf(markdown).content.querySelectorAll("img"), (img) => img.getAttribute("src") ?? ""))];
}

export async function exportHTML(markdown: string, images: Record<string, string>): Promise<string> {
  const template = contentOf(markdown);
  const headings = [...template.content.querySelectorAll("h1, h2, h3, h4, h5, h6")];
  const ids = headingSlugs(headings.map((heading) => heading.textContent ?? ""));
  headings.forEach((heading, index) => { heading.id = ids[index]!; });

  for (const img of template.content.querySelectorAll("img")) {
    const source = img.getAttribute("src") ?? "";
    if (Object.hasOwn(images, source)) img.src = images[source]!;
    else img.replaceWith(document.createTextNode(img.alt));
  }

  for (const code of template.content.querySelectorAll("pre > code.language-mermaid")) {
    if (!code.textContent?.trim()) continue;
    try {
      const figure = document.createElement("figure");
      figure.innerHTML = await renderDiagram(code.textContent, false);
      code.parentElement?.replaceWith(figure);
    } catch {
      // Preserve the source of invalid diagrams in the exported document.
    }
  }
  return previewDocument(template.innerHTML);
}
