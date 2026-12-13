import { Plugin, Selection, type EditorState } from "@milkdown/kit/prose/state";
import type { EditorView } from "@milkdown/kit/prose/view";
import { $prose } from "@milkdown/kit/utils";
import { positionEditorPopover } from "./editor-popover";

export type TableMenuAction = {
  name: string;
  label: string;
  group: "row" | "column" | "table";
  enabled: boolean;
  run(): void;
};

const edges = {
  top: { group: "row", preferred: "addRowAbove", label: "Row actions above" },
  bottom: { group: "row", preferred: "addRowBelow", label: "Row actions below" },
  left: { group: "column", preferred: "addColumnLeft", label: "Column actions on the left" },
  right: { group: "column", preferred: "addColumnRight", label: "Column actions on the right" },
} as const;
type Edge = keyof typeof edges;
type Bounds = Pick<DOMRect, "left" | "right" | "top" | "bottom">;

function nearestEdge(cell: Bounds, x: number, y: number): Edge {
  const distances = { top: Math.abs(y - cell.top), bottom: Math.abs(y - cell.bottom),
    left: Math.abs(x - cell.left), right: Math.abs(x - cell.right) };
  const sides: Edge[] = ["top", "bottom", "left", "right"];
  return sides.reduce((nearest, side) => distances[side] < distances[nearest] ? side : nearest);
}

export function tableCellMenu(actions: (state: EditorState) => TableMenuAction[]) {
  return $prose(() => {
    let menu: TableCellMenu;
    return new Plugin({
      props: {
        handleKeyDown: (_view, event) => {
          if (event.key !== "ContextMenu" && !(event.shiftKey && event.key === "F10")) return false;
          return menu?.openAtSelection() ?? false;
        },
      },
      view: (view) => (menu = new TableCellMenu(view, actions)),
    });
  });
}

class TableCellMenu {
  private readonly targetHighlight: HTMLElement;
  private readonly guide: HTMLElement;
  private readonly trigger: HTMLButtonElement;
  private readonly menu: HTMLElement;
  private cell: HTMLTableCellElement | null = null;
  private edge: Edge | null = null;
  private activeAction: HTMLButtonElement | null = null;

  constructor(private readonly view: EditorView, private readonly actions: (state: EditorState) => TableMenuAction[]) {
    const doc = view.dom.ownerDocument;
    this.menu = doc.createElement("div");
    this.menu.id = "table-cell-menu";
    this.menu.className = "editor-popover table-cell-menu";
    this.menu.setAttribute("role", "menu");
    this.menu.setAttribute("aria-label", "Table actions");
    this.menu.hidden = true;
    this.menu.addEventListener("keydown", this.onMenuKey);
    this.menu.addEventListener("focusin", this.onMenuFocusIn);
    this.menu.addEventListener("focusout", this.onMenuFocusOut);
    this.menu.addEventListener("pointerover", this.onMenuPointerOver);
    this.menu.addEventListener("pointerleave", this.onMenuPointerLeave);

    this.targetHighlight = doc.createElement("div");
    this.targetHighlight.className = "table-target-highlight";
    this.targetHighlight.setAttribute("aria-hidden", "true");
    this.targetHighlight.hidden = true;

    this.guide = doc.createElement("div");
    this.guide.className = "table-edge-guide";
    this.guide.setAttribute("aria-hidden", "true");
    this.guide.hidden = true;

    this.trigger = doc.createElement("button");
    this.trigger.type = "button";
    this.trigger.className = "table-cell-trigger";
    this.trigger.textContent = "⋯";
    this.trigger.setAttribute("aria-label", "Table actions");
    this.trigger.setAttribute("aria-haspopup", "menu");
    this.trigger.setAttribute("aria-controls", this.menu.id);
    this.trigger.setAttribute("aria-expanded", "false");
    this.trigger.hidden = true;
    this.trigger.addEventListener("click", () => {
      if (this.menu.hidden) this.open();
      else this.close();
    });
    this.trigger.addEventListener("pointerleave", this.onLeave);

    doc.body.append(this.targetHighlight, this.guide, this.trigger, this.menu);
    view.dom.addEventListener("pointerover", this.onHover);
    view.dom.addEventListener("pointermove", this.onHover);
    view.dom.addEventListener("pointerout", this.onLeave);
    doc.addEventListener("pointerdown", this.onOutsidePress, true);
    doc.addEventListener("scroll", this.position, true);
    doc.defaultView!.addEventListener("resize", this.position);
    doc.defaultView!.addEventListener("blur", this.hide);
  }

  private readonly onHover = (event: PointerEvent) => {
    if (!this.view.editable || !this.menu.hidden || event.pointerType === "touch") return;
    const cell = this.findCell(event.target as Node);
    const edge = cell && nearestEdge(cell.getBoundingClientRect(), event.clientX, event.clientY);
    if (cell === this.cell && edge === this.edge) return;
    this.cell = cell;
    this.edge = edge;
    this.position();
  };

