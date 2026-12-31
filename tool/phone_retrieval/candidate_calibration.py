"""Candidate-level correctness calibration with rank-mined hard negatives.

The frozen BGE/sparse ranker mines the top five distinct guide IDs per query.
All folds split by query, never by candidate. Regression is evaluation only.
"""
import time
import numpy as np
from sklearn.model_selection import StratifiedKFold
from calibrated_hybrid import model, reliability, summarize_fresh, evidence_features

TOP_K = 5
FEATURES = [
    "dense", "fused", "fused_minus_best_other", "dense_minus_best_other",
    "sparse", "sparse_minus_best_other", "has_sparse", "reciprocal_rank",
]


def candidate_rows(row, ids, alpha):
    dense = np.asarray(row["dense"])
    sparse = np.array([row["sparse_scores"].get(i, 0) / 100 for i in ids])
    fused = dense + alpha * sparse
    order = np.argsort(-fused, kind="stable")
    features = []
    for rank, i in enumerate(order):
        other = np.arange(len(ids)) != i
        features.append([
            dense[i], fused[i], fused[i] - max(fused[other]),
            dense[i] - max(dense[other]), sparse[i],
            sparse[i] - max(sparse[other]), float(sparse[i] > 0),
            1 / (rank + 1),
        ])
    labels = [int(ids[i] == row["expected"]) for i in order]
    return order, np.asarray(features), np.asarray(labels)


def show(order, probs, ids, threshold):
    ranked = sorted(range(len(probs)), key=lambda i: (-probs[i], i))
    return [ids[order[i]] for i in ranked if probs[i] >= threshold][:3]


def quality(rows, shown):
    known = [(r, a) for r, a in zip(rows, shown) if r["expected"] is not None]
    unknown = [a for r, a in zip(rows, shown) if r["expected"] is None]
    top1 = sum(a[:1] == [r["expected"]] for r, a in known)
    top3 = sum(r["expected"] in a for r, a in known)
    reject = sum(not a for a in unknown)
    wrong = sum(i != r["expected"] for r, a in zip(rows, shown) for i in a)
    return {"top1": top1, "top3": top3, "unknown_rejected": reject,
            "incorrect_candidates": wrong, "shown_candidates": sum(map(len, shown)),
            "balanced_accuracy": .5 * (top1 / len(known) + reject / len(unknown))}


