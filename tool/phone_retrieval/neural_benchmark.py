"""Run the BGE benchmark against the same fixed cases. No app changes."""
import argparse
import json
import re
import resource
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "build/phone_retrieval_benchmark"
MODEL = "BAAI/bge-small-zh-v1.5"
PREFIX = "为这个句子生成表示以用于检索相关文章："


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def summary(rows):
    known = [r for r in rows if r["expected"] is not None]
    unknown = [r for r in rows if r["expected"] is None]
    timings = sorted(r["latency_us"] for r in rows)
    import math
    return {
        "known": len(known), "unknown": len(unknown),
        "top1": sum(r["shown"][:1] == [r["expected"]] for r in known),
        "top3": sum(r["expected"] in r["shown"] for r in known),
        "known_rejected": sum(not r["shown"] for r in known),
        "unknown_rejected": sum(not r["shown"] for r in unknown),
        "wrong_single": sum(len(r["shown"]) == 1 and r["shown"][0] != r["expected"] for r in rows),
        "p50_us": timings[math.ceil((len(timings) - 1) * 0.5)],
        "p95_us": timings[math.ceil((len(timings) - 1) * 0.95)],
    }


def choose(scores, ids, threshold, margin):
    if not scores or scores[0][1] < threshold:
        return []
    return [ids[i] for i, s in scores if s >= threshold and scores[0][1] - s <= margin][:3]


def calibrate(rows, ids):
    """Balance known Top-1 and unknown rejection, fit ONLY calibration rows."""
    best = None
    for threshold in [i / 100 for i in range(0, 101, 2)]:
        for margin in [0.02, 0.04, 0.06, 0.10, 0.15]:
            rs = [{**r, "shown": choose(r["ranked"], ids, threshold, margin)} for r in rows]
            m = summary(rs)
            objective = (m["top1"] / m["known"] + m["unknown_rejected"] / m["unknown"]) / 2
            key = (objective, m["unknown_rejected"], m["top3"], threshold, -margin)
            if best is None or key > best[0]:
                best = (key, threshold, margin)
    return best[1], best[2]


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--model", default=MODEL, help="BGE-compatible HF ID or local trained model directory")
    p.add_argument("--query-prefix", default=PREFIX)
    p.add_argument("--allow-download", action="store_true", help="Permit downloading model files")
    p.add_argument("--device", default="cpu")
    args = p.parse_args()

    cases = read(ROOT / "tool/phone_retrieval/cases.json")
    guides = read(ROOT / "assets/phone_knowledge/guides.json")["guides"]
    ids = [g["id"] for g in guides]
    # Same stored examples/keywords as keyword retrieval. No new training text.
    docs = ["。".join([g["title"], *g["keywords"], *g["questions"]]) for g in guides]

    try:
        import numpy as np
        from sentence_transformers import SentenceTransformer
        load_start = time.perf_counter()
        model = SentenceTransformer(args.model, device=args.device, local_files_only=not args.allow_download)
    except (ImportError, OSError, RuntimeError, ValueError) as exc:
        raise SystemExit(f"Model unavailable; no neural results produced. {exc}\n"
                         "Install sentence-transformers and use --allow-download or supply a local model.")
    model_load_seconds = time.perf_counter() - load_start
    model.max_seq_length = 256
    # Float32 PyTorch baseline, not the mobile INT8 model.
    doc_vec = model.encode(docs, normalize_embeddings=True, convert_to_numpy=True, show_progress_bar=False)
    model.encode([args.query_prefix + "手機如何操作"], normalize_embeddings=True, show_progress_bar=False)

    def normalize(s):
        return re.sub(r"[^a-z0-9\u3400-\u9fff]", "", s.lower())

    exact = {normalize(q) for g in guides for q in g["questions"]}
    rows = []
    for case in cases:
        start = time.perf_counter_ns()
        vec = model.encode([args.query_prefix + case["text"]], normalize_embeddings=True, convert_to_numpy=True, show_progress_bar=False)[0]
        scores = doc_vec @ vec
        order = np.argsort(-scores, kind="stable")
        ranked = [(int(i), float(scores[i])) for i in order]
        us = (time.perf_counter_ns() - start) // 1000
        rows.append({**case, "ranked": ranked, "latency_us": us,
                     "exact_example_overlap": normalize(case["text"]) in exact})
    threshold, margin = calibrate([r for r in rows if r["split"] == "calibration"], ids)
    neural = [{**r, "method": "bge_neural_only", "shown": choose(r["ranked"], ids, threshold, margin)} for r in rows]
    all_rows = neural[:]
    # Offline cascade simulation using actual Flutter results if available.
    # It is intentionally not a shipping safety router: unknown/direct/safety
    # cases are scored as negatives rather than silently excluded.
    app_path = OUT / "app_baselines.json"
    if app_path.exists():
        app = read(app_path)["cases"]
        sparse = {r["id"]: r for r in app if r["method"] == "hybrid_sparse"}
        for r in neural:
            prior = sparse.get(r["id"])
            if prior is None or any(prior.get(k) != r.get(k) for k in ("text", "expected", "split")):
                raise SystemExit("App results are stale or incomplete. Rerun Flutter benchmark.")
            all_rows.append({**r, "method": "sparse_then_neural_simulated",
                             "shown": prior["shown"] or r["shown"],
                             "latency_us": prior["latency_us"] + (0 if prior["shown"] else r["latency_us"])})
    report = {
        "model": args.model, "device": args.device, "precision": str(next(model.parameters()).dtype),
        "threshold": threshold, "margin": margin, "calibration_only": True,
        "query_prefix": args.query_prefix, "model_load_seconds": model_load_seconds,
        "parameter_bytes": sum(t.numel() * t.element_size() for t in model.parameters()),
        "peak_process_rss_bytes": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss * (1 if sys.platform == "darwin" else 1024),
        "notes": "Model already loaded; times exclude startup. Cascade is simulated; no production safety gate or phone measurement. Peak RSS includes the whole Python process, not just model weights.",
        "summary": {},
        "cases": all_rows,
    }
    def summarize_group(group, method):
        metrics = summary(group)
        # Separate ranking quality from the calibrated abstention policy.
        if method == "bge_neural_only":
            known = [r for r in group if r["expected"] is not None]
            metrics["raw_top1"] = sum(ids[r["ranked"][0][0]] == r["expected"] for r in known)
            metrics["raw_top3"] = sum(r["expected"] in [ids[i] for i, _ in r["ranked"][:3]] for r in known)
        return metrics

    for method in sorted({r["method"] for r in all_rows}):
        report["summary"][method] = {}
        for split in ["calibration", "test"]:
            group = [r for r in all_rows if r["method"] == method and r["split"] == split]
            report["summary"][method][split] = summarize_group(group, method)
        novel = [r for r in all_rows if r["method"] == method and r["split"] == "test" and not r["exact_example_overlap"]]
        report["summary"][method]["test_without_exact_examples"] = summarize_group(novel, method)
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "neural_results.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({k: v for k, v in report.items() if k != "cases"}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
