// Page entry point: wires the editor to the native app through
// `window.webkit.messageHandlers.iamdee` and exposes `window.iamdee` for the
// Swift side to call with evaluateJavaScript / callAsyncJavaScript.

import "@milkdown/kit/prose/view/style/prosemirror.css";
import "@milkdown/kit/prose/tables/style/tables.css";
import "@milkdown/kit/prose/gapcursor/style/gapcursor.css";
import "./style.css";
import codeStyles from "./code-highlight.css" with { type: "text" };
import { MarkdownEditor, type CommandName } from "./editor";
import { rerenderAll, settled } from "./diagrams";
import { findHeading } from "./anchors";
import { exportHTML, exportImageSources } from "./export";
import { setRemoteImagesAllowed } from "./remote";
import type { Image } from "./images";
import type { Author } from "./highlights";
import type { DiagramImageMessage } from "./diagram-actions";

type Message =
  | DiagramImageMessage
  | { type: "ready" }
  | { type: "changed"; dirty: boolean }
  | { type: "tableCommandsChanged"; commands: readonly string[] }
  | { type: "outlineChanged"; available: boolean; visible: boolean }
  | { type: "openLink"; href: string }
  | { type: "renameAgent"; id: string; name: string };

declare global {
  interface Window {
    webkit?: { messageHandlers?: { iamdee?: { postMessage(message: Message): void } } };
    iamdee: typeof api;
  }
}

const post = (message: Message) => window.webkit?.messageHandlers?.iamdee?.postMessage(message);

const syntaxStylesheet = document.createElement("style");
syntaxStylesheet.textContent = codeStyles;
document.head.append(syntaxStylesheet);

const root = document.getElementById("editor")!;
const editor = new MarkdownEditor(root, {
  changed: (dirty) => post({ type: "changed", dirty }),
  tableCommandsChanged: (commands) => post({ type: "tableCommandsChanged", commands }),
  outlineChanged: (available, visible) => post({ type: "outlineChanged", available, visible }),
  renameAgent: (id, name) => post({ type: "renameAgent", id, name }),
  openLink(href) {
    if (href.startsWith("#")) {
      // Looked up by heading text rather than by id, which could also match
      // the page's own elements.
      const headings = [...root.querySelectorAll(".markdown-body :is(h1, h2, h3, h4, h5, h6)")];
      const index = findHeading(href, headings.map((h) => h.textContent ?? ""));
      headings[index]?.scrollIntoView({ behavior: "smooth" });
      return;
    }
    post({ type: "openLink", href: new URL(href, folder ?? location.href).href });
  },
});

// Links open on Cmd-click, so show the pointer only while Cmd is held.
const trackCmd = (event: KeyboardEvent | MouseEvent) =>
  document.body.classList.toggle("cmd-down", event.metaKey);
window.addEventListener("keydown", trackCmd);
window.addEventListener("keyup", trackCmd);
window.addEventListener("mousemove", trackCmd);
window.addEventListener("blur", () => document.body.classList.remove("cmd-down"));

/**
 * The folder relative links resolve against, or null for a document that has
 * none yet. Resources resolve from the file system root then, so images with
 * absolute paths (dropped into an untitled document) still load.
 */
let folder: string | null = null;

function setBase(href: string | null) {
  folder = href;
  let base = document.querySelector("base");
  if (!base) {
    base = document.createElement("base");
    document.head.prepend(base);
  }
  base.href = href ?? "iamdee://file/";
}

// Where a drag is over the page, so that files the app takes from a drop
// land there.
let dropPoint: { x: number; y: number } | null = null;
window.addEventListener("dragover", (event) => (dropPoint = { x: event.clientX, y: event.clientY }), true);

const api = {
  /** Load a document. `base` is the URL relative images and links resolve against. */
  async load(text: string, base: string | null) {
    setBase(base);
    await editor.load(text);
    editor.focus();
  },
  setBase,
  /**
   * The file changed on disk; fold its new text into the document. `author`
   * is the agent that reported the edit, if any.
   */
  merge: (text: string, author: Author | null = null) => editor.merge(text, author),
  /** An agent was renamed, perhaps in another window. */
  renameAgent: (id: string, name: string) => editor.renameAgent(id, name),
  getMarkdown: () => editor.getMarkdown(),
  serialize: () => editor.serialize(),
  exportHTML,
  exportImageSources,
  collapseSelection: () => editor.collapseSelection(),
  markSaved: (text: string) => editor.markSaved(text),
  run: (name: CommandName, arg?: unknown) => editor.run(name, arg),
  history: (direction: "undo" | "redo") => editor.history(direction),
  setReadOnly: (value: boolean) => editor.setReadOnly(value),
  /** Image files were dropped on the window: link them where the drag ended. */
  insertImages: (images: Image[]) => editor.insertImages(images, dropPoint),
  selectedText: () => editor.selectedText(),
  selectedLink: () => editor.selectedLink(),
  toggleSource: () => editor.toggleSource(),
  toggleOutline: () => editor.toggleOutline(),
  isSourceMode: () => editor.isSourceMode(),
  focus: () => editor.focus(),
  /** Show remote images, which are blocked until the user asks for them. */
  allowRemoteImages() {
    setRemoteImagesAllowed(true);
    rerenderAll();
  },
  /** Resolves once pending diagrams have rendered. */
  settled,
};

window.iamdee = api;
post({ type: "ready" });
