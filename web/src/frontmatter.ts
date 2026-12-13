// The front matter box: a plain text field above the document, with an undo
// history of its own. Like the body, it keeps its text in Yjs, so that undo
// takes back only what the user typed: text merged in from the file is
// applied untracked and stays when the user's edits around it are undone.

import * as Y from "yjs";
import { editText } from "./sync";

/** The Yjs transaction origin for the user's typing, the only one undo tracks. */
const USER = "user";

export class FrontmatterBox {
  readonly element: HTMLElement;
  private ydoc = new Y.Doc();
  private history = this.track();
  private value = "";

  /** `edited` is called after every change the user makes, typing or undoing. */
  constructor(document: Document, private readonly edited: () => void) {
    this.element = document.createElement("pre");
    this.element.className = "frontmatter";
    this.element.setAttribute("contenteditable", "plaintext-only");
    this.element.setAttribute("spellcheck", "false");
    this.element.hidden = true;
    this.element.addEventListener("input", () => {
      const next = this.element.textContent ?? "";
      this.ydoc.transact(() => editText(this.ytext, this.value, next), USER);
      this.value = next;
      this.edited();
    });
    // Cmd-Z in the box, and WebKit's own undo, use this history instead of
    // the browser's, which merges would leave out of step with the text.
    this.element.addEventListener("keydown", (event) => {
      if (!event.metaKey || event.altKey || event.ctrlKey) return;
      const key = event.key.toLowerCase();
      if (key !== "z" && key !== "y") return;
      event.preventDefault();
      if (key === "z" && !event.shiftKey) this.undo();
      else this.redo();
    });
    this.element.addEventListener("beforeinput", (event) => {
      if (event.inputType !== "historyUndo" && event.inputType !== "historyRedo") return;
      event.preventDefault();
      if (event.inputType === "historyUndo") this.undo();
      else this.redo();
    });
  }

  get text(): string {
    return this.value;
  }

  hasFocus(): boolean {
    return this.element.ownerDocument.activeElement === this.element;
  }

  setReadOnly(readOnly: boolean): void {
    this.element.setAttribute("contenteditable", readOnly ? "false" : "plaintext-only");
  }

  /** Show `text` for a newly loaded document, with no history. */
  reset(text: string): void {
    this.history.destroy();
    this.ydoc.destroy();
    this.ydoc = new Y.Doc();
    this.history = this.track();
    this.ydoc.getText().insert(0, text);
    this.show(text);
  }

  /** Show `text` from somewhere other than the user (a merge), not as an undoable edit. */
  update(text: string): void {
    if (text !== this.value) editText(this.ytext, this.value, text);
    this.show(text);
  }

  /** Undo the user's last edit. False if there was none. */
  undo(): boolean {
    return this.step(() => this.history.undo());
  }

  redo(): boolean {
    return this.step(() => this.history.redo());
  }

  private get ytext(): Y.Text {
    return this.ydoc.getText();
  }

  private track(): Y.UndoManager {
    return new Y.UndoManager(this.ydoc.getText(), { trackedOrigins: new Set([USER]) });
  }

  private step(apply: () => unknown): boolean {
    if (this.element.contentEditable === "false") return false;
    const before = this.value;
    if (!apply()) return false;
    const after = this.ytext.toString();
    this.value = after;
    this.element.textContent = after;
    this.placeCaret(caretAfter(before, after));
    this.edited();
    return true;
  }

  private show(text: string): void {
    this.value = text;
    if (this.element.textContent !== text) this.element.textContent = text;
    this.element.hidden = text === "";
  }

  private placeCaret(offset: number): void {
    const node = this.element.firstChild;
    const selection = this.element.ownerDocument.getSelection();
    if (!node || !selection || !this.hasFocus()) return;
    selection.collapse(node, Math.min(offset, node.textContent?.length ?? 0));
  }
}

/** Where the caret goes after `before` became `after`: the end of what changed. */
export function caretAfter(before: string, after: string): number {
  let suffix = 0;
  const max = Math.min(before.length, after.length);
  while (suffix < max && before[before.length - 1 - suffix] === after[after.length - 1 - suffix]) suffix++;
  return after.length - suffix;
}
