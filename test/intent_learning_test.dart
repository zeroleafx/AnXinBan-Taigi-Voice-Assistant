import 'package:an_xin_ban/assistant_controller.dart';
import 'package:an_xin_ban/intent_learning.dart';
import 'package:an_xin_ban/sound_table.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_phone.dart';

void main() {
  test('explicit learning generalizes to edit and phonetic variants', () {
    final model = AdaptiveIntentModel();
    final sounds = SoundTable.parse('M liang 亮量\n');
    expect(model.rank('弄光一點', sounds), isEmpty);
    expect(model.remember('弄光一點', LearnedIntent.brightnessUp, sounds), isTrue);
    expect(model.rank('弄光一點', sounds).first.exact, isTrue);
    expect(
      model.rank('弄光一點點', sounds).first.intent,
      LearnedIntent.brightnessUp,
    );
    model.remember('弄亮一點', LearnedIntent.brightnessUp, sounds);
    expect(model.rank('弄量一點', sounds).first.intent, LearnedIntent.brightnessUp);
    expect(model.rank('弄量一點', sounds).first.exact, isFalse);
    expect(model.rank('我要吃午餐', sounds), isEmpty);
  });

  test(
    'correction updates both classifiers and replaces old exact mapping',
    () {
      final model = AdaptiveIntentModel();
      model.remember('弄光一點', LearnedIntent.brightnessUp, null);
      model.remember(
        '弄光一點',
        LearnedIntent.textUp,
        null,
        alternatives: [LearnedIntent.brightnessUp],
      );
      final restored = AdaptiveIntentModel.fromJson(model.toJson());
      expect(restored.rank('弄光一點', null).first.intent, LearnedIntent.textUp);
      expect(restored.phraseCount, 1);
      final weights = restored.toJson()['weights'] as Map;
      expect(weights.keys, containsAll(['brightnessUp', 'textUp']));
      expect(weights['brightnessUp'], isNot(equals([-3.5, 4.0, 3.0, 2.0])));
      expect(weights['textUp'], isNot(equals([-3.5, 4.0, 3.0, 2.0])));
    },
  );

  test('rejects unsafe inputs and caps memory', () {
    final model = AdaptiveIntentModel();
    for (final text in ['不要弄光一點', '救命', '傳簡訊給阿明', '0900123456']) {
      expect(model.remember(text, LearnedIntent.volumeUp, null), isFalse);
      expect(model.rank(text, null), isEmpty);
    }
    for (var i = 0; i < 90; i++) {
      model.remember(
        '弄光${String.fromCharCode(0x4e00 + i)}一點',
        LearnedIntent.brightnessUp,
        null,
      );
    }
    expect(model.phraseCount, AdaptiveIntentModel.maxPhrases);
  });

  test('別 blocks a phrase only when it means "do not"', () {
    for (final text in ['特別熱', '今天特別暗', '別人的字太小']) {
      expect(AdaptiveIntentModel.eligible(text), text);
    }
    for (final text in ['別開太亮', '你別太大聲', '這個別開', '特別不要太亮']) {
      expect(AdaptiveIntentModel.eligible(text), isNull, reason: text);
    }
  });

  test('explicit opt-in, cancellation, remembered mapping and reset', () async {
    final learning = IntentLearning.memory();
    final phone = FakePhone();
    final assistant = AssistantController(
      phone,
      intentLearning: learning,
      now: () => DateTime(2026, 12, 27, 10),
    );
    addTearDown(assistant.dispose);
    Future<void> tap(String label) => assistant.press(
      assistant.outcome!.buttons.singleWhere((b) => b.label == label),
    );
    Future<void> selectTime() async {
      await tap('選擇其他操作');
      await tap('時間與天氣');
      await tap('查時間');
    }

    await assistant.handle('報一下鐘頭');
    await selectTime();
    await tap('取消');
    expect(await learning.rank('報一下鐘頭', null), isEmpty);
    await assistant.handle('報一下鐘頭');
    await selectTime();
    await tap('只執行這次');
    expect(assistant.outcome!.title, startsWith('現在是'));
    expect(await learning.rank('報一下鐘頭', null), isEmpty);
    await assistant.handle('報一下鐘頭');
    await selectTime();
    await tap('記住並執行');
    await assistant.handle('報一下鐘頭');
    expect(assistant.outcome!.title, '要查時間嗎？');
    await tap('確認');
    assistant.learningPermitted = false;
    await assistant.handle('報一下鐘頭');
    expect(assistant.outcome!.title, '這句我還不會');
    await selectTime();
    expect(
      assistant.outcome!.buttons.map((b) => b.label),
      isNot(contains('記住並執行')),
    );
    await tap('只執行這次');
    expect(assistant.outcome!.title, startsWith('現在是'));
    assistant.learningPermitted = true;
    await learning.clear();
    await assistant.handle('報一下鐘頭');
    expect(assistant.outcome!.title, '這句我還不會');
    await assistant.handle('救命');
    expect(assistant.outcome!.buttons.map((b) => b.label), contains('打 119'));
    expect(phone.dialed, isEmpty);
  });

  test(
    'unknown brightness request offers manual recovery without consent',
    () async {
      final learning = IntentLearning.memory();
      final assistant = AssistantController(
        FakePhone(),
        intentLearning: learning,
      )..learningPermitted = false;
      addTearDown(assistant.dispose);
      Future<void> tap(String label) => assistant.press(
        assistant.outcome!.buttons.singleWhere((b) => b.label == label),
      );
      await assistant.handle('弄光一點');
      expect(assistant.outcome!.title, '這句我還不會');
      await tap('選擇其他操作');
      await tap('螢幕與文字');
      await tap('調高亮度');
      expect(assistant.outcome!.title, '要調高亮度嗎？');
      expect(assistant.outcome!.detail, isNull);
      expect(assistant.outcome!.buttons.map((b) => b.label), ['只執行這次', '取消']);
      await tap('取消');
      expect(await learning.rank('弄光一點', null), isEmpty);
    },
  );

  test(
    'back returns through the actual intent screens without learning',
    () async {
      final learning = IntentLearning.memory();
      final assistant = AssistantController(
        FakePhone(),
        intentLearning: learning,
      );
      addTearDown(assistant.dispose);
      Future<void> tap(String label) => assistant.press(
        assistant.outcome!.buttons.singleWhere((b) => b.label == label),
      );
      await assistant.handle('弄光一點');
      final root = assistant.outcome!;
      await tap('選擇其他操作');
      final categories = assistant.outcome!;
      await tap('螢幕與文字');
      final choices = assistant.outcome!;
      await tap('調高亮度');
      assistant.backIntent(assistant.outcome!);
      expect(assistant.outcome, same(choices));
      assistant.backIntent(assistant.outcome!);
      expect(assistant.outcome, same(categories));
      assistant.backIntent(assistant.outcome!);
      expect(assistant.outcome, same(root));
      assistant.backIntent(assistant.outcome!);
      expect(assistant.outcome, isNull);
      expect(await learning.rank('弄光一點', null), isEmpty);
    },
  );

  test('disabled learning cannot save and queued clear wins', () async {
    final learning = IntentLearning.memory();
    expect(
      await learning.remember(
        '報一下鐘頭',
        LearnedIntent.time,
        null,
        enabled: () => false,
      ),
      isFalse,
    );
    final saved = learning.remember(
      '報一下鐘頭',
      LearnedIntent.time,
      null,
      enabled: () => true,
    );
    final cleared = learning.clear();
    expect(await saved, isTrue);
    await cleared;
    expect(await learning.rank('報一下鐘頭', null), isEmpty);
  });
}
