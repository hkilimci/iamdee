import { isDark } from "./mermaid";
import { renderDiagramsIn } from "./markdown/render-diagrams";

async function renderFinderDiagrams(html: string): Promise<string> {
  const template = document.createElement("template");
  template.innerHTML = html;
  await renderDiagramsIn(template.content, isDark());
  return template.innerHTML;
}

Object.assign(globalThis, { renderFinderDiagrams });
