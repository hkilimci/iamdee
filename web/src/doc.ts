// Pure helpers over markdown text and ProseMirror documents.

import { Mark, type Node as ProseNode } from "@milkdown/kit/prose/model";

/**
 * Pairs of nodes already found equal, keyed by the first. Nodes never change,
 * so a pair that matched once always will: comparing an edited document with
 * the same baseline again only walks the nodes the edit replaced.
 */
export type Matches = WeakMap<ProseNode, ProseNode>;

/**
 * Document equality for dirty tracking. Ignores what the editor derives on its
 * own: generated heading ids, and the empty paragraph the trailing plugin
 * appends after a final table or code block.
 */
export function sameContent(a: ProseNode, b: ProseNode, matches?: Matches): boolean {
  const children = (n: ProseNode) => {
    const nodes = childrenOf(n);
    const last = nodes.at(-1);
    if (nodes.length > 1 && last?.type.name === "paragraph" && last.content.size === 0) nodes.pop();
    return nodes;
  };
  const xs = children(a);
  const ys = children(b);
  return xs.length === ys.length && xs.every((child, i) => sameNode(child, ys[i]!, matches));
}

/**
 * Node equality, ignoring the ids the editor generates for headings. Only
 * text is compared by its marks: Yjs keeps no others, so a node read back
 * from it has none, and the ones that matter are copied into an attribute
 * (see `markdown/inline.ts`).
 */
export function sameNode(a: ProseNode, b: ProseNode, matches?: Matches): boolean {
  if (a === b || matches?.get(a) === b) return true;
  if (a.type !== b.type) return false;
  if (a.isText) return a.text === b.text && Mark.sameSet(a.marks, b.marks);
  const { id: _a, ...attrsA } = a.attrs;
  const { id: _b, ...attrsB } = b.attrs;
  if (a.type.name !== "heading" && a.attrs.id !== b.attrs.id) return false;
  if (JSON.stringify(attrsA) !== JSON.stringify(attrsB)) return false;
  if (a.childCount !== b.childCount) return false;
  for (let i = 0; i < a.childCount; i++) if (!sameNode(a.child(i), b.child(i), matches)) return false;
  matches?.set(a, b);
  return true;
}

export function childrenOf(node: ProseNode): ProseNode[] {
  const nodes: ProseNode[] = [];
  node.forEach((child) => nodes.push(child));
  return nodes;
}

/** The one changed span between two document versions, at positions in each. */
export type DiffRange = {
  before: { from: number; to: number };
  after: { from: number; to: number };
};

export function changedRange(before: ProseNode, after: ProseNode): DiffRange | null {
  const from = before.content.findDiffStart(after.content);
  if (from == null) return null;
  const end = before.content.findDiffEnd(after.content);
  let beforeTo = end?.a ?? from;
  let afterTo = end?.b ?? from;
  // Repeated text can make the two ends cross; push them back past the start.
  const overlap = from - Math.min(beforeTo, afterTo);
  if (overlap > 0) {
    beforeTo += overlap;
    afterTo += overlap;
  }
  return {
    before: { from, to: Math.max(from, beforeTo) },
    after: { from, to: Math.max(from, afterTo) },
  };
}

/** Whether any node in [from, to) satisfies `test`, ancestors included. */
export function rangeTouches(
  doc: ProseNode,
  from: number,
  to: number,
  test: (node: ProseNode) => boolean,
): boolean {
  let found = false;
  if (to <= from) return false;
  doc.nodesBetween(Math.max(0, from), Math.min(doc.content.size, to), (node) => {
    if (test(node)) {
      found = true;
      return false;
    }
    return !found;
  });
  return found;
}
