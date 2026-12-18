// The WYSIWYG editor that runs inside each document window's WKWebView.
//
// The Swift side owns the file; this module owns the rich-text view of it.
// Swift hands over markdown with `load`, asks for it back with `getMarkdown`
// when saving, passes on changes other programs make to the file with
// `merge`, and listens for `changed` so the window's edited state follows the
// document (including undo back to clean).
//
// The rich document lives in a Yjs CRDT bound to ProseMirror. The deciding is
// done by `sync.ts`; this class holds the live state and applies results.

import {
  Editor,
  rootCtx,
  defaultValueCtx,
  editorViewCtx,
  editorViewOptionsCtx,
  parserCtx,
  serializerCtx,
  remarkStringifyOptionsCtx,
  commandsCtx,
  prosePluginsCtx,
} from "@milkdown/kit/core";
import {
  toggleStrongCommand,
  toggleEmphasisCommand,
  toggleInlineCodeCommand,
  wrapInHeadingCommand,
  turnIntoTextCommand,
  wrapInBlockquoteCommand,
  wrapInBulletListCommand,
  wrapInOrderedListCommand,
  createCodeBlockCommand,
  insertHrCommand,
  toggleLinkCommand,
  sinkListItemCommand,
  liftListItemCommand,
} from "@milkdown/kit/preset/commonmark";
import {
  gfm,
  toggleStrikethroughCommand,
  insertTableCommand,
  addRowBeforeCommand,
  addRowAfterCommand,
  addColBeforeCommand,
  addColAfterCommand,
  tableCellSchema,
  tableHeaderSchema,
} from "@milkdown/kit/preset/gfm";
import { clipboard } from "@milkdown/kit/plugin/clipboard";
import { cursor } from "@milkdown/kit/plugin/cursor";
import { indent } from "@milkdown/kit/plugin/indent";
import { trailing } from "@milkdown/kit/plugin/trailing";
import { $prose } from "@milkdown/kit/utils";
import { keymap } from "@milkdown/kit/prose/keymap";
import { Plugin, TextSelection, type Command, type EditorState } from "@milkdown/kit/prose/state";
import { deleteColumn, deleteRow, deleteTable as removeTable, isInTable, selectedRect } from "@milkdown/kit/prose/tables";
import type { Node as ProseNode } from "@milkdown/kit/prose/model";
import type { EditorView } from "@milkdown/kit/prose/view";
import * as Y from "yjs";
import { ySyncPlugin, ySyncPluginKey, yUndoPlugin, yUndoPluginKey, undoCommand, redoCommand } from "y-prosemirror";
import { commonmarkWithAnchors } from "./anchors";
import { diagrams } from "./diagrams";
import { codeHighlighting } from "./code-highlight";
import { DocumentOutline } from "./document-outline";
import { formulas } from "./math";
import { remoteImages } from "./remote";
import { configureBlocks } from "./markdown/blocks";
import { hasDefinitions, links, withoutInlineLinks } from "./markdown/links";
import { changedRange, sameContent, type Matches } from "./doc";
import { joinFrontmatter, splitFrontmatter } from "./markdown/frontmatter";
import { FrontmatterBox } from "./frontmatter";
import { insertImages, insertImagesInSource, type Image } from "./images";
import { BlockSerializer } from "./serialize";
import { changes } from "./changes";
import { caret } from "./caret";
import { slashMenu, type SlashAction } from "./slash-menu";
import { tableCellMenu, type TableMenuAction } from "./table-cell-menu";
import { AgentHighlights, Agents, type Author } from "./highlights";
import { DISK_CLIENT, FRAGMENT, editTowards, mergeText, syncFragment, type State } from "./sync";

export { splitFrontmatter } from "./markdown/frontmatter";

export type Host = {
  /** Called after every change to the content, with whether it is now unsaved. */
  changed(dirty: boolean): void;
  /** Called when the user asks to open a link (Cmd-click). */
  openLink(href: string): void;
  /** Called when the user renames an agent, so other windows can follow. */
  renameAgent?(id: string, name: string): void;
  tableCommandsChanged?(commands: readonly TableCommand[]): void;
  outlineChanged?(available: boolean, visible: boolean): void;
};

