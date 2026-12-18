// The merge core. Documents are Yjs CRDTs, passed around as encoded states
// (`Uint8Array`s): every function here takes states and returns new ones, so
// none of them touch the editor. The editor applies the results.
//
// The file on disk has no CRDT history, only text. When it changes, the
// change is replayed as edits against the state it was last known to hold
// (the base), and Yjs merges those edits with whatever the user did since.

import * as Y from "yjs";
import { updateYFragment, yXmlFragmentToProseMirrorRootNode } from "y-prosemirror";
import { Fragment, type Node as ProseNode } from "@milkdown/kit/prose/model";
import { childrenOf, sameNode } from "./doc";
import { diff, lines } from "./diff";

export type State = Uint8Array;

/** The Yjs type the rich document lives in. y-prosemirror's default name. */
export const FRAGMENT = "prosemirror";

/**
 * The Yjs client id for edits that come from the file. Disk edits form one
 * linear history (each starts from the previous one's result), so a fixed id
 * is safe, and it makes merges deterministic.
 */
export const DISK_CLIENT = 1;

/** An encoded empty document. */
export const EMPTY: State = Y.encodeStateAsUpdate(new Y.Doc());

/** A state holding `doc`, as if typed into an empty document from the file. */
export function stateOf(doc: ProseNode): State {
  return editTowards(EMPTY, doc, DISK_CLIENT);
}

/** The document a state holds. */
export function docOf(state: State, schema: ProseNode["type"]["schema"]): ProseNode {
  return yXmlFragmentToProseMirrorRootNode(load(state).getXmlFragment(FRAGMENT), schema);
}

/**
 * `state` plus the edits, made as `client`, that turn its document into
 * `target`. Unchanged blocks are left alone, so the edits only touch what
 * actually differs and merge cleanly with edits elsewhere.
 */
export function editTowards(state: State, target: ProseNode, client: number, current?: ProseNode): State {
  const ydoc = load(state, client);
  syncFragment(ydoc, target, current);
  return Y.encodeStateAsUpdate(ydoc);
}

/**
 * Edit `ydoc` in place so its document becomes `target`. Empty paragraphs at
 * the end of `target` are left out: they are only there because a document
 * cannot be empty or because the editor keeps one after a final table or
 * code block, and the editor adds its own. `current`, when given, is the
 * document already held by `ydoc`, avoiding a full conversion when it agrees
 * with the Yjs fragment's top level.
 */
export function syncFragment(ydoc: Y.Doc, target: ProseNode, current?: ProseNode): void {
  const fragment = ydoc.getXmlFragment(FRAGMENT);
  const known = current && withoutTrailingSpace(current);
  const from = known && known.childCount === fragment.length
    ? known
    : yXmlFragmentToProseMirrorRootNode(fragment, target.type.schema);
  const meta: Meta = { mapping: new Map(), isOMark: new Map() };
  ydoc.transact(() => syncChildren(ydoc, fragment, from, withoutTrailingSpace(target), meta));
}

function withoutTrailingSpace(doc: ProseNode): ProseNode {
  const children = childrenOf(doc);
  while (children.at(-1)?.type.name === "paragraph" && children.at(-1)!.content.size === 0) children.pop();
  return children.length === doc.childCount ? doc : doc.copy(Fragment.fromArray(children));
}

/** Everything in both states. */
export function merge(a: State, b: State): State {
  return Y.mergeUpdates([a, b]);
}

type Meta = Parameters<typeof updateYFragment>[3];

/**
 * Align `current`'s children with `target`'s, block by block, and edit only
 * the ones that differ. y-prosemirror's own `updateYFragment` pairs children
 * by position once anything differs, so an inserted block would shift every
 * later one into an edit of its neighbour; aligning first avoids that.
 */
function syncChildren(ydoc: Y.Doc, parent: Y.XmlFragment | Y.XmlElement, current: ProseNode, target: ProseNode, meta: Meta) {
  const from = childrenOf(current);
  const to = childrenOf(target);
  // Back to front, so earlier indices stay valid.
  for (const hunk of diff(from, to, sameNode).reverse()) {
    const removed = hunk.aEnd - hunk.aStart;
    const added = hunk.bEnd - hunk.bStart;
    const paired = Math.min(removed, added);
    if (removed > paired) parent.delete(hunk.aStart + paired, removed - paired);
    to.slice(hunk.bStart + paired, hunk.bEnd).forEach((node, i) => insert(ydoc, parent, hunk.aStart + paired + i, node, meta));
    for (let i = paired - 1; i >= 0; i--) {
      const index = hunk.aStart + i;
      const before = from[index]!;
      const after = to[hunk.bStart + i]!;
      const child = parent.get(index);
      if (!(child instanceof Y.XmlElement) || before.type !== after.type) {
        parent.delete(index, 1);
        insert(ydoc, parent, index, after, meta);
      } else if (after.isTextblock || after.isLeaf) {
        updateYFragment(ydoc, child, after, meta);
      } else {
        setAttributes(child, after);
        syncChildren(ydoc, child, before, after, meta);
      }
    }
  }
}

