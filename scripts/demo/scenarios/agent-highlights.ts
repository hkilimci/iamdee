// Two agents edit a plan while it is open: their changes light up in their
// own colors, the user keeps typing, renames one agent, clears the other's
// highlights and minimizes the legend.

import type { Demo } from "../drive";

const claude = { id: "a", name: "Claude · website" };
const codex = { id: "b", name: "Codex · website" };

const v0 = `# Launch plan

We ship the new site on Friday, once the checks pass.

## Steps

- Build the pages
- Check the links
- Publish to GitHub Pages

## Notes

The old blog stays where it is for now.
`;
const v1 = v0.replace("once the checks pass.", "once the checks and the link audit pass.");
const v2 = v1.replace("## Steps\n", "Anyone can preview the build at the staging URL.\n\n## Steps\n");
const v3 = v2.replace("- Check the links\n", "- Check the links\n- Compress the images\n").replace("The old blog stays where it is for now.\n", "");
const v4 = v3.replace("## Notes\n", "## Notes\n\nRedirect the old blog to the archive.\n");

const legendName = (text: string) => ({ selector: ".agent-name", text });

export default async function (demo: Demo) {
  await demo.load(v0);
  await demo.caption("A plan, open in iamdee");
  await demo.hold(1800);

  await demo.caption("Claude edits the file. Its changes light up in its color");
  await demo.hold(700);
  await demo.merge(v1, claude);
  await demo.hold(1300);
  await demo.merge(v2, claude);
  await demo.hold(1800);

  await demo.caption("Codex edits it too, in a color of its own");
  await demo.hold(700);
  await demo.merge(v3, codex);
  await demo.hold(1300);
  await demo.caption("A deleted paragraph leaves a dashed marker");
  await demo.hold(1600);
  await demo.merge(v4, codex);
  await demo.caption("Codex replaces it with something new");
  await demo.hold(1800);

  await demo.caption("Keep typing: highlights stay with the agents' text");
  await demo.caretAfter("Launch plan");
  await demo.hold(600);
  await demo.type(" (draft)");
  await demo.hold(1600);

  await demo.caption("Double-click an agent to give it a better name");
  await demo.point(legendName("Claude"));
  await demo.hold(500);
  await demo.click(legendName("Claude"), 2);
  await demo.hold(600);
  await demo.type("Docs writer", 80);
  await demo.hold(400);
  await demo.key("Enter");
  await demo.hold(1800);

  await demo.caption("Clear an agent's highlights when you're done");
  await demo.point({ selector: ".agent-row:nth-child(3) .agent-clear" });
  await demo.hold(500);
  await demo.click({ selector: ".agent-row:nth-child(3) .agent-clear" });
  await demo.hold(1800);

  await demo.caption("And minimize the legend when it's in the way");
  await demo.point({ selector: ".agent-minimize" });
  await demo.hold(500);
  await demo.click({ selector: ".agent-minimize" });
  await demo.hold(2200);
}
