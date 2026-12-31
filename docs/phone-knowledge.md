# Local Phone Knowledge Base

The initial, versioned knowledge file is `assets/phone_knowledge/guides.json`.
It ships with the app and is read-only at runtime; it does not require Supabase,
an embedding model, internet access, or an LLM. Add a guide by extending the
JSON with a unique id, displayed title, Taiwanese POJ pronunciation, normalized
topic keywords, example questions, platform-specific steps (or common steps),
and source URLs. Rebuild the app to publish changes.

The current 29 topics cover Wi-Fi connection and troubleshooting, Bluetooth,
volume, brightness, text size, LINE photo sending, flashlight, accidental
airplane mode, mobile data, message/network recovery, home screen, app switching,
finding and installing apps, downloaded files, local photos, received LINE
photos, QR codes, copying and pasting, app permissions, phone accounts,
verification-code safety, screenshots, finding Settings, LINE voice/video
calls, LINE voice messages, a phone that makes no sound or does not ring, and
full storage. Each step has local reference symbols
and plain-language button labels; switch examples are illustrative, not live device
state. Optional interactive exercises let the user identify buttons, simulate
switches, and practice a slider without changing actual settings. The offline
prompt opens local context-aware diagnosis.
It never automatically changes connectivity or resends a message. Android menu names
vary by manufacturer and OS version. The content is paraphrased from linked
official documentation; it does not reproduce screenshots. POJ speech and
real-device navigation require native-speaker/device validation.

Explicit question routing runs after scam/safety priority and before ordinary
command/fuzzy matching; direct commands keep their original behavior.
Implicit requests to find or view something can also retrieve a guide when no
direct command is recognized (or the broad “want to see” video pattern is
ambiguous) and a full semantic profile matches. Plain problem statements such
as "我家裡的網路接不到" also reach the local index even without question
words: an unresolved command must match a complete fault-bearing guide
profile before it is routed to troubleshooting. Unmatched statements return to
the original command/intent path. Sensitive
requests are excluded; verification-code education is limited to explicit
approved questions, with scam handling still taking priority.

## Hybrid semantic retrieval

The JSON contains a shared dictionary of 51 domain concepts (`concepts`);
each guide declares alternative concept sets (`semantic`). Mandarin and
Taiwanese variants map to the same conceptual dimension. Longer aliases
suppress nested aliases. The in-memory index uses inverse guide frequency
weights and cosine similarity over sparse binary concept vectors, requiring
at least two distinct concepts and complete profile coverage. Exact question
examples rank first; semantic, keyword and conservative phonetic scores are
combined with max, and near-tied matches are shown for selection. Unrelated
requests are rejected rather than answered with invented instructions.

These are manually curated domain concepts, not learned neural embeddings.
The answer is a retrieved, authored tutorial, not LLM-generated text. This
is a local retrieval layer for possible future RAG, not an unrestricted
generative RAG system. New concepts and profiles can be added in the same JSON.
The library is read-only and the index is built in memory; nothing accumulates
with usage. The current JSON is 118,798 bytes, about 18,670
bytes gzip-compressed; this is not a measurement of final APK/IPA size.
The sparse baseline itself needs no extra model or vector database. See the experimental BGE extension below.

For evaluation, use `includeSemantic: false` to compare the lexical/phonetic
baseline with hybrid retrieval on the same questions. Tests cover paraphrases,
overlapping aliases, rejection and implicit-help routing; the development
smoke cases are not an independent accuracy benchmark. The guide is a
scrollable, step-by-step text/voice view; it does not change system settings,
collect passwords or send anything. It works when personalization is disabled.
Say "手機操作教學" to browse the library. Say "Wi-Fi 怎麼連" for a direct guide.

Run `flutter test test/semantic_guide_index_test.dart test/phone_knowledge_test.dart`
plus existing assistant and voice tests. No measured ASR accuracy or real-device
coverage is claimed. Future versions may add verified guides, content updates
with version validation, held-out elderly-speaker evaluation, and an explicitly
opted-in cloud fallback.

