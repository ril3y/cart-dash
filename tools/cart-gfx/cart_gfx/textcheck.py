"""Heuristic text/logo detector (no OCR model, no downloads).

HEURISTIC, NOT OCR. Two detectors, either one flags the image:
  1. text lines: dense, wide edge blobs whose middle rows cross many vertical
     strokes at a letter-like rate (the shape of a printed word);
  2. glyph rows: five or more glyph-sized local-contrast blobs sharing a
     height, a baseline and an even spacing. It catches typical wordmarks, dealer signs,
plates and watermarks; it can miss single-glyph logos, very stylised script
and tiny text (< ~8 px tall), and can false-positive on regular repeating
patterns (seat stripes, grille slots, tyre tread). Treat a flag as "look at
this image", and a pass as "probably clean".
"""
from __future__ import annotations

from dataclasses import dataclass

import cv2
import numpy as np


@dataclass
class TextCheckParams:
    max_side: int = 1024          # analysis resolution
    min_char_h: int = 8
    max_char_h: int = 90
    min_aspect: float = 0.12      # w / h
    max_aspect: float = 1.3
    max_word_aspect: float = 15.0  # wider blobs are split into glyphs, up to this w/h
    min_fill: float = 0.15        # blob pixels / bbox area
    max_fill: float = 0.92
    min_contrast: float = 35.0    # |mean(blob) - mean(bbox ring)| in grey levels
    local_offset: int = 12        # adaptive-threshold offset (grey levels above local mean)
    height_ratio: float = 1.45    # neighbours' heights within this ratio
    max_gap_h: float = 1.1        # horizontal gap <= this * height
    baseline_tol: float = 0.22    # |bottom diff| <= tol * height
    min_chars: int = 5            # glyphs in a row to call it a word
    min_regularity: float = 0.8   # 0..1 score for spacing/height regularity
    line_min_grad: int = 30       # text-line detector: minimum edge strength
    line_min_fill: float = 0.45   # edge pixels / blob bbox after closing
    line_min_strokes: int = 6     # vertical strokes crossed by the middle rows
    line_rate: tuple[float, float] = (1.0, 5.0)  # strokes per text-height of width


def _to_gray(rgb: np.ndarray, max_side: int) -> tuple[np.ndarray, float]:
    gray = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY) if rgb.ndim == 3 else rgb
    h, w = gray.shape
    # Normalise to max_side both ways so small screenshots get readable glyph sizes.
    s = max_side / max(h, w)
    if abs(s - 1.0) > 0.05:
        interp = cv2.INTER_AREA if s < 1.0 else cv2.INTER_CUBIC
        gray = cv2.resize(gray, (round(w * s), round(h * s)), interpolation=interp)
    else:
        s = 1.0
    return gray, s


def _nms(boxes: list[tuple[int, int, int, int]], iou: float = 0.5) -> list[tuple[int, int, int, int]]:
    if not boxes:
        return []
    b = np.array(boxes, np.float64)
    x1, y1, x2, y2 = b[:, 0], b[:, 1], b[:, 0] + b[:, 2], b[:, 1] + b[:, 3]
    area = b[:, 2] * b[:, 3]
    order = area.argsort()[::-1]
    keep = []
    while order.size:
        i = order[0]
        keep.append(i)
        xx1, yy1 = np.maximum(x1[i], x1[order[1:]]), np.maximum(y1[i], y1[order[1:]])
        xx2, yy2 = np.minimum(x2[i], x2[order[1:]]), np.minimum(y2[i], y2[order[1:]])
        inter = np.clip(xx2 - xx1, 0, None) * np.clip(yy2 - yy1, 0, None)
        ov = inter / np.minimum(area[i], area[order[1:]])
        order = order[1:][ov < iou]
    return [tuple(int(v) for v in boxes[i]) for i in keep]


