# Local Phone Knowledge Base

The initial, versioned knowledge file is `assets/phone_knowledge/guides.json`.
It ships with the app and is read-only at runtime; it does not require Supabase,
an embedding model, internet access, or an LLM. Add a guide by extending the
JSON with a unique id, displayed title, Taiwanese POJ pronunciation, normalized
topic keywords, example questions, platform-specific steps (or common steps),
and source URLs. Rebuild the app to publish changes.

The current eleven topics cover Wi-Fi connection and troubleshooting, Bluetooth,
volume, brightness, text size, LINE photos, flashlight, accidental airplane mode,
mobile data, and message/network recovery. Each step has local reference symbols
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
The search ranks exact question examples, topic anchors and conservative
phonetic matches. Near-tied matches are presented as choices; unrelated
requests are not answered with fabricated instructions. The guide is a
scrollable, step-by-step text/voice view; it does not change system settings,
collect passwords or send anything. It works when personalization is disabled.
Say "手機操作教學" to browse the library. Say "Wi-Fi 怎麼連" for a direct guide.

Run `flutter test test/phone_knowledge_test.dart` plus existing assistant and
voice tests. No measured recognition accuracy or real-device coverage is
claimed. Future versions may add verified guides, content updates with version
validation, semantic retrieval, and an explicitly opted-in cloud fallback.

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