const stringifyOptions = {
  bullet: "-",
  bulletOther: "*",
  bulletOrdered: ".",
  emphasis: "_",
  strong: "*",
  fence: "`",
  fences: true,
  rule: "-",
  listItemIndent: "one",
  incrementListMarker: true,
} as const;

const tableInsertions = {
  addRowAbove: addRowBeforeCommand,
  addRowBelow: addRowAfterCommand,
  addColumnLeft: addColBeforeCommand,
  addColumnRight: addColAfterCommand,
} as const;
const tableDeletions = {
  deleteRow,
  deleteColumn,
  deleteTable(state: EditorState, dispatch: EditorView["dispatch"]): boolean {
    const undoManager = yUndoPluginKey.getState(state)?.undoManager;
    // Make removing the whole table its own undo step.
    undoManager?.stopCapturing();
    const deleted = removeTable(state, dispatch);
    undoManager?.stopCapturing();
    return deleted;
  },
} as const;
type TableCommand = keyof typeof tableInsertions | keyof typeof tableDeletions;

function isTableDeletion(name: string): name is keyof typeof tableDeletions {
  return Object.hasOwn(tableDeletions, name);
}

function availableTableCommands(state: EditorState): TableCommand[] {
  if (!isInTable(state)) return [];
  const { top, left, right, map } = selectedRect(state);
  const available: TableCommand[] = ["addRowBelow", "addColumnLeft", "addColumnRight", "deleteTable"];
  // Markdown requires a header row and at least one column.
  if (top > 0) available.push("addRowAbove", "deleteRow");
  if (right - left < map.width) available.push("deleteColumn");
  return available;
}

const commands = {
  bold: toggleStrongCommand,
  italic: toggleEmphasisCommand,
  code: toggleInlineCodeCommand,
  strike: toggleStrikethroughCommand,
  blockquote: wrapInBlockquoteCommand,
  bulletList: wrapInBulletListCommand,
  orderedList: wrapInOrderedListCommand,
  codeBlock: createCodeBlockCommand,
  rule: insertHrCommand,
  table: insertTableCommand,
  paragraph: turnIntoTextCommand,
  indent: sinkListItemCommand,
  outdent: liftListItemCommand,
  ...tableInsertions,
} as const;

const history: Record<"undo" | "redo", Command> = { undo: undoCommand, redo: redoCommand };

export type CommandName = keyof typeof commands | keyof typeof history | TableCommand | "heading" | "link";
const insertActions: readonly { label: string; keywords?: string; name: CommandName; arg?: number }[] = [
  { label: "Heading 1", keywords: "h1", name: "heading", arg: 1 },
  { label: "Heading 2", keywords: "h2", name: "heading", arg: 2 },
  { label: "Heading 3", keywords: "h3", name: "heading", arg: 3 },
  { label: "Bulleted List", keywords: "bullet unordered", name: "bulletList" },
  { label: "Numbered List", keywords: "number ordered", name: "orderedList" },
  { label: "Quote", keywords: "blockquote", name: "blockquote" },
  { label: "Code Block", keywords: "code fence", name: "codeBlock" },
  { label: "Table", name: "table" },
  { label: "Divider", keywords: "rule separator", name: "rule" },
];
const tableActions: readonly { label: string; name: TableCommand; group: TableMenuAction["group"] }[] = [
  { label: "Add Row Above", name: "addRowAbove", group: "row" },
  { label: "Add Row Below", name: "addRowBelow", group: "row" },
  { label: "Delete Row", name: "deleteRow", group: "row" },
  { label: "Add Column Left", name: "addColumnLeft", group: "column" },
  { label: "Add Column Right", name: "addColumnRight", group: "column" },
  { label: "Delete Column", name: "deleteColumn", group: "column" },
  { label: "Delete Table", name: "deleteTable", group: "table" },
];

/** The Yjs transaction origin for changes read from the file. */
const DISK = "disk";

/**
 * Content as it is, or was, on disk. `doc` and `state` describe the body in
 * the rich editor; both are null in source mode, which only needs `text`.
 */
