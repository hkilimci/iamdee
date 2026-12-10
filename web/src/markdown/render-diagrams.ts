import { renderDiagram } from "../mermaid";

/** Replace valid Mermaid fences in a rendered document. Invalid fences keep their source. */
export async function renderDiagramsIn(content: ParentNode, dark: boolean): Promise<void> {
  for (const code of content.querySelectorAll("pre > code.language-mermaid")) {
    if (!code.textContent?.trim()) continue;
    try {
      const figure = code.ownerDocument.createElement("figure");
      figure.className = "diagram";
      figure.innerHTML = await renderDiagram(code.textContent, dark);
      code.parentElement?.replaceWith(figure);
    } catch {
      // Keep the readable source if the diagram could not be rendered.
    }
  }
}
