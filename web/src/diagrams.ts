// Mermaid diagrams. A ```mermaid code block renders as its diagram; putting
// the cursor in it (or clicking the diagram) reveals the source above a live
// preview. The document model is untouched: it is still a code block, and it
// is saved as one.

import { $prose, $view } from "@milkdown/kit/utils";
import { codeBlockSchema } from "@milkdown/kit/preset/commonmark";
import { Plugin, TextSelection } from "@milkdown/kit/prose/state";
import { Decoration, DecorationSet, type EditorView, type NodeView } from "@milkdown/kit/prose/view";
import type { Node as ProseNode } from "@milkdown/kit/prose/model";

export type Renderer = (id: string, source: string, dark: boolean) => Promise<string>;

const isDiagram = (node: ProseNode) => node.type.name === "code_block" && node.attrs.language === "mermaid";

const darkQuery = typeof matchMedia === "function" ? matchMedia("(prefers-color-scheme: dark)") : null;
const isDark = () => darkQuery?.matches ?? false;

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

const views = new Set<CodeBlockView>();
darkQuery?.addEventListener("change", () => views.forEach((view) => view.render(true)));

/** Render every diagram again, for when what it may load has changed. */
export function rerenderAll(): void {
  views.forEach((view) => view.render(true, true));
}

class CodeBlockView implements NodeView {
  readonly dom: HTMLElement;
  readonly contentDOM: HTMLElement;
  private readonly pre: HTMLElement;
  private readonly preview: HTMLElement;
  private rendered: { source: string; dark: boolean } | null = null;
  private timer: ReturnType<typeof setTimeout> | undefined;

  constructor(
    private node: ProseNode,
    private readonly view: EditorView,
    private readonly getPos: () => number | undefined,
  ) {
    const doc = view.dom.ownerDocument;
    this.dom = doc.createElement("div");
    this.dom.className = "code-block";
    this.pre = doc.createElement("pre");
    this.contentDOM = doc.createElement("code");
    this.pre.append(this.contentDOM);
    this.preview = doc.createElement("div");
    this.preview.className = "diagram";
    this.preview.contentEditable = "false";
    this.preview.addEventListener("mousedown", (event) => this.editSource(event));
    this.dom.append(this.pre, this.preview);
    views.add(this);
    this.sync();
  }

  update(node: ProseNode): boolean {
    if (node.type !== this.node.type) return false;
    this.node = node;
    this.sync();
    return true;
  }

  // The preview is ours; only the code itself is ProseMirror's to watch.
  ignoreMutation(mutation: MutationRecord | { type: "selection"; target: Node }): boolean {
    if (mutation.type === "selection") return false;
    return !this.contentDOM.contains(mutation.target);
  }

  stopEvent(event: Event): boolean {
    return this.preview.contains(event.target as Node);
  }

  destroy(): void {
    clearTimeout(this.timer);
    views.delete(this);
  }

  /** Render the diagram if the source or theme changed since last time, or if `force`d. */
  render(immediately = false, force = false): void {
    clearTimeout(this.timer);
    if (!isDiagram(this.node)) return;
    const source = this.node.textContent;
    const dark = isDark();
    if (!force && this.rendered?.source === source && this.rendered.dark === dark) return;
    const run = () => {
      this.rendered = { source, dark };
      if (!source.trim()) {
        this.show("Empty diagram", "diagram-empty");
        return;
      }
      void renderDiagram(source, dark).then(
        (svg) => {
          if (this.rendered?.source === source) this.preview.innerHTML = svg;
        },
        (error: unknown) => {
          if (this.rendered?.source === source) this.show(errorText(error), "diagram-error");
        },
      );
    };
    // The first render is immediate; re-renders wait for a pause in typing.
    if (immediately || !this.rendered) run();
    else this.timer = setTimeout(run, 300);
  }

  private sync(): void {
    const language = String(this.node.attrs.language ?? "");
    if (language) this.pre.dataset.language = language;
    else delete this.pre.dataset.language;
    const diagram = isDiagram(this.node);
    this.dom.classList.toggle("mermaid", diagram);
    this.preview.hidden = !diagram;
    if (diagram) {
      this.render();
    } else {
      this.rendered = null;
      this.preview.replaceChildren();
    }
  }

  private show(message: string, className: string): void {
    const note = this.preview.ownerDocument.createElement("div");
    note.className = className;
    note.textContent = message;
    this.preview.replaceChildren(note);
  }

  /** Clicking the diagram puts the cursor at the end of its source. */
  private editSource(event: MouseEvent): void {
    event.preventDefault();
    const pos = this.getPos();
    if (pos == null) return;
    const { state } = this.view;
    const end = pos + 1 + this.node.content.size;
    this.view.dispatch(state.tr.setSelection(TextSelection.create(state.doc, end)).scrollIntoView());
    this.view.focus();
  }
}

function errorText(error: unknown): string {
  const message = error instanceof Error ? error.message : String(error);
  return message.split("\n").filter((line) => line.trim()).slice(0, 4).join("\n");
}

const codeBlockView = $view(codeBlockSchema.node, () => (node, view, getPos) => new CodeBlockView(node, view, getPos));

/** Marks the diagram holding the cursor so its source shows. */
const editingDiagram = $prose(
  () =>
    new Plugin({
      props: {
        decorations(state) {
          const { $from, $to } = state.selection;
          for (let depth = $from.depth; depth > 0; depth--) {
            const node = $from.node(depth);
            if (!isDiagram(node)) continue;
            const start = $from.before(depth);
            if ($to.pos > start + node.nodeSize) return null;
            return DecorationSet.create(state.doc, [
              Decoration.node(start, start + node.nodeSize, { class: "editing" }),
            ]);
          }
          return null;
        },
      },
    }),
);

export const diagrams = [codeBlockView, editingDiagram].flat();