function insert(ydoc: Y.Doc, parent: Y.XmlFragment | Y.XmlElement, index: number, node: ProseNode, meta: Meta) {
  const element = new Y.XmlElement(node.type.name);
  parent.insert(index, [element]);
  updateYFragment(ydoc, element, node, meta);
}

/** Node attributes, stored the way y-prosemirror stores them (nulls omitted). */
function setAttributes(element: Y.XmlElement, node: ProseNode) {
  const existing = element.getAttributes();
  for (const [key, value] of Object.entries(node.attrs)) {
    if (value === null) {
      if (key in existing) element.removeAttribute(key);
    } else if (JSON.stringify(existing[key]) !== JSON.stringify(value)) {
      element.setAttribute(key, value);
    }
  }
  for (const key of Object.keys(existing)) if (!(key in node.attrs)) element.removeAttribute(key);
}

/**
 * A document holding `state`, which will write as `client`. The id is set
 * after loading: Yjs takes an update carrying its own id as a sign of a
 * clash and picks a new one, but continuing a history is fine.
 */
function load(state: State, client?: number): Y.Doc {
  const ydoc = new Y.Doc();
  Y.applyUpdate(ydoc, state);
  if (client !== undefined) ydoc.clientID = client;
  return ydoc;
}

// MARK: Plain text

const TEXT = "text";
const BASE_CLIENT = 1;
const MINE_CLIENT = 2;
const THEIRS_CLIENT = 3;

/**
 * Three-way merge of plain text: both sides' changes to `base`, combined.
 * Where both changed the same characters, both versions are kept. `cursor`, an
 * offset into `mine`, comes back mapped into the result.
 */
export function mergeText(base: string, mine: string, theirs: string, cursor = 0): { text: string; cursor: number } {
  if (theirs === base || theirs === mine) return { text: mine, cursor };
  const start = load(EMPTY, BASE_CLIENT);
  start.getText(TEXT).insert(0, base);
  const baseState = Y.encodeStateAsUpdate(start);

  const ours = load(baseState, MINE_CLIENT);
  editText(ours.getText(TEXT), base, mine);
  const anchor = Y.createRelativePositionFromTypeIndex(ours.getText(TEXT), cursor);

  const other = load(baseState, THEIRS_CLIENT);
  editText(other.getText(TEXT), base, theirs);

  const result = load(merge(Y.encodeStateAsUpdate(ours), Y.encodeStateAsUpdate(other)));
  const text = result.getText(TEXT).toString();
  const mapped = Y.createAbsolutePositionFromRelativePosition(anchor, result)?.index ?? text.length;
  return { text, cursor: mapped };
}

/**
 * Edit `ytext` from `from` to `to`, line by line. Within each changed run of
 * lines only the characters that differ are replaced, so two edits to
 * different parts of one line merge cleanly.
 */
export function editText(ytext: Y.Text, from: string, to: string) {
  const a = lines(from);
  const b = lines(to);
  const offsets = [0];
  for (const line of a) offsets.push(offsets.at(-1)! + line.length);
  for (const hunk of diff(a, b).reverse()) {
    const start = offsets[hunk.aStart]!;
    const removed = from.slice(start, offsets[hunk.aEnd]);
    const added = b.slice(hunk.bStart, hunk.bEnd).join("");
    let prefix = 0;
    while (prefix < removed.length && prefix < added.length && removed[prefix] === added[prefix]) prefix++;
    let suffix = 0;
    while (
      suffix < removed.length - prefix &&
      suffix < added.length - prefix &&
      removed[removed.length - 1 - suffix] === added[added.length - 1 - suffix]
    ) suffix++;
    if (removed.length - prefix - suffix > 0) ytext.delete(start + prefix, removed.length - prefix - suffix);
    if (added.length - prefix - suffix > 0) ytext.insert(start + prefix, added.slice(prefix, added.length - suffix));
  }
}
