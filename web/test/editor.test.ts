import { describe, expect, test } from "bun:test";
import { MarkdownEditor, splitFrontmatter } from "../src/editor";
import { editorViewCtx } from "@milkdown/kit/core";
import { TextSelection } from "@milkdown/kit/prose/state";

const sample = await Bun.file(new URL("./sample.md", import.meta.url)).text();

async function make(text: string) {
  const root = document.createElement("div");
  document.body.append(root);
  const events: boolean[] = [];
  const links: string[] = [];
  let tableCommands: readonly string[] = [];
  const ed = new MarkdownEditor(root, {
    changed: (d: boolean) => events.push(d),
    openLink: (h) => links.push(h),
    tableCommandsChanged: (commands) => { tableCommands = commands; },
  });
  await ed.load(text);
  const view = () => (ed as any).editor.action((ctx: any) => ctx.get(editorViewCtx));
  const type = (s: string, at?: number) => {
    const v = view();
    const pos = at ?? v.state.selection.from;
    v.dispatch(v.state.tr.insertText(s, pos));
  };
  const select = (from: number, to: number) => {
    const v = view();
    v.dispatch(v.state.tr.setSelection(TextSelection.create(v.state.doc, from, to)));
  };
  const selectCell = (row: number, column: number) => {
    const paragraph = root.querySelectorAll("tr")[row]!.children[column]!.firstElementChild!;
    const pos = view().posAtDOM(paragraph, 0);
    select(pos, pos);
  };
  return { ed, root, events, links, view, type, select, selectCell, tableCommands: () => tableCommands };
}

// Forces serialization, bypassing the "unchanged returns original" path.
const serialized = (ed: MarkdownEditor) => (ed as any).richMarkdown() as string;

describe("front matter", () => {
  test("splits a leading YAML block", () => {
    expect(splitFrontmatter("---\na: 1\n---\n# Hi\n")).toEqual({
      frontmatter: "---\na: 1\n---\n",
      body: "# Hi\n",
    });
  });
  test("splits a leading TOML block", () => {
    expect(splitFrontmatter('+++\ntags = ["a"]\n[table]\n+++\n\ntext\n')).toEqual({
      frontmatter: '+++\ntags = ["a"]\n[table]\n+++\n',
      body: "\ntext\n",
    });
  });
  test("splits an empty block", () => {
    expect(splitFrontmatter("---\n---\n\ntext\n")).toEqual({ frontmatter: "---\n---\n", body: "\ntext\n" });
    expect(splitFrontmatter("+++\n+++\n")).toEqual({ frontmatter: "+++\n+++\n", body: "" });
  });
  test("does not mix the YAML and TOML fences", () => {
    expect(splitFrontmatter("+++\na = 1\n---\n").frontmatter).toBe("");
    expect(splitFrontmatter("---\na: 1\n+++\n").frontmatter).toBe("");
  });
  test("TOML is saved verbatim, without markdown escapes", async () => {
    const toml = '+++\ntags = ["a"]\n[table]\n+++\n';
    const { ed, root } = await make(toml + "\ntext\n");
    expect((root.querySelector("pre.frontmatter") as HTMLElement).textContent).toBe(toml);
    expect(serialized(ed)).toBe(toml + "\ntext\n");
  });
  test("leaves documents without it alone", () => {
    expect(splitFrontmatter("# Hi\n---\n")).toEqual({ frontmatter: "", body: "# Hi\n---\n" });
  });
  test("is shown separately and preserved verbatim", async () => {
    const { ed, root } = await make(sample);
    const fm = root.querySelector("pre.frontmatter") as HTMLElement;
    expect(fm.hidden).toBe(false);
    expect(fm.textContent).toBe("---\ntitle: Sample\ntags: [a, b]\n---\n");
    expect(serialized(ed).startsWith("---\ntitle: Sample\ntags: [a, b]\n---\n\n# Heading one")).toBe(true);
  });
});

