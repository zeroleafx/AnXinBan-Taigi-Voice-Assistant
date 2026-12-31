// Offline replay of the production scope and ranking policies. No Flutter,
// ASR, command routing, or network access.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:an_xin_ban/bge_ranking_policy.dart';
import 'package:an_xin_ban/guide_scope.dart';

void main() {
  const root = 'build/phone_retrieval_benchmark';
  final report = jsonDecode(File('$root/ood_results.json').readAsStringSync());
  final policy = BgeRankingPolicy.parse(
    jsonDecode(File('assets/bge/index.json').readAsStringSync()),
    ByteData.sublistView(File('assets/bge/prototypes.f16').readAsBytesSync()),
  );
  final cases = report['cases'] as List;
  final changes = <String>[];
  final blocked = <String>[];
  for (final row in cases) {
    final decision = policy.evaluate(
      List<double>.from(row['vector'] as List),
      Map<String, int>.from(row['sparse'] as Map),
    )!;
    if (decision.outOfScope != row['ood'] ||
        jsonEncode(decision.shown) != jsonEncode(row['after'])) {
      throw StateError('OOD parity failed: ${row['text']}');
    }
    final excluded = GuideScope.classify(row['text']) != GuideScope.eligible;
    row['combined'] = excluded ? <String>[] : decision.shown;
    if (excluded || decision.outOfScope) blocked.add(row['text']);
    if (jsonEncode(row['before']) != jsonEncode(row['combined'])) {
      changes.add(row['text']);
    }
  }
  final known = cases.where((r) => r['expected'] != null).toList();
  final unknown = cases.where((r) => r['expected'] == null).toList();
  final results = <String, dynamic>{};
  for (final key in ['before', 'after', 'combined']) {
    results[key] = {
      'known': known.length,
      'unknown': unknown.length,
      'top1': known
          .where((r) => (r[key] as List).firstOrNull == r['expected'])
          .length,
      'top3': known
          .where((r) => (r[key] as List).contains(r['expected']))
          .length,
      'known_rejected': known.where((r) => (r[key] as List).isEmpty).length,
      'unknown_rejected': unknown.where((r) => (r[key] as List).isEmpty).length,
    };
  }
  results['changed'] = changes;
  results['excluded'] = blocked;
  final output = const JsonEncoder.withIndent('  ').convert(results);
  File('$root/ood_summary.json').writeAsStringSync(output);
  stdout.writeln(output);
}