  private readonly onLeave = (event: PointerEvent) => {
    const next = event.relatedTarget as Node | null;
    // The trigger floats above the cell, so entering it also leaves the cell.
    if (this.menu.hidden && !this.cell?.contains(next) && !this.trigger.contains(next)) this.hide();
  };

  private readonly onOutsidePress = (event: PointerEvent) => {
    const target = event.target as Node;
    if (!this.menu.hidden && !this.menu.contains(target) && !this.trigger.contains(target)) this.hide();
  };

  private readonly onMenuFocusOut = (event: FocusEvent) => {
    const next = event.relatedTarget as Node | null;
    if (this.menu.hidden || this.menu.contains(next)) return;
    if (next === this.trigger) this.setActiveAction(null);
    else this.hide();
  };

  private readonly onMenuFocusIn = (event: FocusEvent) => {
    this.setActiveAction(this.menuButton(event.target));
  };

  private readonly onMenuPointerOver = (event: PointerEvent) => {
    this.setActiveAction(this.menuButton(event.target) ?? this.menuButton(this.menu.ownerDocument.activeElement));
  };

  private readonly onMenuPointerLeave = () => {
    this.setActiveAction(this.menuButton(this.menu.ownerDocument.activeElement));
  };

  private menuButton(target: EventTarget | null): HTMLButtonElement | null {
    const button = target instanceof Element ? target.closest<HTMLButtonElement>("button") : null;
    return button && this.menu.contains(button) && !button.disabled ? button : null;
  }

  private setActiveAction(button: HTMLButtonElement | null): void {
    if (button === this.activeAction) return;
    this.activeAction?.removeAttribute("data-active");
    this.activeAction = button;
    button?.setAttribute("data-active", "");
    if (!this.menu.hidden) this.position();
  }

  openAtSelection(): boolean {
    if (!this.view.editable) return false;
    this.cell = this.findCell(this.view.domAtPos(this.view.state.selection.head).node);
    this.edge = null;
    this.position();
    return this.open();
  }

  private findCell(node: Node): HTMLTableCellElement | null {
    const element = node instanceof Element ? node : node.parentElement;
    const cell = element?.closest<HTMLTableCellElement>("td, th");
    return cell && this.view.dom.contains(cell) ? cell : null;
  }

  private selectCell(): boolean {
    if (!this.cell || !this.view.dom.contains(this.cell)) return false;
    const { state } = this.view;
    const insideCell = state.doc.resolve(this.view.posAtDOM(this.cell, 0));
    const selection = Selection.findFrom(insideCell, 1, true);
    if (!selection || this.findCell(this.view.domAtPos(selection.from).node) !== this.cell) return false;
    if (!state.selection.eq(selection)) this.view.dispatch(state.tr.setSelection(selection));
    return true;
  }

  private open(): boolean {
    if (this.trigger.hidden || !this.selectCell()) return false;
    const doc = this.menu.ownerDocument;
    const children: HTMLElement[] = [];
    const edge = this.edge && edges[this.edge];
    const actions = this.actions(this.view.state);
    const visibleActions = edge ? actions.filter((action) => action.group === edge.group || action.group === "table")
      .sort((first, second) => Number(second.name === edge.preferred) - Number(first.name === edge.preferred)) : actions;
    this.menu.setAttribute("aria-label", edge?.label ?? "Table actions");
    let group: TableMenuAction["group"] | undefined;
    for (const action of visibleActions) {
      if (group && group !== action.group) {
        const separator = doc.createElement("hr");
        separator.setAttribute("role", "separator");
        children.push(separator);
      }
      group = action.group;
      const item = doc.createElement("button");
      item.type = "button";
      item.setAttribute("role", "menuitem");
      item.textContent = action.label;
      item.title = action.label;
      item.dataset.action = action.name;
      item.dataset.group = action.group;
      if (group === "table") item.className = "destructive";
      item.tabIndex = -1;
      item.disabled = !action.enabled;
      item.addEventListener("click", () => {
        const selected = this.selectCell();
        this.hide();
        if (selected) action.run();
        this.view.focus();
      });
      children.push(item);
    }
    this.menu.replaceChildren(...children);
    this.menu.hidden = false;
    this.trigger.setAttribute("aria-expanded", "true");
    this.position();
    this.menu.querySelector<HTMLButtonElement>("button:enabled")?.focus({ preventScroll: true });
    return true;
  }

  private readonly onMenuKey = (event: KeyboardEvent) => {
    if (event.key === "Escape") {
      event.preventDefault();
      this.hide();
      this.view.focus();
      return;
    }
    const step = event.key === "ArrowDown" ? 1 : event.key === "ArrowUp" ? -1 : 0;
    if (!step) return;
    event.preventDefault();
    const items = [...this.menu.querySelectorAll<HTMLButtonElement>("button:enabled")];
    const index = items.findIndex((item) => item === event.target);
    items[(index + step + items.length) % items.length]?.focus();
  };

