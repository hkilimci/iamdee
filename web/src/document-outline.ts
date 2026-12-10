import type { Node as ProseNode } from "@milkdown/kit/prose/model";

type Heading = { pos: number; level: number; label: string };

export class DocumentOutline {
  private readonly panel: HTMLElement;
  private readonly list: HTMLElement;
  private headings: Heading[] = [];
  private signature = "";
  private current = -1;
  private expanded = true;
  private available = false;

  constructor(root: HTMLElement, jumpTo: (position: number) => void,
              private readonly visibilityChanged: (available: boolean, visible: boolean) => void) {
    const doc = root.ownerDocument;
    this.panel = doc.createElement("aside");
    this.panel.className = "document-outline";
    this.panel.hidden = true;

    const title = doc.createElement("div");
    title.className = "outline-title";
    title.textContent = "Contents";

    this.list = doc.createElement("nav");
    this.list.setAttribute("aria-label", "Document headings");
    this.list.addEventListener("click", (event) => {
      const button = (event.target as Element).closest<HTMLButtonElement>("[data-heading]");
      const heading = button && this.headings[Number(button.dataset.heading)];
      if (heading) jumpTo(heading.pos);
    });

    this.panel.append(title, this.list);
    root.before(this.panel);
  }

  update(doc: ProseNode | null): void {
    const headings: Heading[] = [];
    doc?.descendants((node, pos) => {
      if (node.type.name !== "heading") return;
      headings.push({ pos, level: node.attrs.level, label: node.textContent.trim() || `Heading ${node.attrs.level}` });
      return false;
    });
    this.headings = headings;
    this.updateVisibility();
    const signature = JSON.stringify(headings.map(({ level, label }) => [level, label]));
    if (signature === this.signature) return;
    this.signature = signature;
    this.current = -1;

    const document = this.list.ownerDocument;
    this.list.replaceChildren(...headings.map(({ level, label }, index) => {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = label;
      button.title = label;
      button.dataset.heading = String(index);
      button.style.setProperty("--heading-depth", String(level - 1));
      return button;
    }));
  }

  toggle(): void {
    if (!this.available) return;
    this.expanded = !this.expanded;
    this.updateVisibility();
  }

  private updateVisibility(): void {
    const available = this.headings.length > 0;
    const visible = available && this.expanded;
    if (this.available === available && this.panel.hidden === !visible) return;
    this.available = available;
    this.panel.hidden = !visible;
    this.visibilityChanged(available, visible);
  }

  setCurrentPosition(pos: number): void {
    const index = this.headings.findLastIndex((heading) => heading.pos < pos);
    if (index === this.current) return;
    this.list.children[this.current]?.removeAttribute("aria-current");
    this.current = index;
    this.list.children[index]?.setAttribute("aria-current", "location");
  }
}
