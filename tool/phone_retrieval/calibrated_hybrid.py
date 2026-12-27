"""Calibrate and fuse BGE + actual Dart sparse evidence. Offline experiment."""
import argparse
import json
import re
import time
from pathlib import Path

import numpy as np
from sklearn.linear_model import LogisticRegression
from sklearn.model_selection import StratifiedKFold
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler

from neural_benchmark import ROOT, OUT, MODEL, PREFIX, read, summary


def normalize(text):
    return re.sub(r"[^a-z0-9\u3400-\u9fff]", "", text.lower())


def rank(row, ids, alpha):
    dense = np.asarray(row["dense"])
    sparse = np.asarray([row["sparse_scores"].get(i, 0) / 100 for i in ids])
    fused = dense + alpha * sparse
    order = np.argsort(-fused, kind="stable")
    return [(int(i), float(fused[i])) for i in order]


def raw_metrics(rows, ids, alpha):
    known = [r for r in rows if r["expected"] is not None]
    rankings = [rank(r, ids, alpha) for r in known]
    return (
        sum(ids[o[0][0]] == r["expected"] for o, r in zip(rankings, known)),
        sum(r["expected"] in [ids[i] for i, _ in o[:3]] for o, r in zip(rankings, known)),
    )


def pick_alpha(development, ids):
    # Only old, already inspected development cases. Smaller bonus on ties.
    grid = [0.0, .05, .10, .15, .20, .25, .30]
    return max(grid, key=lambda a: (*raw_metrics(development, ids, a), -a))


def evidence_features(row, ids, alpha, use_sparse):
    start = time.perf_counter_ns()
    ranked = rank(row, ids, alpha)
    top, best = ranked[0]
    second = ranked[1][1]
    dense = np.asarray(row["dense"])
    sorted_dense = np.sort(dense)[::-1]
    # Score and relative rank separation; absolute cosine is not confidence.
    x = [dense[top], best - second, dense[top] - float(sorted_dense[1])]
    if use_sparse:
        sparse = row["sparse_scores"]
        support = sparse.get(ids[top], 0) / 100
        other = max((v for k, v in sparse.items() if k != ids[top]), default=0) / 100
        x += [support, support - other, float(support > 0),
              float(support > 0 and support >= other)]
    label = int(ids[top] == row["expected"])
    return ranked, x, label, (time.perf_counter_ns() - start) // 1000


def model():
    return make_pipeline(StandardScaler(), LogisticRegression(C=.5, max_iter=1000, random_state=19))


def policy(ranked, confidence, ids, threshold, margin):
    if confidence < threshold:
        return []
    return [ids[i] for i, score in ranked if ranked[0][1] - score <= margin][:3]


def optimize_policy(rows, rankings, probabilities, ids):
    # All score/policy selection is on old development OOF probabilities.
    best = None
    for threshold in np.arange(.05, .96, .05):
        for margin in [.02, .04, .06, .08, .10, .15]:
            shown = [policy(o, p, ids, threshold, margin) for o, p in zip(rankings, probabilities)]
            known = [(r, a) for r, a in zip(rows, shown) if r["expected"] is not None]
            unknown = [a for r, a in zip(rows, shown) if r["expected"] is None]
            top1 = sum(a[:1] == [r["expected"]] for r, a in known)
            top3 = sum(r["expected"] in a for r, a in known)
            reject = sum(not a for a in unknown)
            objective = .5 * (top1 / len(known) + reject / len(unknown))
            # Favor unknown rejection, then correct inclusion, then fewer options.
            key = (objective, reject, top3, -sum(map(len, shown)), -margin, threshold)
            if best is None or key > best[0]:
                best = (key, float(threshold), margin)
    return best[1:]


def reliability(labels, probs):
    labels, probs = np.asarray(labels), np.asarray(probs)
    bins = []
    ece = 0.
    for lo, hi in zip(np.linspace(0, 1, 6)[:-1], np.linspace(0, 1, 6)[1:]):
        mask = (probs >= lo) & ((probs < hi) if hi < 1 else (probs <= hi))
        if mask.any():
            count = int(mask.sum())
            acc, conf = float(labels[mask].mean()), float(probs[mask].mean())
            ece += count / len(labels) * abs(acc - conf)
            bins.append({"lo": float(lo), "hi": float(hi), "count": count, "accuracy": acc, "confidence": conf})
    return {"brier": float(np.mean((labels - probs)**2)), "ece_5bins": ece, "bins": bins}


def fit_and_test(development, fresh, ids, alpha, use_sparse, fixed_policy=None):
    d = [evidence_features(r, ids, alpha, use_sparse) for r in development]
    ranks = [e[0] for e in d]
    x, y = np.asarray([e[1] for e in d]), np.asarray([e[2] for e in d])
    folds = StratifiedKFold(n_splits=5, shuffle=True, random_state=19)
    oof = np.zeros(len(y))
    for train, val in folds.split(x, y):
        classifier = model().fit(x[train], y[train])
        oof[val] = classifier.predict_proba(x[val])[:, 1]
    threshold, margin = (
        optimize_policy(development, ranks, oof, ids)
        if fixed_policy is None else fixed_policy
    )
    classifier = model().fit(x, y)
    outputs, labels, probs = [], [], []
    for r in fresh:
        ranked, features, label, rank_us = evidence_features(r, ids, alpha, use_sparse)
        start = time.perf_counter_ns()
        prob = float(classifier.predict_proba([features])[0, 1])
        shown = policy(ranked, prob, ids, threshold, margin)
        decision_us = (time.perf_counter_ns() - start) // 1000
        outputs.append({**r, "shown": shown, "raw_ranked": ranked, "confidence": prob,
                        "latency_us": r["dense_latency_us"] + rank_us + decision_us +
                        (r["sparse_latency_us"] if use_sparse else 0)})
        labels.append(label); probs.append(prob)
    scaler = classifier.named_steps["standardscaler"]
    logistic = classifier.named_steps["logisticregression"]
    features = ["dense_score_of_first", "fused_top1_minus_top2", "dense_score_of_first_minus_dense_runner_up"]
    if use_sparse:
        features += ["sparse_support_of_first", "sparse_support_minus_best_other",
                     "has_sparse_support", "agrees_with_sparse_best"]
    return outputs, {"alpha": alpha, "probability_threshold": threshold, "margin": margin,
                     "classifier": {"feature_names": features, "mean": scaler.mean_.tolist(),
                                    "scale": scaler.scale_.tolist(), "weights": logistic.coef_[0].tolist(),
                                    "intercept": float(logistic.intercept_[0])},
                     "oof_dev_reliability": reliability(y, oof),
                     "test_reliability": reliability(labels, probs)}


