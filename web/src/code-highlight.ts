import { $prose } from "@milkdown/kit/utils";
import type { Node as ProseNode } from "@milkdown/kit/prose/model";
import { Plugin, PluginKey } from "@milkdown/kit/prose/state";
import { Decoration, DecorationSet } from "@milkdown/kit/prose/view";
import { codeTokens, type CodeToken } from "./markdown/code-tokens";
import { changedRange, rangeTouches } from "./doc";

export const codeHighlighting = $prose(() => {
  const key = new PluginKey<DecorationSet>("codeHighlighting");
  const cache = new WeakMap<ProseNode, CodeToken[]>();

  function highlight(doc: ProseNode): DecorationSet {
    const decorations: Decoration[] = [];
    doc.descendants((node, pos) => {
      if (node.type.name !== "code_block") return;
      let tokens = cache.get(node);
      if (!tokens) {
        tokens = codeTokens(node.textContent, node.attrs.language ?? "");
        cache.set(node, tokens);
      }
      const start = pos + 1;
      for (const token of tokens) {
        decorations.push(Decoration.inline(start + token.from, start + token.to, { class: token.className }));
      }
      return false;
    });
    return DecorationSet.create(doc, decorations);
  }

  const isCodeBlock = (node: ProseNode) => node.type.name === "code_block";

  return new Plugin({
    key,
    state: {
      init: (_, state) => highlight(state.doc),
      apply: (tr, current, oldState, newState) => {
        if (!tr.docChanged) return current;
        const change = changedRange(oldState.doc, newState.doc);
        if (!change) return current;
        if (!rangeTouches(oldState.doc, change.before.from, change.before.to, isCodeBlock)
            && !rangeTouches(newState.doc, change.after.from, change.after.to, isCodeBlock)) {
          return current.map(tr.mapping, newState.doc);
        }
        return highlight(newState.doc);
      },
    },
    props: { decorations: (state) => key.getState(state) },
  });
});