def fit_candidates(development, regression, ids, alpha, mined=True, legacy_policy=None, legacy_outputs=None):
    k = min(TOP_K, len(ids))
    dev = [candidate_rows(r, ids, alpha) for r in development]
    reg, rank_times = [], []
    for r in regression:
        start = time.perf_counter_ns()
        reg.append(candidate_rows(r, ids, alpha))
        rank_times.append((time.perf_counter_ns() - start) // 1000)
    train_k = k if mined else len(ids)

    def fit(indices):
        x = np.concatenate([dev[i][1][:train_k] for i in indices])
        y = np.concatenate([dev[i][2][:train_k] for i in indices])
        return model().fit(x, y)

    # One query's candidates never cross a train/validation boundary.
    fold = StratifiedKFold(n_splits=5, shuffle=True, random_state=19)
    oof = np.zeros((len(dev), k))
    legacy_oof = np.zeros(len(dev))
    legacy_features = [evidence_features(r, ids, alpha, True) for r in development]
    known = np.array([r["expected"] is not None for r in development])
    for train, val in fold.split(np.zeros(len(dev)), known):
        clf = fit(train)
        legacy_clf = model().fit([legacy_features[i][1] for i in train],
                                 [legacy_features[i][2] for i in train])
        legacy_oof[val] = legacy_clf.predict_proba([legacy_features[i][1] for i in val])[:, 1]
        for i in val:
            oof[i] = clf.predict_proba(dev[i][1][:k])[:, 1]

    def choose(threshold):
        predictions = [show(o, p, ids, threshold) for (o, _, _), p in zip(dev, oof)]
        q = quality(development, predictions)
        return (q["balanced_accuracy"], q["unknown_rejected"], q["top3"],
                -q["incorrect_candidates"], threshold)

    threshold = max((i / 100 for i in range(5, 96)), key=choose)
    clf = fit(range(len(dev)))
    scaler = clf.named_steps["standardscaler"]
    logistic = clf.named_steps["logisticregression"]
    config = {"version": 1, "top_k": k, "threshold": threshold,
              "classifier": {"feature_names": FEATURES, "mean": scaler.mean_.tolist(),
                             "scale": scaler.scale_.tolist(), "weights": logistic.coef_[0].tolist(),
                             "intercept": float(logistic.intercept_[0])}}
    outputs, probabilities = [], []
    for r, (order, x, y), rank_us in zip(regression, reg, rank_times):
        start = time.perf_counter_ns()
        p = clf.predict_proba(x[:k])[:, 1]
        probabilities.extend(p)
        reranked = sorted(range(k), key=lambda i: (-p[i], i))
        raw = [(int(order[i]), float(p[i])) for i in reranked]
        outputs.append({**r, "shown": show(order, p, ids, threshold),
                        "raw_ranked": raw, "confidence": float(max(p)),
                        "candidate_confidences": {ids[order[i]]: float(p[i]) for i in range(k)},
                        "latency_us": r["dense_latency_us"] + r["sparse_latency_us"] + rank_us +
                        (time.perf_counter_ns() - start) // 1000})
    dev_quality = quality(development, [show(o, p, ids, threshold) for (o, _, _), p in zip(dev, oof)])
    summary = {**summarize_fresh(outputs, ids),
               **quality(regression, [r["shown"] for r in outputs])}
    # Counts describe the mined training distribution, not independent examples.
    labels = np.concatenate([y[:train_k] for _, _, y in dev])
    report = {"policy": config, "training_pairs": len(labels),
              "positive_pairs": int(labels.sum()), "negative_pairs": int(len(labels) - labels.sum()),
              "negative_pairs_by_rank": [sum(not y[i] for _, _, y in dev) for i in range(train_k)],
              "oof_development": dev_quality,
              "oof_reliability": reliability(np.concatenate([y[:k] for _, _, y in dev]), oof.ravel()),
              "regression_reliability": reliability(np.concatenate([y[:k] for _, _, y in reg]), probabilities),
              "summary": summary}
    if legacy_policy is None:
        return outputs, report

    # Preserve the independently calibrated first candidate. The mined model
    # independently decides whether additional alternatives deserve display.
    # Choose a separate secondary cutoff using development OOF, and value a recovered correct tutorial three times a wrong extra.
    # Extra tutorial choices are non-executing and selectable, unlike actions.
    def hybrid(order, probs, legacy_conf, cutoff):
        if legacy_conf < legacy_policy["probability_threshold"]:
            return []
        extras = sorted(range(1, len(probs)), key=lambda i: (-probs[i], i))
        return [ids[order[0]]] + [
            ids[order[i]] for i in extras if probs[i] >= cutoff
        ][:2]

    def secondary_objective(cutoff):
        shown = [hybrid(order, p, legacy_p, cutoff)
                 for (order, _, _), p, legacy_p in zip(dev, oof, legacy_oof)]
        correct = sum(r["expected"] in a[1:] for r, a in zip(development, shown))
        wrong = sum(i != r["expected"] for r, a in zip(development, shown) for i in a[1:])
        return (3 * correct - wrong, correct, -wrong, cutoff)

    secondary_threshold = max([i / 100 for i in range(1, 101)], key=secondary_objective)
    hybrid_config = {**config, "mode": "preserve_calibrated_first",
                     "secondary_threshold": secondary_threshold}
    hybrid_outputs = []
    for r, (order, _, _), legacy in zip(outputs, reg, legacy_outputs):
        start = time.perf_counter_ns()
        p = [r["candidate_confidences"][ids[i]] for i in order[:k]]
        probabilities = dict(r["candidate_confidences"])
        probabilities[ids[order[0]]] = legacy["confidence"]
        hybrid_outputs.append({**r, "shown": hybrid(order, p, legacy["confidence"], secondary_threshold),
                               "raw_ranked": legacy["raw_ranked"],
                               "confidence": legacy["confidence"],
                               "candidate_confidences": probabilities,
                               "latency_us": r["latency_us"] + (time.perf_counter_ns() - start) // 1000})
    hybrid_report = {"policy": hybrid_config,
                     "oof_secondary_objective": secondary_objective(secondary_threshold),
                     "oof_secondary_grid": {str(i / 100): secondary_objective(i / 100) for i in range(1, 101)},
                     "summary": {**summarize_fresh(hybrid_outputs, ids),
                                 **quality(regression, [r["shown"] for r in hybrid_outputs])}}
    for key in ("p50_us", "p95_us"):
        hybrid_report["summary"].pop(key, None)
    return outputs, report, hybrid_outputs, hybrid_report
