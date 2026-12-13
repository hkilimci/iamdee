import { $node, $remark, $view } from "@milkdown/kit/utils";
import remarkMath from "remark-math";
import { renderMath } from "./markdown/math-render";

const syntax = $remark("iamdeeMath", () => remarkMath);

function formula(block: boolean) {
  const name = block ? "math_block" : "math_inline";
  const mdast = block ? "math" : "inlineMath";
  const tag = block ? "div" : "span";
  const node = $node(name, () => ({
    group: block ? "block" : "inline",
    inline: !block,
    atom: true,
    attrs: { value: { default: "" }, meta: { default: null } },
    parseDOM: [{
      tag: `${tag}[data-formula]`,
      getAttrs: (dom) => ({ value: dom.getAttribute("data-formula"), meta: dom.getAttribute("data-meta") }),
    }],
    toDOM: (node) => [tag, { "data-formula": node.attrs.value, "data-meta": node.attrs.meta }, node.attrs.value],
    parseMarkdown: {
      match: (node) => node.type === mdast,
      runner: (state, node, type) => state.addNode(type, { value: node.value, meta: node.meta ?? null }),
    },
    toMarkdown: {
      match: (node) => node.type.name === name,
      runner: (state, node) => state.addNode(mdast, undefined, node.attrs.value, { meta: node.attrs.meta }),
    },
  }));

  const view = $view(node, () => (current, editor, getPos) => {
    const dom = editor.dom.ownerDocument.createElement(tag);
    dom.className = block ? "formula formula-block" : "formula";
    dom.contentEditable = "false";
    let field: HTMLInputElement | HTMLTextAreaElement | undefined;

    const render = () => {
      dom.innerHTML = renderMath(current.attrs.value, block);
      dom.title = "Double-click to edit LaTeX";
    };
    render();

    dom.addEventListener("dblclick", (event) => {
      if (!editor.editable || field) return;
      event.preventDefault();
      field = dom.ownerDocument.createElement(block ? "textarea" : "input");
      field.value = current.attrs.value;
      field.spellcheck = false;
      field.setAttribute("aria-label", "LaTeX source");
      dom.replaceChildren(field);
      field.focus();
      field.select();
      let cancelled = false;
      field.addEventListener("keydown", (event) => {
        if (!(event instanceof KeyboardEvent)) return;
        if (event.key === "Escape") cancelled = true;
        if (cancelled || (event.key === "Enter" && (!block || event.metaKey))) {
          event.preventDefault();
          field?.blur();
          editor.focus();
        }
      });
      field.addEventListener("blur", () => {
        const value = field?.value;
        field = undefined;
        const pos = getPos();
        if (editor.editable && !cancelled && value !== undefined && value !== current.attrs.value && pos !== undefined) {
          editor.dispatch(editor.state.tr.setNodeMarkup(pos, undefined, { ...current.attrs, value }));
        }
        render();
      }, { once: true });
    });

    return {
      dom,
      update(next) {
        if (next.type !== current.type) return false;
        current = next;
        if (!field) render();
        return true;
      },
      ignoreMutation: () => true,
      stopEvent: (event) => field?.contains(event.target as Node) ?? false,
    };
  });
  return [node, view];
}

export const formulas = [...syntax, ...formula(false), ...formula(true)];
