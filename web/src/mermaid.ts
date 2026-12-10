export type Renderer = (id: string, source: string, dark: boolean) => Promise<string>;

export const darkQuery = typeof matchMedia === "function" ? matchMedia("(prefers-color-scheme: dark)") : null;
export const isDark = () => darkQuery?.matches ?? false;

// Mermaid is a few megabytes, so it loads on first use, not with the page.
let mermaid: Promise<typeof import("mermaid").default> | null = null;
let mermaidTheme: boolean | null = null;

const mermaidRenderer: Renderer = async (id, source, dark) => {
  mermaid ??= import("mermaid").then((module) => module.default);
  const api = await mermaid;
  if (mermaidTheme !== dark) {
    api.initialize({
      startOnLoad: false,
      securityLevel: "strict",
      theme: dark ? "dark" : "default",
      fontFamily: getComputedStyle(document.documentElement).getPropertyValue("--font-body"),
    });
    mermaidTheme = dark;
  }
  const { svg } = await api.render(id, source);
  return svg;
};

let renderer: Renderer = mermaidRenderer;

/** Swap the renderer (tests run without a layout engine Mermaid can use). */
export function setRenderer(next: Renderer | null): void {
  renderer = next ?? mermaidRenderer;
}

// Mermaid keeps global state while rendering, so renders run one at a time.
let queue: Promise<unknown> = Promise.resolve();
let nextId = 0;

/** Render through the same queue in the editor and in exported documents. */
export function renderDiagram(source: string, dark: boolean): Promise<string> {
  const id = `iamdee-diagram-${nextId++}`;
  const result = queue.then(() => renderer(id, source, dark)).catch((error: unknown) => {
    document.getElementById(id)?.remove();
    document.getElementById(`d${id}`)?.remove();
    throw error;
  });
  queue = result.catch(() => {});
  return result;
}

/** Resolves once every queued diagram has rendered. */
export function settled(): Promise<void> {
  const current = queue;
  return current.then(() => (queue === current ? undefined : settled()));
}