type Baseline = { text: string; frontmatter: string; doc: ProseNode | null; state: State | null };

/**
 * One editor surface: a front matter box, the rich editor, and a raw
 * markdown view that can be swapped in for it.
 */
export class MarkdownEditor {
  private editor: Editor | null = null;
  private ydoc: Y.Doc | null = null;
  private serializer: BlockSerializer | null = null;
  /** Blocks known to match the baseline's, so dirty checks skip them. */
  private readonly matches: Matches = new WeakMap();
  private baseline: Baseline = { text: "", frontmatter: "", doc: null, state: null };
  /** What the last `getMarkdown` handed out, which becomes the baseline once saved. */
  private pendingSave: { baseline: Baseline; sourceMode: boolean } | null = null;
  private sourceMode = false;
  private readOnly = false;
  private tableCommands: readonly TableCommand[] = [];
  /** Who has changed the file from outside, and the highlights on their changes. */
  private readonly agents: Agents;
  private highlights: AgentHighlights | null = null;
  /**
   * The public operations that replace content or the baseline (load, merge,
   * getMarkdown, markSaved, toggleSource) run one at a time, in order. Each
   * awaits a mount, and none may see the others half done.
   */
  private queue: Promise<unknown> = Promise.resolve();

  private readonly frontmatter: FrontmatterBox;
  private readonly outline: DocumentOutline;
  private readonly richEl: HTMLElement;
  private readonly sourceEl: HTMLTextAreaElement;

  constructor(private readonly root: HTMLElement, private readonly host: Host) {
    const doc = root.ownerDocument;
    this.frontmatter = new FrontmatterBox(doc, () => this.report());
    this.outline = new DocumentOutline(root, (pos) => this.withView((view) => {
      view.dispatch(view.state.tr.setSelection(TextSelection.create(view.state.doc, pos + 1)));
      view.focus();
      const heading = view.nodeDOM(pos);
      if (heading instanceof Element) heading.scrollIntoView({ block: "start", inline: "nearest" });
    }), (available, visible) => host.outlineChanged?.(available, visible));

    this.richEl = doc.createElement("div");
    this.richEl.className = "rich";

    this.sourceEl = doc.createElement("textarea");
    this.sourceEl.className = "source";
    this.sourceEl.spellcheck = false;
    this.sourceEl.hidden = true;
    this.sourceEl.addEventListener("input", () => this.report());

    this.agents = new Agents(doc, {
      reveal: (agent) => this.withView((view) => this.highlights?.reveal(view, agent)),
      clear: (agent) => this.withView((view) => this.highlights?.clear(view, agent)),
      rename: (agent, name) => {
        this.renameAgent(agent.id, name);
        host.renameAgent?.(agent.id, name);
      },
    });

    root.append(this.frontmatter.element, this.richEl, this.sourceEl, this.agents.legend.element);
    this.richEl.addEventListener("click", (event) => this.onClick(event));
    this.richEl.addEventListener("focusin", () => this.withView((view) => this.reportTableCommands(view.state)));
    this.frontmatter.element.addEventListener("focusin", () => this.reportTableCommands());
  }

  /**
   * Replace the whole document. The loaded text becomes the clean baseline.
   * Text comes in, and goes out, with LF line endings: the app keeps the
   * file's own line endings and puts them back when it writes.
   */
  load(text: string): Promise<void> {
    return this.serially(() => this.loadNow(text));
  }

  private async loadNow(text: string): Promise<void> {
    this.baseline = { text, frontmatter: "", doc: null, state: null };
    this.pendingSave = null;
    if (this.sourceMode) {
      this.sourceEl.value = text;
    } else {
      await this.mountRich(text);
    }
    this.report();
  }

  /**
   * The file now holds `text`, written by someone else. Their changes are
   * merged into the document, keeping any unsaved edits, and `text` becomes
   * the clean baseline. In the rich editor their changes are highlighted as
   * `author`'s, or as an unknown program's when null.
   */
  merge(text: string, author: Author | null = null): Promise<void> {
    return this.serially(() => this.mergeNow(text, author));
  }

