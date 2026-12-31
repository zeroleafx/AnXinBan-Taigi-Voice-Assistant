import 'dart:math';

/// Small, domain-specific sparse concept vectors. Synonymous Mandarin and
/// Taiwanese surface forms share one dimension. No learned language model,
/// network access, or user history is required.
class SemanticGuideIndex {
  SemanticGuideIndex({
    required Map<String, List<String>> aliases,
    required Map<String, List<List<String>>> profiles,
  }) : _aliases = {
         for (final entry in aliases.entries)
           entry.key: entry.value
               .map(normalize)
               .where((s) => s.isNotEmpty)
               .toSet()
               .toList(growable: false),
       },
       _profiles = {
         for (final entry in profiles.entries)
           entry.key: [for (final profile in entry.value) profile.toSet()],
       } {
    final frequency = <String, int>{};
    for (final profiles in _profiles.values) {
      for (final concept in profiles.expand((p) => p).toSet()) {
        frequency.update(concept, (n) => n + 1, ifAbsent: () => 1);
      }
      for (final profile in profiles) {
        if (profile.length < 2 ||
            profile.any((id) => !_aliases.containsKey(id))) {
          throw const FormatException('invalid semantic profile');
        }
      }
    }
    _weights = {
      for (final id in _aliases.keys)
        id: 1 + log((_profiles.length + 1) / ((frequency[id] ?? 0) + 1)),
    };
  }

  factory SemanticGuideIndex.fromJson(Map<String, dynamic> json) =>
      SemanticGuideIndex(
        aliases: {
          for (final entry in (json['concepts'] as Map? ?? {}).entries)
            entry.key as String: List<String>.from(entry.value as List),
        },
        profiles: {
          for (final guide in json['guides'] as List)
            if (guide['semantic'] != null)
              guide['id'] as String: [
                for (final profile in guide['semantic'] as List)
                  List<String>.from(profile as List),
              ],
        },
      );

  final Map<String, List<String>> _aliases;
  final Map<String, List<Set<String>>> _profiles;
  late final Map<String, double> _weights;

  static String normalize(String text) =>
      text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u3400-\u9fff]'), '');

  /// Prefer longer expressions when aliases overlap (e.g. a received photo
  /// must not be mistaken for sending a photo). Partial overlaps are allowed
  /// when they capture separate concepts, such as adjusting brightness.
  Set<String> concepts(String input) {
    final text = normalize(input);
    final hits = <({String id, int start, int length})>[];
    for (final entry in _aliases.entries) {
      for (final word in entry.value) {
        var i = text.indexOf(word);
        while (i >= 0) {
          hits.add((id: entry.key, start: i, length: word.length));
          i = text.indexOf(word, i + word.length);
        }
      }
    }
    hits.sort((a, b) {
      final order = b.length.compareTo(a.length);
      return order == 0 ? a.start.compareTo(b.start) : order;
    });
    final chosen = <String>{};
    final spans = <({int start, int end})>[];
    for (final hit in hits) {
      final end = hit.start + hit.length;
      // Suppress nested aliases ("傳" inside "傳來"). Partial overlap is
      // allowed ("調亮" + "亮度") to preserve both action and target.
      if (spans.any((span) => span.start <= hit.start && span.end >= end)) {
        continue;
      }
      spans.add((start: hit.start, end: end));
      chosen.add(hit.id);
    }
    return chosen;
  }

  double _mass(Iterable<String> ids) =>
      ids.fold(0.0, (sum, id) => sum + pow(_weights[id]!, 2));

  /// Each profile requires a complete conjunction of at least two distinct
  /// concepts. IDF-weighted cosine similarity rewards relevant context while
  /// missing concepts cause rejection. Scores are heuristic, not probabilities.
  Map<String, int> rank(String input, {String? requireConcept}) {
    final query = concepts(input);
    if (query.length < 2) return {};
    final mass = _mass(query);
    final scores = <String, int>{};
    for (final entry in _profiles.entries) {
      for (final profile in entry.value) {
        if ((requireConcept != null && !profile.contains(requireConcept)) ||
            !query.containsAll(profile)) {
          continue;
        }
        final cosine = sqrt(_mass(profile) / mass);
        if (cosine < .58) continue;
        final score = min(88, (32 + 20 * cosine + 9 * profile.length).round());
        scores[entry.key] = max(scores[entry.key] ?? 0, score);
      }
    }
    return scores;
  }
}
