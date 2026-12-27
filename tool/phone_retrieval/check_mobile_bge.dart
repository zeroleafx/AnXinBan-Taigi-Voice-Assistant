// Standalone Dart/Python parity check. No Flutter engine or ML model needed.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../lib/bge_ranking_policy.dart';

void main() {
  final policy = BgeRankingPolicy.parse(
    jsonDecode(File('assets/bge/index.json').readAsStringSync())
        as Map<String, dynamic>,
    ByteData.sublistView(File('assets/bge/prototypes.f16').readAsBytesSync()),
  );
  final cases = jsonDecode(
    File('test/support/bge_prototype_parity.json').readAsStringSync(),
  ) as List;
  if (cases.isEmpty) throw StateError('No parity fixtures');
  for (final row in cases) {
    final embedding = (row['vector'] as List)
        .map((x) => (x as num).toDouble())
        .toList();
    final decision = policy.evaluate(
      embedding,
      Map<String, int>.from(row['sparse'] as Map),
    )!;
    if (jsonEncode(decision.shown) != jsonEncode(row['shown']) ||
        (decision.confidence - (row['confidence'] as num)).abs() > 1e-5) {
      throw StateError('Ranking or confidence mismatch: ${row['id']}');
    }
    final expected = row['candidate_confidences'] as Map;
    if (decision.candidateConfidences.length != expected.length) {
      throw StateError('Candidate count mismatch: ${row['id']}');
    }
    for (final entry in decision.candidateConfidences.entries) {
      if ((entry.value - (expected[entry.key] as num)).abs() > 1e-5) {
        throw StateError(
          'Candidate probability mismatch: ${row['id']} / ${entry.key}',
        );
      }
    }
    if (decision.shown.any(
      (id) =>
          decision.candidateConfidences[id]! <
          policy.thresholdFor(decision, id),
    )) {
      throw StateError('Uncalibrated candidate shown: ${row['id']}');
    }
    for (final score in decision.ranked) {
      if ((score.dense - (row['dense'][score.id] as num)).abs() > 1e-5) {
        throw StateError('Dense score mismatch: ${row['id']} / ${score.id}');
      }
    }
  }
  final reported = jsonDecode(
    File('test/support/bge_routing_conflicts.json').readAsStringSync(),
  ) as List;
  for (final row in reported) {
    final embedding = (row['vector'] as List)
        .map((x) => (x as num).toDouble())
        .toList();
    final shown = policy.rank(
      embedding,
      Map<String, int>.from(row['sparse'] as Map),
    );
    if (shown.firstOrNull != row['expected']) {
      throw StateError('Reported routing regression: ${row['expected']}');
    }
  }
  stdout.writeln(
    'Packaged LiteRT query fixtures: ${reported.length}/${reported.length} passed.',
  );
  stdout.writeln(
    'BGE FP16 index: ${cases.length}/${cases.length} Dart/Python parity cases passed.',
  );
}
