# Phone knowledge retrieval benchmark

Run from the repository root. This is an offline text retrieval experiment,
not an ASR, live-device, safety or human-participant evaluation. It does not
change the app or the knowledge base.

## Dataset

`tool/phone_retrieval/cases.json` contains 96 manually authored, synthetic
queries: calibration = 24 known + 8 unknown; test = 48 known + 16 unknown.
All 24 guide IDs appear in both splits. Unknown includes direct commands,
sensitive requests, unsupported tasks and conversational statements (these
should not produce a guide). Categories include Mandarin, Taiwanese-Mandarin
mix, paraphrases, problem statements and simulated ASR errors. No real elderly
speaker recordings are used. Some cases intentionally reproduce previously
reported problems or supported exact education queries; this is not an
independent population benchmark. The JSON flags exact-question overlap in
reports, with a separate test subset excluding it. Do not revise the guides,
model or thresholds using test errors and then report the same split as held-out.

## Run

1. Pure Dart probe of the actual sparse semantic index, without the app's
   question/fault gates, keywords or phonetics. No Flutter engine needed:

   ```sh
   dart tool/phone_retrieval/sparse_probe.dart
   ```

2. Actual shipping `PhoneKnowledgeBase.search` methods, using iOS guide
   availability and the bundled pronunciation table. Requires Flutter SDK:

   ```sh
   ANXIN_PHONE_BENCH=1 flutter test test/phone_retrieval_benchmark_test.dart -r expanded
   ```

   Methods: keyword (includes exact examples), keyword + phonetics,
   hybrid sparse (the actual app search path). This measures the knowledge
   retrieval component, not AssistantController/scam detection, device actions,
   ASR, or actual on-screen guidance.

3. Neural baseline: existing Python environment or a virtualenv with
   `sentence-transformers` installed. Allow a model download explicitly on
   first run (or supply a local cached BGE-compatible model directory with
   `--model`). Only model files are downloaded; queries are encoded locally.

   ```sh
   python tool/phone_retrieval/neural_benchmark.py --allow-download
   ```

   The default model is BAAI/bge-small-zh-v1.5, CPU, PyTorch FP32, not quantized
   mobile ONNX. The benchmark encodes one document per guide using its title,
   keywords and example questions, and uses the BGE query prefix, normalized
   embeddings and cosine similarity. The threshold and near-tie margin are
   selected only on the calibration set, maximizing balanced known Top-1
   and unknown rejection, then evaluated unchanged on the test set.
   If Flutter baselines already exist, it also simulates sparse-first neural
   fallback (only when sparse produces no guide). The simulation does **not**
   enforce the production safety router: never deploy it as-is. It may produce
   candidates for direct and sensitive requests; these count as errors.

## Results and interpretation

JSON files in ignored `build/phone_retrieval_benchmark/`:
`sparse_probe.json`, `app_baselines.json`, `neural_results.json`. Each
has per-query outputs and separate calibration/test summaries.

- Top-1 and Top-3: correct guide among the first / up to three shown candidates,
  divided by known cases, so an empty result is a miss.
- Unknown rejection: empty result divided by unknown cases.
- Wrong single: exactly one incorrect guide, including false positive on an
  unknown; this is not an executed phone action.
- Known rejected: a supported query with no candidates.
- Warm latency: per-query retrieval time, p50/p95, excludes initial load and
  offline document encoding. Dart and Python numbers are host process values,
  **not** phone latency. Cascade timing is the sum of measured component times.
- Neural report also records model load time, parameter bytes, and peak RSS of
  the Python process (including runtime). It is not final model file size or
  on-device peak memory. Measure INT8 model size, cold/warm latency and peak
  memory on both physical iOS/Android devices separately before shipping.

Initial local run of the pure sparse index, unmodified from the app:
test Top-1 22/48 (45.8%), Top-3 24/48 (50.0%), unknown rejected 13/16
(81.3%); 20 known queries were rejected. This intentionally excludes lexical
and phonetic retrieval and app gates, so it is **not** the current full hybrid
system accuracy. Test cases without exact-example overlap: Top-1 22/46,
Top-3 24/46. Flutter baselines remain pending due to SDK cache permissions.

## First BGE run (desktop CPU, FP32)