def summarize_fresh(rows, ids):
    info = summary(rows)
    known = [r for r in rows if r["expected"] is not None]
    info["raw_top1"] = sum(bool(r["raw_ranked"]) and ids[r["raw_ranked"][0][0]] == r["expected"] for r in known)
    info["raw_top3"] = sum(r["expected"] in [ids[i] for i, _ in r["raw_ranked"][:3]] for r in known)
    info["menus"] = sum(len(r["shown"]) > 1 for r in rows)
    return info


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--model", default=MODEL)
    p.add_argument("--device", default="cpu")
    args = p.parse_args()
    old = read(ROOT / "tool/phone_retrieval/cases.json")
    new = read(ROOT / "tool/phone_retrieval/calibration_test_v2.json")
    guides = read(ROOT / "assets/phone_knowledge/guides.json")["guides"]
    ids = [g["id"] for g in guides]
    sparse_evidence = {r["id"]: r for r in read(OUT / "hybrid_evidence.json")}
    assert len(sparse_evidence) == len(old) + len(new)
    assert not {normalize(r["text"]) for r in old} & {normalize(r["text"]) for r in new}
    assert len({normalize(r["text"]) for r in new}) == len(new)
    for row in old + new:
        found = sparse_evidence[row["id"]]
        assert all(found[k] == row[k] for k in ("text", "expected", "split")), "Rerun Dart evidence exporter"

    from sentence_transformers import SentenceTransformer
    encoder = SentenceTransformer(args.model, device=args.device, local_files_only=True)
    encoder.max_seq_length = 256
    docs = ["。".join([g["title"], *g["keywords"], *g["questions"]]) for g in guides]
    doc_vec = encoder.encode(docs, normalize_embeddings=True, show_progress_bar=False)
    encoder.encode([PREFIX + "手機如何操作"], normalize_embeddings=True, show_progress_bar=False)

    exact = {normalize(q) for g in guides for q in g["questions"]}
    def encode(rows):
        results = []
        for r in rows:
            start = time.perf_counter_ns()
            v = encoder.encode([PREFIX + r["text"]], normalize_embeddings=True, show_progress_bar=False)[0]
            dense = (doc_vec @ v).tolist()
            elapsed = (time.perf_counter_ns() - start) // 1000
            results.append({**sparse_evidence[r["id"]], "dense": dense, "dense_latency_us": elapsed,
                            "exact_example_overlap": normalize(r["text"]) in exact})
        return results

    development = encode(old)
    # No fresh test inputs/labels are passed to alpha or policy fitting.
    alpha = pick_alpha(development, ids)
    fresh = encode(new)
    dense_rows, dense_fit = fit_and_test(development, fresh, ids, 0., False)
    fused_rows, fused_fit = fit_and_test(development, fresh, ids, alpha, True)

    legacy, sparse_rows = [], []
    for r in fresh:
        o = rank(r, ids, 0)
        # Policy from the previous benchmark, unchanged.
        shown = [ids[i] for i,s in o if s >= .70 and o[0][1] - s <= .02][:3]
        legacy.append({**r, "shown": shown, "raw_ranked": o, "latency_us": r["dense_latency_us"]})
        so = sorted(((ids.index(i), s) for i,s in r["sparse_scores"].items()), key=lambda p: -p[1])
        sparse_shown = [ids[i] for i,s in so if so[0][1]-s <= 6][:3] if so else []
        sparse_rows.append({**r, "shown": sparse_shown, "raw_ranked": so, "latency_us": r["sparse_latency_us"]})

    methods = {"sparse_index_only": sparse_rows, "bge_old_threshold": legacy,
               "bge_calibrated": dense_rows, "sparse_bge_calibrated": fused_rows}
    report = {
        "model": args.model, "device": args.device, "precision": str(next(encoder.parameters()).dtype),
        "development_count": len(old), "fresh_test_count": len(new),
        "calibration": {"bge_calibrated": dense_fit, "sparse_bge_calibrated": fused_fit},
        "summary": {k: summarize_fresh(v, ids) for k,v in methods.items()},
        "test_without_exact_examples": {
            k: summarize_fresh([r for r in v if not r["exact_example_overlap"]], ids)
            for k,v in methods.items()
        },
        "cases": [{**r, "method": k} for k,v in methods.items() for r in v],
        "notes": "Raw sparse index, not full app/router. Calibration predicts correctness of first result; probabilities approximate, not safety guarantees. Host CPU latency only; sparse+BGE timing combines two process measurements.",
    }
    output = OUT / "calibrated_hybrid_results.json"
    output.write_text(json.dumps(report, ensure_ascii=False, indent=2)+"\n", encoding="utf-8")
    print(json.dumps({k:v for k,v in report.items() if k != "cases"}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
