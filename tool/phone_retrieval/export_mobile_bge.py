"""Build/check the offline multi-prototype BGE index.

No model download or network access by default. --check needs only Python's
standard library and can run in CI. Building also needs Dart, NumPy,
sentence-transformers and scikit-learn; all calibration uses development data.
"""
import argparse
import guide_ood
import hashlib
import json
import math
import os
import re
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "build/phone_retrieval_benchmark"
ASSETS = ROOT / "assets/bge"
KB = ROOT / "assets/phone_knowledge/guides.json"
DEV = ROOT / "tool/phone_retrieval/cases.json"
REGRESSION = ROOT / "tool/phone_retrieval/calibration_test_v2.json"
MODEL = "BAAI/bge-small-zh-v1.5"
REVISION = "7999e1d3359715c523056ef9478215996d62a620"
PREFIX = "为这个句子生成表示以用于检索相关文章："
DIMENSIONS = 512
MAX_PROTOTYPES = 10
VERSION = 4
POOLING = "max_top2_blend"
MAX_WEIGHT = .8


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def sha(data):
    return hashlib.sha256(data).hexdigest()


def normalize(text):
    return re.sub(r"[^a-z0-9\u3400-\u9fff]", "", text.lower())


def prototype_plan(guides):
    """Deterministic, bounded prototypes from existing authored guide fields."""
    texts, groups, seen_ids = [], [], set()
    for g in guides:
        if not g["id"] or g["id"] in seen_ids:
            raise ValueError(f"Duplicate/empty guide id: {g['id']}")
        seen_ids.add(g["id"])
        # Two document-style representatives and separate query-like examples.
        # Questions are embedded individually with the same query instruction
        # as speech, not concatenated into a single averaged representation.
        candidates = [
            ("document", "。".join([g["title"], *g["keywords"], *g["questions"]])),
            ("document", "。".join([g["title"], *g["keywords"]])),
            *(("query", q) for q in g.get("embedding_examples", [])),
            *(("query", q) for q in g["questions"]),
        ]
        seen = set()
        start = len(texts)
        for kind, text in candidates:
            key = normalize(text)
            if not key or key in seen:
                continue
            seen.add(key)
            texts.append(PREFIX + text if kind == "query" else text)
            if len(texts) - start == MAX_PROTOTYPES:
                break
        count = len(texts) - start
        if count < 1:
            raise ValueError(f"No prototypes for {g['id']}")
        groups.append({"id": g["id"], "start": start, "count": count})
    if len(groups) < 2:
        raise ValueError("At least two guide topics are required")
    return texts, groups


def check():
    """Check coherence without loading ML packages or running inference."""
    metadata = read(ASSETS / "index.json")
    _, groups = prototype_plan(read(KB)["guides"])
    binary = (ASSETS / "prototypes.f16").read_bytes()
    count = sum(g["count"] for g in groups)
    expected = {
        "version": VERSION,
        "model": MODEL,
        "model_revision": REVISION,
        "dimensions": DIMENSIONS,
        "encoding": "float16-le",
        "pooling": POOLING,
        "max_weight": MAX_WEIGHT,
        "max_prototypes": MAX_PROTOTYPES,
        "knowledge_sha256": sha(KB.read_bytes()),
        "calibration_sha256": sha(DEV.read_bytes()),
        "vectors_sha256": sha(binary),
        "vocab_sha256": sha((ASSETS / "vocab.txt").read_bytes()),
        "prototype_count": count,
        "guides": groups,
    }
    for key, value in expected.items():
        if metadata.get(key) != value:
            raise ValueError(f"Index mismatch: {key}; rebuild the BGE index")
    if len(binary) != count * DIMENSIONS * 2:
        raise ValueError("Prototype byte count mismatch")
    guide_ood.validate(metadata["ood"], read(DEV))
    policy = metadata["policy"]
    classifier = policy["classifier"]
    for field in ("mean", "scale", "weights"):
        if len(classifier[field]) != 7 or not all(math.isfinite(v) for v in classifier[field]):
            raise ValueError(f"Invalid classifier field: {field}")
    if any(x <= 0 for x in classifier["scale"]):
        raise ValueError("Invalid classifier scales")
    if not all(math.isfinite(policy[k]) for k in ("alpha", "probability_threshold", "margin")):
        raise ValueError("Invalid policy")
    if not 0 <= policy["probability_threshold"] <= 1 or not math.isfinite(classifier["intercept"]):
        raise ValueError("Invalid confidence calibration")
    candidate = policy["candidate"]
    c = candidate["classifier"]
    if candidate["version"] != 1 or not 1 <= candidate["top_k"] <= min(5, len(groups)):
        raise ValueError("Invalid candidate shortlist")
    if candidate["mode"] != "preserve_calibrated_first" or not 0 <= candidate["secondary_threshold"] <= 1 or not 0 <= candidate["threshold"] <= 1:
        raise ValueError("Invalid candidate threshold")
    for field in ("mean", "scale", "weights"):
        if len(c[field]) != 8 or not all(math.isfinite(v) for v in c[field]):
            raise ValueError(f"Invalid candidate classifier: {field}")
    if any(x <= 0 for x in c["scale"]) or not math.isfinite(c["intercept"]):
        raise ValueError("Invalid candidate classifier parameters")
    print(f"BGE index OK: {len(groups)} guides, {count} prototypes, {len(binary):,} vector bytes")


