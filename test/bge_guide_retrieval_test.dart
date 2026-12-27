import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:an_xin_ban/assistant_controller.dart';
import 'package:an_xin_ban/bge_guide_retrieval.dart';
import 'package:an_xin_ban/bge_tokenizer.dart';
import 'package:an_xin_ban/phone_knowledge.dart';
import 'package:an_xin_ban/intent_learning.dart';
import 'package:an_xin_ban/voice_command.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_phone.dart';

class _FakeNeural implements NeuralGuideRetriever {
  int calls = 0;
  List<String> results = ['wifi_connect'];

  @override
  Future<List<String>> search(
    String transcript,
    Map<String, int> sparse,
  ) async {
    calls++;
    return results;
  }
}

void main() {
  test('tokenizer matches upstream benchmark fixtures', () {
    final tokenizer = BgeTokenizer(
      File('assets/bge/vocab.txt').readAsStringSync(),
    );
    final fixtures = jsonDecode(
      File('test/support/bge_tokens.json').readAsStringSync(),
    ) as List;
    for (final fixture in fixtures) {
      final text = fixture['text'] as String;
      final expected = fixture['ids'] as List;
      expect(tokenizer.encode(text), expected, reason: text);
      final padded = tokenizer.padded(text);
      expect(padded.ids, hasLength(512));
      expect(padded.ids.take(expected.length), expected);
      expect(padded.mask.take(expected.length), everyElement(1));
      expect(padded.mask.skip(expected.length), everyElement(0));
    }
    expect(tokenizer.encode(List.filled(500, '手機').join()), hasLength(256));
  });

  test('ranker rejects invalid embeddings and ranks a known guide first', () {
    final policy = BgeRankingPolicy.parse(
      jsonDecode(File('assets/bge/index.json').readAsStringSync())
          as Map<String, dynamic>,
      ByteData.sublistView(File('assets/bge/prototypes.f16').readAsBytesSync()),
    );
    expect(policy.rank(List.filled(512, 0.0), {}), isEmpty);
    expect(policy.rank([double.nan], {}), isEmpty);
    expect(
      policy.rank(policy.prototypes['wifi_connect']!.first, {
        'wifi_connect': 100,
      }).first,
      'wifi_connect',
    );
  });

  test('prototype ranking matches offline calibration for real embeddings', () {
    final data = jsonDecode(
      File('assets/bge/index.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final bytes = ByteData.sublistView(
      File('assets/bge/prototypes.f16').readAsBytesSync(),
    );
    final policy = BgeRankingPolicy.parse(data, bytes);
    final fixtures = jsonDecode(
      File('test/support/bge_prototype_parity.json').readAsStringSync(),
    ) as List;
    expect(fixtures, isNotEmpty);
    for (final fixture in fixtures) {
      final embedding = (fixture['vector'] as List)
          .map((x) => (x as num).toDouble())
          .toList();
      final sparse = Map<String, int>.from(fixture['sparse'] as Map);
      final decision = policy.evaluate(embedding, sparse)!;
      expect(decision.shown, fixture['shown'], reason: fixture['id']);
      expect(decision.confidence, closeTo(fixture['confidence'], 1e-5));
      for (final score in decision.ranked) {
        expect(score.dense, closeTo(fixture['dense'][score.id], 1e-5));
      }
    }
    final stale = {...data, 'prototype_count': data['prototype_count'] + 1};
    expect(() => BgeRankingPolicy.parse(stale, bytes), throwsFormatException);
  });

  test('the neural gate has no positive keyword or question requirement', () {
    for (final text in [
      '這頁的字實在太細',
      '日頭照落來看袂著',
      '這个黑白方塊愛按怎用',
      '冷氣怎麼修',
      '今天心情不錯',
      '無線耳機想要聽音樂',
      '開手電筒', // Direct commands are excluded by routing, not this gate.
    ]) {
      expect(allowsNeuralGuide(text), isTrue, reason: text);
    }
    for (final text in ['嗯', '銀行叫我開手機付款', '手機驗證碼怎麼給別人', '打給阿明']) {
      expect(allowsNeuralGuide(text), isFalse, reason: text);
    }
  });

  test('neural fallback offers selection; exact queries bypass it', () async {
    final kb = PhoneKnowledgeBase.parse(
      File('assets/phone_knowledge/guides.json').readAsStringSync(),
    );
    final phone = FakePhone();
    final neural = _FakeNeural();
    final assistant = AssistantController(
      phone,
      phoneKnowledge: kb,
      guidePlatform: GuidePlatform.ios,
      neuralGuides: neural,
    );
    addTearDown(assistant.dispose);
    await assistant.handle('Wi-Fi 怎麼連');
    expect(neural.calls, 0);
    const query = '手機要怎麼使用指紋功能';
    expect(kb.search(query, GuidePlatform.ios), isEmpty);
    await assistant.handle(query);
    expect(neural.calls, 1);
    expect(assistant.outcome!.title, '你想學啥物？');
    expect(
      assistant.outcome!.buttons.map((b) => b.label),
      contains('連接 Wi-Fi'),
    );
    expect(phone.opened, isEmpty);
    expect(phone.dialed, isEmpty);
    await assistant.handle('開手電筒');
    expect(neural.calls, 1);
  });
  test(
    'unresolved statements reach BGE without keywords or question words',
    () async {
      final kb = PhoneKnowledgeBase.parse(
        File('assets/phone_knowledge/guides.json').readAsStringSync(),
      );
      final phone = FakePhone();
      final neural = _FakeNeural()..results = ['text_size'];
      final assistant = AssistantController(
        phone,
        phoneKnowledge: kb,
        guidePlatform: GuidePlatform.ios,
        neuralGuides: neural,
      );
      addTearDown(assistant.dispose);
      const query = '這頁的字實在太細';
      expect(parseVoiceCommand(query), isA<UnknownCommand>());
      expect(PhoneKnowledgeBase.isQuestion(query), isFalse);
      expect(kb.search(query, GuidePlatform.ios), isEmpty);
      await assistant.handle(query);
      expect(neural.calls, 1);
      expect(assistant.outcome!.title, '你想學啥物？');
      expect(phone.opened, isEmpty);
      expect(phone.dialed, isEmpty);
      // Unrelated speech may reach the ranker, but rejection uses the old
      // recovery UI rather than inventing a guide.
      neural.results = [];
      await assistant.handle('今天心情不錯');
      expect(neural.calls, 2);
      expect(assistant.outcome!.title, isNot('你想學啥物？'));
      await assistant.handle('開手電筒');
      expect(neural.calls, 2);
      await assistant.handle('救命');
      expect(neural.calls, 2);
      await assistant.handle('打給阿明');
      expect(neural.calls, 2);
    },
  );

  test('an existing learned intent takes priority over BGE', () async {
    final kb = PhoneKnowledgeBase.parse(
      File('assets/phone_knowledge/guides.json').readAsStringSync(),
    );
    final learning = IntentLearning.memory();
    expect(
      await learning.remember(
        '弄光一點',
        LearnedIntent.brightnessUp,
        null,
        enabled: () => true,
      ),
      isTrue,
    );
    final neural = _FakeNeural();
    final assistant = AssistantController(
      FakePhone(),
      phoneKnowledge: kb,
      guidePlatform: GuidePlatform.ios,
      intentLearning: learning,
      neuralGuides: neural,
    );
    addTearDown(assistant.dispose);
    await assistant.handle('弄光一點');
    expect(neural.calls, 0);
    expect(assistant.outcome!.title, '要調高亮度嗎？');
  });
}
