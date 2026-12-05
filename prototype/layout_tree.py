"""Prototype of a region-and-whitespace visual source.

The frame is turned into a set of nested boxes once, instead of walking
outward from the cursor on every mouse move. Two kinds of box come out:

- **surface**: a connected area of one colour that is roughly rectangular
  (a panel, a card, a button fill, the inside of an outlined box);
- **group**: ink (text, icons, images) on one surface that whitespace
  separates from the ink around it (a paragraph, a message, a line).

Only numpy and Pillow are used, and every step is a scan over rows and
columns, so the port to Swift needs no dependency.

    python3 layout_tree.py frame.png --scale 2 --point 900,520 --out overlay.png
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass, field

import numpy as np
from PIL import Image, ImageDraw


@dataclass
class Params:
    # Neighbouring pixels whose channels all differ by at most this (0...255)
    # belong to the same region. Small, so a gradient stays one region and two
    # flat fills that differ by 5 or more stay apart.
    tolerance: float = 2.0
    # A straight run of one region at least this long (map pixels) and at most
    # `rule_thickness` thick is a rule: a border, a divider, a hairline.
    rule_length: int = 20
    rule_thickness: int = 3
    # A region made mostly of such runs is a rule as a whole (a rounded
    # border, a grid of dividers).
    rule_fraction: float = 0.6
    # Smallest region that can be a surface (map pixels).
    surface_min_short: int = 10
    surface_min_long: int = 24
    # How much of its bounding box a surface must fill once its holes are
    # filled in, so that the text and images lying on it do not count against
    # it. 0.75 lets a pill pass.
    surface_cover: float = 0.75
    # A rule this close to a surface's side is its border.
    snap: int = 3
    # Narrowest empty band that separates two groups: rows, then columns.
    # The column value is wider than the space between two words.
    gutter_rows: int = 2
    gutter_columns: int = 6
    # On a block lower than `single_line`, a column band must be at least
    # `word_gap` times the block's height.
    single_line: int = 24
    word_gap: float = 0.6
    # Rows reported beside a column cut must be at least this far apart,
    # which is more than the gap between two lines of a paragraph.
    loose_row_gap: int = 6
    # A vertical rule this close to a block's side can be its bar.
    bar_distance: int = 24
    # At each level only the bands at least this wide, relative to the widest,
    # are cut. Narrower ones are cut one level down. This is what makes
    # paragraphs the children of a column and lines the children of a
    # paragraph.
    level_ratio: float = 0.75
    # Blocks smaller than this are not cut further or reported.
    min_block: int = 8


@dataclass(frozen=True)
class Box:
    """A rectangle in map pixels; x1 and y1 are exclusive."""

    x0: int
    y0: int
    x1: int
    y1: int
    kind: str = "group"

    @property
    def area(self) -> int:
        return (self.x1 - self.x0) * (self.y1 - self.y0)

    def contains(self, x: int, y: int) -> bool:
        return self.x0 <= x < self.x1 and self.y0 <= y < self.y1

    def scaled(self, factor: int) -> tuple[int, int, int, int]:
        """x, y, width, height in source pixels."""
        return (self.x0 * factor, self.y0 * factor, (self.x1 - self.x0) * factor, (self.y1 - self.y0) * factor)


@dataclass
class Layout:
    width: int
    height: int
    downscale: int
    boxes: list[Box] = field(default_factory=list)

    def candidates(self, x: int, y: int) -> list[Box]:
        """Boxes enclosing a source-pixel point, smallest first."""
        mx, my = x // self.downscale, y // self.downscale
        return sorted((b for b in self.boxes if b.contains(mx, my)), key=lambda b: b.area)


# MARK: - Regions

def load_map(path: str, scale: int) -> tuple[np.ndarray, int]:
    """The image as floats, one map pixel per point (2x2 box average on Retina)."""
    image = np.asarray(Image.open(path).convert("RGB")).astype(np.float32)
    if scale < 2:
        return image, 1
    h, w = image.shape[0] // 2 * 2, image.shape[1] // 2 * 2
    return image[:h, :w].reshape(h // 2, 2, w // 2, 2, 3).mean(axis=(1, 3)), 2


def label_regions(image: np.ndarray, tolerance: float) -> np.ndarray:
    """Connected regions of near-equal colour (4-connected), as an int map.

    Row runs are joined to the runs above them with union-find, which is the
    form the Swift port will take.
    """
    h, w, _ = image.shape
    starts = np.ones((h, w), dtype=bool)
    starts[:, 1:] = np.abs(image[:, 1:] - image[:, :-1]).max(axis=-1) > tolerance
    run = np.cumsum(starts.ravel()).reshape(h, w) - 1
    count = int(run.max()) + 1

    joined = np.abs(image[1:] - image[:-1]).max(axis=-1) <= tolerance
    pairs = np.unique(run[1:][joined].astype(np.int64) * count + run[:-1][joined])
    parent = list(range(count))

    def find(i: int) -> int:
        root = i
        while parent[root] != root:
            root = parent[root]
        while parent[i] != root:
            parent[i], i = root, parent[i]
        return root

    for pair in pairs.tolist():
        a, b = find(pair // count), find(pair % count)
        if a != b:
            parent[max(a, b)] = min(a, b)
    roots = np.fromiter((find(i) for i in range(count)), dtype=np.int64, count=count)
    _, compact = np.unique(roots, return_inverse=True)
    return compact[run]


def run_lengths(labels: np.ndarray) -> np.ndarray:
    """For every pixel, the length of the horizontal run of its region."""
    h, w = labels.shape
    starts = np.ones((h, w), dtype=bool)
    starts[:, 1:] = labels[:, 1:] != labels[:, :-1]
    run = np.cumsum(starts.ravel()) - 1
    return np.bincount(run)[run].reshape(h, w)


def bounding_boxes(labels: np.ndarray, count: int) -> np.ndarray:
    """x0, y0, x1, y1 (exclusive) of every region."""
    h, w = labels.shape
    order = np.argsort(labels.ravel(), kind="stable")
    first = np.searchsorted(labels.ravel()[order], np.arange(count))
    ys, xs = np.divmod(order, w)
    return np.stack([
        np.minimum.reduceat(xs, first), np.minimum.reduceat(ys, first),
        np.maximum.reduceat(xs, first) + 1, np.maximum.reduceat(ys, first) + 1,
    ], axis=1)


def hull(mask: np.ndarray) -> np.ndarray:
    """The region with its holes filled: every pixel that lies between the
    region's first and last pixel both in its row and in its column. Text on
    a card is inside the card's hull; the corners cut off a rounded card are
    not."""
    def between(m: np.ndarray) -> np.ndarray:
        present = m.any(axis=1)
        first = m.argmax(axis=1)
        last = m.shape[1] - 1 - m[:, ::-1].argmax(axis=1)
        index = np.arange(m.shape[1])
        return present[:, None] & (index >= first[:, None]) & (index <= last[:, None])
    return between(mask) & between(mask.T).T


# MARK: - Whitespace cuts

def empty_bands(filled: np.ndarray) -> list[tuple[int, int]]:
    """Runs of False strictly inside a 1-D profile, as (start, end)."""
    bands = []
    start = None
    for i, value in enumerate(filled.tolist()):
        if not value and start is None:
            start = i
        elif value and start is not None:
            if start > 0:
                bands.append((start, i))
            start = None
    return bands


Rect = tuple[int, int, int, int]
Band = tuple[int, bool, int, int]  # width, holds a rule, start, end


def cut(ink: np.ndarray, rule: np.ndarray, box: Rect, cell: Rect, bars: tuple[int, int], p: Params, out: list[Rect]) -> None:
    """Reports the block of ink in `box` and the blocks whitespace splits it into.

    `cell` is the room the block has: `box` grown into the empty bands around
    it. `bars` is the range of columns in which a vertical rule beside the
    block belongs to it (the bar of a quotation).
    """
    x0, y0, x1, y1 = box
    sub = ink[y0:y1, x0:x1]
    rows, columns = sub.any(axis=1), sub.any(axis=0)
    if not rows.any():
        return
    ys, xs = np.flatnonzero(rows), np.flatnonzero(columns)
    x0, x1, y0, y1 = x0 + int(xs[0]), x0 + int(xs[-1]) + 1, y0 + int(ys[0]), y0 + int(ys[-1]) + 1
    if x1 - x0 < p.min_block or y1 - y0 < p.min_block:
        return
    cx0, cy0, cx1, cy1 = cell

    # A vertical rule that runs beside most of the block and ends within the
    # block's room is part of it.
    beside = rule[cy0:cy1, :]
    reach = beside[y0 - cy0:y1 - cy0].mean(axis=0) >= 0.6
    ends = ~(beside[0] & beside[-1]) if (cy0 < y0 or cy1 > y1) else np.ones(beside.shape[1], dtype=bool)
    owned = reach & ends
    left = [c for c in range(max(bars[0], x0 - p.bar_distance), x0) if owned[c]]
    right = [c for c in range(x1, min(bars[1], x1 + p.bar_distance)) if owned[c]]
    out.append((left[0] if left else x0, y0, right[-1] + 1 if right else x1, y1))

    sub = ink[y0:y1, x0:x1]
    lines = rule[y0:y1, x0:x1]

    def bands(profile: np.ndarray, ruled_profile: np.ndarray, narrowest: float) -> list[Band]:
        found = []
        for a, b in empty_bands(profile):
            ruled = bool(ruled_profile[a:b].any())
            if b - a >= narrowest or ruled:
                found.append((b - a, ruled, a, b))
        return found

    # On a single line of text the space between two words must not count as
    # a column gap, so there the band has to be wide relative to the line.
    height = y1 - y0
    narrowest_column = p.gutter_columns if height >= p.single_line else max(p.gutter_columns, p.word_gap * height)
    # A band is ruled when a rule runs along most of it.
    ruled_rows = lines.mean(axis=1) >= 0.6
    across = bands(sub.any(axis=1), ruled_rows, p.gutter_rows)
    down = bands(sub.any(axis=0), lines.mean(axis=0) >= 0.6, narrowest_column)
    if not across and not down:
        return

    def pieces(start: int, end: int, room: tuple[int, int], chosen: list[Band]) -> list[tuple[int, int, int, int]]:
        """Each piece between the chosen bands as (start, end, room start, room end)."""
        edges = [start] + [start + v for _, _, a, b in chosen for v in (a, b)] + [end]
        result = []
        for i in range(0, len(edges), 2):
            before = edges[i - 1] if i > 0 else room[0]
            after = edges[i + 2] if i + 2 < len(edges) else room[1]
            result.append((edges[i], edges[i + 1], before, after))
        return result

    def widest(found: list[Band]) -> int:
        return max((width for width, _, _, _ in found), default=0)

    def level(found: list[Band]) -> list[Band]:
        return [band for band in found if band[0] >= p.level_ratio * widest(found)]

    # Which way to cut first:
    # 1. along drawn rules, if there are any (rows before columns);
    # 2. otherwise along the wider bands, rows winning a near tie, because
    #    rows are the unit in lists, tables and conversations.
    ruled_across = [band for band in across if band[1]]
    ruled_down = [band for band in down if band[1]]
    if ruled_across:
        # Between two rules the row is everything from one rule to the next,
        # padding included, as wide as the rules or the ink, whichever is wider.
        ruled = np.flatnonzero(lines[ruled_rows].any(axis=0))
        rx0, rx1 = min(x0, x0 + int(ruled[0])), max(x1, x0 + int(ruled[-1]) + 1)
        tops = [cy0] + [y0 + a + int(np.flatnonzero(ruled_rows[a:b])[-1]) + 1 for _, _, a, b in ruled_across]
        bottoms = [y0 + a + int(np.flatnonzero(ruled_rows[a:b])[0]) for _, _, a, b in ruled_across] + [cy1]
        for top, bottom in zip(tops, bottoms):
            if bottom - top >= p.min_block and ink[top:bottom, x0:x1].any():
                out.append((rx0, top, rx1, bottom))
        for a, b, before, after in pieces(y0, y1, (cy0, cy1), ruled_across):
            cut(ink, rule, (x0, a, x1, b), (cx0, before, cx1, after), bars, p, out)
    elif ruled_down:
        for a, b, before, after in pieces(x0, x1, (cx0, cx1), ruled_down):
            cut(ink, rule, (a, y0, b, y1), (before, cy0, after, cy1), (a, b), p, out)
    elif across and widest(across) >= p.level_ratio * widest(down):
        for a, b, before, after in pieces(y0, y1, (cy0, cy1), level(across)):
            cut(ink, rule, (x0, a, x1, b), (cx0, before, cx1, after), bars, p, out)
    else:
        # Label on the left, value on the right, nothing drawn between rows:
        # the columns are further apart than the rows, yet the rows are what
        # people see. Report the rows as well, without cutting them further
        # (their cells come from the columns).
        loose = [band for band in level(across) if band[0] >= p.loose_row_gap]
        for a, b, _, _ in pieces(y0, y1, (cy0, cy1), loose) if loose else []:
            filled = np.flatnonzero(ink[a:b, x0:x1].any(axis=0))
            if len(filled) and b - a >= p.min_block:
                out.append((x0 + int(filled[0]), a, x0 + int(filled[-1]) + 1, b))
        for a, b, before, after in pieces(x0, x1, (cx0, cx1), level(down)):
            cut(ink, rule, (a, y0, b, y1), (before, cy0, after, cy1), (a, b), p, out)


# MARK: - Layout

def analyse(path: str, scale: int = 2, params: Params | None = None) -> Layout:
    p = params or Params()
    image, factor = load_map(path, scale)
    h, w, _ = image.shape
    labels = label_regions(image, p.tolerance)
    count = int(labels.max()) + 1
    area = np.bincount(labels.ravel(), minlength=count)
    bbox = bounding_boxes(labels, count)

    # Rules: long thin straight runs, and regions made mostly of them.
    across = run_lengths(labels)
    down = run_lengths(labels.T).T
    thin = ((across >= p.rule_length) & (down <= p.rule_thickness)) | ((down >= p.rule_length) & (across <= p.rule_thickness))
    rule_region = np.bincount(labels.ravel(), weights=thin.ravel(), minlength=count) / area >= p.rule_fraction

    # Surfaces: regions large and rectangular enough to be a container.
    widths, heights = bbox[:, 2] - bbox[:, 0], bbox[:, 3] - bbox[:, 1]
    plausible = (
        ~rule_region
        & (np.minimum(widths, heights) >= p.surface_min_short)
        & (np.maximum(widths, heights) >= p.surface_min_long)
    )
    surfaces: list[tuple[int, int, int, int]] = []
    hulls: dict[tuple[int, int, int, int], np.ndarray] = {}
    is_surface = np.zeros(count, dtype=bool)
    for region in np.flatnonzero(plausible).tolist():
        x0, y0, x1, y1 = bbox[region].tolist()
        filled = hull(labels[y0:y1, x0:x1] == region)
        if filled.mean() >= p.surface_cover:
            is_surface[region] = True
            surfaces.append((x0, y0, x1, y1))
            hulls[(x0, y0, x1, y1)] = filled

    # A thin run of a surface is the surface showing between two letters or
    # two lines, not a rule.
    rule = rule_region[labels] | (thin & ~is_surface[labels])

    # Ink: whatever is neither a surface nor a rule.
    ink = ~is_surface[labels] & ~rule

    # Each surface's children are the surfaces inside it; the frame holds the rest.
    surfaces.sort(key=lambda s: (s[2] - s[0]) * (s[3] - s[1]))
    frame = (0, 0, w, h)
    children: dict[tuple[int, int, int, int], list[tuple[int, int, int, int]]] = {frame: []}
    for index, s in enumerate(surfaces):
        if s == frame:
            continue
        children.setdefault(s, [])
        parent = next(
            (t for t in surfaces[index + 1:] if t != s and t[0] <= s[0] and t[1] <= s[1] and t[2] >= s[2] and t[3] >= s[3]),
            frame,
        )
        children.setdefault(parent, []).append(s)

    def snapped(s: tuple[int, int, int, int]) -> tuple[int, int, int, int]:
        """The surface grown over the rule that borders it, side by side."""
        x0, y0, x1, y1 = s
        nx0, ny0, nx1, ny1 = s
        for _ in range(p.snap):
            if ny0 > 0 and rule[ny0 - 1, x0:x1].mean() >= 0.7:
                ny0 -= 1
            if ny1 < h and rule[ny1, x0:x1].mean() >= 0.7:
                ny1 += 1
            if nx0 > 0 and rule[y0:y1, nx0 - 1].mean() >= 0.7:
                nx0 -= 1
            if nx1 < w and rule[y0:y1, nx1].mean() >= 0.7:
                nx1 += 1
        return nx0, ny0, nx1, ny1

    boxes: dict[tuple[int, int, int, int], str] = {}
    for s in surfaces:
        boxes[snapped(s)] = "surface"

    # Groups: inside each surface, its own ink plus its child surfaces as
    # solid blocks, split along the empty bands between them.
    for s, inside in children.items():
        x0, y0, x1, y1 = s
        local = ink[y0:y1, x0:x1].copy()
        if s in hulls:
            local &= hulls[s]
        for cx0, cy0, cx1, cy1 in inside:
            local[cy0 - y0:cy1 - y0, cx0 - x0:cx1 - x0] = True
        found: list[tuple[int, int, int, int]] = []
        whole = (0, 0, x1 - x0, y1 - y0)
        cut(local, rule[y0:y1, x0:x1], whole, whole, (0, x1 - x0), p, found)
        for gx0, gy0, gx1, gy1 in found:
            boxes.setdefault((gx0 + x0, gy0 + y0, gx1 + x0, gy1 + y0), "group")

    # A group that is a surface give or take its border is that surface.
    kept: list[Box] = []
    for rect, kind in sorted(boxes.items(), key=lambda item: (item[1] != "surface", item[0])):
        if any(max(abs(a - b) for a, b in zip(rect, (k.x0, k.y0, k.x1, k.y1))) <= p.snap for k in kept):
            continue
        kept.append(Box(*rect, kind=kind))
    kept.sort(key=lambda b: (b.area, b.y0, b.x0))
    return Layout(width=w, height=h, downscale=factor, boxes=kept)


# MARK: - Drawing

COLOURS = {"surface": (255, 59, 48), "group": (0, 122, 255)}


def draw_overlay(path: str, layout: Layout, out: str, point: tuple[int, int] | None = None) -> None:
    """Every box on the image, or only the ones enclosing `point`."""
    image = Image.open(path).convert("RGB")
    draw = ImageDraw.Draw(image)
    boxes = layout.candidates(*point) if point else layout.boxes
    for box in sorted(boxes, key=lambda b: -b.area):
        x, y, bw, bh = box.scaled(layout.downscale)
        draw.rectangle([x, y, x + bw - 1, y + bh - 1], outline=COLOURS[box.kind], width=2)
    if point:
        px, py = point
        draw.ellipse([px - 7, py - 7, px + 7, py + 7], fill=(255, 204, 0), outline=(0, 0, 0))
    image.save(out)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("image")
    parser.add_argument("--scale", type=int, default=2, help="2 for a Retina capture, 1 otherwise")
    parser.add_argument("--point", help="x,y in image pixels: list only the boxes enclosing it")
    parser.add_argument("--out", help="write the image with the boxes drawn on it")
    args = parser.parse_args()

    layout = analyse(args.image, args.scale)
    point = tuple(int(v) for v in args.point.split(",")) if args.point else None
    boxes = layout.candidates(*point) if point else layout.boxes
    for box in boxes:
        print(f"{box.kind:8s} {list(box.scaled(layout.downscale))}")
    if args.out:
        draw_overlay(args.image, layout, args.out, point)


if __name__ == "__main__":
    main()
