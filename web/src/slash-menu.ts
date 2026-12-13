import { Plugin, PluginKey, TextSelection, type EditorState } from "@milkdown/kit/prose/state";
import type { EditorView } from "@milkdown/kit/prose/view";
import { $prose } from "@milkdown/kit/utils";
import { positionEditorPopover } from "./editor-popover";

type Query = { from: number; to: number; text: string };
export type SlashAction = { label: string; keywords?: string; run(): void };
const key = new PluginKey<Query | null>("slashMenu");

export function slashMenu(actions: (state: EditorState) => SlashAction[]) {
  return $prose(() => {
    let menu: SlashMenu;
    return new Plugin<Query | null>({
      key,
      state: {
        init: () => null,
        apply(tr, previous, oldState, state) {
          const start = tr.getMeta(key) as number | false | undefined;
          if (start === false || (start === undefined && !previous)) return null;
          if (!tr.docChanged && !state.selection.eq(oldState.selection)) return null;
          const from = start ?? tr.mapping.map(previous!.from, -1);
          const selection = state.selection;
          const to = selection.from;
          if (!(selection instanceof TextSelection) || !selection.empty || to - from < 1 || to - from > 32) return null;
          const { $from } = selection;
          if (from < $from.start()) return null;
          const trigger = state.doc.textBetween(from, to, "\n", "\ufffc");
          return /^\/[\p{L}\p{N}-]*$/u.test(trigger) ? { from, to, text: trigger.slice(1) } : null;
        },
      },
      props: {
        handleTextInput(view, from, to, text) {
          return text === "/" && insertSlash(view, from, to);
        },
        handleKeyDown(view, event) {
          if (event.key === "/" && !event.metaKey && !event.ctrlKey && !event.altKey && !event.isComposing) {
            const { from, to } = view.state.selection;
            return insertSlash(view, from, to);
          }
          return menu?.onKey(event) ?? false;
        },
      },
      view: (view) => (menu = new SlashMenu(view, actions)),
    });
  });
}

function insertSlash(view: EditorView, from: number, to: number): boolean {
  if (view.composing || from !== to) return false;
  const $pos = view.state.doc.resolve(from);
  const marks = view.state.storedMarks ?? $pos.marks();
  if (!$pos.parent.isTextblock || $pos.parent.type.spec.code || marks.some((mark) => mark.type.spec.code)) return false;
  const offset = $pos.parentOffset;
  const before = $pos.parent.textBetween(Math.max(0, offset - 1), offset, "", "\ufffc");
  if (before && !/\s$/.test(before)) return false;
  view.dispatch(view.state.tr.insertText("/", from, to).setMeta(key, from));
  return true;
}

class SlashMenu {
  private readonly element: HTMLElement;
  private options: SlashAction[] = [];
  private selected = 0;
  private previousText: string | null = null;

  constructor(private readonly view: EditorView, private readonly actions: (state: EditorState) => SlashAction[]) {
    const doc = view.dom.ownerDocument;
    this.element = doc.createElement("div");
    this.element.id = "slash-insert-menu";
    this.element.className = "editor-popover slash-menu";
    this.element.setAttribute("role", "listbox");
    this.element.setAttribute("aria-label", "Insert in document");
    this.element.hidden = true;
    this.element.addEventListener("mousedown", (event) => event.preventDefault());
    this.element.addEventListener("click", this.onClick);
    doc.body.append(this.element);
    view.dom.addEventListener("blur", this.close);
    doc.defaultView!.addEventListener("resize", this.position);
    doc.addEventListener("scroll", this.position, true);
  }

  update(): void {
    const query = this.view.editable ? key.getState(this.view.state) : null;
    this.element.hidden = !query;
    if (!query) {
      this.previousText = null;
      this.view.dom.removeAttribute("aria-activedescendant");
      this.view.dom.removeAttribute("aria-controls");
      return;
    }

    const search = query.text.toLowerCase();
    const options = this.actions(this.view.state).filter(({ label, keywords }) =>
      `${label.replaceAll(" ", "")} ${keywords ?? ""}`.toLowerCase().includes(search));
    if (query.text !== this.previousText || options.map(({ label }) => label).join() !== this.options.map(({ label }) => label).join()) {
      this.previousText = query.text;
      this.selected = 0;
      this.render(options);
    }
    this.options = options;
    this.position();
  }

  private render(options: SlashAction[]): void {
    const doc = this.element.ownerDocument;
    this.view.dom.setAttribute("aria-controls", this.element.id);
    if (!options.length) {
      const empty = doc.createElement("div");
      empty.className = "slash-empty";
      empty.setAttribute("role", "status");
      empty.textContent = "No matching commands";
      this.element.replaceChildren(empty);
      this.view.dom.removeAttribute("aria-activedescendant");
      return;
    }
    this.element.replaceChildren(...options.map(({ label }, index) => {
      const option = doc.createElement("div");
      option.id = `slash-option-${index}`;
      option.dataset.option = String(index);
      option.setAttribute("role", "option");
      option.textContent = label;
      return option;
    }));
    this.element.scrollTop = 0;
    this.highlight();
  }

  onKey(event: KeyboardEvent): boolean {
    if (this.element.hidden || event.isComposing || event.metaKey || event.ctrlKey || event.altKey) return false;
    if (event.key === "Escape") {
      this.close();
      return true;
    }
    if (!this.options.length) return false;
    if (event.key === "Enter") {
      this.choose(this.selected);
      return true;
    }
    if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return false;
    const step = event.key === "ArrowDown" ? 1 : -1;
    this.selected = (this.selected + step + this.options.length) % this.options.length;
    this.highlight();
    return true;
  }

  private highlight(): void {
    const active = this.element.children[this.selected] as HTMLElement;
    for (const option of this.element.children) option.setAttribute("aria-selected", String(option === active));
    this.view.dom.setAttribute("aria-activedescendant", active.id);
    const top = active.offsetTop;
    const bottom = top + active.offsetHeight;
    if (top < this.element.scrollTop) this.element.scrollTop = top;
    if (bottom > this.element.scrollTop + this.element.clientHeight) {
      this.element.scrollTop = bottom - this.element.clientHeight;
    }
  }

  private readonly onClick = (event: MouseEvent) => {
    const option = (event.target as Element).closest<HTMLElement>("[data-option]");
    if (option) this.choose(Number(option.dataset.option));
  };

  private choose(index: number): void {
    const query = key.getState(this.view.state);
    const action = this.options[index];
    if (!this.view.editable || !query || !action) return;
    this.view.dispatch(this.view.state.tr.delete(query.from, query.to).setMeta(key, false));
    action.run();
    this.view.focus();
  }

  private readonly close = () => {
    if (key.getState(this.view.state)) this.view.dispatch(this.view.state.tr.setMeta(key, false));
  };

  private readonly position = () => {
    const query = key.getState(this.view.state);
    if (!query) return;
    positionEditorPopover(this.element, this.view.coordsAtPos(query.from + 1));
  };

  destroy(): void {
    const doc = this.element.ownerDocument;
    this.view.dom.removeEventListener("blur", this.close);
    doc.defaultView!.removeEventListener("resize", this.position);
    doc.removeEventListener("scroll", this.position, true);
    this.element.remove();
  }
}
