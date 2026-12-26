import 'package:an_xin_ban/assistant_controller.dart';
import 'package:an_xin_ban/scam_check.dart';
import 'package:an_xin_ban/taigi_phrases.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_phone.dart';

void main() {
  test('voice follow-up describes a request without running it', () async {
    final phone = FakePhone();
    final assistant = AssistantController(phone);
    addTearDown(assistant.dispose);

    await assistant.handle('幫我看這是不是詐騙');
    expect(assistant.outcome?.title, '對方要求你做什麼？');
    expect(taigiSpeech(assistant.outcome!), isNotNull);

    await assistant.handle('對方叫我打給110然後給他驗證碼123456');
    expect(assistant.outcome?.title, '先不要給驗證碼或密碼');
    expect(assistant.outcome?.heard, isNull);
    expect(taigiSpeech(assistant.outcome!), isNotNull);
    expect(phone.dialed, isEmpty);
  });

  test('「這是不是騙人的」 also asks what the caller wants', () async {
    final assistant = AssistantController(FakePhone());
    addTearDown(assistant.dispose);

    for (final words in ['這是不是騙人的', '這是不是詐騙']) {
      await assistant.handle(words);
      expect(assistant.outcome?.title, '對方要求你做什麼？', reason: words);
      expect(assistant.awaitingScamAnswer, isTrue);
      await assistant.handle('取消');
      expect(assistant.awaitingScamAnswer, isFalse);
    }
    // Said with the request: the advice at once, and nothing more to ask.
    await assistant.handle('這是不是騙人的，他叫我去提款機');
    expect(assistant.outcome?.title, '先不要匯款');
    expect(assistant.awaitingScamAnswer, isFalse);
  });

  test('the question and money warning use short spoken phrases', () async {
    final assistant = AssistantController(FakePhone());
    addTearDown(assistant.dispose);
    await assistant.handle('這是不是騙人的');
    expect(
      taigiSpeech(assistant.outcome!),
      'I kiò lí chò siáⁿ? Mài kóng bi̍t-bé.',
    );
    await assistant.handle('伊叫我匯款敢是詐騙');
    expect(
      taigiSpeech(assistant.outcome!),
      'Mài hō͘ i chîⁿ, tāi-seng mn̄g ka-jîn',
    );
  });

  test(
    'direct checks and uncertain descriptions provide cautious advice',
    () async {
      final assistant = AssistantController(FakePhone());
      addTearDown(assistant.dispose);

      await assistant.handle('伊叫我匯款敢是詐騙');
      expect(assistant.outcome?.title, '先不要匯款');
      await assistant.handle('幫我看這是不是詐騙');
      await assistant.handle('對方說有一個包裹');
      expect(assistant.outcome?.title, '目前無法判斷');
      await assistant.handle('現在幾點');
      expect(assistant.outcome?.title, startsWith('現在是'));
    },
  );

  test('being told to pay warns without being asked', () async {
    final phone = FakePhone();
    final assistant = AssistantController(phone);
    addTearDown(assistant.dispose);
    for (final (said, title) in [
      ('有人叫我匯款', '先不要匯款'),
      ('叫我匯款', '先不要匯款'),
      ('剛剛有人打電話叫我去轉帳', '先不要匯款'),
      ('警察說我帳戶有問題要我去提款機', '先不要匯款'),
      ('伊叫我去買點數', '先不要匯款'),
      ('我兒子打來說出事了要我匯錢', '先不要匯款'),
      ('對方跟我要驗證碼', '先不要給驗證碼或密碼'),
      ('銀行叫我點連結', '先不要點連結或裝程式'),
    ]) {
      await assistant.handle(said);
      expect(assistant.outcome!.title, title, reason: said);
      expect(assistant.outcome!.heard, isNull);
      expect(assistant.awaitingScamAnswer, isFalse);
      expect(assistant.outcome!.buttons.map((b) => b.label), [
        '打給家人',
        '打 165 反詐騙專線',
      ]);
    }
    expect(phone.dialed, isEmpty);
    await assistant.press(assistant.outcome!.buttons.last);
    expect(phone.dialed, ['165']);

    for (final said in [
      '傳簡訊給阿明說有人叫我匯款',
      '女兒叫我下載LINE',
      '女兒叫我吃飯',
      '有人叫我去吃飯',
      '我要匯款',
      '打給阿明',
    ]) {
      expect(checkScam(said, awaitingDescription: false), isNull, reason: said);
    }
  });
}
