import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'sound_table.dart';
import 'voice_command.dart';

/// Only fixed, reversible or informational operations are learnable. Never
/// learn a contact, message, arbitrary destination, SOS or location sharing.
enum LearnedIntent {
  volumeUp('調高音量', ['大聲一點', '調高音量'], AccessCommand.volumeUp),
  volumeDown('調低音量', ['小聲一點', '調低音量'], AccessCommand.volumeDown),
  brightnessUp('調高亮度', ['亮一點', '螢幕太暗'], AccessCommand.brightnessUp),
  brightnessDown('調低亮度', ['暗一點', '螢幕太亮'], AccessCommand.brightnessDown),
  textUp('放大文字', ['字太小', '放大字體'], AccessCommand.textUp),
  textDown('縮小文字', ['字太大', '縮小字體'], AccessCommand.textDown),
  magnifier('開啟放大鏡', ['放大鏡'], AccessCommand.magnifier),
  time('查時間', ['現在幾點'], TimeCommand()),
  date('查日期', ['今天幾號'], DateCommand()),
  weather('查天氣', ['今天天氣'], WeatherCommand());

  const LearnedIntent(this.label, this.examples, this.command);
  final String label;
  final List<String> examples;
  final VoiceCommand command;
}

class IntentCandidate {
  const IntentCandidate(this.intent, this.score, this.exact);
  final LearnedIntent intent;

  /// Ranking score, not a calibrated probability.
  final double score;
  final bool exact;
}

/// Bounded local prototypes + incremental, per-intent logistic ranker.
/// Explicit corrections update weights; no audio or ASR parameters change.
class AdaptiveIntentModel {
  AdaptiveIntentModel();
  static const maxPhrases = 80;
  static const maxLength = 24;
  final _phrases = <String, LearnedIntent>{};
  final _weights = <LearnedIntent, List<double>>{};
  static const _prior = [-3.5, 4.0, 3.0, 2.0];

  int get phraseCount => _phrases.length;

  /// Null when [input] may not be learned. 別 counts as "do not" only when it
  /// stands alone, not in words such as 特別, 分別 or 別人.
  static String? eligible(String input) {
    final text = normalizeTranscript(input);
    if (text.runes.length < 3 ||
        text.runes.length > maxLength ||
        !RegExp(r'^[\u3400-\u9fff]+$').hasMatch(text) ||
        RegExp(
          r'不要|不用|不想|(?<![特分區差類級性告離識])別(?![人的])|毋|莫|免|取消|停止|救命|救我|求救|救護|胸痛|喘不過|打給|打電話|傳訊|傳簡訊|地址|密碼|電話|身分證|急救|迷路',
        ).hasMatch(text)) {
      return null;
    }
    return text;
  }

  List<double> _features(
    String text,
    LearnedIntent intent,
    SoundTable? sounds,
  ) {
    var edit = 0.0, phonetic = 0.0, exact = 0.0;
    for (final phrase in [
      ...intent.examples,
      ..._phrases.entries.where((e) => e.value == intent).map((e) => e.key),
    ]) {
      edit = max(edit, _similarity(text, phrase));
      if (text == phrase) exact = 1;
      if (text.runes.length >= 4 && phrase.runes.length >= 4) {
        final cost = sounds?.alike(text, phrase);
        if (cost != null) phonetic = max(phonetic, 1 - cost / 6);
      }
    }
    return [1, edit, phonetic, exact];
  }

  static double _similarity(String a, String b) {
    final x = a.runes.toList(), y = b.runes.toList();
    var prev = List.generate(y.length + 1, (i) => i);
    for (var i = 0; i < x.length; i++) {
      final row = List.filled(y.length + 1, 0)..[0] = i + 1;
      for (var j = 0; j < y.length; j++) {
        row[j + 1] = min(
          min(row[j] + 1, prev[j + 1] + 1),
          prev[j] + (x[i] == y[j] ? 0 : 1),
        );
      }
      prev = row;
    }
    return 1 - prev.last / max(x.length, y.length);
  }

  double _score(LearnedIntent intent, List<double> x) {
    final w = _weights[intent] ?? _prior;
    final z = List.generate(
      x.length,
      (i) => w[i] * x[i],
    ).reduce((a, b) => a + b);
    return 1 / (1 + exp(-z));
  }

  List<IntentCandidate> rank(String input, SoundTable? sounds) {
    final text = eligible(input);
    if (text == null) return [];
    final candidates = <IntentCandidate>[];
    for (final intent in LearnedIntent.values) {
      final x = _features(text, intent, sounds);
      final exact = _phrases[text] == intent;
      // Independent similarity gate prevents the learned bias inventing a
      // match for unrelated utterances, even after many corrections.
      if (!exact &&
          x[3] == 0 &&
          (text.runes.length < 4 || (x[1] < .75 && x[2] < .66))) {
        continue;
      }
      final score = _score(intent, x);
      if (exact || score >= .40) {
        candidates.add(IntentCandidate(intent, score, exact));
      }
    }
    candidates.sort((a, b) {
      if (a.exact != b.exact) return a.exact ? -1 : 1;
      return b.score.compareTo(a.score);
    });
    return candidates.take(2).toList();
  }