Model revision `7999e1d3359715c523056ef9478215996d62a620`, cached under
`build/phone_retrieval_benchmark/hf_cache/`. Calibration selected cosine
threshold 0.70 and near-tie margin 0.02. On the 64 test cases:

| Method | Shown Top-1 | Shown Top-3 | Unknown rejected |
| --- | ---: | ---: | ---: |
| Sparse index only | 22/48 | 24/48 | 13/16 |
| BGE with calibrated rejection | 4/48 | 4/48 | 15/16 |

BGE's **raw ranking before rejection** was Top-1 35/48 and Top-3 47/48.
44/48 known test questions were rejected under the frozen threshold, compared
with 8/24 on calibration. This is evidence that the current calibration and
document/query representation do not transfer well to these paraphrases, not
evidence that BGE cannot rank relevant guides. Raw rank is diagnostic only;
returning three results for every query would discard unknown rejection.

Measured warm p50 8.795 ms, p95 9.556 ms. FP32 parameter bytes: 95,815,680;
whole Python process peak RSS: 787,775,488 bytes. First model construction
took ~33 s including network download; do not treat it as offline load time.
These numbers are host measurements, not mobile INT8. No test-based threshold
retuning was performed. Assemble a new independent calibration/test set
before measuring changes to the retriever or rejection policy.

## Confidence calibration and Sparse + BGE fusion (v2)

The original 96 cases are now **development** data, because their results
were inspected. A new fixed synthetic evaluation set
`tool/phone_retrieval/calibration_test_v2.json` contains 48 supported and
24 unsupported queries. It was authored before the v2 run. All 24 guide
topics are represented; two approved exact verification-code questions
overlap the knowledge base. A separate report excludes those two cases.
Neither the new cases nor their outcomes are used to fit the model, select
fusion weights, choose the policy threshold, or update the knowledge base.

Run from the repo root using cached BGE (no network needed):

```sh
dart tool/phone_retrieval/hybrid_evidence.dart
HF_HOME="$PWD/build/phone_retrieval_benchmark/hf_cache" \
  HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 \
  python -B tool/phone_retrieval/calibrated_hybrid.py
```

Requires numpy, scikit-learn, sentence-transformers, and the cached model.
The Dart exporter calls the **actual** `SemanticGuideIndex.rank` and saves
per-guide scores. Python preserves the original BGE document representation.
Development-only grid search selects the sparse bonus (0.15). Fusion is
`BGE cosine + alpha * sparse_score / 100`. The standardized logistic
classifier estimates whether the first candidate is correct using dense
score, fused gap, relative dense score, and (for the hybrid) sparse support
and agreement. Five-fold out-of-fold development predictions are used to
choose the confidence threshold and candidate margin, optimizing the mean
of known Top-1 and unknown rejection. The final classifier is refit on all
96 development rows. Model parameters and per-query predictions are
exported in ignored `build/phone_retrieval_benchmark/calibrated_hybrid_results.json`.

Measured v2 results (same 72 new cases, desktop CPU; no threshold retuning
on this set):

| Method | Shown Top-1 (48) | Shown Top-3 (48) | Unknown rejected (24) | Known rejected (48) |
| --- | ---: | ---: | ---: | ---: |
| Sparse index only | 28 | 29 | 19 | 18 |
| BGE old 0.70 threshold | 9 | 9 | 24 | 38 |
| Calibrated BGE | 32 | 34 | 12 | 12 |
| Calibrated Sparse + BGE | 37 | 39 | 13 | 8 |

Before rejection, BGE ranked the correct guide first on 36/48 and in the
top three on 45/48. Fusion improved this to 43/48 and 48/48. After rejection,
fusion increased known Top-1 and coverage, but incorrectly returned a guide
for 11/24 unsupported cases, including 4/6 direct commands and 3/4 sensitive
cases. It is not safe to replace existing command/scam routing with this
experimental confidence policy. Brier (lower is better) for the calibrated
BGE and fused top-result correctness on the new test set was 0.1964 and
0.1834; 5-bin ECE was 0.1124 and 0.1073. These are small synthetic-set
estimates, not evidence of calibrated real-world probabilities.

