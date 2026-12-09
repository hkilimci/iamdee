// Remote images. Like Mail, a window loads nothing from the network until the
// user asks (View > Load Remote Images), so an image in a document can't
// report that it was opened. The app also blocks network loads in WebKit;
// this module keeps the page from asking for them, shows a placeholder in
// their place, and swaps the real images in once they are allowed. (Mermaid
// diagrams can name remote images too; WebKit blocks those, and allowing
// them re-renders the diagrams.)

import { $view } from "@milkdown/kit/utils";
import { imageSchema } from "@milkdown/kit/preset/commonmark";
import type { NodeView } from "@milkdown/kit/prose/view";
import type { Node as ProseNode } from "@milkdown/kit/prose/model";

/** Schemes that never touch the network (the app's `RemoteContent.localSchemes`). */
const localProtocols = new Set(["iamdee:", "data:", "blob:"]);

/**
 * Whether loading `src`, resolved against `base`, would go to the network.
 * Anything that doesn't resolve counts as remote, so it is never fetched.
 */
export function isRemote(src: string, base: string): boolean {
  try {
    return !localProtocols.has(new URL(src, base).protocol);
  } catch {
    return true;
  }
}

let allowed = false;
const views = new Set<ImageView>();

/** Allow (or block again) remote images, updating every image shown. */
export function setRemoteImagesAllowed(value: boolean): void {
  allowed = value;
  views.forEach((view) => view.render());
}

/** An image, or a placeholder for one that would load from the network. */
class ImageView implements NodeView {
  readonly dom: HTMLElement;

  constructor(private node: ProseNode) {
    this.dom = document.createElement("span");
    this.dom.className = "image";
    views.add(this);
    this.render();
  }

  update(node: ProseNode): boolean {
    if (node.type !== this.node.type) return false;
    this.node = node;
    this.render();
    return true;
  }

  destroy(): void {
    views.delete(this);
  }

  render(): void {
    const { src, alt, title } = this.node.attrs as { src: string; alt: string; title: string };
    const blocked = !allowed && isRemote(src, this.dom.ownerDocument.baseURI);
    const current = this.dom.firstElementChild;
    if (blocked) {
      // Alt text after a picture icon, with the address as a tooltip.
      const placeholder = document.createElement("span");
      placeholder.className = "remote-image";
      placeholder.title = src;
      placeholder.textContent = alt;
      this.dom.replaceChildren(placeholder);
      return;
    }
    const img = current instanceof HTMLImageElement ? current : document.createElement("img");
    // Setting src again would refetch, so only set what changed.
    if (img.getAttribute("src") !== src) img.setAttribute("src", src);
    img.alt = alt;
    if (title) img.title = title;
    else img.removeAttribute("title");
    if (img !== current) this.dom.replaceChildren(img);
  }
}

export const remoteImages = $view(imageSchema.node, () => (node) => new ImageView(node));