describe("round trip", () => {
  test("serialization is stable after one normalization pass", async () => {
    const first = serialized((await make(sample)).ed);
    const second = serialized((await make(first)).ed);
    expect(second).toBe(first);
  });

  test.each([
    ["# Title\n\nPara with **bold** and *em*.\n"],
    ["- a\n- b\n  - c\n"],
    ["1. one\n2. two\n"],
    ["- [ ] todo\n- [x] done\n"],
    ["> quote\n"],
    ["```python\nprint('hi')\n```\n"],
    ["| a | b |\n| - | - |\n| 1 | 2 |\n"],
    ["Text[^1].\n\n[^1]: Note.\n"],
    ["![img](a/b.png)\n"],
    ["Line one\\\nline two\n"],
  ])("%j survives unchanged", async (md) => {
    expect(serialized((await make(md)).ed)).toBe(md);
  });

  test("keeps LaTeX formulas editable and serializes their source", async () => {
    const markdown = "Inline $x^2$.\n\n$$\n\\frac{1}{2}\n$$\n";
    const { ed, root } = await make(markdown);
    expect(root.querySelectorAll("math")).toHaveLength(2);
    expect(serialized(ed)).toBe(markdown);

    root.querySelector(".formula")!.dispatchEvent(new MouseEvent("dblclick", { bubbles: true }));
    const field = root.querySelector<HTMLInputElement>(".formula input")!;
    field.value = "y^2";
    field.blur();
    expect(serialized(ed)).toBe(markdown.replace("x^2", "y^2"));
  });

  test("renders GFM structures as rich content", async () => {
    const { root } = await make(sample);
    expect(root.querySelector("h1")?.textContent).toBe("Heading one");
    expect(root.querySelector("table")).not.toBeNull();
    expect(root.querySelector("del, s")?.textContent).toBe("strike");
    expect(root.querySelector('li[data-item-type="task"]')).not.toBeNull();
    expect(root.querySelector("img[src]")?.getAttribute("src")).toBe("images/pic.png");
  });
});

describe("saving", () => {
  test("a document ending in a table is clean right after loading", async () => {
    const { ed } = await make("| a |\n| - |\n| 1 |\n");
    expect(ed.isDirty()).toBe(false);
  });

  test("an untouched document saves back byte-for-byte", async () => {
    const odd = "Some  *odd*   formatting\n\n\n\n* star\n+ plus\n";
    const { ed } = await make(odd);
    expect(ed.isDirty()).toBe(false);
    expect(await ed.getMarkdown()).toBe(odd);
  });

  test("an edited document saves as markdown", async () => {
    const { ed, type } = await make("# Title\n\nBody.\n");
    type("New ", 1);
    expect(ed.isDirty()).toBe(true);
    expect(await ed.getMarkdown()).toBe("# New Title\n\nBody.\n");
  });

  test("markSaved makes the current content the clean baseline", async () => {
    const { ed, type, events } = await make("Hello\n");
    type("Oh, ", 1);
    const saved = (await ed.getMarkdown());
    await ed.markSaved(saved);
    expect(ed.isDirty()).toBe(false);
    expect(events.at(-1)).toBe(false);
    expect(await ed.getMarkdown()).toBe(saved);
  });
});

describe("dirty tracking", () => {
  test("reports edits, and undoing back to the original is clean again", async () => {
    const { ed, type, events } = await make("Hello\n");
    expect(events.length).toBeGreaterThan(0);
    expect(events.every((dirty) => !dirty)).toBe(true);
    type("!", 6);
    expect(events.at(-1)).toBe(true);
    ed.run("undo");
    expect(ed.isDirty()).toBe(false);
    expect(events.at(-1)).toBe(false);
  });

  test("front matter edits count", async () => {
    const { ed, root } = await make(sample);
    const fm = root.querySelector("pre.frontmatter") as HTMLElement;
    fm.textContent = "---\ntitle: Changed\n---\n";
    fm.dispatchEvent(new Event("input"));
    expect(ed.isDirty()).toBe(true);
    expect((await ed.getMarkdown()).startsWith("---\ntitle: Changed\n---\n\n# Heading one")).toBe(true);
  });
});

