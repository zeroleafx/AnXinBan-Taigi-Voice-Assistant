"""Offline negative prototypes. No regression labels or mobile model updates."""
import base64
import math

DIM = 512
MIN_SIMILARITY = .70
MIN_GAP = .02


def negatives(rows):
    # Actual commands and safety requests have dedicated upstream routes.
    return [r for r in rows if r["expected"] is None and
            r["category"] in ("out_of_scope", "unrelated")]


def validate(config, rows):
    raw = base64.b64decode(config["vectors_i8"], validate=True)
    if (config["version"] != 1 or len(raw) != len(negatives(rows)) * DIM or
            not raw or any(not any(raw[i:i+DIM]) for i in range(0, len(raw), DIM)) or
            config["min_similarity"] != MIN_SIMILARITY or
            not MIN_GAP <= config["margin"] <= 2 or not math.isfinite(config["margin"])):
        raise ValueError("Invalid OOD index")


def build(dev, vectors):
    import numpy as np
    # Quantize each row independently. L2 normalization cancels the scale.
    matrix = np.stack([vectors[r["id"]] for r in negatives(dev)])
    packed = np.rint(127 * matrix / np.abs(matrix).max(axis=1, keepdims=True)).astype('i1')
    bank = packed.astype('f4')
    bank /= np.linalg.norm(bank, axis=1, keepdims=True)
    # Only in-scope development questions set the false-rejection guard.
    gaps = []
    for r in dev:
        if r["expected"] is not None:
            sim = float(max(bank @ vectors[r["id"]]))
            if sim >= MIN_SIMILARITY:
                gaps.append(sim - max(r["dense"]))
    margin = max(MIN_GAP, max(gaps, default=0) + .001)
    return {"version": 1, "margin": margin, "min_similarity": MIN_SIMILARITY,
            "vectors_i8": base64.b64encode(packed.tobytes()).decode()}, bank


def score(row, vector, config, bank):
    sim = float(max(bank @ vector))
    gap = sim - max(row["dense"])
    blocked = sim >= config["min_similarity"] and gap >= config["margin"]
    return {**row, "ood_similarity": sim, "ood_gap": gap, "ood": blocked,
            "shown": [] if blocked else row["shown"]}
