// Exports actual Dart sparse scores (not a Python reimplementation).
import 'dart:convert';
import 'dart:io';

import '../../lib/semantic_guide_index.dart';

void main() {
  final knowledge = jsonDecode(
    File('assets/phone_knowledge/guides.json').readAsStringSync(),
  );
  final index = SemanticGuideIndex.fromJson(knowledge);
  final old = (jsonDecode(
    File('tool/phone_retrieval/cases.json').readAsStringSync(),
  ) as List).cast<Map<String, dynamic>>();
  final fresh = (jsonDecode(
    File('tool/phone_retrieval/calibration_test_v2.json').readAsStringSync(),
  ) as List).cast<Map<String, dynamic>>();
  final seen = <String>{};
  final texts = <String>{};
  final evidence = <Map<String, dynamic>>[];
  for (final row in [...old, ...fresh]) {
    final q = row['text'] as String;
    if (!seen.add(row['id']) || !texts.add(q)) {
      throw FormatException('Duplicate query: $row');
    }
    index.rank(q); // Warm-up excluded.
    final watch = Stopwatch()..start();
    final scores = index.rank(q);
    watch.stop();
    evidence.add({
      ...row,
      'sparse_scores': scores,
      'sparse_latency_us': watch.elapsedMicroseconds,
    });
  }
  final output = File('build/phone_retrieval_benchmark/hybrid_evidence.json');
  output.parent.createSync(recursive: true);
  output.writeAsStringSync(jsonEncode(evidence));
  stdout.writeln('Exported ${evidence.length} sparse evidence rows.');
}
