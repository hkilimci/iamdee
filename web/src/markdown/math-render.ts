import katex, { type KatexOptions } from "katex";

// Native MathML avoids bundling fonts for previews and standalone exports.
export const mathRenderOptions = {
  output: "mathml",
  throwOnError: false,
  trust: false,
} satisfies KatexOptions;

export function renderMath(source: string, displayMode: boolean): string {
  return katex.renderToString(source, { ...mathRenderOptions, displayMode });
}
