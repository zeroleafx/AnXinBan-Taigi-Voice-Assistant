# Local Phone Knowledge Base

The initial, versioned knowledge file is `assets/phone_knowledge/guides.json`.
It ships with the app and is read-only at runtime; it does not require Supabase,
an embedding model, internet access, or an LLM. Add a guide by extending the
JSON with a unique id, displayed title, Taiwanese POJ pronunciation, normalized
topic keywords, example questions, platform-specific steps (or common steps),
and source URLs. Rebuild the app to publish changes.

The current 24 topics cover Wi-Fi connection and troubleshooting, Bluetooth,
volume, brightness, text size, LINE photo sending, flashlight, accidental
airplane mode, mobile data, message/network recovery, home screen, app switching,
finding and installing apps, downloaded files, local photos, received LINE
photos, QR codes, copying and pasting, app permissions, phone accounts,
verification-code safety, and screenshots. Each step has local reference symbols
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

The JSON contains a shared dictionary of 42 domain concepts (`concepts`);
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
with usage. The current JSON is 89,810 bytes (previously 40,678), about 13,467
bytes gzip-compressed; this is not a measurement of final APK/IPA size.
No extra model or vector database is bundled.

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