## Context-aware network diagnosis

- The existing connectivity plugin reports a link type, not end-to-end internet
  reachability. No external probe or cloud access is needed.
- Android additionally reads airplane mode and Wi-Fi enabled flags through
  `anxinban/network` when available. The channel is read-only. A denied or
  unavailable reading is represented as unknown, never as false.
- iOS cannot read those flags reliably through public APIs. If no link is
  reported and airplane state is unknown, the user can identify the airplane
  symbol (yes/no/unsure). The decision policy in `lib/guide_network.dart`
  separates airplane guidance, Wi-Fi connection, and mobile-data guidance.
- An available link takes priority over airplane mode: Wi-Fi can remain
  usable in airplane mode. A link is not proof that LINE or the internet works.
- The guide refreshes on return to the foreground, connectivity changes,
  and explicit recheck. A changed diagnosis suggests the next steps without
  automatically restarting the original operation or sending a message.
- The mini exercises use local widget state only. They do not collect progress,
  change device settings, or prevent the user from continuing with the guide.

Run `flutter test test/phone_knowledge_test.dart test/guide_practice_test.dart`
and test airplane/Wi-Fi/mobile toggles on physical devices. Verify Android's
radio-state visibility on each target OS/device and the iOS manual fallback.

## Experimental mobile BGE fallback

The original sparse index above remains the first pass and works independently
of BGE. Unresolved utterances (including plain problem statements without
question words or phone-domain keywords) and ambiguous guide results can use
the packaged BGE-small-zh-v1.5 encoder on Android (LiteRT) and iOS (Core ML).
Triggering is based on command resolution and local guide results, with
existing safety and bounded-length exclusions rather than a positive keyword
whitelist. The existing explicit-help route can still disambiguate commands
that look like instructions. A recognized direct or fuzzy action, a unique
local guide, or an existing adaptive intent recommendation for unresolved
non-question speech takes priority. Unrelated unresolved speech can now reach
BGE too, so broader recall must be evaluated alongside false suggestions.
Calibration is unchanged and all neural suggestions still require a tap.
The app combines normalized CLS-vector cosine similarity with sparse support
and the experimental logistic calibration policy. A neural result is always
a selectable tutorial, never an automatic action. Direct commands and
scam/safety routing keep priority. If inference, index loading, or calibration
fails, the original local route remains available.

Each native platform packages its own model (approximately 26.5 MB Android,
24.4 MB iOS); the small shared vocabulary/index are bundled via Flutter.
The model uses fixed 512-token native inputs with masked padding and a
256-token query cap. Inference is on the existing serial speech queue, with
the large ASR model released first to avoid keeping both loaded. A subsequent
ASR call may therefore take longer to initialize. Native compilation/cache
can also add storage and cold-start overhead. No inference request leaves
the device and no usage records are collected by this feature.

See assets/bge/NOTICE.txt for model provenance. The multi-prototype index is
generated from the authored knowledge base, using up to ten distinct
representatives per guide: the combined document, the title/keyword summary,
and individual authored questions/optional `embedding_examples`.
Embedding-only examples do not become fixed keyword or exact-question rules.
Query-like prototypes use the BGE query instruction. The compact, little-endian FP16 vector file is decoded and
normalized once into Float32Lists. One BGE query embedding is compared against
all prototypes; the guide score is 0.8 times its highest cosine plus 0.2 times
its second-highest cosine (one prototype uses its own score twice). Sparse
fusion and the same seven class-agnostic confidence features are calculated
at guide level, not per prototype. The first result retains its seven-feature
correctness calibrator. The remaining top-five fused guide candidates are
independently scored by a second eight-feature logistic model trained on
high-ranked false matches (hard negatives); only individually accepted
alternatives are shown, at most two. No additional encoder inference, model
weights update or user-data upload occurs. A rejected first result still
falls back to the existing recovery UI. If the sentence asks something, that
screen has a **看看相關教學** button, which lists the three closest guides on
request whatever their confidence. The candidate threshold is selected
using query-grouped development OOF predictions at build time.

