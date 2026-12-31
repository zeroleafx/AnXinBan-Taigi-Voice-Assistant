// Shared reporting for the pure index probe and the Flutter retrieval benchmark.
import 'dart:convert';
import 'dart:io';

typedef Retrieval = List<String> Function(String query);

List<Map<String, dynamic>> loadCases() {
  final rows = (jsonDecode(
    File('tool/phone_retrieval/cases.json').readAsStringSync(),
  ) as List).cast<Map<String, dynamic>>();
  final ids = <String>{};
  final texts = <String>{};
  final records =
      (jsonDecode(
            File('assets/phone_knowledge/guides.json').readAsStringSync(),
          )['guides']
          as List);
  final guides = records.map((g) => g['id']).toSet();
  String normalize(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u3400-\u9fff]'), '');
  final questions = {
    for (final g in records)
      for (final q in g['questions'] as List) normalize(q as String),
  };
  for (final row in rows) {
    if (!ids.add(row['id']) ||
        !texts.add(row['text']) ||
        !const {'test', 'calibration'}.contains(row['split']) ||
        (row['expected'] != null && !guides.contains(row['expected']))) {
      throw FormatException('Invalid benchmark row: $row');
    }
    row['exact_example_overlap'] = questions.contains(
      normalize(row['text'] as String),
    );
  }
  return rows;
}

Map<String, dynamic> summarize(List<Map<String, dynamic>> rows) {
  final known = rows.where((r) => r['expected'] != null).toList();
  final unknown = rows.where((r) => r['expected'] == null).toList();
  final timings = rows.map((r) => r['latency_us'] as int).toList()..sort();
  int percentile(double p) => timings[((timings.length - 1) * p).ceil()];
  int count(
    Iterable<Map<String, dynamic>> rs,
    bool Function(Map<String, dynamic>) fn,
  ) => rs.where(fn).length;
  return {
    'known': known.length,
    'unknown': unknown.length,
    'top1': count(
      known,
      (r) => (r['shown'] as List).firstOrNull == r['expected'],
    ),
    'top3': count(known, (r) => (r['shown'] as List).contains(r['expected'])),
    'known_rejected': count(known, (r) => (r['shown'] as List).isEmpty),
    'unknown_rejected': count(unknown, (r) => (r['shown'] as List).isEmpty),
    'wrong_single': count(
      rows,
      (r) =>
          (r['shown'] as List).length == 1 &&
          (r['shown'] as List).single != r['expected'],
    ),
    'p50_us': percentile(.5),
    'p95_us': percentile(.95),
  };
}

void benchmark(Map<String, Retrieval> methods, String filename) {
  final cases = loadCases();
  final rows = <Map<String, dynamic>>[];
  for (final entry in methods.entries) {
    for (final row in cases) {
      final query = row['text'] as String;
      entry.value(query); // warm-up, excluded
      final watch = Stopwatch()..start();
      final shown = entry.value(query);
      watch.stop();
      rows.add({
        ...row,
        'method': entry.key,
        'shown': shown,
        'latency_us': watch.elapsedMicroseconds,
      });
    }
  }
  final summaries = {
    for (final method in methods.keys)
      method: {
        'test_without_exact_examples': summarize(
          rows
              .where(
                (r) =>
                    r['method'] == method &&
                    r['split'] == 'test' &&
                    r['exact_example_overlap'] == false,
              )
              .toList(),
        ),
        for (final split in ['calibration', 'test'])
          split: summarize(
            rows
                .where((r) => r['method'] == method && r['split'] == split)
                .toList(),
          ),
      },
  };
  final path = File('build/phone_retrieval_benchmark/$filename');
  path.parent.createSync(recursive: true);
  path.writeAsStringSync(
    const JsonEncoder.withIndent('  ')
        .convert({'summary': summaries, 'cases': rows}),
  );
  stdout.writeln(const JsonEncoder.withIndent('  ').convert(summaries));
}