  private mergeNow(text: string, author: Author | null): void {
    if (text === this.baseline.text) return;
    if (this.sourceMode) {
      const merged = mergeText(this.baseline.text, this.sourceEl.value, text, this.sourceEl.selectionStart);
      this.baseline = { text, frontmatter: "", doc: null, state: null };
      if (merged.text !== this.sourceEl.value) {
        this.sourceEl.value = merged.text;
        this.sourceEl.setSelectionRange(merged.cursor, merged.cursor);
      }
    } else {
      const { frontmatter, body } = splitFrontmatter(text);
      const doc = this.parse(body);
      const state = editTowards(this.baseline.state!, doc, DISK_CLIENT, this.baseline.doc ?? undefined);
      const mergedFrontmatter = mergeText(this.baseline.frontmatter, this.frontmatter.text, frontmatter).text;
      this.baseline = { text, frontmatter, doc, state };
      const before = this.currentDoc()!;
      Y.applyUpdate(this.ydoc!, state, DISK);
      this.frontmatter.update(mergedFrontmatter);
      this.withView((view) => this.highlights?.add(view, this.agents.agent(author), changes(before, view.state.doc)));
    }
    this.report();
  }

  /**
   * The document as markdown. Returns the original text if nothing changed.
   * Pass the result to `markSaved` once it is on disk.
   */
  getMarkdown(): Promise<string> {
    return this.serially(() => {
      const baseline = this.isDirty() ? this.capture() : this.baseline;
      this.pendingSave = { baseline, sourceMode: this.sourceMode };
      return baseline.text;
    });
  }

  /**
   * `text`, from `getMarkdown`, is now on disk, so the content it was taken
   * from is the clean baseline. Edits made since then stay unsaved.
   */
  markSaved(text: string): Promise<void> {
    return this.serially(() => this.markSavedNow(text));
  }

  private async markSavedNow(text: string): Promise<void> {
    const pending = this.pendingSave;
    this.pendingSave = null;
    if (pending?.baseline.text === text && pending.sourceMode === this.sourceMode) {
      this.baseline = pending.baseline;
    } else {
      // The view changed mode while saving, so the captured baseline belongs
      // to the other one. Source mode only needs the text; the rich editor is
      // rebuilt on top of it, with the current content as unsaved edits.
      this.baseline = { text, frontmatter: "", doc: null, state: null };
      if (!this.sourceMode) await this.mountRich(this.serialize());
    }
    this.report();
  }

  /** Show the agent with this id under `name`, here and in its later changes. */
  renameAgent(id: string, name: string): void {
    if (!this.agents.rename(id, name)) return;
    if (this.highlights) this.withView((view) => this.highlights!.refresh(view));
  }

  /** Serialize the current content, even if it is unchanged. */
  serialize(): string {
    return this.sourceMode ? this.sourceEl.value : this.richMarkdown();
  }

  /** Collapse the selection to its start, so a new search can match there again. */
  collapseSelection(): void {
    if (this.sourceMode) {
      const start = this.sourceEl.selectionStart;
      this.sourceEl.setSelectionRange(start, start);
    } else {
      this.root.ownerDocument.getSelection()?.collapseToStart();
    }
  }

  isDirty(): boolean {
    if (this.sourceMode) return this.sourceEl.value !== this.baseline.text;
    const doc = this.currentDoc();
    if (!doc || !this.baseline.doc) return false;
    return this.frontmatter.text !== this.baseline.frontmatter || !sameContent(doc, this.baseline.doc, this.matches);
  }

  isSourceMode(): boolean {
    return this.sourceMode;
  }

  setReadOnly(readOnly: boolean): void {
    this.readOnly = readOnly;
    this.sourceEl.readOnly = readOnly;
    this.frontmatter.setReadOnly(readOnly);
    this.withView((view) => {
      view.updateState(view.state);
      this.reportTableCommands(view.state);
      if (readOnly) view.dom.querySelector<HTMLElement>(".formula :focus")?.blur();
    });
  }

  history(direction: "undo" | "redo"): void {
    if (this.readOnly) return;
    if (this.sourceMode) this.sourceEl.ownerDocument.execCommand(direction);
    else this.run(direction);
  }

