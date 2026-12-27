import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'sound_table.dart';
import 'voice_command.dart';

enum GuidePlatform {
  ios,
  android,
  other;

  static GuidePlatform get current => kIsWeb
      ? other
      : switch (defaultTargetPlatform) {
          TargetPlatform.iOS => ios,
          TargetPlatform.android => android,
          _ => other,
        };
}

enum GuideSymbol {
  settings,
  airplane,
  wifi,
  cellular,
  bluetooth,
  volume,
  brightness,
  textSize,
  photo,
  send,
  flashlight,
  swipeDown,
  swipeUp,
  check,
  message,
  lock,
  search,
  people,
  slider,
}

enum GuideSwitchState { on, off }

class GuideCue {
  const GuideCue(this.symbol, this.label, {this.state});
  final GuideSymbol symbol;
  final String label;
  final GuideSwitchState? state;

  factory GuideCue.parse(Map json) => GuideCue(
    GuideSymbol.values.byName(json['symbol'] as String),
    json['label'] as String,
    state: json['state'] == null
        ? null
        : GuideSwitchState.values.byName(json['state'] as String),
  );
}

class PhoneGuideStep {
  const PhoneGuideStep(this.text, this.speech, {this.cues = const []});
  final List<GuideCue> cues;
  final String text;
  final String speech;
}

class PhoneGuide {
  const PhoneGuide({
    required this.id,
    required this.title,
    required this.speech,
    required this.keywords,
    required this.questions,
    required this.steps,
    required this.sources,
  });
  final String id;
  final String title;
  final String speech;
  final List<String> keywords;
  final List<String> questions;
  final Map<String, List<PhoneGuideStep>> steps;
  final List<String> sources;

  List<PhoneGuideStep> forPlatform(GuidePlatform platform) =>
      steps[platform.name] ?? steps['common'] ?? const [];
}

/// Read-only bundled knowledge base. No conversation or settings are saved.
class PhoneKnowledgeBase {
  PhoneKnowledgeBase(this.guides);
  final List<PhoneGuide> guides;
  static Future<PhoneKnowledgeBase>? _loaded;
  static Future<PhoneKnowledgeBase> load() => _loaded ??= _read();

  static Future<PhoneKnowledgeBase> _read() async {
    try {
      return PhoneKnowledgeBase.parse(
        await rootBundle.loadString('assets/phone_knowledge/guides.json'),
      );
    } catch (_) {
      _loaded = null;
      return PhoneKnowledgeBase([]);
    }
  }

  factory PhoneKnowledgeBase.parse(String raw) {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    if (data['version'] != 1) throw const FormatException('guide schema');
    final guides = <PhoneGuide>[];
    final seen = <String>{};
    for (final entry in data['guides'] as List) {
      final json = entry as Map<String, dynamic>;
      final steps = <String, List<PhoneGuideStep>>{};
      for (final entry in (json['steps'] as Map).entries) {
        steps[entry.key as String] = [
          for (final step in entry.value as List)
            PhoneGuideStep(
              step['text'] as String,
              step['speech'] as String,
              cues: [
                for (final cue in (step['cues'] as List? ?? const []))
                  GuideCue.parse(cue as Map),
              ],
            ),
        ];
      }
      final id = json['id'] as String;
      if (!seen.add(id) ||
          steps.isEmpty ||
          steps.values.any(
            (s) =>
                s.isEmpty || s.any((s) => s.text.isEmpty || s.speech.isEmpty),
          )) {
        throw const FormatException('invalid guide');
      }
      guides.add(
        PhoneGuide(
          id: id,
          title: json['title'] as String,
          speech: json['speech'] as String,
          keywords: List<String>.from(json['keywords'] as List),
          questions: List<String>.from(json['questions'] as List),
          steps: steps,
          sources: List<String>.from(json['sources'] as List),
        ),
      );
    }
    return PhoneKnowledgeBase(List.unmodifiable(guides));
  }

  static String normalize(String text) =>
      normalizeTranscript(text)
          .replaceAll(RegExp(r'[^a-z0-9\u3400-\u9fff]'), '');

  /// Route explicit questions and common connection failures, not direct
  /// commands such as "開手電筒" or "調高音量".
  static bool isQuestion(String input) {
    final text = normalize(input);
    if (text.length < 3 || text.length > 80) return false;
    // Do not reinterpret quoted messages, financial or emergency requests.
    if (RegExp(
      r'^(?:幫我|請)?(?:打給|打予|撥打|(?:傳簡訊|傳訊息|發訊息|傳line)(?:給|予|乎|互|跟|和|佮))|救命|救我|求救|報警|救護車|胸痛|匯款|轉帳|驗證碼|銀行密碼',
    ).hasMatch(text)) {
      return false;
    }
    return RegExp(
      r'怎麼|怎樣|如何|按怎|安怎|按呢|何如|啥物方法|什麼方法|教我|不會|袂曉|不曉得|連不上|無法連|不能上網|無法上網|沒有網路|無網路|網路壞|為什麼|哪會|怎麼辦|(?:不小心|無細膩).{0,8}(?:飛航|飛機模式|網路|數據)|(?:開到|打開了|開了|關掉|關閉|關了)(?:飛航模式|飛航|飛機模式|網路|行動數據|行動網路|wifi)|(?:飛航模式|飛機模式)(?:開著|開了|打開了)|(?:網路|行動數據|行動網路|wifi)(?:關掉|關閉|關了|沒開|無開)|傳不出去|傳袂出去|傳送失敗|沒辦法傳|無法傳|不能傳|傳袂出',
    ).hasMatch(text);
  }

  /// Conservative whole-question examples + topic anchors, with bounded
  /// equal-length phonetic matching for ASR errors. Scores are heuristics,
  /// not probabilities. Near-tied topics are shown for explicit selection.
  List<PhoneGuide> search(
    String input,
    GuidePlatform platform, {
    SoundTable? sounds,
  }) {
    if (!isQuestion(input)) return [];
    final text = normalize(input);
    final matches = <({PhoneGuide guide, int score})>[];
    for (final guide in guides) {
      if (guide.forPlatform(platform).isEmpty) continue;
      var score = 0;
      if (guide.questions.any((q) => normalize(q) == text)) score = 100;
      for (final keyword in guide.keywords) {
        final word = normalize(keyword);
        if (word.isEmpty) continue;
        if (text.contains(word)) {
          score = max(score, 20 + min(word.length, 18) * 3);
          continue;
        }
        if (sounds == null ||
            word.length < 3 ||
            !RegExp(r'^[\u3400-\u9fff]+$').hasMatch(word)) {
          continue;
        }
        // Exact surrounding context beats homophones; no arbitrary substring
        // guessing based only on a single short syllable.
        for (var i = 0; i + word.length <= text.length; i++) {
          final cost = sounds.alike(text.substring(i, i + word.length), word);
          if (cost != null && cost <= 2) {
            score = max(score, 10 + word.length * 2 - cost);
          }
        }
      }
      if (score >= 15) matches.add((guide: guide, score: score));
    }
    matches.sort((a, b) => b.score.compareTo(a.score));
    if (matches.isEmpty) return [];
    final best = matches.first.score;
    return matches
        .where((m) => best - m.score <= 6)
        .take(3)
        .map((m) => m.guide)
        .toList();
  }
}
