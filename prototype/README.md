# Visual source prototype

A Python prototype of a replacement for the visual source (`EdgeMap` + `OutwardWalk`). It is not wired into the app. It exists to test the approach on images before porting it to Swift.

```bash
python3 prototype/evaluate.py                    # both algorithms on every fixture
python3 prototype/evaluate.py --overlays out/    # also draw what the prototype finds
python3 prototype/layout_tree.py frame.png --scale 2 --point 900,520 --out overlay.png
node prototype/render_pages.js                   # regenerate prototype/rendered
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

| Fixtures | Shipping source | Prototype |
|---|---|---|
| Drawn fixtures (`Tests/.../Fixtures`), sides within 4 px | 15 / 15 | 15 / 15 |
| Rendered pages (`prototype/rendered`), IoU of 0.8 or more | 9 / 20 | 20 / 20 |

`baseline.py` is a line-for-line port of the shipping source; finding all 15 drawn cases, as the Swift tests do, is the check that the port is faithful.

The rendered pages are four small HTML pages (`pages/`) drawn by Chromium with real text, shadows and rounded corners: a borderless chat, shadowed cards, a settings list and an article. Their expected boxes come from the DOM. The cases the shipping source misses are the ones with no line around them: a chat message, a paragraph, a heading with its byline, a list row, a button on a card.

`overview.png` shows every box the prototype finds on the four pages (red: surface, blue: group).

## What these numbers do not show

- **The rendered pages were written alongside the prototype and it was tuned on them.** 20 / 20 is a development score, not a measure of how it does on unseen screens. Real screenshots are still needed.
- No photographs, no text over pictures or gradients, no translucent macOS materials and no dark rendered page have been tried.
- Speed is unmeasured. Python takes about 0.15 s per 1600x1000 frame; every step is a linear scan, so the Swift port should fit the existing 50 ms budget, but that is an expectation.

## Known weak spots

- A card that differs from the page only by a soft shadow has no region boundary on the sides where the shadow fades out. It is still found as a group when whitespace surrounds it.
- Monospaced text splits into words, because the gap between words is as wide as the column threshold.
- Rows between hairlines also produce a thin extra box at each hairline.
- A layout with a label column and a value column and no rules is cut into columns first; the rows are reported as extra boxes, not as parents of their cells.
- Flat areas inside a photograph can come out as surfaces.
- Vertical rules between columns cut, but do not produce full-height cells the way hairlines between rows do.
