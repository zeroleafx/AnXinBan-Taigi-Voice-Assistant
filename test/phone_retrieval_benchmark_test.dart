import 'dart:io';

import 'package:an_xin_ban/phone_knowledge.dart';
import 'package:an_xin_ban/sound_table.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tool/phone_retrieval/benchmark.dart';

void main() {
  test(
    'compare shipping phone retrieval methods',
    () {
      final kb = PhoneKnowledgeBase.parse(
        File('assets/phone_knowledge/guides.json').readAsStringSync(),
      );
      final sounds = SoundTable.parse(
        File('assets/fuzzy/char_readings.txt').readAsStringSync(),
      );
      List<String> search(
        String q, {
        SoundTable? table,
        bool semantic = false,
      }) => kb
          .search(
            q,
            GuidePlatform.ios,
            sounds: table,
            includeSemantic: semantic,
          )
          .map((g) => g.id)
          .toList();
      benchmark({
        'keyword': (q) => search(q),
        'keyword_phonetic': (q) => search(q, table: sounds),
        'hybrid_sparse': (q) => search(q, table: sounds, semantic: true),
      }, 'app_baselines.json');
    },
    skip: Platform.environment['ANXIN_PHONE_BENCH'] != '1'
        ? 'Set ANXIN_PHONE_BENCH=1 to execute the benchmark.'
        : false,
  );
}
