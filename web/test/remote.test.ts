import { afterEach, describe, expect, test } from "bun:test";
import fc from "fast-check";
import { editorViewCtx } from "@milkdown/kit/core";
import { TextSelection } from "@milkdown/kit/prose/state";
import { MarkdownEditor } from "../src/editor";
import { isRemote, setRemoteImagesAllowed } from "../src/remote";

const base = "iamdee://file/Users/me/notes/";

afterEach(() => setRemoteImagesAllowed(false));

describe("isRemote", () => {
  test.each([
    ["pic.png", false],
    ["../img/pic.png", false],
    ["/Users/me/pic.png", false],
    ["//example.com/pic.png", false], // takes the page's own scheme
    ["", false],
    ["data:image/png;base64,iVBORw0KGgo=", false],
    ["blob:iamdee://app/1234", false],
    ["iamdee://file/tmp/pic.png", false],
    ["http://example.com/p.png", true],
    ["https://example.com/p.png", true],
    ["HTTPS://example.com/p.png", true],
    ["ftp://example.com/p.png", true],
    ["file:///etc/p.png", true],
    ["javascript:alert(1)", true],
  ])("%p is remote: %p", (src, remote) => {
    expect(isRemote(src, base)).toBe(remote);
  });

  test("an address that doesn't resolve counts as remote", () => {
    expect(isRemote("pic.png", "not a base")).toBe(true);
  });

  test("every web address is remote, whatever the base", () => {
    fc.assert(
      fc.property(fc.webUrl(), fc.constantFrom(base, "iamdee://app/index.html"), (url, b) => isRemote(url, b)),
    );
  });

  test("every relative path is local", () => {
    const segment = fc.stringMatching(/^[a-zA-Z0-9 ._-]{1,12}$/);
    fc.assert(
      fc.property(fc.array(segment, { minLength: 1, maxLength: 4 }), (parts) => !isRemote(parts.join("/"), base)),
    );
  });
});

const doc = "# Pics\n\nA ![tracker](http://example.com/p.png \"Pixel\") and ![local](pic.png).\n";

async function make(text: string) {
  const root = document.createElement("div");
  document.body.append(root);
  const ed = new MarkdownEditor(root, { changed() {}, openLink() {} });
  await ed.load(text);
  const view = () => (ed as any).editor.action((ctx: any) => ctx.get(editorViewCtx));
  return { ed, root, view };
}

const sources = (root: HTMLElement) => [...root.querySelectorAll(".image img")].map((img) => img.getAttribute("src"));

describe("remote images", () => {
  test("are not requested until allowed: a placeholder shows the alt text", async () => {
    const { root } = await make(doc);
    expect(sources(root)).toEqual(["pic.png"]);
    const placeholder = root.querySelector<HTMLElement>(".image .remote-image")!;
    expect(placeholder.textContent).toBe("tracker");
    expect(placeholder.title).toBe("http://example.com/p.png");
  });

  test("allowing them swaps the images in, keeping the document, edits, selection and undo", async () => {
    const { ed, root, view } = await make(doc);
    const local = root.querySelector("img");
    let v = view();
    v.dispatch(v.state.tr.insertText("New ", 1));
    v = view();
    v.dispatch(v.state.tr.setSelection(TextSelection.create(v.state.doc, 3, 6)));
    const before = { markdown: ed.serialize(), doc: v.state.doc, selection: v.state.selection };

    setRemoteImagesAllowed(true);

    expect(sources(root)).toEqual(["http://example.com/p.png", "pic.png"]);
    expect(root.querySelector(".remote-image")).toBeNull();
    expect(root.querySelector("img")!.title).toBe("Pixel");
    expect(root.querySelector("img[src='pic.png']")).toBe(local); // untouched, not reloaded
    v = view();
    expect(v.state.doc).toBe(before.doc);
    expect(v.state.selection.eq(before.selection)).toBe(true);
    expect(ed.serialize()).toBe(before.markdown);
    expect(ed.isDirty()).toBe(true);
    ed.run("undo");
    expect(ed.isDirty()).toBe(false);
    expect(sources(root)).toEqual(["http://example.com/p.png", "pic.png"]);
  });

  test("images added while blocked are blocked, and load once allowed", async () => {
    const { root, view } = await make("Text\n");
    const v = view();
    const image = v.state.schema.nodes.image.create({ src: "https://example.com/new.png", alt: "new" });
    v.dispatch(v.state.tr.insert(1, image));
    expect(root.querySelector(".remote-image")?.textContent).toBe("new");
    expect(sources(root)).toEqual([]);
    setRemoteImagesAllowed(true);
    const after = view();
    after.dispatch(after.state.tr.insert(1, image.type.create({ src: "https://example.com/two.png" })));
    expect(sources(root)).toEqual(["https://example.com/two.png", "https://example.com/new.png"]);
  });

  test("a placeholder follows changes to the image", async () => {
    const { root, view } = await make(doc);
    const v = view();
    let pos = -1;
    v.state.doc.descendants((node: any, at: number) => {
      if (node.type.name === "image" && pos < 0) pos = at;
    });
    v.dispatch(v.state.tr.setNodeAttribute(pos, "alt", "renamed"));
    expect(root.querySelector(".remote-image")?.textContent).toBe("renamed");
    const after = view();
    after.dispatch(after.state.tr.setNodeAttribute(pos, "src", "local.png"));
    expect(root.querySelector(".remote-image")).toBeNull();
    expect(sources(root)).toEqual(["local.png", "pic.png"]);
  });

  test("the file is unchanged by blocking", async () => {
    const { ed } = await make(doc);
    expect((ed as any).richMarkdown()).toBe(doc);
  });
});