  toggleOutline(): void {
    this.outline.toggle();
  }

  /** Swap between the rendered editor and the raw markdown text. */
  toggleSource(): Promise<boolean> {
    return this.serially(() => this.toggleSourceNow());
  }

  private async toggleSourceNow(): Promise<boolean> {
    if (this.sourceMode) {
      const text = this.sourceEl.value;
      this.sourceMode = false;
      this.sourceEl.hidden = true;
      this.richEl.hidden = false;
      await this.mountRich(text);
    } else {
      const text = this.isDirty() ? this.richMarkdown() : this.baseline.text;
      this.sourceMode = true;
      this.destroyRich();
      // The document belonged to the destroyed editor's schema. Switching back
      // parses the baseline again in the new editor's schema.
      this.baseline = { ...this.baseline, doc: null, state: null };
      this.frontmatter.element.hidden = true;
      this.richEl.hidden = true;
      this.sourceEl.hidden = false;
      this.sourceEl.value = text;
      this.sourceEl.setSelectionRange(0, 0);
    }
    this.report();
    this.focus();
    return this.sourceMode;
  }

  /**
   * Run a formatting or history command against the current selection.
   * Undo and redo apply to the front matter instead while it has focus.
   */
  run(name: CommandName, arg?: unknown): boolean {
    if (this.readOnly) return false;
    if ((name === "undo" || name === "redo") && this.frontmatter.hasFocus()) return this.frontmatter[name]();
    if (this.sourceMode || !this.editor) return false;
    return this.editor.action((ctx) => {
      if (name === "undo" || name === "redo") {
        const view = ctx.get(editorViewCtx);
        return history[name](view.state, view.dispatch) ?? false;
      }
      const cmds = ctx.get(commandsCtx);
      if (name === "heading") return cmds.call(wrapInHeadingCommand.key, Number(arg) || 1);
      if (name === "link") return this.toggleLink(ctx, typeof arg === "string" ? arg : "");
      if (Object.hasOwn(tableInsertions, name) || isTableDeletion(name)) {
        const view = ctx.get(editorViewCtx);
        if (this.frontmatter.hasFocus() || !availableTableCommands(view.state).includes(name as TableCommand)) return false;
        if (isTableDeletion(name)) return tableDeletions[name](view.state, view.dispatch);
      }
      const command = commands[name];
      if (!command) return false;
      return cmds.call(command.key as never);
    });
  }

  /** Insert dropped images at `point` (viewport coordinates), or at the cursor. */
  insertImages(images: Image[], point: { x: number; y: number } | null): boolean {
    if (this.readOnly) return false;
    if (this.sourceMode) return insertImagesInSource(this.sourceEl, images, point);
    return this.editor?.action((ctx) => insertImages(ctx.get(editorViewCtx), images, point)) ?? false;
  }

  focus(): void {
    if (this.sourceMode) {
      this.sourceEl.focus();
      return;
    }
    this.editor?.action((ctx) => ctx.get(editorViewCtx).focus());
  }

  /** The selected text, if any, for prefilling search. */
  selectedText(): string | null {
    if (this.sourceMode) {
      const { selectionStart, selectionEnd, value } = this.sourceEl;
      const text = selectionEnd > selectionStart ? value.slice(selectionStart, selectionEnd).trim() : "";
      return text || null;
    }
    const selection = this.root.ownerDocument.getSelection();
    if (selection && !selection.isCollapsed && selection.anchorNode && this.richEl.contains(selection.anchorNode)) {
      const text = selection.toString().trim();
      if (text) return text;
    }
    if (this.editor && this.richEl.contains(this.richEl.ownerDocument.activeElement)) {
      const text = this.editor.action((ctx) => {
        const { state } = ctx.get(editorViewCtx);
        const { from, to, empty } = state.selection;
        return empty ? "" : state.doc.textBetween(from, to, " ", " ");
      }).trim();
      if (text) return text;
    }
    if (!selection || selection.isCollapsed || !selection.anchorNode || !this.root.contains(selection.anchorNode)) return null;
    const text = selection.toString().trim();
    return text || null;
  }

