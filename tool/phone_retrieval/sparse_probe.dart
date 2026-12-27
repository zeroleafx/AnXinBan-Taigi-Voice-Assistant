// The real semantic index only; deliberately excludes the question/router gate.
import 'dart:convert';
import 'dart:io';

import 'package:an_xin_ban/semantic_guide_index.dart';

import 'benchmark.dart';

void main() {
  final index = SemanticGuideIndex.fromJson(
    jsonDecode(File('assets/phone_knowledge/guides.json').readAsStringSync()),
  );
  benchmark({
    'sparse_index_only': (query) {
      final ranked = index.rank(query).entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      if (ranked.isEmpty) return [];
      return ranked
          .where((e) => ranked.first.value - e.value <= 6)
          .take(3)
          .map((e) => e.key)
          .toList();
    },
  }, 'sparse_probe.json');
}
