import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'sound_table.dart';
import 'semantic_guide_index.dart';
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
  home,
  apps,
  folder,
  download,
  qr,
  copy,
  paste,
  camera,
  store,
  touch,
  screen,
  person,
  call,
  videoCall,
  mic,
  bell,
  doNotDisturb,
  storage,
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
  PhoneKnowledgeBase(this.guides, [this._semantic]);
  final SemanticGuideIndex? _semantic;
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
    return PhoneKnowledgeBase(
      List.unmodifiable(guides),
      SemanticGuideIndex.fromJson(data),
    );
  }

  static String normalize(String text) =>
      normalizeTranscript(text)
          .replaceAll(RegExp(r'[^a-z0-9\u3400-\u9fff]'), '');

  // Limited to explicit education, never a request to reveal or forward a code.
  static const _safeCodeQuestions = {
    '驗證碼是什麼',
    '什麼是驗證碼',
    '驗證碼是啥物',
    '驗證碼按怎用',
    '驗證碼怎麼用',
    '驗證碼有什麼用',
    '驗證碼可以給別人嗎',
    '密碼跟驗證碼有什麼不同',
  };

  /// Safety/length exclusions, not a positive topic or question-word whitelist.
  /// The neural retriever can evaluate any unresolved non-sensitive utterance.
  static bool allowsNeuralFallback(String input) {
    final text = normalize(input);
    return text.length >= 3 &&
        text.length <= 80 &&
        !RegExp(
          r'救命|救我|求救|報警|救護|匯款|轉帳|銀行|信用卡|付款|驗證碼|密碼|打給|打予|撥打|傳簡訊|傳訊息|發訊息|(?:傳|用)line.{0,20}(?:說|講|寫|告訴)',
        ).hasMatch(text);
  }

  /// Preserve the sparse index's existing conservative media exclusions.
  /// They are not needed for the neural fallback: direct media commands are
  /// handled by the command parser, and neural results require selection.
  static bool allowsSemanticFallback(String input) =>
      allowsNeuralFallback(input) &&
      !RegExp(r'影片|視頻|電影|youtube|歌曲|音樂|唱歌').hasMatch(normalize(input));

  /// Implicit help may disambiguate the broad "want to see" video pattern.
  static bool isImplicitHelp(String input) {
    if (!allowsSemanticFallback(input)) return false;
    final text = normalize(input);
    return RegExp(r'^(?:我|阮|咱)?(?:想欲|想要|想|欲|要)(?:看|找|揣|翻|查看|知影)')
        .hasMatch(text);
  }

  /// Route explicit questions and common connection failures, not direct
  /// commands such as "開手電筒" or "調高音量".
  static bool isQuestion(String input) {
    final text = normalize(input);
    if (text.length < 3 || text.length > 80) return false;
    if (_safeCodeQuestions.contains(text)) return true;
    // Do not reinterpret quoted messages, financial or emergency requests.
    if (RegExp(
      r'^(?:幫我|請)?(?:打給|打予|撥打|(?:傳簡訊|傳訊息|發訊息|傳line)(?:給|予|乎|互|跟|和|佮))|救命|救我|求救|報警|救護車|胸痛|匯款|轉帳|銀行|信用卡|付款|驗證碼',
    ).hasMatch(text)) {
      return false;
    }
    return RegExp(
      r'怎麼|怎樣|如何|是什麼|是啥物|什麼是|找不到|找無|揣無|揣袂著|毋知影|不知影|忘記|袂記得|跑去哪|去哪(?:找|開|關|調)|要去哪|去哪裡|不見了|藏在哪|放在哪|看無|在哪|佗位|按哪|按怎|安怎|按呢|何如|啥物方法|什麼方法|教我|不會|袂曉|不曉得|連不上|無法連|不能上網|無法上網|沒有網路|無網路|網路壞|為什麼|哪會|怎麼辦|(?:不小心|無細膩).{0,8}(?:飛航|飛機模式|網路|數據)|(?:開到|打開了|開了|關掉|關閉|關了)(?:飛航模式|飛航|飛機模式|網路|行動數據|行動網路|wifi)|(?:飛航模式|飛機模式)(?:開著|開了|打開了)|(?:網路|行動數據|行動網路|wifi)(?:關掉|關閉|關了|沒開|無開)|傳不出去|傳袂出去|傳送失敗|沒辦法傳|無法傳|不能傳|傳袂出|'
      r'(?:手機|儲存|記憶體)(?!.*(?:電池|電量)).{0,6}(?:不足|不夠|無夠|毋夠|滿了)|'
      r'(?:手機|電話|來電).{0,4}(?:沒響|無響|不響|沒鈴聲|沒有鈴聲|無鈴聲)',
    ).hasMatch(text);
  }

  /// "LINE 要怎麼打電話給女兒" asks how LINE works; it does not call anyone.
  /// 賴 is also a family name, so on its own it is not enough.
  static bool asksHowToCallOnLine(String input) {
    final text = normalize(input);
    return isQuestion(input) &&
        RegExp(r'line|用賴|賴(?:的|要|怎|按)').hasMatch(text) &&
        RegExp(r'打電話|講電話|敲電話|通話|視訊').hasMatch(text) &&
        RegExp(r'怎麼|怎樣|如何|按怎|安怎|袂曉|不會|教我').hasMatch(text);
  }

  /// Whether [input] asks for something in any way, also in words that are too
  /// general for [isQuestion]. Only decides if related tutorials are offered.
  static bool asksSomething(String input) =>
      isQuestion(input) ||
      RegExp(r'怎|哪|佗|啥|什麼|能不能|可不可以|會使').hasMatch(normalize(input));

  /// Raw sparse evidence for the experimental BGE reranking fallback.
  Map<String, int> semanticScores(String input) =>
      _semantic?.rank(normalize(input)) ?? const <String, int>{};

  /// Conservative whole-question examples + topic anchors, with bounded
  /// equal-length phonetic matching for ASR errors. Scores are heuristics,
  /// not probabilities. Near-tied topics are shown for explicit selection.
  List<PhoneGuide> search(
    String input,
    GuidePlatform platform, {
    SoundTable? sounds,
    bool includeSemantic = true,
  }) {
    final explicit = isQuestion(input);
    if (!explicit && !(includeSemantic && allowsSemanticFallback(input))) {
      return [];
    }
    final text = normalize(input);
    final semantics = includeSemantic
        ? (_semantic?.rank(
                text,
                // A plain problem statement needs a matching troubleshooting
                // profile, not a question-word or exact sentence whitelist.
                requireConcept: explicit || isImplicitHelp(input)
                    ? null
                    : 'fault',
              ) ??
              const <String, int>{})
        : const <String, int>{};
    if (!explicit && semantics.isEmpty) return [];
    // Credentials-related education is opt-in and exact; never infer a route
    // from an utterance containing actual credentials or an outside request.
    final codeEducation = _safeCodeQuestions.contains(text);

    final matches = <({PhoneGuide guide, int score})>[];
    for (final guide in guides) {
      if (guide.forPlatform(platform).isEmpty) continue;
      if (guide.id == 'verification_safety' && !codeEducation) continue;
      if (codeEducation && guide.id != 'verification_safety') continue;
      if (!explicit && !semantics.containsKey(guide.id)) continue;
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
      // Exact examples always win. Otherwise combine the independent routes
      // without adding arbitrary bonuses for multiple synonymous hits.
      score = max(score, semantics[guide.id] ?? 0);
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
