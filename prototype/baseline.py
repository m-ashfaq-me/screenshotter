"""Python port of the shipping visual source, for comparison only.

`EdgeMap.swift` and `OutwardWalk.swift` line for line, with the same default
options. The port is checked by `evaluate.py`: it must find every case in the
drawn fixtures, as the Swift tests do.
"""

from __future__ import annotations

from dataclasses import dataclass

import numpy as np
from PIL import Image


@dataclass
class Options:
    threshold: float = 6
    min_run: int = 8
    max_gap: int = 2
    max_edges_per_direction: int = 24
    max_edge_thickness: int = 6
    corner_fraction: float = 0.3
    min_corner_slack: int = 3
    max_corner_slack: int = 20
    min_box_side: int = 12
    crossing_margin: int = 8
    max_boxes: int = 64


@dataclass
class EdgeMap:
    width: int
    height: int
    downscale: int
    horizontal: np.ndarray  # 1 where brightness changes going down
    vertical: np.ndarray    # 1 where brightness changes going across


def edge_map(path: str, scale: int, options: Options = Options()) -> EdgeMap:
    rgb = np.asarray(Image.open(path).convert("RGB")).astype(np.int32)
    gray = ((54 * rgb[..., 0] + 183 * rgb[..., 1] + 19 * rgb[..., 2]) >> 8).astype(np.float32)
    factor = 2 if scale >= 2 else 1
    if factor == 2:
        h, w = gray.shape[0] // 2, gray.shape[1] // 2
        gray = gray[:h * 2, :w * 2].reshape(h, 2, w, 2).mean(axis=(1, 3))
    h, w = gray.shape
    horizontal = np.zeros((h, w), dtype=np.uint8)
    vertical = np.zeros((h, w), dtype=np.uint8)
    horizontal[1:-1] = np.abs(gray[2:] - gray[:-2]) >= options.threshold
    vertical[:, 1:-1] = np.abs(gray[:, 2:] - gray[:, :-2]) >= options.threshold
    return EdgeMap(w, h, factor, horizontal, vertical)


Edge = tuple[int, int, int]  # position, low, high


def scan(lines: np.ndarray, start: int, cursor: int, step: int, o: Options) -> list[Edge]:
    """`lines[line, along]`: rows of the horizontal map, or columns of the vertical one."""
    line_count, line_length = lines.shape
    result: list[Edge] = []
    group_open = False
    group_first = group_last = group_low = group_high = 0
    missed = 0

    def close_group() -> None:
        nonlocal group_open
        if not group_open:
            return
        group_open = False
        if abs(group_last - group_first) + 1 > o.max_edge_thickness:
            return
        result.append((group_last + 1 if step < 0 else group_last, group_low, group_high))

    line = start
    while 0 <= line < line_count and len(result) < o.max_edges_per_direction:
        base = lines[line]
        seed = -1
        if base[cursor]:
            seed = cursor
        else:
            for offset in range(1, o.max_gap + 1):
                if cursor - offset >= 0 and base[cursor - offset]:
                    seed = cursor - offset
                    break
                if cursor + offset < line_length and base[cursor + offset]:
                    seed = cursor + offset
                    break

        hit = False
        if seed >= 0:
            low = high = seed
            gap = 0
            i = seed - 1
            while i >= 0:
                if base[i]:
                    low, gap = i, 0
                else:
                    gap += 1
                    if gap > o.max_gap:
                        break
                i -= 1
            gap = 0
            i = seed + 1
            while i < line_length:
                if base[i]:
                    high, gap = i, 0
                else:
                    gap += 1
                    if gap > o.max_gap:
                        break
                i += 1
            if high - low + 1 >= o.min_run:
                hit = True
                if group_open:
                    group_last = line
                    group_low = min(group_low, low)
                    group_high = max(group_high, high + 1)
                else:
                    group_open = True
                    group_first = group_last = line
                    group_low, group_high = low, high + 1

        if hit:
            missed = 0
        elif group_open:
            missed += 1
            if missed > 1:
                close_group()
        line += step
    close_group()
    return result


def find_edges(m: EdgeMap, x: int, y: int, o: Options):
    w, h = m.width, m.height
    columns = np.ascontiguousarray(m.vertical.T)
    ups = scan(m.horizontal, y, x, -1, o)
    downs = scan(m.horizontal, y + 1, x, 1, o)
    leftward = scan(columns, x, y, -1, o)
    rightward = scan(columns, x + 1, y, 1, o)

    tops = [e for e in ups if e[0] <= y]
    if not any(e[0] == 0 for e in tops):
        tops.append((0, 0, w))
    bottoms = list(downs)
    if not any(e[0] == h for e in bottoms):
        bottoms.append((h, 0, w))
    lefts = [e for e in leftward if e[0] <= x]
    if not any(e[0] == 0 for e in lefts):
        lefts.append((0, 0, h))
    rights = list(rightward)
    if not any(e[0] == w for e in rights):
        rights.append((w, 0, h))
    return tops, bottoms, lefts, rights


