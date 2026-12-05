"""Runs the shipping visual source and the prototype over fixture folders.

    python3 evaluate.py                      # the drawn fixtures and prototype/rendered
    python3 evaluate.py --overlays out/      # also draw what the prototype finds

A fixture is an image and a JSON file as described in
Tests/ScreenshotterCoreTests/Fixtures/README.md. A manifest may set `"match"`:

- `"sides"` (default): every side within 4 source pixels, as FixtureTests does;
- `"iou"`: intersection over union of at least 0.8. Used for the rendered
  pages, whose expected boxes come from the DOM and include the line spacing
  around text, which no pixel method can see.

A case may set `"solid": true` for something that should be one piece, such
as a photograph. The boxes offered inside it are then counted as well.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import time

import baseline
import layout_tree

ROOT = pathlib.Path(__file__).resolve().parent
DEFAULT_FOLDERS = [ROOT.parent / "Tests/ScreenshotterCoreTests/Fixtures", ROOT / "rendered"]
SIDE_TOLERANCE = 4
MIN_IOU = 0.8


def iou(a, b) -> float:
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    overlap = max(0, min(ax + aw, bx + bw) - max(ax, bx)) * max(0, min(ay + ah, by + bh) - max(ay, by))
    union = aw * ah + bw * bh - overlap
    return overlap / union if union else 0.0


def inside(found, want) -> int:
    """How many boxes lie within `want` and are clearly smaller than it."""
    wx, wy, ww, wh = want
    slack = 6
    return sum(
        1 for x, y, w, h in found
        if x >= wx - slack and y >= wy - slack and x + w <= wx + ww + slack and y + h <= wy + wh + slack
        and w * h < 0.8 * ww * wh
    )


def best(found, want, match: str):
    """(hit, closest box, its IoU) among `found`."""
    if not found:
        return False, None, 0.0
    closest = max(found, key=lambda box: iou(box, want))
    score = iou(closest, want)
    if match == "iou":
        return score >= MIN_IOU, closest, score
    hit = any(
        abs(x - want[0]) <= SIDE_TOLERANCE and abs(y - want[1]) <= SIDE_TOLERANCE
        and abs(x + w - want[0] - want[2]) <= SIDE_TOLERANCE and abs(y + h - want[1] - want[3]) <= SIDE_TOLERANCE
        for x, y, w, h in found
    )
    return hit, closest, score


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("folders", nargs="*", type=pathlib.Path)
    parser.add_argument("--overlays", type=pathlib.Path, help="folder to write overlay images into")
    args = parser.parse_args()
    if args.overlays:
        args.overlays.mkdir(parents=True, exist_ok=True)

    totals = {}
    for folder in args.folders or DEFAULT_FOLDERS:
        manifests = sorted(folder.glob("*.json"))
        if not manifests:
            continue
        print(f"\n{folder.relative_to(ROOT.parent) if folder.is_relative_to(ROOT.parent) else folder}")
        old_hits = new_hits = cases = 0
        old_clean = new_clean = solid_cases = 0
        for manifest_path in manifests:
            manifest = json.loads(manifest_path.read_text())
            image = str(folder / manifest["image"])
            scale = manifest.get("scale", 2)
            match = manifest.get("match", "sides")

            edges = baseline.edge_map(image, scale)
            started = time.perf_counter()
            layout = layout_tree.analyse(image, scale)
            elapsed = time.perf_counter() - started
            print(f"  {manifest['image']}  ({len(layout.boxes)} boxes in the frame, {elapsed:.2f} s in Python, match by {match})")
            if args.overlays:
                layout_tree.draw_overlay(image, layout, str(args.overlays / f"{manifest_path.stem}.all.png"))

            for index, case in enumerate(manifest["cases"]):
                x, y = case["cursor"]
                want = tuple(case["expect"])
                old = baseline.candidates(edges, x, y)
                new = [box.scaled(layout.downscale) for box in layout.candidates(x, y)]
                old_hit, _, old_iou = best(old, want, match)
                new_hit, new_box, new_iou = best(new, want, match)
                cases += 1
                old_hits += old_hit
                new_hits += new_hit
                line = (
                    f"    {case['name']:44s} old {'ok  ' if old_hit else 'MISS'} {old_iou:.2f} ({len(old):2d} boxes)"
                    f"   new {'ok  ' if new_hit else 'MISS'} {new_iou:.2f} ({len(new):2d} boxes)"
                )
                if case.get("solid"):
                    # Boxes offered inside something that should be one piece.
                    old_inside, new_inside = inside(old, want), inside(new, want)
                    solid_cases += 1
                    old_clean += old_inside == 0
                    new_clean += new_inside == 0
                    line += f"   inside it: old {old_inside}, new {new_inside}"
                if not new_hit:
                    line += f"   wanted {list(want)}, closest {list(new_box) if new_box else None}"
                print(line)
                if args.overlays:
                    layout_tree.draw_overlay(image, layout, str(args.overlays / f"{manifest_path.stem}.{index}.png"), (x, y))
        print(f"  found: old {old_hits}/{cases}, new {new_hits}/{cases}")
        if solid_cases:
            print(f"  nothing offered inside a picture: old {old_clean}/{solid_cases}, new {new_clean}/{solid_cases}")
        totals[str(folder)] = (old_hits, new_hits, cases)


if __name__ == "__main__":
    main()
