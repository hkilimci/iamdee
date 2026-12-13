export type DiagramImageMessage = {
  type: "saveDiagramPNG" | "copyDiagramPNG";
  svg: string;
  width: number;
  height: number;
  dark: boolean;
};

export function diagramActions(svg: SVGSVGElement): HTMLElement {
  const doc = svg.ownerDocument;
  const actions = doc.createElement("div");
  actions.className = "diagram-actions";
  actions.setAttribute("role", "group");
  actions.setAttribute("aria-label", "Diagram actions");

  const button = (label: string, action: () => void) => {
    const control = doc.createElement("button");
    control.type = "button";
    control.textContent = label;
    control.addEventListener("click", action);
    return control;
  };
  const dimensions = () => {
    const box = svg.viewBox.baseVal;
    return { width: box.width || svg.clientWidth, height: box.height || svg.clientHeight };
  };
  const exportImage = (type: DiagramImageMessage["type"]) => {
    const dark = doc.defaultView?.matchMedia("(prefers-color-scheme: dark)").matches ?? false;
    doc.defaultView?.webkit?.messageHandlers?.iamdee?.postMessage({
      type, svg: svg.outerHTML, ...dimensions(), dark,
    });
  };
  const imageButtons = () => [
    button("Save PNG…", () => exportImage("saveDiagramPNG")),
    button("Copy PNG", () => exportImage("copyDiagramPNG")),
  ];
  const expand = button("Enlarge", () => {
    const dialog = doc.createElement("dialog");
    dialog.className = "diagram-viewer";
    dialog.setAttribute("aria-label", "Enlarged diagram");
    const controls = doc.createElement("div");
    controls.className = "diagram-actions";
    const viewport = doc.createElement("div");
    viewport.className = "diagram-viewport";
    const image = svg.cloneNode(true) as SVGSVGElement;
    const size = dimensions();
    const zoom = button("Actual Size", () => {
      const actualSize = viewport.classList.toggle("actual-size");
      zoom.textContent = actualSize ? "Fit to Window" : "Actual Size";
      viewport.scrollTo(0, 0);
    });
    image.style.setProperty("--diagram-width", `${size.width}px`);
    image.style.setProperty("--diagram-ratio", String(size.width / size.height));
    viewport.append(image);
    controls.append(zoom, ...imageButtons(), button("Close", () => dialog.close()));
    dialog.append(controls, viewport);
    dialog.addEventListener("close", () => {
      dialog.remove();
      if (expand.isConnected) expand.focus();
    }, { once: true });
    doc.body.append(dialog);
    dialog.showModal();
  });
  actions.append(expand, ...imageButtons());
  return actions;
}