  private close(): void {
    this.menu.hidden = true;
    this.setActiveAction(null);
    this.targetHighlight.hidden = true;
    this.trigger.setAttribute("aria-expanded", "false");
  }

  private readonly hide = () => {
    this.cell = null;
    this.edge = null;
    this.guide.hidden = true;
    this.trigger.hidden = true;
    this.close();
  };

  update(view: EditorView, previous: EditorState): void {
    if (!view.editable || (!this.menu.hidden && previous.doc !== view.state.doc)) this.hide();
    else this.position();
  }

  private showTarget(cell: HTMLTableCellElement, cellRect: Bounds, table: HTMLTableElement, clip: Bounds): void {
    const action = this.activeAction?.dataset.action;
    const group = this.edge ? edges[this.edge].group : this.activeAction?.dataset.group;
    if ((group !== "row" && group !== "column") || action === "deleteTable") {
      this.targetHighlight.hidden = true;
      return;
    }

    const rect = group === "row" ? cell.parentElement!.getBoundingClientRect() : {
      left: cellRect.left,
      right: cellRect.right,
      top: table.rows[0]!.getBoundingClientRect().top,
      bottom: table.rows[table.rows.length - 1]!.getBoundingClientRect().bottom,
    };
    const left = Math.max(rect.left, clip.left);
    const right = Math.min(rect.right, clip.right);
    const top = Math.max(rect.top, clip.top);
    const bottom = Math.min(rect.bottom, clip.bottom);
    this.targetHighlight.hidden = right <= left || bottom <= top;
    this.targetHighlight.dataset.group = group;
    this.targetHighlight.toggleAttribute("data-destructive", action === "deleteRow" || action === "deleteColumn");
    Object.assign(this.targetHighlight.style, {
      left: `${left}px`, top: `${top}px`, width: `${right - left}px`, height: `${bottom - top}px`,
    });
  }

  private readonly position = () => {
    const cell = this.cell;
    if (!cell || !this.view.dom.contains(cell)) {
      this.hide();
      return;
    }
    const win = this.menu.ownerDocument.defaultView!;
    const rect = cell.getBoundingClientRect();
    const table = cell.closest("table")!;
    const tableRect = table.getBoundingClientRect();
    const clip = { left: Math.max(tableRect.left, 0), right: Math.min(tableRect.right, win.innerWidth),
      top: Math.max(tableRect.top, 0), bottom: Math.min(tableRect.bottom, win.innerHeight) };
    const left = Math.max(rect.left, clip.left);
    const right = Math.min(rect.right, clip.right);
    const top = Math.max(rect.top, clip.top);
    const bottom = Math.min(rect.bottom, clip.bottom);
    if (right <= left || bottom <= top) {
      this.hide();
      return;
    }

    const edge = this.edge;
    const direction = edge && edges[edge];
    const vertical = direction?.group === "column";
    const line = edge ? rect[edge] : 0;
    if (edge && (line < (vertical ? clip.left : clip.top) || line > (vertical ? clip.right : clip.bottom))) {
      this.hide();
      return;
    }

    this.trigger.hidden = false;
    this.trigger.dataset.edge = edge ?? "";
    this.trigger.setAttribute("aria-label", direction?.label ?? "Table actions");
    this.trigger.title = direction?.label ?? "Table actions";
    this.trigger.textContent = vertical ? "⋮" : "⋯";
    const width = this.trigger.offsetWidth;
    const height = this.trigger.offsetHeight;
    const x = edge ? (vertical ? line : (left + right) / 2) - width / 2 : right - width - 2;
    const y = edge ? (vertical ? (top + bottom) / 2 : line) - height / 2 : top + 2;
    this.trigger.style.left = `${Math.max(0, Math.min(x, win.innerWidth - width))}px`;
    this.trigger.style.top = `${Math.max(0, Math.min(y, win.innerHeight - height))}px`;

    this.guide.hidden = !edge;
    if (edge) {
      this.guide.style.left = `${vertical ? line : clip.left}px`;
      this.guide.style.top = `${vertical ? clip.top : line}px`;
      this.guide.style.width = `${vertical ? 1 : clip.right - clip.left}px`;
      this.guide.style.height = `${vertical ? clip.bottom - clip.top : 1}px`;
    }
    if (!this.menu.hidden) {
      this.showTarget(cell, rect, table, clip);
      positionEditorPopover(this.menu, this.trigger.getBoundingClientRect());
    }
  };

  destroy(): void {
    const doc = this.menu.ownerDocument;
    this.view.dom.removeEventListener("pointerover", this.onHover);
    this.view.dom.removeEventListener("pointermove", this.onHover);
    this.view.dom.removeEventListener("pointerout", this.onLeave);
    doc.removeEventListener("pointerdown", this.onOutsidePress, true);
    doc.removeEventListener("scroll", this.position, true);
    doc.defaultView!.removeEventListener("resize", this.position);
    doc.defaultView!.removeEventListener("blur", this.hide);
    this.trigger.remove();
    this.guide.remove();
    this.targetHighlight.remove();
    this.menu.remove();
  }
}