Warm desktop p50 for calibrated Sparse + BGE was approximately 9 ms. The
neural model was FP32 and no mobile load, peak memory, or latency was
measured. The full Flutter Hybrid (keyword, phonetic, sparse, production
routing) is not represented: this experiment only fuses the raw sparse
index with BGE. All results are research-only; no App code was changed.


## Multi-prototype FP16 regression (v3)

`python tool/phone_retrieval/export_mobile_bge.py` regenerates the index and
calibrates the score distribution from the 96 original development cases.
It embeds each guide's aggregate text, title/keyword summary and individual
authored example questions (138 vectors across 24 topics), quantizes them to
FP16 and scores a topic with 0.8 × max cosine + 0.2 × second-highest cosine.
Fusion alpha (0.20), probability threshold (0.50) and margin (0.15) were
selected on development data, not on the regression cases. The previously
inspected v2 set is a regression comparison, **not an independent held-out
evaluation for this iteration**.

| Method | Raw Top-1 / 48 | Raw Top-3 / 48 | Shown Top-1 / 48 | Shown Top-3 / 48 | Unknown rejected / 24 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Single prototype + sparse | 43 | 48 | 37 | 39 | 13 |
| Multi-prototype FP16 + sparse | 42 | 47 | 38 | 40 | 16 |

Known rejections remain 8/48. Thus the combined calibrated system has a
modest regression improvement in displayed results and unknown rejection;
raw ranking slightly worsens. This comparison changes representation and
refits calibration, so it does not isolate the effect of prototypes alone.
The generator exports `build/phone_retrieval_benchmark/multi_prototype_results.json`
with per-case outputs and reliability metrics. Host FP32 query encoding with
FP16 stored vectors is not an end-to-end phone latency or accuracy benchmark.
Use new, independently authored/recorded data before claiming gains to judges.


## Action/guide collision regression (v4)

Reported screenshots exposed overly permissive command grammar: an embedded
travel verb was accepted as navigation, and an app mention with trailing
problem-description context was accepted as an open-app command. Whole-request
app grammar, anchored travel grammar, and rejection of unspecified destinations
allow these unresolved utterances to reach retrieval. Existing explicit app,
travel and LINE call commands retain their parser behavior.

The text-size and volume guides now include separate, diverse embedding-only
examples (146 total prototypes). The exact screenshot utterances were not
inserted as fixed questions or prototypes. The builder refits calibration
weights on development data while retaining the v3 deployed decision policy
(alpha 0.20, probability threshold 0.50, margin 0.15), rather than automatically
moving the operating point for a small guide edit. On the previously inspected
72-case v2 regression set: shown Top-1 37/48, Top-3 39/48, unknown rejection
16/24, known rejected 9/48. The last v3 results were 38/48, 40/48, 16/24,
8/48 respectively. A broad improvement is not established.

Desktop LiteRT using the packaged model, Dart tokenizer and FP16 ranker:
"手機最小聲要去哪裡" ranked volume first (confidence 0.504),
and "看訊息的時候要靠很近" ranked text_size first (0.556). Both passed the
unchanged threshold; additional candidates may still be shown. The fixed
regression fixtures contain those actual embeddings; these are targeted
development cases, not independently held-out or real-device results.


## Candidate-level calibration and hard negative mining (v5)

The frozen BGE encoder and 146 FP16 prototypes are unchanged from v4. The
candidate classifier uses eight dense/sparse/rank features, including margins
against other guides. For each of 96 development queries, mine up to five
distinct highest fused candidates and label each according to the expected
guide (all negative for unknown queries). This yields 480 training pairs:
71 positive and 409 hard negatives. The all-candidate ablation uses 2,304
pairs (72 positive, 2,232 negative). Five-fold stratified cross-validation
splits by **query**, not candidate; all threshold selection uses development
out-of-fold predictions. No encoder weights are updated.

| Method | Shown Top-1 / 48 | Shown Top-3 / 48 | Unknown rejected / 24 | Incorrect suggestions (count) |
| --- | ---: | ---: | ---: | ---: |
| Legacy v4 | 37 | 39 | 16 | 37 |
| Candidate model, all pairs | 35 | 35 | 16 | 10 |
| Candidate model, mined top five | 34 | 34 | 16 | 10 |
| Deployed hybrid (legacy first + mined alternatives) | 37 | 37 | 16 | 11 |

