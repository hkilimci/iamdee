// Serializing a large document takes long enough to stall typing, and
// autosave does it every few seconds. Most of the document is unchanged
// between saves, so this reuses the markdown of every run of top-level blocks
// the edits did not replace.
//
// That is exact because of how mdast-util-to-markdown writes a document: each
// top-level block is written on its own, with a blank line between neighbours
// (the root has no join rule other than one for indented code, which fenced
// output never uses) and a final newline if the text lacks one. The only
// state carried from one block into the next is the bullet a list used, which
// the block right after it sees (for its own bullets, or those of a list
// nested inside it). So a run only ends after a block that is not a list.
//
// Runs are cached a few at a time, in chunks: a chunk not seen before is
// written with a marker paragraph after it, and so many markers would make
// the first save of a large document slower than writing it whole. Chunks
// start at blocks picked at random, once per block, so an edit moves only
// the chunk boundaries around the blocks it replaced.

import type { Node as ProseNode } from "@milkdown/kit/prose/model";

const LISTS = new Set(["bullet_list", "ordered_list"]);

/** A chunk of top-level blocks and their markdown, without a trailing newline. */
type Chunk = { nodes: ProseNode[]; text: string };

export class BlockSerializer {
  /** Chunks by their first block. Blocks never change, so identity is enough. */
  private readonly chunks = new WeakMap<ProseNode, Chunk>();
  /** A random number for each block, which says whether a chunk starts there. */
  private readonly draws = new WeakMap<ProseNode, number>();
  private last: { doc: ProseNode; text: string } | null = null;
  /** Text no document holds, written between chunks to tell them apart. */
  private marker: string | null = null;

  private readonly chunkSize: number;
  private readonly independent: (doc: ProseNode) => boolean;

  /**
   * `serialize` writes a whole document, as Milkdown's serializer does.
   * Chunks hold `chunkSize` runs on average. `independent` says whether a
   * document's blocks can be written apart; when it says no, the document is
   * written whole.
   */
  constructor(
    private readonly serialize: (doc: ProseNode) => string,
    { chunkSize = 16, independent = () => true }: { chunkSize?: number; independent?: (doc: ProseNode) => boolean } = {},
  ) {
    this.chunkSize = chunkSize;
    this.independent = independent;
  }

  /** `doc` as markdown, exactly as `serialize(doc)` would write it. */
  markdown(doc: ProseNode): string {
    if (this.last?.doc === doc) return this.last.text;
    if (!this.independent(doc)) {
      const text = this.serialize(doc);
      this.last = { doc, text };
      return text;
    }
    const runs: ProseNode[][] = [];
    doc.forEach((child) => {
      const last = runs.at(-1);
      if (last && LISTS.has(last.at(-1)!.type.name)) last.push(child);
      else runs.push([child]);
    });
    // The end of the document is written as a document of its own, since
    // that is where Milkdown leaves out the editor's trailing empty
    // paragraph. Two runs, so it has something to write.
    const end = runs.splice(-2).flat();
    const tail = this.serialize(doc.type.create(doc.attrs, end));
    const chunks: ProseNode[][] = [];
    for (const run of runs) {
      if (chunks.length && !this.startsChunk(run[0]!)) chunks.at(-1)!.push(...run);
      else chunks.push([...run]);
    }
    const parts = tail ? this.chunkTexts(doc, chunks) : null;
    const text = parts ? [...parts, tail].join("\n\n") : this.serialize(doc);
    this.last = { doc, text };
    return text;
  }

  /** The markdown of each chunk, or null if the serializer wrote something unexpected. */
  private chunkTexts(doc: ProseNode, chunks: ProseNode[][]): string[] | null {
    const texts = chunks.map((nodes) => this.cached(nodes));
    const missing = chunks.filter((_, i) => texts[i] === null);
    if (!missing.length) return texts as string[];
    // The chunks not seen before are written together, each followed by a
    // marker paragraph, so that a cold start costs one pass like a full
    // serialize. The marker also keeps a chunk's own text from ending in the
    // final newline, which would be ambiguous if its markdown already ended
    // in a blank line.
    const { schema } = doc.type;
    this.marker ??= `iamdee${Math.random().toString().slice(2)}`;
    const marker = schema.nodes.paragraph!.create(null, schema.text(this.marker));
    const written = this.serialize(doc.type.create(doc.attrs, missing.flatMap((nodes) => [...nodes, marker])));
    const end = `\n\n${this.marker}\n`;
    if (!written.endsWith(end)) return null;
    const fresh = written.slice(0, -end.length).split(`\n\n${this.marker}\n\n`);
    if (fresh.length !== missing.length) return null;
    missing.forEach((nodes, i) => this.chunks.set(nodes[0]!, { nodes, text: fresh[i]! }));
    return texts.map((text) => text ?? fresh.shift()!);
  }

  private cached(nodes: ProseNode[]): string | null {
    const chunk = this.chunks.get(nodes[0]!);
    const same = chunk && chunk.nodes.length === nodes.length && chunk.nodes.every((node, i) => node === nodes[i]);
    return same ? chunk.text : null;
  }

  private startsChunk(block: ProseNode): boolean {
    let draw = this.draws.get(block);
    if (draw === undefined) this.draws.set(block, (draw = Math.random()));
    return draw * this.chunkSize < 1;
  }
}
