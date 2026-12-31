import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:an_xin_ban/assistant_controller.dart';
import 'package:an_xin_ban/bge_guide_retrieval.dart';
import 'package:an_xin_ban/bge_tokenizer.dart';
import 'package:an_xin_ban/phone_knowledge.dart';
import 'package:an_xin_ban/intent_learning.dart';
import 'package:an_xin_ban/voice_command.dart';
import 'package:an_xin_ban/sound_table.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_phone.dart';

class _FakeNeural implements NeuralGuideRetriever {
  int calls = 0;
  bool outOfScope = false;
  List<String> results = ['wifi_connect'];
  List<String> related = [];

  @override
  Future<GuideMatches> search(
    String transcript,
    Map<String, int> sparse,
  ) async {
    calls++;
    return (shown: results, related: related, outOfScope: outOfScope);
  }
}

void main() {
  test('outside-domain requests cannot surface guides via local or related results', () async {
    final kb = PhoneKnowledgeBase.parse(
      File('assets/phone_knowledge/guides.json').readAsStringSync(),
    );
    final neural = _FakeNeural()..outOfScope = true;
    final assistant = AssistantController(
      FakePhone(),
      phoneKnowledge: kb,
      guidePlatform: GuidePlatform.ios,
      neuralGuides: neural,
    );
    addTearDown(assistant.dispose);
    for (final query in ['電視沒聲音怎麼辦', '冰箱空間不夠怎麼辦']) {
      await assistant.handle(query);
      expect(assistant.outcome!.title, '目前沒有這個操作教學');
    }
    expect(neural.calls, 0);
    await assistant.handle('手機要怎麼使用指紋功能');
    expect(neural.calls, 1);
    expect(assistant.outcome!.title, '目前沒有這個操作教學');
    expect(
      assistant.outcome!.buttons.map((b) => b.label),
      isNot(contains('看看相關教學')),
    );
  });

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
      expect(decision.outOfScope, fixture['ood']);
      expect(
        decision.nearestNegative,
        closeTo(fixture['ood_similarity'], 1e-5),
      );
      expect(decision.shown, fixture['shown'], reason: fixture['id']);
      expect(decision.confidence, closeTo(fixture['confidence'], 1e-5));
      final expected = fixture['candidate_confidences'] as Map;
      expect(
        decision.candidateConfidences.keys,
        unorderedEquals(expected.keys),
      );
      for (final entry in decision.candidateConfidences.entries) {
        expect(entry.value, closeTo(expected[entry.key], 1e-5));
      }
      expect(
        decision.shown.every(
          (id) =>
              decision.candidateConfidences[id]! >=
              policy.thresholdFor(decision, id),
        ),
        isTrue,
      );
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
  test('a question BGE is unsure about offers the closest tutorials', () async {
    final kb = PhoneKnowledgeBase.parse(
      File('assets/phone_knowledge/guides.json').readAsStringSync(),
    );
    final neural = _FakeNeural()
      ..results = []
      ..related = [
        'verification_safety',
        'find_photos',
        'screenshot',
        'volume',
        'text_size',
      ];
    final assistant = AssistantController(
      FakePhone(),
      phoneKnowledge: kb,
      guidePlatform: GuidePlatform.ios,
      intentLearning: IntentLearning.memory(),
      neuralGuides: neural,
    );
    addTearDown(assistant.dispose);
    List<String> labels() => [
      for (final b in assistant.outcome!.buttons) b.label,
    ];
    Future<void> tap(String label) => assistant.press(
      assistant.outcome!.buttons.singleWhere((b) => b.label == label),
    );
    String title(String id) => kb.guides.firstWhere((g) => g.id == id).title;

    await assistant.handle('手機正在顯示的畫面能不能存成一張照片');
    final unsure = assistant.outcome!;
    expect(unsure.title, '這句我還不會');
    expect(labels(), ['看看相關教學', '選擇其他操作', '取消']);
    await tap('看看相關教學');
    expect(labels(), [
      title('find_photos'),
      title('screenshot'),
      title('volume'),
      '選擇其他操作',
      '取消',
    ]);
    assistant.backIntent(assistant.outcome!);
    expect(assistant.outcome, same(unsure));

    // "LINE" keeps this one from being taught, not from being looked up.
    await assistant.handle('從相簿選一張圖片送到LINE聊天視窗怎麼做');
    expect(labels(), ['看看相關教學', '取消']);

    // Small talk is not a question about the phone.
    await assistant.handle('我昨天跟孫子去公園散步');
    expect(labels(), ['選擇其他操作', '取消']);
  });

  test('asking where something is does not run a command', () async {
    final kb = PhoneKnowledgeBase.parse(
      File('assets/phone_knowledge/guides.json').readAsStringSync(),
    );
    final phone = FakePhone();
    final neural = _FakeNeural();
    final assistant =
        AssistantController(
            phone,
            phoneKnowledge: kb,
            guidePlatform: GuidePlatform.ios,
            neuralGuides: neural,
          )
          ..sounds = SoundTable.parse(
            File('assets/fuzzy/char_readings.txt').readAsStringSync(),
          );
    addTearDown(assistant.dispose);
    for (final MapEntry(key: heard, value: id) in {
      '手電同的開關在哪': 'flashlight',
      '欲用手機照路，手電筒按佗位開': 'flashlight',
      '手電筒去哪開': 'flashlight',
      '音量鍵在哪': 'volume',
      '相簿在哪': 'find_photos',
    }.entries) {
      await assistant.handle(heard);
      expect(
        assistant.outcome!.title,
        kb.guides.firstWhere((g) => g.id == id).title,
        reason: heard,
      );
      expect(assistant.torchOn, isFalse, reason: heard);
    }
    // Places still get directions, without a tutorial in between.
    final calls = neural.calls;
    for (final heard in ['郵局在哪', '台大醫院佇佗位', '照相館在哪裡']) {
      await assistant.handle(heard);
      expect(assistant.outcome!.title, '要開啟導航嗎？', reason: heard);
    }
    expect(neural.calls, calls);
    await assistant.handle('開手電筒');
    expect(assistant.torchOn, isTrue);
  });

  test('a wrong tutorial suggestion can be corrected and stays so', () async {
    final kb = PhoneKnowledgeBase.parse(
      File('assets/phone_knowledge/guides.json').readAsStringSync(),
    );
    final learning = IntentLearning.memory();
    final neural = _FakeNeural();
    final assistant = AssistantController(
      FakePhone(),
      phoneKnowledge: kb,
      guidePlatform: GuidePlatform.ios,
      intentLearning: learning,
      neuralGuides: neural,
    );
    addTearDown(assistant.dispose);
    Future<void> tap(String label) => assistant.press(
      assistant.outcome!.buttons.singleWhere((b) => b.label == label),
    );
    // A statement, and a question that has "how" in it.
    for (final query in ['弄光一點', '手機要怎麼使用指紋功能']) {
      await assistant.handle(query);
      final suggested = assistant.outcome!;
      expect(suggested.title, '你想學啥物？', reason: query);
      await tap('選擇其他操作');
      assistant.backIntent(assistant.outcome!);
      expect(assistant.outcome, same(suggested));
      await tap('選擇其他操作');
      await tap('螢幕與文字');
      await tap('調高亮度');
      await tap('記住並執行');
      final calls = neural.calls;
      await assistant.handle(query);
      expect(neural.calls, calls);
      expect(assistant.outcome!.title, '要調高亮度嗎？', reason: query);
      await learning.clear();
    }
    // Browsing every tutorial is not a sentence to teach.
    await assistant.handle('手機操作教學');
    expect(
      assistant.outcome!.buttons.map((b) => b.label),
      isNot(contains('選擇其他操作')),
    );
  });
  test('reported action conflicts reach the intended tutorial', () async {
    final kb = PhoneKnowledgeBase.parse(
      File('assets/phone_knowledge/guides.json').readAsStringSync(),
    );
    final phone = FakePhone();
    final neural = _FakeNeural();
    final assistant =
        AssistantController(
            phone,
            phoneKnowledge: kb,
            guidePlatform: GuidePlatform.ios,
            neuralGuides: neural,
          )
          ..sounds = SoundTable.parse(
            File('assets/fuzzy/char_readings.txt').readAsStringSync(),
          );
    addTearDown(assistant.dispose);
    for (final entry in {
      '手機最小聲要去哪裡': 'volume',
      '看訊息的時候要靠很近': 'text_size',
    }.entries) {
      expect(parseVoiceCommand(entry.key), isA<UnknownCommand>());
      expect(guessVoiceCommand(entry.key, assistant.sounds!), isNull);
      neural.results = [entry.value];
      await assistant.handle(entry.key);
      final title = kb.guides.firstWhere((g) => g.id == entry.value).title;
      expect(
        assistant.outcome!.title == title ||
            assistant.outcome!.buttons.any((b) => b.label == title),
        isTrue,
        reason: entry.key,
      );
      expect(phone.places, isEmpty);
      expect(phone.opened, isEmpty);
    }
    final calls = neural.calls;
    await assistant.handle('我要看簡訊');
    expect(assistant.outcome!.title, '要開啟 簡訊 嗎？');
    await assistant.handle('我要去郵局');
    expect(assistant.outcome!.title, '要開啟導航嗎？');
    expect(neural.calls, calls);
  });

  test('packaged LiteRT embeddings retrieve the reported help requests', () {
    final index = BgeRankingPolicy.parse(
      jsonDecode(File('assets/bge/index.json').readAsStringSync())
          as Map<String, dynamic>,
      ByteData.sublistView(File('assets/bge/prototypes.f16').readAsBytesSync()),
    );
    final fixtures = jsonDecode(
      File('test/support/bge_routing_conflicts.json').readAsStringSync(),
    ) as List;
    for (final fixture in fixtures) {
      final embedding = (fixture['vector'] as List)
          .map((x) => (x as num).toDouble())
          .toList();
      final sparse = Map<String, int>.from(fixture['sparse'] as Map);
      expect(index.rank(embedding, sparse).firstOrNull, fixture['expected']);
    }
  });
}