Incorrect suggestions count each displayed guide that differs from the
expected guide (all suggestions on unknown queries count as incorrect).
The standalone candidate model reduced unrelated options but rejected more
known queries and failed a targeted reported volume query. The conservative
hybrid retains the existing first-candidate decision and only shows extra
candidates if their independent confidence meets the development-selected
secondary threshold (0.15; cost objective grants one recovered correct
alternative the value of three incorrect alternatives). The secondary
threshold recovered one correct alternative with three wrong extras in
development OOF predictions. On the regression set, Top-3 dropped by two
while incorrect suggestions fell by 26/37 (70.3%). Wrong single suggestions
increased from 8 to 9; do not claim an overall accuracy improvement or
improved unknown rejection. Both previously reported LiteRT query fixtures
still retrieve the intended guide first, with no unrelated extras.

The builder exports candidate calibration ablations, OOF reliability,
threshold-selection details and case outputs to
`build/phone_retrieval_benchmark/candidate_calibration_results.json`.
This is the same previously inspected 72-case regression set, not an
independent test, not elderly speech recordings and not a full application
benchmark. Candidate pruning does not improve the underlying BGE recall.


## Five more guides

Finding Settings, LINE voice/video calls, LINE voice messages, no sound / not
ringing, and full storage were added (24 to 29 guides, 146 to 195 prototypes),
with 20 labelled and 8 unrelated development sentences. "手機沒聲音怎麼辦" now
opens the no-sound checklist instead of the volume guide. Calibration was refitted;
the decision policy is unchanged (0.20 / 0.50 / 0.15).

The app's whole routing on a desktop, with stored query vectors, before and after
(right guide shown, plus reachable through 看看相關教學):

| Sentences | Before | After |
| --- | ---: | ---: |
| Development, earlier guides (72) | 54 + 6 | 54 + 6 |
| v2 regression, earlier guides (48) | 37 + 6 | 37 + 5 |
| v2 regression, unrelated: a guide is shown (24) | 2 | 3 |
| Development, new guides (20) | - | 16 + 1 |

The wording of the new guides was adjusted after looking at these results, so
they are not an independent accuracy figure. Sentences about other appliances
("冰箱空間不夠怎麼辦", "電視沒聲音怎麼辦") can still list a phone guide; it needs a
tap and nothing opens by itself. The steps follow the linked official pages and
have not been walked through on a real iPhone or Android phone, and the Taiwanese
has not been checked by a native speaker.

## Tutorial OOD detection (29 guides, index schema 4)

Rebuild with the cached encoder, then replay the same 72 queries in Dart:

```sh
python tool/phone_retrieval/export_mobile_bge.py
dart tool/phone_retrieval/check_mobile_bge.dart
dart tool/phone_retrieval/benchmark_ood.dart
```

The exporter encodes 21 development examples labelled out_of_scope or
unrelated as per-row int8 prototypes (10,752 bytes before base64). It excludes
commands and safety examples. The Dart ranker reuses the existing query vector.
A veto requires cosine >= 0.70 and a lead over the best pooled guide score of
at least max(0.02, largest qualifying in-domain development gap + 0.001).
The current margin is 0.13681. The veto also hides related suggestions.
A separate text check before local guide lookup catches explicit other-device
subjects and resolved connectivity statements. Explicit phone contexts can
override the device check. Unique local hits bypass the neural step.

| Retrieval replay | Top-1 / 48 | Top-3 / 48 | Known rejected / 48 | Unknown rejected / 24 |
| --- | ---: | ---: | ---: | ---: |
| Previous hybrid | 36 | 36 | 9 | 15 |
| Semantic veto only | 36 | 36 | 9 | 15 |
| Semantic veto and text check | 36 | 36 | 9 | 18 |

All three additional rejections came from text rules written with knowledge
of these regression failures. Semantic vetoes applied to three already empty
direct results. The six remaining false suggestions are command/safety inputs
normally handled upstream. This replay does not measure full routing,
related-menu reachability, ASR or unseen users. Validate on fresh prompts
including mixed-device questions. See build/phone_retrieval_benchmark/ood_summary.json
for the Dart comparison and ood_results.json for host vectors and labels.