def build(args):
    import time
    import numpy as np
    from huggingface_hub import snapshot_download
    from sentence_transformers import SentenceTransformer
    from calibrated_hybrid import pick_alpha, fit_and_test, summarize_fresh
    from candidate_calibration import fit_candidates, quality

    guides = read(KB)["guides"]
    ids = [g["id"] for g in guides]
    texts, groups = prototype_plan(guides)
    # Recompute sparse features directly from the current Dart index, not a
    # stale JSON report from an earlier knowledge base.
    subprocess.run([args.dart, "tool/phone_retrieval/hybrid_evidence.dart"],
                   cwd=ROOT, check=True)
    evidence = {r["id"]: r for r in read(OUT / "hybrid_evidence.json")}
    development, regression = read(DEV), read(REGRESSION)
    if len({r["id"] for r in development + regression}) != len(development) + len(regression):
        raise ValueError("Duplicate case IDs across development and regression")
    if {normalize(r["text"]) for r in development} & {normalize(r["text"]) for r in regression}:
        raise ValueError("Development and regression queries overlap")
    for r in development + regression:
        if r["expected"] is not None and r["expected"] not in ids:
            raise ValueError(f"Case {r['id']} references removed guide {r['expected']}; update the corpus")
        if any(evidence[r["id"]][k] != r[k] for k in ("text", "expected", "split")):
            raise ValueError("Stale sparse evidence")
    uncovered = set(ids) - {r["expected"] for r in development}
    if uncovered:
        print("Warning: no positive development cases for new guides:", ", ".join(sorted(uncovered)))
    # Explicit cache path and pinned revision prevent mixing different
    # embedding spaces with the shipped mobile model.
    snapshot = snapshot_download(
        MODEL, revision=REVISION, cache_dir=args.cache_dir,
        local_files_only=not args.allow_download,
    )
    encoder = SentenceTransformer(snapshot, device="cpu", local_files_only=True)
    encoder.max_seq_length = 256
    if (Path(snapshot) / "vocab.txt").read_bytes() != (ASSETS / "vocab.txt").read_bytes():
        raise ValueError("Bundled vocabulary differs from the pinned model")
    vectors = encoder.encode(texts, normalize_embeddings=True, show_progress_bar=False)
    if vectors.shape != (len(texts), DIMENSIONS) or not np.isfinite(vectors).all():
        raise ValueError("Unexpected model output")
    packed = vectors.astype("<f2")
    binary = packed.tobytes()
    # Fit calibration using the stored precision and same L2 normalization
    # performed when the Flutter ranker loads the binary.
    stored = packed.astype(np.float32)
    stored /= np.linalg.norm(stored, axis=1, keepdims=True)
    examples = {
        normalize(q) for g in guides
        for q in [*g["questions"], *g.get("embedding_examples", [])]
    }
    # Cross-language regression fixtures use existing cases, not labels for
    # model fitting. Include accepted and rejected examples.
    parity_ids = {r["id"] for r in (
        [r for r in regression if r["expected"] is not None][:3]
        + [r for r in regression if r["expected"] is None][:3]
    )}
    parity_vectors = {}
    queries = {}

    def encode(rows):
        result = []
        for r in rows:
            start = time.perf_counter_ns()
            vector = encoder.encode([PREFIX + r["text"]], normalize_embeddings=True,
                                    show_progress_bar=False)[0]
            queries[r["id"]] = vector
            if r["id"] in parity_ids:
                parity_vectors[r["id"]] = vector.tolist()
            scores = stored @ vector
            dense = []
            for g in groups:
                s = np.sort(scores[g["start"]:g["start"] + g["count"]])
                # Limit the effect of a single accidentally high prototype.
                dense.append(float(MAX_WEIGHT * s[-1] + (1 - MAX_WEIGHT) * s[-min(2, len(s))]))
            result.append({**evidence[r["id"]], "dense": dense,
                           "dense_latency_us": (time.perf_counter_ns() - start) // 1000,
                           "exact_example_overlap": normalize(r["text"]) in examples})
        return result

    dev_rows = encode(development)
    alpha = pick_alpha(dev_rows, ids) if args.fixed_policy is None else args.fixed_policy[0]
    # The previous v2 split has already been inspected. It is regression
    # feedback, not a new independent held-out benchmark for this release.
    regression_rows = encode(regression)
    outputs, fit = fit_and_test(
        dev_rows, regression_rows, ids, alpha, True,
        fixed_policy=None if args.fixed_policy is None else tuple(args.fixed_policy[1:]),
    )
    policy = {k: fit[k] for k in ("alpha", "probability_threshold", "margin", "classifier")}
    candidate_outputs, candidate_fit, deployed_outputs, deployed_fit = fit_candidates(
        dev_rows, regression_rows, ids, alpha, legacy_policy=policy, legacy_outputs=outputs)
    _, uniform_fit = fit_candidates(dev_rows, regression_rows, ids, alpha, mined=False)
    policy["candidate"] = deployed_fit["policy"]
    ood, bank = guide_ood.build(dev_rows, queries)
    gated = [guide_ood.score(r, queries[r["id"]], ood, bank) for r in deployed_outputs]
    # Include an actual veto in Python/Dart numerical parity checks.
    for r in gated:
        if r["ood"]:
            parity_vectors[r["id"]] = queries[r["id"]].tolist()
            break
    metadata = {
        "ood": ood,
        "version": VERSION, "model": MODEL, "model_revision": REVISION,
        "dimensions": DIMENSIONS, "encoding": "float16-le",
        "pooling": POOLING, "max_weight": MAX_WEIGHT,
        "max_prototypes": MAX_PROTOTYPES, "prototype_count": len(texts),
        "knowledge_sha256": sha(KB.read_bytes()), "calibration_sha256": sha(DEV.read_bytes()),
        "vectors_sha256": sha(binary), "vocab_sha256": sha((ASSETS / "vocab.txt").read_bytes()),
        "guides": groups, "policy": policy,
    }
    report = {
        "method": POOLING, "prototype_count": len(texts), "vector_bytes": len(binary),
        "fixed_policy": args.fixed_policy,
        "development_count": len(development), "regression_count": len(regression),
        "uncovered_development_guides": sorted(uncovered), "calibration": fit,
        "summary": summarize_fresh(outputs, ids),
        "without_exact_examples": summarize_fresh([r for r in outputs if not r["exact_example_overlap"]], ids),
        "cases": outputs,
        "notes": "Previously inspected synthetic v2 regression set. FP32 host queries with FP16 stored prototypes. Not mobile/ASR accuracy or independent test evidence.",
    }
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "multi_prototype_results.json").write_text(json.dumps(report, ensure_ascii=False, indent=2)+"\n")
    def metrics(rows):
        summary = summarize_fresh(rows, ids)
        return {**{k: v for k, v in summary.items() if not k.endswith("_us")},
                **quality(rows, [r["shown"] for r in rows])}

    comparison = {"baseline": metrics(deployed_outputs), "semantic_ood": metrics(gated),
                  "negative_count": len(bank), "margin": ood["margin"],
                  "cases": [{"text": r["text"], "expected": r["expected"],
                             "vector": queries[r["id"]].tolist(), "sparse": r["sparse_scores"],
                             "before": original["shown"], "after": r["shown"], "ood": r["ood"]}
                            for r, original in zip(gated, deployed_outputs)]}
    (OUT / "ood_results.json").write_text(json.dumps(comparison, ensure_ascii=False))
    print("OOD", {k: v for k, v in comparison.items() if k != "cases"})
    candidate_report = {
        "development_count": len(development), "regression_count": len(regression),
        "legacy": {**report["summary"], **quality(regression_rows, [r["shown"] for r in outputs])},
        "all_candidates": uniform_fit, "hard_negative_mining": candidate_fit,
        "deployed_hybrid": deployed_fit, "candidate_only_cases": candidate_outputs,
        "cases": deployed_outputs,
        "notes": "Five-fold query-level development OOF; previously inspected regression, not independent or mobile end-to-end evidence.",
    }
    (OUT / "candidate_calibration_results.json").write_text(
        json.dumps(candidate_report, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps({k: v["summary"] if "summary" in v else v for k, v in candidate_report.items() if k in ("legacy", "all_candidates", "hard_negative_mining", "deployed_hybrid")}, indent=2))
    # Atomic replacement per file; a mismatched pair fails hash validation.
    for name, content in [
        ("prototypes.f16", binary),
        ("index.json", (json.dumps(metadata, ensure_ascii=False, separators=(",", ":"))+"\n").encode()),
    ]:
        tmp = ASSETS / (name + ".tmp")
        tmp.write_bytes(content)
        os.replace(tmp, ASSETS / name)
    parity = [
        {
            "id": r["id"], "vector": parity_vectors[r["id"]],
            "sparse": r["sparse_scores"], "dense": dict(zip(ids, r["dense"])),
            "confidence": r["confidence"], "shown": r["shown"],
            "candidate_confidences": r["candidate_confidences"],
            "ood": r["ood"], "ood_similarity": r["ood_similarity"],
        }
        for r in gated if r["id"] in parity_vectors
    ]
    (ROOT / "test/support/bge_prototype_parity.json").write_text(
        json.dumps(parity, ensure_ascii=False, separators=(",", ":")) + "\n"
    )
    check()
    print(json.dumps({k:v for k,v in report.items() if k not in ("cases", "calibration")}, ensure_ascii=False, indent=2))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--check", action="store_true")
    p.add_argument("--dart", default=shutil.which("dart") or "dart")
    p.add_argument("--cache-dir", default=str(OUT / "hf_cache/hub"))
    selection = p.add_mutually_exclusive_group()
    selection.add_argument("--fixed-policy", nargs=3, type=float,
                   metavar=("ALPHA", "THRESHOLD", "MARGIN"),
                   help="Refit classifier with an explicitly specified decision policy")
    selection.add_argument("--reselect-policy", action="store_true",
                   help="Reselect fusion/threshold/margin on development data instead of retaining the deployed policy")
    p.add_argument("--allow-download", action="store_true",
                   help="Explicitly allow download of the pinned upstream model if not cached")
    args = p.parse_args()
    # Incremental KB edits should not unexpectedly change the user-facing
    # decision policy. Refit weights, but retain the current operating point
    # unless the developer explicitly requests a new selection.
    if not args.check and not args.reselect_policy and args.fixed_policy is None:
        index = ASSETS / "index.json"
        if index.exists():
            previous = read(index)
            if previous.get("version") in (2, 3, VERSION) and previous.get("model_revision") == REVISION:
                policy = previous["policy"]
                args.fixed_policy = [policy["alpha"], policy["probability_threshold"], policy["margin"]]
                print("Retaining deployed decision policy:", args.fixed_policy)
    if args.fixed_policy is not None:
        alpha, threshold, margin = args.fixed_policy
        if not all(math.isfinite(v) for v in args.fixed_policy) or not (
            alpha >= 0 and 0 <= threshold <= 1 and margin >= 0
        ):
            p.error("Invalid fixed policy values")
    if args.check:
        check()
    else:
        build(args)


if __name__ == "__main__":
    main()
