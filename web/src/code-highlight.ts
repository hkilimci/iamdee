import { $prose } from "@milkdown/kit/utils";
import type { Node as ProseNode } from "@milkdown/kit/prose/model";
import { Plugin, PluginKey } from "@milkdown/kit/prose/state";
import { Decoration, DecorationSet } from "@milkdown/kit/prose/view";
import { codeTokens, type CodeToken } from "./markdown/code-tokens";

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

  return new Plugin({
    key,
    state: {
      init: (_, state) => highlight(state.doc),
      apply: (tr, current) => tr.docChanged ? highlight(tr.doc) : current,
    },
    props: { decorations: (state) => key.getState(state) },
  });
});