  /// Learn only an expressly remembered mapping. A correction replaces its
  /// previous target and trains against alternatives actually displayed.
  bool remember(
    String input,
    LearnedIntent selected,
    SoundTable? sounds, {
    Iterable<LearnedIntent> alternatives = const [],
  }) {
    final text = eligible(input);
    if (text == null) return false;
    final old = _phrases[text];
    final rejected = {...alternatives, ?old}..remove(selected);
    for (final intent in [selected, ...rejected]) {
      final x = _features(text, intent, sounds);
      final weights = _weights.putIfAbsent(intent, () => List.of(_prior));
      final error = (intent == selected ? 1.0 : 0.0) - _score(intent, x);
      for (var i = 0; i < weights.length; i++) {
        // Bounded SGD with a small pull toward the original prior.
        weights[i] =
            (weights[i] + .30 * error * x[i] - .02 * (weights[i] - _prior[i]))
                .clamp(-8.0, 8.0);
      }
    }
    _phrases.remove(text);
    _phrases[text] = selected;
    if (_phrases.length > maxPhrases) _phrases.remove(_phrases.keys.first);
    return true;
  }

  Map<String, dynamic> toJson() => {
    'phrases': {for (final e in _phrases.entries) e.key: e.value.name},
    'weights': {for (final e in _weights.entries) e.key.name: e.value},
  };

  factory AdaptiveIntentModel.fromJson(Map<String, dynamic> json) {
    final model = AdaptiveIntentModel();
    final phrases = json['phrases'] as Map? ?? {};
    final weights = json['weights'] as Map? ?? {};
    for (final intent in LearnedIntent.values) {
      final values = weights[intent.name];
      if (values is List &&
          values.length == _prior.length &&
          values.every((e) => e is num && e.isFinite && e.abs() <= 8)) {
        model._weights[intent] = values
            .map((e) => (e as num).toDouble())
            .toList();
      }
    }
    for (final e
        in phrases.entries
            .toList()
            .reversed
            .take(maxPhrases)
            .toList()
            .reversed) {
      if (e.key is! String || eligible(e.key as String) != e.key) continue;
      for (final intent in LearnedIntent.values) {
        if (intent.name == e.value) model._phrases[e.key as String] = intent;
      }
    }
    return model;
  }
}

/// Secure, per-profile storage. Reads/writes are serialized with reset.
class IntentLearning {
  IntentLearning.memory() : _key = null;
  IntentLearning.device(String profile) : _key = 'intent_learning_v1.$profile';
  final String? _key;
  String? _memory;
  static const _storage = FlutterSecureStorage();
  static Future<void> _devicePending = Future.value();
  Future<void> _memoryPending = Future.value();
  Future<void> get _pending => _key == null ? _memoryPending : _devicePending;
  set _pending(Future<void> value) {
    if (_key == null) {
      _memoryPending = value;
    } else {
      _devicePending = value;
    }
  }

  Future<AdaptiveIntentModel> _load() async {
    final raw = _key == null ? _memory : await _storage.read(key: _key);
    if (raw == null) return AdaptiveIntentModel();
    try {
      return AdaptiveIntentModel.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      return AdaptiveIntentModel();
    }
  }

  Future<List<IntentCandidate>> rank(String text, SoundTable? sounds) async {
    try {
      await _pending.timeout(const Duration(milliseconds: 250));
      return (await _load().timeout(const Duration(milliseconds: 250)))
          .rank(text, sounds);
    } catch (_) {
      return AdaptiveIntentModel().rank(text, sounds);
    }
  }

  Future<bool> remember(
    String text,
    LearnedIntent intent,
    SoundTable? sounds, {
    Iterable<LearnedIntent> alternatives = const [],
    required bool Function() enabled,
  }) {
    final task = _pending.then((_) async {
      if (!enabled()) return false;
      final model = await _load();
      if (!enabled() ||
          !model.remember(text, intent, sounds, alternatives: alternatives)) {
        return false;
      }
      final raw = jsonEncode(model.toJson());
      if (_key == null) {
        _memory = raw;
      } else {
        await _storage.write(key: _key, value: raw);
      }
      return true;
    });
    _pending = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return task;
  }

  Future<void> clear() {
    final task = _pending.then((_) async {
      if (_key == null) {
        _memory = null;
      } else {
        await _storage.delete(key: _key);
      }
    });
    _pending = task.catchError((Object _) {});
    return task;
  }
}