  /** The URL of the link under the selection, if any (for the link dialog). */
  selectedLink(): string | null {
    if (this.sourceMode || !this.editor) return null;
    return this.editor.action((ctx) => {
      const view = ctx.get(editorViewCtx);
      const link = view.state.schema.marks.link;
      if (!link) return null;
      const { $from } = view.state.selection;
      const mark = link.isInSet($from.marks()) ?? link.isInSet($from.nodeAfter?.marks ?? []);
      return mark ? String(mark.attrs.href ?? "") : null;
    });
  }

  private toggleLink(ctx: Parameters<Parameters<Editor["action"]>[0]>[0], href: string): boolean {
    const view = ctx.get(editorViewCtx);
    const { state } = view;
    const link = state.schema.marks.link;
    if (!link) return false;
    const { from, to, empty } = state.selection;
    if (!href) {
      // Remove the link around the cursor or across the selection.
      const range = empty ? markRange(state.doc, from, link) : { from, to };
      if (!range) return false;
      view.dispatch(state.tr.removeMark(range.from, range.to, link));
      return true;
    }
    if (empty) {
      const range = markRange(state.doc, from, link);
      if (range) {
        view.dispatch(state.tr.addMark(range.from, range.to, link.create({ href })));
        return true;
      }
      // Nothing selected: insert the URL itself as the link text.
      const tr = state.tr.insert(from, state.schema.text(href, [link.create({ href })]));
      view.dispatch(tr.setSelection(TextSelection.create(tr.doc, from + href.length)));
      return true;
    }
    return ctx.get(commandsCtx).call(toggleLinkCommand.key, { href });
  }

  private onClick(event: MouseEvent): void {
    const target = event.target as HTMLElement | null;
    const task = target?.closest<HTMLElement>('li[data-item-type="task"]');
    if (!this.readOnly && task && this.toggleTask(task, event)) return;
    if (!event.metaKey) return;
    const anchor = (event.target as HTMLElement | null)?.closest("a");
    const href = anchor?.getAttribute("href");
    if (!href) return;
    event.preventDefault();
    this.host.openLink(href);
  }

  /** Clicking the checkbox (drawn in the item's left gutter) toggles it. */
  private toggleTask(item: HTMLElement, event: MouseEvent): boolean {
    const content = item.firstElementChild ?? item;
    if (event.clientX >= content.getBoundingClientRect().left) return false;
    return this.editor?.action((ctx) => {
      const view = ctx.get(editorViewCtx);
      const pos = view.posAtDOM(item, 0) - 1;
      const node = view.state.doc.nodeAt(pos);
      if (!node || node.attrs.checked == null) return false;
      event.preventDefault();
      view.dispatch(view.state.tr.setNodeAttribute(pos, "checked", !node.attrs.checked));
      return true;
    }) ?? false;
  }

  private serially<T>(operation: () => T | Promise<T>): Promise<T> {
    const result = this.queue.then(operation);
    this.queue = result.catch(() => {});
    return result;
  }

