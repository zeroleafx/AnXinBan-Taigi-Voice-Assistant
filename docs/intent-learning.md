# Hybrid adaptive intent learning

The existing deterministic command parser and safety/scam checks retain priority.
An unresolved utterance can enter manual operation selection even when learning
is disabled. Only reading and updating the personalized model requires local
learning consent (and family learning enabled in paired mode). Safety-
sensitive fuzzy matches also retain priority. The first version learns ten fixed
operations: volume, brightness, font size, magnifier, time, date and weather.

For each intent, compute features from its fixed examples and explicitly saved
short phrases: bias, maximum normalized Levenshtein similarity, maximum
Taiwanese/Mandarin phonetic similarity (SoundTable), and exact match. A
four-feature logistic classifier per intent ranks candidates. Independent
similarity gating precedes ranking; scores are not calibrated probabilities.
No inferred operation is executed without a tap. Selecting a different operation
and choosing **記住並執行** supplies a positive label for that intent and
negative labels for the other offered intents. Bounded SGD updates the respective
weights with a small regularization term toward the fixed prior. Exact remembered
phrases take precedence over the learned ranker, but not the deterministic parser.
Only explicitly remembered mappings are persisted; **只執行這次** and cancel
do not train. A mistaken remembered mapping can be replaced through **選擇其他操作**.

## Storage and control

One secure-storage record per profile, max 80 recent phrases of 3–24 Han
characters, and 40 classifier weights. Digits and selected negation/sensitive
patterns are rejected. User-entered phrases are not uploaded. The existing
Supabase family learning toggle/reset controls local intent learning too;
no schema changes or deployments are required. Per-intent history is local,
not synced between devices. Existing privacy controls clear phrases and weights.

## Validation

Run `flutter test test/intent_learning_test.dart test/assistant_controller_test.dart test/privacy_page_test.dart test/taigi_phrases_test.dart`.
For an on-device check, enable local personalization and utter an unsupported
short phrase (e.g. "報一下鐘頭"; first check the ASR transcript). Select other
operations > time/weather > time > remember and execute. Repeat the same phrase,
confirm the proposed operation, then correct it or reset learning.

Synthetic tests cover ranking, phonetic variations, bounded memory, manual
correction, one-time execution, consent, and cancellation. Real speech accuracy,
calibrated confidence, latency and battery impact are not yet measured.