### Rebuilding the index when adding guides

From the project root, install the offline builder dependencies (Python
`sentence-transformers`, `numpy`, `scikit-learn` and a working Dart SDK).
Run:

```sh
python tool/phone_retrieval/export_mobile_bge.py
python tool/phone_retrieval/export_mobile_bge.py --check
dart tool/phone_retrieval/check_mobile_bge.dart
```

The default model cache is `build/phone_retrieval_benchmark/hf_cache/hub`;
use `--cache-dir` for another Hugging Face cache or explicitly opt in with
`--allow-download` on the first run. `--dart /path/to/dart` can select
an existing Dart SDK directly. The builder regenerates real sparse scores,
builds the FP16 index, refits the calibration (retaining the deployed decision threshold, fusion
weight and historical baseline margin by default), refits the mined
candidate model and its secondary cutoff, and writes `index.json`,
`prototypes.f16` and the Dart/Python parity fixture. It needs no prior report
or manually enumerated guide IDs. New guides without positive development
examples are flagged, but do not prevent vector generation; collect validated
examples for those guides before relying on the calibrator. If a guide is
removed, update labeled cases that refer to it.

CI runs the lightweight standard-library `--check` command and fails on
stale corpus/calibration/vocabulary hashes, invalid metadata, or a mismatched
binary. The app separately verifies the corpus, vocabulary and vector hashes
before using BGE. Keep the generated artifacts committed alongside guide
changes. Use `--reselect-policy` only when intentionally re-evaluating the
operating point on development cases; `--fixed-policy ALPHA THRESHOLD MARGIN`
can explicitly preserve a particular deployed decision policy. The build-time
regeneration is one explicit command, not an automatic model download or
rerun on the phone. No usage-dependent accumulation occurs.

Current index: 29 guides, 195 prototypes, 199,680 vector bytes (195 KiB).
The current calibrator was fitted on synthetic/development questions; the
desktop benchmark is not evidence of real older-adult or mobile-device accuracy.


### Model attribution and reproducibility

The BGE encoder is based on the pretrained BAAI model, not trained by the
AnXinBan team. The mobile artifacts are third-party LiteRT/Core ML conversions.
The project's guide corpus, retrieval pipeline, and calibration are separate
from the pretrained encoder.

- Paper: Xiao et al. (2024), [C-Pack: Packed Resources For General Chinese
  Embeddings](https://doi.org/10.1145/3626772.3657878), SIGIR 2024, 641–649.
- Upstream: [BAAI/bge-small-zh-v1.5](https://huggingface.co/BAAI/bge-small-zh-v1.5),
  MIT.
- Mobile conversion: [zhufucdev/BAAI-bge-small-zh-v1.5](https://huggingface.co/zhufucdev/BAAI-bge-small-zh-v1.5),
  Apache-2.0 as declared by the conversion repository.

Full attribution, pinned revisions, license texts, and reusable BibTeX are
included in `assets/bge/NOTICE.txt`, `assets/bge/LICENSE-MIT.txt`,
`assets/bge/LICENSE-APACHE.txt`, and `assets/bge/CITATION.bib`. These files
are included in both Flutter mobile builds via the existing assets/bge/
asset declaration. Verify the packaged notices in the release build.


Historical single-prototype routing-change smoke probe (desktop LiteRT,
packaged Android model, Dart tokenizer and sparse concept scores, previous
calibration threshold 0.45):
"字太細看不清楚" ranked text_size at 0.464 and was accepted; "這頁的字實在太細"
ranked text_size at 0.346 and was rejected; "今天心情不錯" and "冷氣怎麼修"
were rejected at 0.212 and 0.218. These are exploratory text-only cases, not
end-to-end app results or an independent benchmark. The new router still
needs Flutter tests and physical-device verification.