  /**
   * Show `text` in a new rich editor. The body lives in a Yjs document whose
   * history starts at the baseline, so that later merges have a common
   * ancestor; any difference between `text` and the baseline is replayed on
   * top as the user's own (unsaved) edits.
   */
  private async mountRich(text: string): Promise<void> {
    this.destroyRich();
    const { frontmatter, body } = splitFrontmatter(text);
    this.frontmatter.reset(frontmatter);

    const self = this;
    const changeReporter = $prose(
      () =>
        new Plugin({
          view: () => ({
            update(view, prev) {
              const docChanged = view.state.doc !== prev.doc;
              if (docChanged) {
                self.report();
                self.outline.update(view.state.doc, prev.doc, changedRange(prev.doc, view.state.doc));
              }
              if (docChanged || !view.state.selection.eq(prev.selection)) {
                self.outline.setCurrentPosition(view.state.selection.head);
                self.reportTableCommands(view.state);
              }
            },
          }),
        }),
    );

    const editor = await Editor.make()
      .config((ctx) => {
        ctx.set(rootCtx, this.richEl);
        ctx.set(defaultValueCtx, body);
        ctx.update(remarkStringifyOptionsCtx, (prev) => ({ ...prev, ...stringifyOptions }));
        configureBlocks(ctx);
        // A column without alignment parses as null. Yjs stores no attribute
        // for null, so the default has to be null too or it comes back "left".
        for (const schema of [tableCellSchema, tableHeaderSchema]) {
          ctx.update(schema.key, (prev) => (ctx) => {
            const spec = prev(ctx);
            return { ...spec, attrs: { ...spec.attrs, alignment: { ...spec.attrs?.alignment, default: null } } };
          });
        }
        ctx.update(editorViewOptionsCtx, (prev) => ({
          ...prev,
          editable: () => !this.readOnly,
          attributes: { class: "markdown-body", spellcheck: "true" },
        }));
      })
      .use(slashMenu((state) => this.slashActions(state)))
      .use(tableCellMenu((state) => this.tableMenuActions(state)))
      .use(withoutInlineLinks(commonmarkWithAnchors))
      .use(gfm)
      .use(links)
      .use(clipboard)
      .use(cursor)
      .use(indent)
      .use(trailing)
      .use(diagrams)
      .use(codeHighlighting)
      .use(formulas)
      .use(remoteImages)
      .use(caret)
      .use(changeReporter)
      .create();
    this.editor = editor;
    this.serializer = new BlockSerializer(editor.action((ctx) => ctx.get(serializerCtx)), {
      independent: (doc) => !hasDefinitions(doc),
    });

    // The baseline parsed by *this* editor's schema, so that toggling modes
    // and undoing back still compare equal.
    const clean = splitFrontmatter(this.baseline.text);
    const baseDoc = body === clean.body
      ? editor.action((ctx) => ctx.get(editorViewCtx).state.doc)
      : this.baseline.doc ?? this.parse(clean.body);
    this.baseline = { ...this.baseline, frontmatter: clean.frontmatter, doc: baseDoc };

    editor.action((ctx) => {
      const view = ctx.get(editorViewCtx);
      const ydoc = new Y.Doc();
      const clientID = ydoc.clientID;
      ydoc.clientID = DISK_CLIENT;
      syncFragment(ydoc, baseDoc);
      const base = Y.encodeStateAsUpdate(ydoc);
      ydoc.clientID = clientID;
      if (body !== clean.body) syncFragment(ydoc, view.state.doc);
      const highlights = new AgentHighlights(ydoc, (counts) => this.agents.legend.show(counts));
      const plugins = [
        ySyncPlugin(ydoc.getXmlFragment(FRAGMENT)),
        yUndoPlugin(),
        keymap({ "Mod-z": undoCommand, "Mod-y": redoCommand, "Shift-Mod-z": redoCommand }),
        highlights.plugin,
      ];
      // First, so ySync writes each edit to Yjs before plugins that react to
      // it (heading ids) dispatch their own changes, which are kept out of
      // undo history and would take the edit with them.
      ctx.update(prosePluginsCtx, (prev) => [...plugins, ...prev]);
      view.updateState(view.state.reconfigure({ plugins: ctx.get(prosePluginsCtx) }));

      // When Yjs changes the document (a merge, undo, or the first render),
      // ySync redraws it while ignoring ProseMirror changes, so what the
      // editor's own plugins add in response (a trailing paragraph, heading
      // ids) is not written back. Left pending, it would go out with the
      // next edit, and one sync that touches both ends of the document makes
      // y-prosemirror rewrite every block in between, dropping concurrent
      // edits to them. So write it back straight away, outside undo history.
      const flush = () => view.dispatch(view.state.tr.setMeta("addToHistory", false));
      ydoc.on("afterTransaction", (transaction) => {
        if (transaction.origin !== ySyncPluginKey) flush();
      });
      flush();

      this.baseline.state = base;
      this.ydoc = ydoc;
      this.highlights = highlights;
      this.outline.update(view.state.doc);
      this.outline.setCurrentPosition(view.state.selection.head);
      this.reportTableCommands(view.state);
    });
  }

