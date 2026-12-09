---
name: demo-video
description: Record or re-record iamdee's short demo videos (MP4 and GIF) with scripts/demo, write a scenario for a release's new features, check the frames, and attach the videos to a GitHub release. Use when asked for a demo, a video or a GIF of iamdee, when a feature that already has a demo changes how it looks, or when preparing a release.
---

# Demo videos

Every release ships with short demo videos of what changed. A demo is a
scenario script that plays the editor page in headless Chrome, frame by
frame, with captions and a pointer. `scripts/demo/record.sh` turns it into
`build/demo/NAME.mp4` (2x, H.264) and `build/demo/NAME.gif` (1x).

The video shows the app's real editor page, built from the current code,
but not the macOS window around it: macOS will not let a script record the
screen. Say so when you hand a video over.

## Files

- `scripts/demo/scenarios/NAME.ts`: one per demo. The default export plays
  it; optional `viewport` and `theme` exports change the frame size (default
  900x680) and color scheme (default light).
- `scripts/demo/drive.ts`: the runner, and the `Demo` API scenarios use.
  Read its `Demo` interface before writing a scenario.
- `scripts/demo/demo.html`: the page the runner loads. It holds the caption
  pill, the pointer, and the in-page helpers behind `Demo`.
- `scripts/demo/encode.swift`: MP4 encoding with AVFoundation, so no ffmpeg.
- `scripts/demo/record.sh`: rebuilds the app, stages its page, records, and
  encodes. Needs bun, Google Chrome and ImageMagick (`magick`).

## Recording a release's demos

1. Find what the release adds: `git log --oneline $(git describe --tags --abbrev=0)..HEAD`.
   A release without a tag yet starts from the first commit. Pick the
   user-visible features worth showing. Most releases need one or two demos.
2. For each feature, update its scenario if one exists, or copy
   `scenarios/agent-highlights.ts` as a starting point. Name the file after
   the feature in kebab case.
3. Record: `scripts/demo/record.sh NAME [NAME...]` (`THEME=dark` for dark).
4. Check the result before showing anyone (see below). Fix and re-record
   until every caption step shows what it says.
5. Release with the demos attached:
   `DEMOS="NAME OTHER" scripts/release.sh`. It records them again from the
   release build before tagging, so a broken demo stops the release, and
   attaches both files to the GitHub release. `DRY_RUN=1` does everything
   except publish. To show a GIF in the release notes, link the asset:
   `![NAME](https://github.com/hkilimci/iamdee/releases/download/vVERSION/NAME.gif)`.

## Writing a scenario

- Simulate outside programs with `demo.merge(markdown, author)`. It is the
  call the app makes when the file changes on disk, so highlights and
  merging behave as they do in the app. Pass `null` for an unreported
  change. Nothing touches a real file.
- `demo.hold(ms)` captures a frame and shows it for `ms`. Every visible
  change needs a hold after it, or it never appears in the video.
- Move the pointer with `demo.point(target)` before `demo.click(target)`, so
  viewers see where the click lands. Targets are CSS selectors, optionally
  narrowed by the element's leading text: `{ selector: ".agent-name", text: "Claude" }`.
- `demo.type(text)` types into whatever has focus, one frame per character:
  the document after `demo.caretAfter("…")`, or a field the page focused.
- Keep a demo to 15 to 30 seconds, one caption per step, and hold each new
  state for 1.3 to 2 seconds. Captions are short sentences in sentence case
  with no em dashes.
- Use made-up but plausible content and agent names ("Claude · website").
  Never put the user's real files, paths or private names in a demo.

## Checking the frames

You cannot watch the GIF, so look at the frames, which are kept in
`build/demo/frames/NAME/` (PNGs at 2x, with durations in `frames.json`).
Read the last frame of each caption step, and the end. To check the encoded
file itself, pull a frame out of the MP4 with `AVAssetImageGenerator` in a
small Swift script.

Things that have gone wrong before:

- A stale bundle: `record.sh` rebuilds first, but with `APP=` set it records
  that build as it is.
- Native tooltips (`title`) never render in headless Chrome. Show the
  information another way, or leave it out of the demo.
- The page never has window focus. A feature that waits for a `focus` or
  `blur` event may behave differently than in the app; check those frames.
- The floating legend sits bottom right. If it covers text the demo is
  about, make the viewport taller or the document shorter.