def form_boxes(tops, bottoms, lefts, rights, o: Options) -> list[tuple[int, int, int, int]]:
    loose = o.max_corner_slack

    def covers(edge: Edge, start: int, end: int, slack: int) -> bool:
        return edge[1] <= start + slack and edge[2] >= end - slack

    def ends_at(edge: Edge, start: int, end: int, slack: int) -> bool:
        return covers(edge, start, end, slack) and edge[1] >= start - slack and edge[2] <= end + slack

    proposals: set[tuple[int, int, int, int, bool, bool]] = set()  # top, bottom, left, right, maximalAcross, maximalDown

    for li, left in enumerate(lefts):
        for ri, right in enumerate(rights):
            l, r = left[0], right[0]
            if r - l < o.min_box_side:
                continue
            reach_up = max(left[1], right[1]) - loose
            reach_down = min(left[2], right[2]) + loose
            fitting_tops = [ti for ti, top in enumerate(tops) if top[0] >= reach_up and covers(top, l, r, loose)]
            if not fitting_tops:
                continue
            fitting_bottoms = [bi for bi, bottom in enumerate(bottoms) if bottom[0] <= reach_down and covers(bottom, l, r, loose)]
            if not fitting_bottoms:
                continue
            proposals.add((fitting_tops[0], fitting_bottoms[0], li, ri, False, False))
            proposals.add((fitting_tops[-1], fitting_bottoms[-1], li, ri, True, False))

    for ti, top in enumerate(tops):
        for bi, bottom in enumerate(bottoms):
            t, b = top[0], bottom[0]
            if b - t < o.min_box_side:
                continue
            reach_left = max(top[1], bottom[1]) - loose
            reach_right = min(top[2], bottom[2]) + loose
            fitting_lefts = [li for li, left in enumerate(lefts) if left[0] >= reach_left and covers(left, t, b, loose)]
            if not fitting_lefts:
                continue
            fitting_rights = [ri for ri, right in enumerate(rights) if right[0] <= reach_right and covers(right, t, b, loose)]
            if not fitting_rights:
                continue
            proposals.add((ti, bi, fitting_lefts[0], fitting_rights[0], False, False))
            proposals.add((ti, bi, fitting_lefts[-1], fitting_rights[-1], False, True))

    kept: set[tuple[int, int, int, int]] = set()
    for ti, bi, li, ri, maximal_across, maximal_down in proposals:
        top, bottom, left, right = tops[ti], bottoms[bi], lefts[li], rights[ri]
        t, b, l, r = top[0], bottom[0], left[0], right[0]
        width, height = r - l, b - t
        if width < o.min_box_side or height < o.min_box_side:
            continue
        slack = min(o.max_corner_slack, max(o.min_corner_slack, int(o.corner_fraction * min(width, height))))
        if not (covers(top, l, r, slack) and covers(bottom, l, r, slack) and covers(left, t, b, slack) and covers(right, t, b, slack)):
            continue
        margin = o.crossing_margin
        crossed_side_to_side = any(t + margin <= e[0] <= b - margin and covers(e, l, r, slack) for e in tops + bottoms)
        crossed_top_to_bottom = any(l + margin <= e[0] <= r - margin and covers(e, t, b, slack) for e in lefts + rights)
        sides_end = ends_at(left, t, b, slack) and ends_at(right, t, b, slack)
        caps_end = ends_at(top, l, r, slack) and ends_at(bottom, l, r, slack)
        sibling_run = (crossed_side_to_side and not sides_end) or (crossed_top_to_bottom and not caps_end)
        maximal = (maximal_across and not crossed_top_to_bottom) or (maximal_down and not crossed_side_to_side)
        if sibling_run and not maximal:
            continue
        kept.add((l, t, r, b))

    ordered = sorted(kept, key=lambda k: ((k[2] - k[0]) * (k[3] - k[1]), k[1], k[0]))
    return ordered[:o.max_boxes]


def candidates(m: EdgeMap, x: int, y: int, options: Options = Options()) -> list[tuple[int, int, int, int]]:
    """Boxes enclosing a source-pixel point as x, y, width, height in source pixels."""
    mx, my = x // m.downscale, y // m.downscale
    if not (0 <= mx < m.width and 0 <= my < m.height):
        return []
    f = m.downscale
    return [(l * f, t * f, (r - l) * f, (b - t) * f) for l, t, r, b in form_boxes(*find_edges(m, mx, my, options), options)]