def _binarisations(gray: np.ndarray, p: TextCheckParams):
    """Light-on-dark and dark-on-light local-contrast binarisations at two block sizes.

    The small block keeps thin glyphs apart; the large one catches big letters.
    """
    for block in sorted({15, max(15, (p.max_char_h // 2) | 1)}):
        for img in (gray, 255 - gray):
            yield cv2.adaptiveThreshold(img, 255, cv2.ADAPTIVE_THRESH_MEAN_C, cv2.THRESH_BINARY, block,
                                        -p.local_offset)


def _contrasty(g32: np.ndarray, m: np.ndarray, x: int, y: int, w: int, h: int, p: TextCheckParams) -> bool:
    H, W = g32.shape
    inside = g32[y:y + h, x:x + w][m].mean()
    pad = max(2, h // 4)
    X0, Y0, X1, Y1 = max(0, x - pad), max(0, y - pad), min(W, x + w + pad), min(H, y + h + pad)
    ring = g32[Y0:Y1, X0:X1]
    ring_mask = np.ones(ring.shape, bool)
    ring_mask[y - Y0:y - Y0 + h, x - X0:x - X0 + w] = False
    if not ring_mask.any():
        return False
    return abs(inside - ring[ring_mask].mean()) >= p.min_contrast


def _split_word(m: np.ndarray, x: int, y: int, p: TextCheckParams) -> list[tuple[int, int, int, int]]:
    h = m.shape[0]
    cols = m.sum(axis=0)
    cut = cols <= max(1, int(0.12 * h))
    pieces, start = [], None
    for i, c in enumerate(list(cut) + [True]):
        if not c and start is None:
            start = i
        elif c and start is not None:
            pieces.append((start, i))
            start = None
    out = []
    for a, b in pieces:
        sub = m[:, a:b]
        rows = np.where(sub.any(axis=1))[0]
        if rows.size == 0:
            continue
        ph = int(rows[-1] - rows[0] + 1)
        pw = b - a
        if ph < p.min_char_h or not (p.min_aspect <= pw / ph <= p.max_aspect):
            continue
        fill = sub[rows[0]:rows[-1] + 1].sum() / float(pw * ph)
        if p.min_fill <= fill <= p.max_fill:
            out.append((x + a, y + int(rows[0]), pw, ph))
    return out


def glyph_candidates(gray: np.ndarray, p: TextCheckParams) -> list[tuple[int, int, int, int]]:
    """Connected components of local-contrast binarisations that look like glyphs.

    (OpenCV's MSER returns almost nothing on clean synthetic text in OpenCV 5,
    so we use adaptive thresholding + connected components instead.)
    """
    cands = []
    H, W = gray.shape
    g32 = gray.astype(np.float32)
    for binimg in _binarisations(gray, p):
        n, labels, stats, _ = cv2.connectedComponentsWithStats(binimg, connectivity=8)
        for k in range(1, n):
            x, y, w, h, area = (int(v) for v in stats[k])
            if not (p.min_char_h <= h <= p.max_char_h):
                continue
            m = labels[y:y + h, x:x + w] == k
            if not _contrasty(g32, m, x, y, w, h, p):
                continue
            if w / h > p.max_aspect:
                # Letters often touch after blur/resampling: split the blob at
                # thin columns and judge the pieces as glyphs.
                if w / h <= p.max_word_aspect:
                    cands.extend(_split_word(m, x, y, p))
                continue
            if p.min_aspect <= w / h and p.min_fill <= area / float(w * h) <= p.max_fill:
                cands.append((x, y, w, h))
    return _nms(cands)


def group_rows(boxes: list[tuple[int, int, int, int]], p: TextCheckParams) -> list[list[tuple[int, int, int, int]]]:
    """Greedy left-to-right chaining of same-height, same-baseline neighbours."""
    boxes = sorted(boxes, key=lambda b: b[0])
    used = [False] * len(boxes)
    rows = []
    for i, b in enumerate(boxes):
        if used[i]:
            continue
        row, used[i] = [b], True
        cur = b
        while True:
            best, best_gap = None, None
            for j in range(len(boxes)):
                if used[j]:
                    continue
                c = boxes[j]
                hr = max(c[3], cur[3]) / min(c[3], cur[3])
                if hr > p.height_ratio:
                    continue
                h = (c[3] + cur[3]) / 2
                gap = c[0] - (cur[0] + cur[2])
                if gap < -0.3 * h or gap > p.max_gap_h * h:
                    continue
                if abs((c[1] + c[3]) - (cur[1] + cur[3])) > p.baseline_tol * h:
                    continue
                if best_gap is None or gap < best_gap:
                    best, best_gap = j, gap
            if best is None:
                break
            used[best] = True
            cur = boxes[best]
            row.append(cur)
        rows.append(row)
    return rows


def row_regularity(row: list[tuple[int, int, int, int]]) -> float:
    """1.0 = perfectly even heights, baselines and gaps."""
    hs = np.array([b[3] for b in row], np.float64)
    bottoms = np.array([b[1] + b[3] for b in row], np.float64)
    mh = hs.mean()
    h_cv = hs.std() / mh
    base = bottoms.std() / mh
    gaps = np.array([row[k + 1][0] - (row[k][0] + row[k][2]) for k in range(len(row) - 1)], np.float64)
    gap_cv = gaps.std() / mh if len(gaps) > 1 else 0.0
    return float(max(0.0, 1.0 - (h_cv + base + 0.5 * gap_cv)))


def text_lines(gray: np.ndarray, p: TextCheckParams) -> list[dict]:
    """Edge-density text-line detector.

    Morphological gradient -> strong-edge mask -> short horizontal close, so the
    strokes of a word fuse into one wide blob. A blob is text-like when it is
    wide (w/h >= 2), densely edged, and its middle rows cross many vertical
    strokes at a letter-like rate. Seat stripes (few crossings) and plain
    panels (low edge density) fail these tests.
    """
    grad = cv2.morphologyEx(gray, cv2.MORPH_GRADIENT, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (3, 3)))
    otsu, _ = cv2.threshold(grad, 0, 255, cv2.THRESH_BINARY | cv2.THRESH_OTSU)
    bw = np.where(grad > max(p.line_min_grad, otsu), 255, 0).astype(np.uint8)
    closed = cv2.morphologyEx(bw, cv2.MORPH_CLOSE, cv2.getStructuringElement(cv2.MORPH_RECT, (9, 1)))
    n, _, stats, _ = cv2.connectedComponentsWithStats(closed, connectivity=8)
    out = []
    for k in range(1, n):
        x, y, w, h, area = (int(v) for v in stats[k])
        if not (p.min_char_h <= h <= p.max_char_h) or not (2.0 <= w / h <= 25.0):
            continue
        fill = area / float(w * h)
        if fill < p.line_min_fill:
            continue
        sub = bw[y:y + h, x:x + w] > 0
        crossings = []
        for fy in (0.35, 0.5, 0.65):
            row = sub[min(h - 1, int(fy * h))]
            crossings.append(int(np.count_nonzero(row[1:] & ~row[:-1])))
        t = int(np.median(crossings))
        rate = t / (w / h)  # strokes per text-height of width
        if t >= p.line_min_strokes and p.line_rate[0] <= rate <= p.line_rate[1]:
            out.append({"box": (x, y, w, h), "strokes": t, "rate": round(rate, 2), "fill": round(fill, 2)})
    return out


def text_check_array(rgb: np.ndarray, params: TextCheckParams | None = None) -> dict:
    p = params or TextCheckParams()
    gray, s = _to_gray(rgb, p.max_side)

    def unscale(b):
        return [int(b[0] / s), int(b[1] / s), int(b[2] / s), int(b[3] / s)]

    lines = [{"box_xywh": unscale(l["box"]), "strokes": l["strokes"], "rate": l["rate"]}
             for l in text_lines(gray, p)]
    cands = glyph_candidates(gray, p)
    words = []
    for row in group_rows(cands, p):
        if len(row) < p.min_chars:
            continue
        reg = row_regularity(row)
        if reg < p.min_regularity:
            continue
        xs = [b[0] for b in row] + [b[0] + b[2] for b in row]
        ys = [b[1] for b in row] + [b[1] + b[3] for b in row]
        words.append({"box_xywh": unscale((min(xs), min(ys), max(xs) - min(xs), max(ys) - min(ys))),
                      "glyphs": len(row), "regularity": round(reg, 3)})
    words.sort(key=lambda w: (-w["glyphs"], -w["regularity"]))
    lines.sort(key=lambda l: -l["strokes"])
    word_score = max((min(1.0, w["glyphs"] / 8) * w["regularity"] for w in words), default=0.0)
    line_score = max((min(1.0, l["strokes"] / 16) for l in lines), default=0.0)
    return {
        "flagged": bool(lines or words),
        "score": round(max(word_score, line_score), 3),
        "line_boxes": lines[:20],
        "word_boxes": words[:20],
        "glyph_candidates": len(cands),
        "method": "heuristic (not OCR): edge-density text lines + glyph-row grouping",
    }
