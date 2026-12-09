// Images dropped on the document. The app works out each file's link (see
// ImageLink in IamdeeCore); this puts them where they were dropped.

import { Fragment, Slice } from "@milkdown/kit/prose/model";
import { TextSelection } from "@milkdown/kit/prose/state";
import { dropPoint } from "@milkdown/kit/prose/transform";
import type { EditorView } from "@milkdown/kit/prose/view";

export type Image = { src: string; alt: string };

/**
 * Insert `images` at the document position under `point` (viewport
 * coordinates), or at the cursor when there is none, and put the cursor
 * after them.
 */
export function insertImages(view: EditorView, images: Image[], point: { x: number; y: number } | null): boolean {
  const { schema } = view.state;
  const image = schema.nodes.image;
  if (!image || !images.length) return false;
  const content = Fragment.from(images.flatMap((attrs, i) => [...(i ? [schema.text(" ")] : []), image.create(attrs)]));
  // Where a block can't hold images, such as a code block, they go before or
  // after it instead, whichever is nearer, as ProseMirror's own drops and its
  // drop cursor do. Between blocks, they go in a paragraph of their own.
  const fit = (pos: number | null) => (pos === null ? null : dropPoint(view.state.doc, pos, new Slice(content, 0, 0)));
  const pos = fit(point && positionAt(view, point)) ?? fit(view.state.selection.from);
  if (pos === null) return false;
  const tr = view.state.tr.replaceWith(pos, pos, content);
  const end = tr.mapping.map(pos);
  view.dispatch(tr.setSelection(TextSelection.near(tr.doc.resolve(end), -1)).scrollIntoView());
  view.focus();
  return true;
}

function positionAt(view: EditorView, point: { x: number; y: number }): number | null {
  try {
    return view.posAtCoords({ left: point.x, top: point.y })?.pos ?? null;
  } catch {
    return null; // outside the document, or no layout to measure
  }
}

/** `images` as markdown, for the source view. */
export function imagesMarkdown(images: Image[]): string {
  const escape = (text: string) => text.replace(/[\\[\]]/g, "\\$&");
  return images.map(({ src, alt }) => `![${escape(alt)}](${src})`).join(" ");
}

/**
 * Insert `images` into the source view as markdown, under `point` or at the
 * selection. It goes in as typing would, so that undo takes it out again;
 * setting the textarea's value would wipe its undo history.
 */
export function insertImagesInSource(textarea: HTMLTextAreaElement, images: Image[], point: { x: number; y: number } | null): boolean {
  if (!images.length) return false;
  const offset = point && sourceOffsetAt(textarea, point);
  textarea.focus();
  if (offset !== null) textarea.setSelectionRange(offset, offset);
  return textarea.ownerDocument.execCommand("insertText", false, imagesMarkdown(images));
}

// A textarea can't say which character is under a point, so this lays its
// text out again in a div of the same size and style over it and asks that.
const MIRRORED = [
  "box-sizing", "width", "padding-top", "padding-right", "padding-bottom", "padding-left",
  "border-top-width", "border-right-width", "border-bottom-width", "border-left-width", "border-style",
  "font", "letter-spacing", "word-spacing", "text-indent", "text-transform", "line-height", "tab-size",
  "white-space", "overflow-wrap", "word-break",
];

/** The offset in `textarea`'s value under `point`, or null if the point is outside it. */
function sourceOffsetAt(textarea: HTMLTextAreaElement, point: { x: number; y: number }): number | null {
  const doc = textarea.ownerDocument;
  const box = textarea.getBoundingClientRect();
  if (point.x < box.left || point.x > box.right || point.y < box.top || point.y > box.bottom) return null;
  const style = getComputedStyle(textarea);
  const mirror = doc.createElement("div");
  for (const name of MIRRORED) mirror.style.setProperty(name, style.getPropertyValue(name));
  Object.assign(mirror.style, {
    position: "fixed",
    left: `${box.left}px`,
    top: `${box.top - textarea.scrollTop}px`,
    height: `${box.height}px`,
    margin: "0",
    opacity: "0",
    zIndex: "2147483647",
  });
  const text = doc.createTextNode(textarea.value);
  mirror.append(text);
  doc.body.append(mirror);
  try {
    const range = doc.caretRangeFromPoint?.(point.x, point.y);
    if (range?.startContainer === text) return range.startOffset;
    // In the padding, or an empty textarea.
    return range?.startContainer === mirror ? (range.startOffset ? textarea.value.length : 0) : null;
  } finally {
    mirror.remove();
  }
}
