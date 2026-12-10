import { headingSlugs } from "./anchors";
import { previewDocument, renderMarkdownBody } from "./markdown/render";
import { renderDiagramsIn } from "./markdown/render-diagrams";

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

  await renderDiagramsIn(template.content, false);
  return previewDocument(template.innerHTML);
}
