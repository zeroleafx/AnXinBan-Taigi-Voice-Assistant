import 'package:an_xin_ban/assistant_controller.dart';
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
      'I kiò lí chò siánn Mài kóng bi̍t-bé',
    );
    await assistant.handle('伊叫我匯款敢是詐騙');
    expect(
      taigiSpeech(assistant.outcome!),
      'Mài hō͘ i chînn Tāi-seng mn̄g ka-jîn',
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
}
