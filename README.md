# iamdee

A macOS Markdown editor based on [iamdee](https://github.com/hkilimci/iamdee), with a focused set of fork additions.

## Fork features

- **Draft restoration settings** — **iamdee → Settings…** (Cmd-,) opens a settings window with switches:
  - **Restore drafts at launch** restores unsaved drafts on a normal launch.
  - **Reopen drafts from the Dock** restores closed drafts when iamdee is reopened with no open windows.
  - **Restore drafts with a saved file** also restores drafts when iamdee starts from a saved file. Off by default.
- **Dock draft recovery** — closing an untitled window with the red button keeps the draft; clicking the Dock icon when iamdee has no windows restores closed drafts instead of opening a blank document. Opening a saved file leaves drafts closed.
- **Floating Find panel** — Cmd-F opens a centered search panel, prefilled with the selected text when present. Cmd-F toggles it closed; Escape closes it. Works in the rendered editor and Markdown source mode.
- **Toolbar lock button** — the lock button at the left of the formatting toolbar toggles read-only mode for both the rendered editor and the Markdown source view.
- **Table edge actions** — hover a table cell edge to open quick actions. Top and bottom edges prioritize column actions; left and right edges prioritize row actions. The menu includes **Delete Table**, and the affected row or column is previewed before deleting.
- **Wide tables** — tables center in the window and can use the available window space beside the text measure and Contents sidebar.
- **Incremental editor updates** — edits outside headings and code blocks update outline positions and syntax highlighting incrementally, keeping long documents responsive.
- **Save panel fix** — Finder tags are hidden in the save panel so saving does not stall when the macOS metadata service is unresponsive.

## Build

Requires macOS 14 or later, Xcode or the Swift toolchain, and [bun](https://bun.sh).

```sh
make install     # builds build/iamdee.app and installs to ~/Applications
make check       # runs all tests
```
