# Visual source fixtures

Each fixture is an image and a JSON file with the same name. `FixtureTests` runs the visual source over every pair in this folder and checks that each marked rectangle is found from its cursor position, to within 4 pixels per side.

```json
{
  "image": "chat-dark.png",
  "scale": 2,
  "cases": [
    { "name": "attachment card", "cursor": [900, 520], "expect": [520, 400, 700, 220] }
  ]
}
```

- `scale`: 2 for a capture from a Retina display, 1 otherwise.
- `cursor`: x, y in image pixels, origin top-left.
- `expect`: x, y, width, height in image pixels. Include the border if the element has one.

## What is here

The four images in this folder are **drawn mock layouts**, not screenshots of real apps. They are generated from `Support/Scenes.swift`:

```bash
SCREENSHOTTER_WRITE_FIXTURES=$PWD/Tests/ScreenshotterCoreTests/Fixtures swift test --filter testWriteFixtures
```

| File | Stands in for |
|---|---|
| `web-cards-light` | a web page of bordered, rounded cards (Chrome) |
| `chat-dark` | a dark chat app with a sidebar, an attachment and a composer (Slack) |
| `editor-dark` | a code editor with side bars, a panel and a status bar (VS Code) |
| `design-canvas` | a design tool with panels around a canvas (Figma) |

## Adding real screenshots

Real captures of Chrome, Slack, VS Code and Figma are still to be added. They need someone at the Mac, and they should not contain anything private, because this repository is public.

1. Capture a window (⌘⇧4, Space, click) and save the PNG here.
2. Find rectangles worth testing. `Screenshotter --render-ui out --frame the.png --point X,Y` draws what the visual source finds at a point (in points, so half the pixel values for a Retina capture).
3. Write the JSON next to the image. The test picks it up; nothing else needs registering.
