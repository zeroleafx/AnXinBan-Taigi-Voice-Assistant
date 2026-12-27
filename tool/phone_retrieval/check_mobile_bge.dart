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
    for (final score in decision.ranked) {
      if ((score.dense - (row['dense'][score.id] as num)).abs() > 1e-5) {
        throw StateError('Dense score mismatch: ${row['id']} / ${score.id}');
      }
    }
  }
  stdout.writeln(
    'BGE FP16 index: ${cases.length}/${cases.length} Dart/Python parity cases passed.',
  );
}
