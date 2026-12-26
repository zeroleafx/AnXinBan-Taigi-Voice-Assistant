import 'dart:math';

import 'contact_matcher.dart';
import 'sound_table.dart';
import 'voice_command.dart';

enum CallDecision { confirm, choose, clarify }

/// Ranking evidence, not an ASR probability. Only score shortlisted contacts.
double contactConfidence(
  String query,
  ContactEntry contact,
  int fuzzy, {
  SoundTable? sounds,
  bool? confirmedAlias,
  double? history,
}) {
  // A manually verified alias is an exact label even if the phone book
  // contains only the legal name.
  if (confirmedAlias == true) fuzzy = 10000;
  if (query.isEmpty || fuzzy <= 0) return 0;
  // Preserve the matcher's kinship equivalents and title stripping.
  var text = 0.0;
  double? phonetic;
  for (final raw in [contact.name, ?contact.nickname, ...contact.aliases]) {
    final label = normalizeTranscript(raw);
    if (label.isEmpty) continue;
    if (confirmedAlias == true || label == query) {
      text = 1;
      phonetic = 1;
      break;
    }
    text = max(text, _similarity(query, label));
    if (sounds == null) continue;
    final cost = sounds.alike(query, label, name: true);
    if (cost != null) {
      phonetic = max(phonetic ?? 0.0, 1 - cost / (10 * query.length));
    } else if (query.length >= 2 && label.length > query.length) {
      final part = sounds.within(query, label, name: true, heardIsPart: true);
      if (part != null) {
        phonetic = max(phonetic ?? 0.0, .85 - part / (10 * query.length));
      }
    }
    if (isNameEditScore(fuzzy)) {
      // The matcher's edit-distance fallback has a separate, weak score
      // range. Scale the cost by the longer name, including the gap.
      final edit = sounds.nameEditCost(query, label);
      if (edit != null) {
        phonetic = max(
          phonetic ?? 0,
          1 - edit / (10 * max(query.length, label.length)),
        );
      }
    }
  }
  final structural = fuzzy / 10000;
  // Reuse the original score as a floor for kinship and title matches.
  text = max(text, structural);
  final weighted =
      (4 * text +
          3 * (phonetic ?? 0) +
          (confirmedAlias == true ? 2 : 0) +
          (history ?? 0)) /
      (4 +
          (phonetic == null ? 0 : 3) +
          (confirmedAlias == null ? 0 : 2) +
          (history == null ? 0 : 1));
  return weighted.clamp(0.0, 1.0);
}

CallDecision decideCall(double first, double? second) {
  if (first < .60) return CallDecision.clarify;
  if (first >= .85 && (second == null || first - second >= .15 - 1e-9)) {
    return CallDecision.confirm;
  }
  return CallDecision.choose;
}

double _similarity(String a, String b) {
  final x = a.runes.toList(), y = b.runes.toList();
  if (x.length > 80 || y.length > 80) return 0;
  final row = List.generate(y.length + 1, (i) => i);
  for (var i = 0; i < x.length; i++) {
    var diagonal = row[0];
    row[0] = i + 1;
    for (var j = 0; j < y.length; j++) {
      final old = row[j + 1];
      row[j + 1] = min(min(old, row[j]) + 1, diagonal + (x[i] == y[j] ? 0 : 1));
      diagonal = old;
    }
  }
  return 1 - row.last / max(x.length, y.length);
}

/// Returns the actual choices offered by the call screen. An empty result
/// asks for clarification, a singleton still requires dial confirmation.
List<ContactEntry> confidenceChoices(
  String key,
  List<ContactEntry> candidates,
  Map<ContactEntry, int> scores, {
  Set<ContactEntry> assigned = const {},
  Map<ContactEntry, double>? history,
  SoundTable? sounds,
}) {
  if (candidates.isEmpty) return const [];
  final confidence = {
    for (final c in candidates)
      c: contactConfidence(
        key,
        c,
        scores[c] ?? 0,
        sounds: sounds,
        confirmedAlias: assigned.isEmpty ? null : assigned.contains(c),
        history: history?[c],
      ),
  };
  final ranked = candidates.indexed.toList()
    ..sort((a, b) {
      final order = confidence[b.$2]!.compareTo(confidence[a.$2]!);
      return order != 0 ? order : a.$1.compareTo(b.$1);
    });
  var found = [for (final (_, c) in ranked) c];
  // The caller asks for identity before offering to remember a title.
  // A previous selection alone must not eliminate other surname matches.
  if (assigned.isEmpty && needsTitleCheck(key, candidates)) return found;
  final decision = decideCall(
    confidence[found.first]!,
    found.length > 1 ? confidence[found[1]] : null,
  );
  if (decision == CallDecision.clarify) return const [];
  // Always preserve explicit corrections and competing homophones.
  final ambiguous =
      assigned.isNotEmpty ||
      found.any((c) => isNameEditScore(scores[c])) ||
      found.any(
        (c) => (scores[c] ?? 0) >= 7500 && matchContacts(key, [c]).isEmpty,
      );
  if (decision == CallDecision.confirm && !ambiguous) {
    found = found.take(1).toList();
  }

  return found;
}
