import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:an_xin_ban/contact_matcher.dart';
import 'package:an_xin_ban/contact_confidence.dart';
import 'package:an_xin_ban/call_feedback.dart';
import 'package:an_xin_ban/voice_command.dart';

import 'support/sounds.dart';

enum Method { exact, fuzzy, personalized, confidence, editRecovery }

typedef Scenario = (String, String, int?);
const names = [
  '王小明',
  '陳志明',
  '林美玲',
  '陳美齡',
  '爸爸',
  '媽媽',
  '兒子',
  '女兒',
  '阿宏',
  '阿鴻',
  '林老師',
  '林志豪',
  '張志豪',
  '李秀英',
  '王秀英',
  '陳怡君',
  '黃雅婷',
  '李小華',
  '陳小華',
  '王醫生',
];
final book = [
  for (final (i, name) in names.indexed)
    ContactEntry(
      name: name,
      numbers: ['000$i'],
      aliases: [if (i == 6) '大漢的', if (i == 7) '細漢的'],
    ),
];

// Fixed earlier calls, independent of the expected test results.
// Both a repeated intention and a change of intention are tested per query.
const prior = {'阿明': 1, '志豪': 12, '秀英': 14, '小華': 18, '阿宏': 9};
final cases = <Scenario>[
  for (final i in [0, 1, 2, 4, 6, 13, 11, 15]) ('exact', names[i], i),
  ('family', '阿爸', 4),
  ('family', '阿母', 5),
  ('family', '後生', 6),
  ('family', '查某囝', 7),
  ('alias', '大漢的', 6),
  ('alias', '細漢的', 7),
  ('partial', '小明', 0),
  ('partial', '雅婷', 16),
  ('partial', '怡君', 15),
  ('partial', '醫生', 19),
  ('sound', '王小銘', 0),
  ('sound', '林美齡', 2),
  ('sound', '陳美玲', 3),
  ('sound', '黃雅庭', 16),
  ('sound', '陳志銘', 1),
  ('sound', '阿紅', 9),
  ('repeat', '阿明', 1),
  ('repeat', '志豪', 12),
  ('repeat', '秀英', 14),
  ('repeat', '小華', 18),
  ('repeat', '阿宏', 9),
  ('changed', '阿明', 0),
  ('changed', '志豪', 11),
  ('changed', '秀英', 13),
  ('changed', '小華', 17),
  ('changed', '阿宏', 8),
  for (final q in ['阿發', '小美', '阿強', '阿華', '張醫生', '阿珠', '隔壁阿伯', '陳老師'])
    ('unknown', q, null),
];
final now = DateTime.utc(2026, 12, 21);

Future<List<ContactEntry>> runCase(
  Method method,
  String raw,
  CallFeedback feedback,
) async {
  final q = normalizeTranscript(raw);
  bool alias(ContactEntry c) =>
      c.aliases.any((a) => normalizeTranscript(a) == q);
  if (method == Method.exact) {
    return book
        .where((c) => normalizeTranscript(c.name) == q || alias(c))
        .take(3)
        .toList();
  }
  final scores = <ContactEntry, int>{};
  final found = matchContacts(
    q,
    book,
    limit: 3,
    sounds: shippedSounds,
    includePhoneticAlternatives: true,
    checkTitles: method == Method.confidence || method == Method.editRecovery,
    allowNameEdits: method == Method.editRecovery,
    scores: scores,
  );
  if (method == Method.fuzzy || found.isEmpty) return found;
  final history = await feedback.evidence(q, found, now);
  if (method == Method.personalized) {
    final sorted = found.indexed.toList()
      ..sort((a, b) {
        if (alias(a.$2) != alias(b.$2)) return alias(a.$2) ? -1 : 1;
        final cmp = (history[b.$2] ?? 0).compareTo(history[a.$2] ?? 0);
        return cmp == 0 ? a.$1.compareTo(b.$1) : cmp;
      });
    return [for (final (_, c) in sorted) c];
  }
  return confidenceChoices(
    q,
    found,
    scores,
    assigned: found.where(alias).toSet(),
    history: history,
    sounds: shippedSounds,
  );
}

