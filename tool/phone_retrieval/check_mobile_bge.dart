// Standalone Dart/Python parity check. No Flutter engine or ML model needed.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:an_xin_ban/bge_ranking_policy.dart';
import 'package:an_xin_ban/guide_scope.dart';

void main() {
  for (final entry in {
    '電視沒聲音': GuideScope.otherDevice,
    '冰箱空間不夠怎麼辦': GuideScope.otherDevice,
    '我的 Wi-Fi 連好了，謝謝': GuideScope.resolved,
    '手機沒聲音': GuideScope.eligible,
    '手機空間不夠': GuideScope.eligible,
    '電視怎麼連手機': GuideScope.eligible,
    'Wi-Fi連好了還是不能傳訊息': GuideScope.eligible,
    '藍牙連上了嗎': GuideScope.eligible,
    'Wi-Fi 連好了？': GuideScope.eligible,
  }.entries) {
    if (GuideScope.classify(entry.key) != entry.value) {
      throw StateError('Scope regression: ${entry.key}');
    }
  }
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
    if (decision.outOfScope != row['ood'] ||
        (decision.nearestNegative - (row['ood_similarity'] as num)).abs() >
            1e-5) {
      throw StateError('OOD parity mismatch: ${row['id']}');
    }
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
