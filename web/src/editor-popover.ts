export function positionEditorPopover(element: HTMLElement, anchor: { left: number; top: number; bottom: number }): void {
  const win = element.ownerDocument.defaultView!;
  const margin = 8;
  const below = Math.max(0, win.innerHeight - anchor.bottom - margin * 2);
  const above = Math.max(0, anchor.top - margin * 2);
  const placeAbove = element.scrollHeight > below && above > below;

  element.style.maxHeight = `${Math.min(placeAbove ? above : below, 332)}px`;
  const maxLeft = win.innerWidth - element.offsetWidth - margin;
  element.style.left = `${Math.max(margin, Math.min(anchor.left, maxLeft))}px`;
  element.style.top = `${placeAbove ? anchor.top - margin - element.offsetHeight : anchor.bottom + margin}px`;
}