void main() {
  test('name edit recovery compared with original confidence matcher', () {
    // Synthetic omitted-character cases and equally plausible unknown names.
    // These are a targeted stress test, not a distribution of real ASR errors.
    const edits = <Scenario>[
      ('omission', '王明', 0),
      ('omission', '陳明', 1),
      ('omission', '李英', 13),
      ('omission', '陳君', 15),
      ('omission', '黃婷', 16),
      ('omission', '林玲', 2),
      ('unknown', '林豪', null),
      ('unknown', '張豪', null),
      ('unknown', '李華', null),
      ('unknown', '周強', null),
      ('unknown', '田梅', null),
      ('unknown', '許勝', null),
    ];
    for (final enabled in [false, true]) {
      var top1 = 0, top3 = 0, unknownOffered = 0;
      for (final (_, query, target) in edits) {
        final scores = <ContactEntry, int>{};
        final candidates = matchContacts(
          query,
          book,
          limit: 3,
          sounds: shippedSounds,
          includePhoneticAlternatives: true,
          checkTitles: true,
          allowNameEdits: enabled,
          scores: scores,
        );
        final shown = confidenceChoices(
          query,
          candidates,
          scores,
          sounds: shippedSounds,
        );
        if (target == null) {
          if (shown.isNotEmpty) unknownOffered++;
        } else {
          if (shown.firstOrNull == book[target]) top1++;
          if (shown.contains(book[target])) top3++;
        }
      }
      stdout.writeln(
        'nameEdit=$enabled top1=$top1/6 top3=$top3/6 unknownOffered=$unknownOffered/6',
      );
      expect(top3, greaterThanOrEqualTo(top1));
      if (enabled) expect(top3, greaterThan(0));
    }
  });

  test('contact benchmark on fixed synthetic transcripts', () async {
    final feedback = CallFeedback.memory();
    for (final e in prior.entries) {
      for (final days in [3, 2, 1]) {
        feedback.record(
          CallAttempt(e.key),
          book[e.value],
          true,
          now.subtract(Duration(days: days)),
        );
      }
    }
    expect((await feedback.history()).length, 15);
    final known = cases.where((c) => c.$3 != null).length;
    final unknown = cases.length - known;
    final rows = ['method,group,query,target,shown'];
    final summary = [
      'method,top1,top3,wrongSingle,clarify,unknownOffered,repeatTop1,changedTop1,p50_us,p95_us',
    ];
    for (final m in Method.values) {
      final expected = [
        for (final (_, q, _) in cases) await runCase(m, q, feedback),
      ];
      final hits = <String, int>{};
      var top1 = 0, top3 = 0, wrong = 0, clarify = 0, offered = 0;
      for (final (i, (group, q, id)) in cases.indexed) {
        final shown = expected[i];
        final target = id == null ? null : book[id];
        if (target != null) {
          if (shown.firstOrNull == target) {
            top1++;
            hits[group] = (hits[group] ?? 0) + 1;
          }
          if (shown.contains(target)) top3++;
        } else if (shown.isNotEmpty) {
          offered++;
        }
        if (shown.length == 1 && shown.single != target) wrong++;
        final needsEditConfirmation =
            m == Method.editRecovery &&
            shown.isNotEmpty &&
            matchContacts(
              q,
              book,
              limit: 3,
              sounds: shippedSounds,
              includePhoneticAlternatives: true,
              checkTitles: true,
            ).isEmpty;
        if (shown.length != 1 ||
            needsEditConfirmation ||
            ((m == Method.confidence || m == Method.editRecovery) &&
                needsTitleCheck(normalizeTranscript(q), shown))) {
          clarify++;
        }
        rows.add(
          [
            m.name,
            group,
            q,
            target?.name ?? '-',
            shown.map((c) => c.name).join('|'),
          ].join(','),
        );
      }
      final times = <int>[];
      for (var round = 0; round < 10; round++) {
        for (final (i, (_, q, _)) in cases.indexed) {
          final watch = Stopwatch()..start();
          final actual = await runCase(m, q, feedback);
          watch.stop();
          times.add(watch.elapsedMicroseconds);
          expect(actual, orderedEquals(expected[i]));
        }
      }
      times.sort();
      int percentile(double p) => times[(times.length * p).ceil() - 1];
      summary.add(
        [
          m.name,
          '$top1/$known',
          '$top3/$known',
          '$wrong/${cases.length}',
          '$clarify/${cases.length}',
          '$offered/$unknown',
          '${hits["repeat"] ?? 0}/5',
          '${hits["changed"] ?? 0}/5',
          percentile(.5),
          percentile(.95),
        ].join(','),
      );
      expect(top3, greaterThanOrEqualTo(top1));
      // The exact transcript 阿宏 can refer to the homophone 阿鴻.
      if (m == Method.exact) {
        expect(wrong, 1);
        expect(offered, 0);
      }
    }
    stdout.writeln(summary.join('\n'));
    final dir = Platform.environment['ANXIN_BENCH_DIR'];
    if (dir != null && dir.isNotEmpty) {
      Directory(dir).createSync(recursive: true);
      File('$dir/summary.csv').writeAsStringSync('${summary.join('\n')}\n');
      File('$dir/cases.csv').writeAsStringSync('${rows.join('\n')}\n');
    }
  });
}