  private destroyRich(): void {
    if (!this.editor) return;
    void this.editor.destroy();
    this.editor = null;
    this.outline.update(null);
    this.reportTableCommands();
    this.serializer = null;
    this.ydoc?.destroy();
    this.ydoc = null;
    // Highlights are anchored in the Yjs document, so they go with it.
    this.highlights = null;
    this.agents.legend.show(new Map());
    this.richEl.replaceChildren();
  }

  private parse(markdown: string): ProseNode {
    return this.editor!.action((ctx) => {
      const parsed = ctx.get(parserCtx)(markdown);
      if (typeof parsed === "string") throw new Error(parsed);
      return parsed;
    });
  }

  /** The current content as a baseline, as if it were saved now. */
  private capture(): Baseline {
    const text = this.serialize();
    if (this.sourceMode) return { text, frontmatter: "", doc: null, state: null };
    return {
      text,
      frontmatter: this.frontmatter.text,
      doc: this.currentDoc(),
      state: this.ydoc ? Y.encodeStateAsUpdate(this.ydoc) : null,
    };
  }

  private withView(action: (view: EditorView) => void): void {
    this.editor?.action((ctx) => action(ctx.get(editorViewCtx)));
  }

  private currentDoc(): ProseNode | null {
    return this.editor?.action((ctx) => ctx.get(editorViewCtx).state.doc) ?? null;
  }

  private richMarkdown(): string {
    const doc = this.currentDoc();
    const body = doc && this.serializer ? this.serializer.markdown(doc) : "";
    return joinFrontmatter(this.frontmatter.text, body);
  }

  private report(): void {
    this.host.changed(this.isDirty());
  }

  private reportTableCommands(state?: EditorState): void {
    if (!this.host.tableCommandsChanged) return;
    const available = state && !this.readOnly && !this.frontmatter.hasFocus() ? availableTableCommands(state) : [];
    if (available.length === this.tableCommands.length && available.every((name, i) => name === this.tableCommands[i])) return;
    this.tableCommands = available;
    this.host.tableCommandsChanged(available);
  }

  private slashActions(state: EditorState): SlashAction[] {
    if (isInTable(state)) {
      const available = availableTableCommands(state);
      return tableActions.filter(({ name }) => Object.hasOwn(tableInsertions, name) && available.includes(name))
        .map(({ label, name }) => ({ label, run: () => this.run(name) }));
    }
    return insertActions.map(({ label, keywords, name, arg }) => ({ label, keywords, run: () => this.run(name, arg) }));
  }

  private tableMenuActions(state: EditorState): TableMenuAction[] {
    const available = availableTableCommands(state);
    if (!available.length) return [];
    const { top, left, map, table } = selectedRect(state);
    const heading = table.nodeAt(map.map[left]!)?.textContent.trim().replace(/\s+/g, " ");
    const labels: Partial<Record<TableCommand, string>> = {
      deleteRow: top === 0 ? "Delete Header Row" : `Delete Row ${top}`,
      deleteColumn: `Delete Column ${heading ? `“${heading}”` : left + 1}`,
    };
    return tableActions.map(({ label, group, name }) => ({
      name, group, label: labels[name] ?? label, enabled: available.includes(name), run: () => this.run(name),
    }));
  }
}

/** The extent of `markType` around `pos`, if the position sits inside one. */
function markRange(
  doc: ProseNode,
  pos: number,
  markType: import("@milkdown/kit/prose/model").MarkType,
): { from: number; to: number } | null {
  const $pos = doc.resolve(pos);
  const parent = $pos.parent;
  const start = $pos.parentOffset;
  let mark = null;
  let from = -1;
  let to = -1;
  let offset = 0;
  for (let i = 0; i < parent.childCount; i++) {
    const child = parent.child(i);
    const end = offset + child.nodeSize;
    const found = markType.isInSet(child.marks);
    if (found && (!mark || found.eq(mark)) && (from >= 0 || (start >= offset && start <= end))) {
      if (from < 0) from = offset;
      mark = found;
      to = end;
    } else if (from >= 0) {
      if (start <= to) break;
      from = -1;
      mark = null;
    }
    offset = end;
  }
  if (from < 0 || start > to) return null;
  const base = $pos.start();
  return { from: base + from, to: base + to };
}