describe("source mode", () => {
  test("shows the raw text and round-trips edits made there", async () => {
    const { ed, root } = await make("# Title\n");
    expect(await ed.toggleSource()).toBe(true);
    const ta = root.querySelector("textarea") as HTMLTextAreaElement;
    expect(ta.value).toBe("# Title\n");
    expect(ed.isDirty()).toBe(false);
    ta.value = "# Title\n\n**more**\n";
    ta.dispatchEvent(new Event("input"));
    expect(ed.isDirty()).toBe(true);
    expect(await ed.getMarkdown()).toBe("# Title\n\n**more**\n");
    expect(await ed.toggleSource()).toBe(false);
    expect(root.querySelector("strong")?.textContent).toBe("more");
    expect(ed.isDirty()).toBe(true);
  });

  test("toggling without edits stays clean", async () => {
    const { ed } = await make(sample);
    await ed.toggleSource();
    await ed.toggleSource();
    expect(ed.isDirty()).toBe(false);
    expect(await ed.getMarkdown()).toBe(sample);
  });
});

describe("commands", () => {
  test("keeps code colors aligned when text before the block changes", async () => {
    const { root, type } = await make("Intro.\n\n```js\nconst x = 1;\n```\n");
    type("More text. ", 1);
    expect(root.querySelector("pre > code .hljs-keyword")?.textContent).toBe("const");
    expect(root.querySelector("pre > code .hljs-number")?.textContent).toBe("1");
  });

  test("outline heading positions follow edits before them", async () => {
    const { root, type, view } = await make("Intro.\n\n## Target\n\nAfter.\n");
    type("Longer intro. ", 1);
    const panel = root.previousElementSibling as HTMLElement;
    (panel.querySelector('[data-heading="0"]') as HTMLButtonElement).click();
    expect(view().state.doc.resolve(view().state.selection.from).parent.textContent).toBe("Target");
  });

  test("colors code tokens as a fence is edited without changing its Markdown", async () => {
    const source = 'const answer = "🧪"; // note';
    const markdown = `\`\`\`JS\n${source}\n\`\`\`\n\n\`\`\`unknown\n${source}\n\`\`\`\n`;
    const { ed, root, type, view } = await make(markdown);
    const [javascript, unknown] = root.querySelectorAll("pre > code");
    expect(javascript?.querySelector(".hljs-keyword")?.textContent).toBe("const");
    expect(javascript?.querySelector(".hljs-string")?.textContent).toBe('"🧪"');
    expect(javascript?.querySelector(".hljs-comment")?.textContent).toBe("// note");
    expect(unknown?.innerHTML).not.toContain("hljs-");
    expect(await ed.getMarkdown()).toBe(markdown);

    type("\nlet next = 42;", view().state.doc.firstChild.nodeSize - 1);
    expect(root.querySelector("pre > code .hljs-number")?.textContent).toBe("42");
    expect(await ed.getMarkdown()).toBe(markdown.replace(source, `${source}\nlet next = 42;`));
  });

  test("adds rows and columns on either side of a cell and deletes the selected row and column", async () => {
    const { ed, root, selectCell } = await make("| Item | Qty |\n| :--- | ---: |\n| Pen | 2 |\n| Book | 3 |\n");
    const cells = () => [...root.querySelectorAll("tr")].map((row) => [...row.cells].map((cell) => cell.textContent));

    selectCell(1, 0);
    expect(ed.run("addRowAbove")).toBe(true);
    selectCell(2, 0);
    expect(ed.run("addRowBelow")).toBe(true);
    expect(cells().map((row) => row[0])).toEqual(["Item", "", "Pen", "", "Book"]);

    selectCell(0, 1);
    expect(ed.run("addColumnLeft")).toBe(true);
    selectCell(0, 2);
    expect(ed.run("addColumnRight")).toBe(true);
    expect(cells()[0]).toEqual(["Item", "", "Qty", ""]);
    expect(cells()[4]).toEqual(["Book", "", "3", ""]);

    selectCell(2, 0);
    expect(ed.run("deleteRow")).toBe(true);
    selectCell(3, 2);
    expect(ed.run("deleteColumn")).toBe(true);
    const edited = await ed.getMarkdown();
    expect(edited).toContain(":---");
    await ed.load(edited);
    expect(cells()).toEqual([["Item", "", ""], ["", "", ""], ["", "", ""], ["Book", "", ""]]);
  });

  test("preserves the header and last column and clears table tools outside the table", async () => {
    const { ed, select, selectCell, tableCommands } = await make("Intro\n\n| H |\n| - |\n| A |\n");
    expect(tableCommands()).toEqual([]);
    expect(ed.run("addRowBelow")).toBe(false);
    selectCell(0, 0);
    expect(ed.run("addRowAbove")).toBe(false);
    expect(ed.run("deleteRow")).toBe(false);
    expect(ed.run("deleteColumn")).toBe(false);

    selectCell(1, 0);
    expect(tableCommands()).toContain("deleteRow");
    expect(tableCommands()).not.toContain("deleteColumn");
    expect(ed.run("deleteRow")).toBe(true);
    expect(await ed.getMarkdown()).toContain("| H |");
    select(1, 1);
    expect(tableCommands()).toEqual([]);
  });

  test("bold toggles the selection", async () => {
    const { ed, select } = await make("make me bold\n");
    select(9, 13);
    expect(ed.run("bold")).toBe(true);
    expect(await ed.getMarkdown()).toBe("make me **bold**\n");
  });

  test("heading levels", async () => {
    const { ed, select } = await make("title\n");
    select(2, 2);
    ed.run("heading", 2);
    expect(await ed.getMarkdown()).toBe("## title\n");
    ed.run("paragraph");
    expect(await ed.getMarkdown()).toBe("title\n");
  });

  test("link: add to a selection, edit, and remove", async () => {
    const { ed, select } = await make("see docs here\n");
    select(5, 9);
    ed.run("link", "https://a.example");
    expect(await ed.getMarkdown()).toBe("see [docs](https://a.example) here\n");
    select(6, 6);
    expect(ed.selectedLink()).toBe("https://a.example");
    ed.run("link", "https://b.example");
    expect(await ed.getMarkdown()).toBe("see [docs](https://b.example) here\n");
    select(6, 6);
    ed.run("link", "");
    expect(await ed.getMarkdown()).toBe("see docs here\n");
  });

  test("clicking a task's checkbox gutter toggles it", async () => {
    const { ed, root } = await make("- [ ] todo\n");
    const li = root.querySelector('li[data-item-type="task"]') as HTMLElement;
    const p = li.firstElementChild as HTMLElement;
    p.getBoundingClientRect = () => ({ left: 30 }) as DOMRect;
    li.dispatchEvent(new MouseEvent("click", { bubbles: true, clientX: 40 }));
    expect(ed.isDirty()).toBe(false);
    li.dispatchEvent(new MouseEvent("click", { bubbles: true, clientX: 10 }));
    expect(await ed.getMarkdown()).toBe("- [x] todo\n");
  });

  test("cmd-click on a link asks the host to open it", async () => {
    const { root, links } = await make("[x](https://example.com)\n");
    const a = root.querySelector("a")!;
    a.dispatchEvent(new MouseEvent("click", { bubbles: true, metaKey: true }));
    a.dispatchEvent(new MouseEvent("click", { bubbles: true }));
    expect(links).toEqual(["https://example.com"]);
  });
});
