// Heading anchors that match GitHub's, so a table of contents written for
// GitHub (`[What's new](#whats-new)`) scrolls here too.
//
// The ids are derived from the heading text: dirty tracking and merging
// ignore them (see `sameNode` in doc.ts), and the plugin below writes them
// outside undo history.

import { commonmark, headingSchema, syncHeadingIdPlugin } from "@milkdown/kit/preset/commonmark";
import type { MilkdownPlugin } from "@milkdown/kit/ctx";
import { Plugin, PluginKey } from "@milkdown/kit/prose/state";
import type { EditorView } from "@milkdown/kit/prose/view";
import { $prose } from "@milkdown/kit/utils";
import { changedRange, rangeTouches } from "./doc";

/**
 * GitHub's anchor for a heading's text, as github-slugger makes it: lower
 * case, punctuation and symbols dropped (but not `-` or `_`), spaces turned
 * into hyphens. github-slugger lists the characters it drops as of Unicode
 * 13; the property classes here follow the engine's newer Unicode instead.
 */
export function slug(text: string): string {
  return text.toLowerCase().replace(/[^\p{L}\p{M}\p{Nd}\p{Nl}\p{Pc}\- ]/gu, "").replace(/ /g, "-");
}

/**
 * The anchors for a document's headings, in document order. A repeated slug
 * gets `-1`, `-2`, ... appended, skipping any that another heading already
 * took, as github-slugger does.
 */
export function headingSlugs(texts: readonly string[]): string[] {
  const seen = new Map<string, number>();
  return texts.map((text) => {
    const base = slug(text);
    let result = base;
    while (seen.has(result)) {
      const count = seen.get(base)! + 1;
      seen.set(base, count);
      result = `${base}-${count}`;
    }
    seen.set(result, 0);
    return result;
  });
}

/**
 * Which heading a `#fragment` link points at: an index into `texts`, or -1.
 * The fragment is percent-decoded when it can be, and matched as written
 * when it is malformed (`#%`) rather than throwing.
 */
export function findHeading(fragment: string, texts: readonly string[]): number {
  let id = fragment.replace(/^#/, "");
  try {
    id = decodeURIComponent(id);
  } catch {
    // Not valid percent-encoding: look it up as written.
  }
  const slugs = headingSlugs(texts);
  const exact = slugs.indexOf(id);
  return exact >= 0 ? exact : slugs.indexOf(id.toLowerCase());
}

const headingAnchors = $prose((ctx) => {
  const update = (view: EditorView) => {
    if (view.composing) return;
    const type = headingSchema.type(ctx);
    const headings: { pos: number; text: string; id: unknown }[] = [];
    view.state.doc.descendants((node, pos) => {
      if (node.type === type) headings.push({ pos, text: node.textContent, id: node.attrs.id });
    });
    const ids = headingSlugs(headings.map((h) => h.text));
    const tr = view.state.tr.setMeta("addToHistory", false);
    headings.forEach((heading, i) => {
      if (heading.id !== ids[i]) tr.setNodeAttribute(heading.pos, "id", ids[i]);
    });
    if (tr.docChanged) view.dispatch(tr);
  };
  return new Plugin({
    key: new PluginKey("iamdee-heading-anchors"),
    view(view) {
      update(view);
      return {
        update(view, prev) {
          if (view.state.doc === prev.doc) return;
          const change = changedRange(prev.doc, view.state.doc);
          if (!change) return;
          const type = headingSchema.type(ctx);
          const isHeading = (node: { type: unknown }) => node.type === type;
          if (!rangeTouches(prev.doc, change.before.from, change.before.to, isHeading)
              && !rangeTouches(view.state.doc, change.after.from, change.after.to, isHeading)) return;
          update(view);
        },
      };
    },
  });
});

/**
 * Milkdown's commonmark preset with its heading ids replaced by GitHub's.
 * Its own id plugin numbers repeats `-#2`, `-#3`, so it is swapped for one
 * that numbers them the GitHub way. Parsed headings have no id, so every id
 * in the document comes from this plugin.
 */
export const commonmarkWithAnchors: MilkdownPlugin[] = [
  ...commonmark.filter((plugin) => plugin !== syncHeadingIdPlugin),
  headingAnchors,
].flat();
