# Visual source prototype

A Python prototype of a replacement for the visual source (`EdgeMap` + `OutwardWalk`). It is not wired into the app. It exists to test the approach on images before porting it to Swift.

```bash
python3 prototype/evaluate.py                    # both algorithms on every fixture
python3 prototype/evaluate.py --overlays out/    # also draw what the prototype finds
python3 prototype/layout_tree.py frame.png --scale 2 --point 900,520 --out overlay.png
node prototype/render_pages.js                   # regenerate prototype/rendered
python3 prototype/make_pictures.py               # regenerate the pictures the pages use
```

Needs numpy and Pillow. `render_pages.js` needs Playwright with Chromium.

## The approach

The shipping source walks outward from the pointer and needs a straight brightness edge on all four sides. The prototype instead analyses the whole frame once and produces nested boxes of two kinds:

- **Surface**: a connected area of one colour that is roughly rectangular, such as a panel, a card, a button fill or the inside of an outlined box. Compared in colour, not brightness.
- **Group**: text, icons and pictures on one surface that whitespace separates from what is around them, such as a message, a paragraph or a row.

Steps, all in `layout_tree.py`:

1. Label connected regions of near-equal colour.
2. Mark **rules**: long, thin, straight regions (borders, dividers, hairlines).
3. Regions that are large and fill most of their bounding box are surfaces. A surface grows over the rule that borders it.
4. Everything else is ink. Inside each surface, split the ink along its empty bands, widest bands first, so paragraphs come out before lines. Drawn rules win over whitespace, and rows win a near tie with columns.

The candidates at a point are the boxes containing it, which is what `CandidatePool` already takes.

## Results

| Fixtures | Cases | Shipping source | Prototype |
|---|---|---|---|
| Drawn fixtures (`Tests/.../Fixtures`), sides within 4 px | 15 | 15 | 15 |
| Rendered pages, light: chat, cards, settings, article | 20 | 9 | 20 |
| The same four pages, dark | 20 | 8 | 20 |
| Photographs (`gallery`) | 10 | 5 | 10 |
| Text over pictures (`hero`) | 7 | 4 | 3 |
| Translucent panels over a wallpaper (`materials`) | 8 | 6 | 7 |

Rendered pages count as found at an IoU of 0.8 or more.

`baseline.py` is a line-for-line port of the shipping source; finding all 15 drawn cases, as the Swift tests do, is the check that the port is faithful.

The rendered pages (`pages/`) are drawn by Chromium with real text, shadows and rounded corners, and their expected boxes come from the DOM. `render_pages.js` writes them to `rendered/`. The pictures in them are synthetic (`make_pictures.py`), with grain, gradients, JPEG artefacts and flat straight-sided patches.

`overview.png` shows every box the prototype finds on the four light pages, `overview-hard.png` on the photograph, text-over-picture, translucent and dark pages (red: surface, blue: group).

### Where the prototype fails

These pages were added as tests before any fix, so the failures below are open.

- **Boxes inside photographs.** Every photograph is found as a whole, but on 5 of 8 pointer positions the prototype also offers boxes inside it: bands of sky, a window, blobs of light. The shipping source does the same on 4 of 8.
- **Text over pictures.** A heading, a caption and a pill label lying on a picture are not found, and a full-width banner picture is lost because the page below it is not a separate region. Buttons with their own fill or outline are found.
- **A window made of a translucent sidebar and an opaque pane** is found as its two halves, not as one window. The wallpaper around it also yields stray boxes.

Dark pages needed no change.

## What these numbers do not show

- **The four light pages were written alongside the prototype and it was tuned on them.** The dark, photograph, text-over-picture and translucent pages were not tuned on, but they are still pages written for this purpose. Real screenshots are still needed.
- The translucent panels are CSS backdrop blur over a synthetic wallpaper. That is a stand-in for macOS materials, not the real thing.
- Speed is unmeasured. Python takes about 0.15 s per 1600x1000 frame; every step is a linear scan, so the Swift port should fit the existing 50 ms budget, but that is an expectation.

## Known weak spots

- A card that differs from the page only by a soft shadow has no region boundary on the sides where the shadow fades out. It is still found as a group when whitespace surrounds it.
- Monospaced text splits into words, because the gap between words is as wide as the column threshold.
- Rows between hairlines also produce a thin extra box at each hairline.
- A layout with a label column and a value column and no rules is cut into columns first; the rows are reported as extra boxes, not as parents of their cells.
- Vertical rules between columns cut, but do not produce full-height cells the way hairlines between rows do.
