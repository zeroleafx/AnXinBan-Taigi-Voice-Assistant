import 'dart:io';

import 'package:an_xin_ban/assistant_controller.dart';
import 'package:an_xin_ban/guide_network.dart';
import 'package:an_xin_ban/intent_learning.dart';
import 'package:an_xin_ban/phone_knowledge.dart';
import 'package:an_xin_ban/sound_table.dart';
import 'package:an_xin_ban/taigi_phrases.dart';
import 'package:an_xin_ban/taigi_sounds.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_phone.dart';

void main() {
  late PhoneKnowledgeBase kb;

  setUp(() {
    kb = PhoneKnowledgeBase.parse(
      File('assets/phone_knowledge/guides.json').readAsStringSync(),
    );
  });

  test('bundled guides have unique ids and both mobile platforms', () {
    expect(kb.guides, hasLength(29));
    for (final guide in kb.guides) {
      expect(guide.sources, isNotEmpty);
      for (final platform in [GuidePlatform.ios, GuidePlatform.android]) {
        expect(guide.forPlatform(platform), isNotEmpty, reason: guide.id);
        for (final step in guide.forPlatform(platform)) {
          expect(step.text, isNotEmpty);
          expect(step.cues, isNotEmpty);
          expect(step.cues.every((cue) => cue.label.isNotEmpty), isTrue);
          expect(taigiSounds(step.speech), isNotEmpty, reason: step.speech);
        }
      }
    }
  });

  test(
    'Wi-Fi variants, troubleshooting and platform specific instructions',
    () {
      for (final platform in [GuidePlatform.ios, GuidePlatform.android]) {
        for (final input in ['Wi-Fi 怎麼連', 'wifi按怎連', '歪嗨按怎連', '無線網路如何連線']) {
          expect(
            kb.search(input, platform).single.id,
            'wifi_connect',
            reason: input,
          );
        }
        expect(
          kb.search('wifi連不上怎麼辦', platform).single.id,
          'wifi_troubleshoot',
        );
        expect(kb.search('手機沒聲音怎麼辦', platform).single.id, 'no_sound');
        expect(kb.search('音量怎麼調', platform).single.id, 'volume');
        expect(kb.search('LINE怎麼傳相片', platform).single.id, 'line_photo');
      }
      final wifi = kb.guides.firstWhere((g) => g.id == 'wifi_connect');
      expect(wifi.forPlatform(GuidePlatform.ios)[1].text, contains('Wi-Fi'));
      expect(
        wifi.forPlatform(GuidePlatform.android)[1].text,
        contains('網路與網際網路'),
      );
      expect(kb.search('Wi-Fi怎麼連', GuidePlatform.other), isEmpty);
    },
  );

  test('semantic paraphrases, implicit help and lexical ablation', () {
    for (final platform in [GuidePlatform.ios, GuidePlatform.android]) {
      for (final entry in {
        '我袂曉接上家裡的網路': 'wifi_connect',
        '我欲看彼張囝仔傳來的相片': 'line_received_photo',
        '想要找前天的相片': 'find_photos',
        '我想欲揣下載的pdf': 'find_files',
        '我要怎樣換回剛才的軟體': 'switch_apps',
        '請教我對準黑白方塊': 'scan_qr',
        '相機問我是否同意怎麼辦': 'app_permissions',
      }.entries) {
        expect(
          kb.search(entry.key, platform).map((g) => g.id),
          contains(entry.value),
          reason: entry.key,
        );
      }
      expect(
        kb.search('我欲看彼張囝仔傳來的相片', platform, includeSemantic: false),
        isEmpty,
      );
      expect(kb.search('驗證碼是什麼', platform).single.id, 'verification_safety');
      for (final input in [
        '驗證碼123456怎麼給別人',
        '有人叫我給驗證碼',
        '銀行帳號在哪裡',
        '打給阿明說wifi怎麼連',
        '開手電筒',
      ]) {
        expect(kb.search(input, platform), isEmpty, reason: input);
      }
    }
  });

  test('settings, LINE calls, voice messages, no sound and full storage', () {
    for (final platform in [GuidePlatform.ios, GuidePlatform.android]) {
      for (final entry in {
        '設定在哪': 'open_settings',
        '我找不到設定那個圖': 'open_settings',
        'LINE要怎麼打電話給女兒': 'line_call',
        '我想跟阿孫視訊，毋知影按怎用': 'line_call',
        '怎麼錄音傳給兒子': 'line_voice_message',
        '怎麼把聲音傳給阿明': 'line_voice_message',
        '怎麼關掉靜音': 'no_sound',
        '手機空間不夠': 'storage_full',
        '手機說儲存空間不足': 'storage_full',
        // The new topics do not take over what others already answer.
        '藍牙設定在哪': 'bluetooth',
        '字體的設定在哪': 'text_size',
        '鈴聲怎麼調大聲': 'volume',
        'LINE怎麼傳照片': 'line_photo',
        'LINE傳不出去怎麼辦': 'message_troubleshoot',
      }.entries) {
        expect(kb.search(entry.key, platform).map((g) => g.id), [
          entry.value,
        ], reason: entry.key);
      }
      for (final input in ['提醒我清冰箱', '手機電池容量不足', '冰箱空間不夠']) {
        expect(kb.search(input, platform), isEmpty, reason: input);
      }
    }
  });

  test('asking how to call on LINE is not a call; a call still is', () async {
    final phone = FakePhone();
    final assistant = AssistantController(
      phone,
      phoneKnowledge: kb,
      guidePlatform: GuidePlatform.ios,
    );
    addTearDown(assistant.dispose);
    await assistant.handle('LINE要怎麼打電話給女兒');
    expect(assistant.outcome!.title, '用 LINE 語音、視訊通話');
    for (final input in ['用LINE打電話給阿明', '打電話給賴小姐', '怎麼打電話給賴小姐']) {
      expect(
        PhoneKnowledgeBase.asksHowToCallOnLine(input),
        isFalse,
        reason: input,
      );
      await assistant.handle(input);
      expect(assistant.outcome!.title, isNot('用 LINE 語音、視訊通話'), reason: input);
    }
    expect(phone.dialed, isEmpty);
  });

  test('implicit photo question opens a guide, not an app', () async {
    final phone = FakePhone();
    final assistant = AssistantController(
      phone,
      phoneKnowledge: kb,
      guidePlatform: GuidePlatform.ios,
    );
    addTearDown(assistant.dispose);
    await assistant.handle('我欲看彼張囝仔傳來的相片');
    expect(assistant.outcome!.title, '找家人傳來的照片');
    expect(phone.opened, isEmpty);
    expect(phone.dialed, isEmpty);
  });

  test('phonetic fallback and cautious rejection', () {
    final sounds = SoundTable.parse('M tong 筒桶\n');
    expect(
      kb.search('手電桶按怎開', GuidePlatform.ios, sounds: sounds).single.id,
      'flashlight',
    );
    for (final input in [
      '開手電筒',
      '音量調大',
      '手機沒聲音',
      '今天心情不錯',
      '怎麼煮飯',
      '打給阿明說wifi怎麼連',
      '救命wifi怎麼連',
    ]) {
      expect(kb.search(input, GuidePlatform.ios), isEmpty, reason: input);
    }
    expect(kb.search('亮度跟音量怎麼調', GuidePlatform.ios).length, 2);
  });

  test(
    'guide supports back, next, speech and finish without device action',
    () async {
      final phone = FakePhone()..offline = true;
      final assistant = AssistantController(
        phone,
        phoneKnowledge: kb,
        guidePlatform: GuidePlatform.ios,
      );
      addTearDown(assistant.dispose);
      Future<void> tap(String label) => assistant.press(
        assistant.outcome!.buttons.singleWhere((b) => b.label == label),
      );
      await assistant.handle('Wi-Fi 怎麼連');
      final first = assistant.outcome!;
      expect(first.title, '連接 Wi-Fi');
      expect(first.guideProgress, '第 1 / 5 步');
      expect(taigiSpeech(first), first.guideSpeech);
      await tap('下一步');
      expect(assistant.outcome!.guideProgress, '第 2 / 5 步');
      assistant.backIntent(assistant.outcome!);
      expect(assistant.outcome, same(first));
      for (var i = 0; i < 4; i++) {
        await tap('下一步');
      }
      await tap('完成');
      expect(assistant.outcome!.title, '教學完成');
      expect(phone.settingsOpened, 0);
      expect(phone.opened, isEmpty);
      expect(phone.dialed, isEmpty);
      // How-to must not switch the light; the imperative still does.
      await assistant.handle('手電筒怎麼開');
      expect(assistant.outcome!.title, '使用手電筒');
      expect(phone.torch, isNull);
      await assistant.handle('開手電筒');
      expect(phone.torch, isTrue);
      await assistant.handle('救命');
      expect(assistant.outcome!.buttons.map((b) => b.label), contains('打 119'));
    },
  );

  test('network complaints select offline recovery guides', () {
    for (final platform in [GuidePlatform.ios, GuidePlatform.android]) {
      for (final entry in {
        '不小心開到飛航': 'airplane_mode',
        '飛航模式開了': 'airplane_mode',
        '關掉網路': 'mobile_data',
        '行動數據沒開': 'mobile_data',
        '沒辦法傳東西': 'message_troubleshoot',
        'LINE傳不出去': 'message_troubleshoot',
        '傳訊息傳不出去': 'message_troubleshoot',
        '關掉網路沒辦法傳東西': 'message_troubleshoot',
      }.entries) {
        expect(
          kb.search(entry.key, platform).single.id,
          entry.value,
          reason: entry.key,
        );
      }
      expect(kb.search('傳訊息給阿明說LINE傳不出去', platform), isEmpty);
      final airplane = kb.guides.firstWhere((g) => g.id == 'airplane_mode');
      expect(
        airplane
            .forPlatform(platform)
            .expand((s) => s.cues)
            .any(
              (c) =>
                  c.symbol == GuideSymbol.airplane &&
                  c.state == GuideSwitchState.off,
            ),
        isTrue,
      );
    }
  });

  test('declarative network complaints use semantic fallback, not a question whitelist', () {
    for (final platform in [GuidePlatform.ios, GuidePlatform.android]) {
      for (final input in [
        '我家裡的網路接不到',
        '家裡網路接不上',
        'Wi-Fi連不到',
        '網路連袂到',
        'wifi斷線',
      ]) {
        expect(PhoneKnowledgeBase.isQuestion(input), isFalse, reason: input);
        expect(
          kb.search(input, platform).single.id,
          'wifi_troubleshoot',
          reason: input,
        );
        expect(
          kb.search(input, platform, includeSemantic: false),
          isEmpty,
          reason: input,
        );
      }
      for (final input in [
        '我家裡有網路',
        '我家裡的網路連接好了',
        '我下載了新的App',
        '我想看電影',
        '打給阿明說我家裡的網路接不到',
        '用LINE跟女兒說家裡網路接不到',
        '我家裡的瓦斯接不到',
      ]) {
        expect(kb.search(input, platform), isEmpty, reason: input);
      }
    }
  });

  test(
    'screenshot transcript opens network diagnosis before intent learning',
    () async {
      final phone = FakePhone()..offline = true;
      final assistant =
          AssistantController(
              phone,
              phoneKnowledge: kb,
              guidePlatform: GuidePlatform.ios,
              intentLearning: IntentLearning.memory(),
            )
            ..sounds = SoundTable.parse(
              File('assets/fuzzy/char_readings.txt').readAsStringSync(),
            );
      addTearDown(assistant.dispose);
      await assistant.handle('我家裡的網路接不到');
      expect(assistant.outcome!.title, '檢查網路');
      expect(assistant.outcome!.buttons.map((b) => b.label), contains('有小飛機'));
      expect(phone.opened, isEmpty);
      expect(phone.dialed, isEmpty);
    },
  );

  test('offline app launch offers recovery without sending anything', () async {
    final phone = FakePhone()..offline = true;
    final assistant = AssistantController(
      phone,
      phoneKnowledge: kb,
      guidePlatform: GuidePlatform.ios,
    );
    addTearDown(assistant.dispose);
    Future<void> tap(String label) => assistant.press(
      assistant.outcome!.buttons.singleWhere((b) => b.label == label),
    );
    await assistant.handle('打開LINE');
    await tap('確認');
    final original = assistant.outcome!;
    expect(original.title, '手機目前沒有網路連線');
    await tap('檢查網路');
    expect(assistant.outcome!.title, '檢查網路與訊息傳送');
    expect(assistant.outcome!.guideCues.single.symbol, GuideSymbol.airplane);
    assistant.backIntent(assistant.outcome!);
    expect(assistant.outcome, same(original));
    expect(phone.lineShares, isEmpty);
    expect(phone.opened, isEmpty);
  });

  test('iOS asks rather than guessing, then routes by answer', () async {
    final phone = FakePhone()..offline = true;
    final assistant = AssistantController(
      phone,
      phoneKnowledge: kb,
      guidePlatform: GuidePlatform.ios,
    );
    addTearDown(assistant.dispose);
    Future<void> tap(String label) => assistant.press(
      assistant.outcome!.buttons.singleWhere((b) => b.label == label),
    );
    await assistant.handle('LINE傳不出去');
    expect(assistant.outcome!.buttons.map((b) => b.label), contains('有小飛機'));
    expect(taigiSounds(assistant.outcome!.guideSpeech!), isNotEmpty);
    final initial = assistant.outcome!;
    await tap('沒有小飛機');
    expect(
      assistant.outcome!.buttons.map((b) => b.label),
      contains('連家裡的 Wi-Fi'),
    );
    await tap('連家裡的 Wi-Fi');
    expect(assistant.outcome!.title, '連接 Wi-Fi');
    assistant.backIntent(assistant.outcome!);
    assistant.backIntent(assistant.outcome!);
    expect(assistant.outcome, same(initial));
    await tap('有小飛機');
    await assistant.recheckGuideNetwork(assistant.outcome!);
    expect(assistant.outcome!.buttons.map((b) => b.label), contains('有小飛機'));
    await tap('有小飛機');
    await tap('檢查飛航模式');
    expect(assistant.outcome!.title, '不小心開到飛航模式');
    expect(phone.settingsOpened, 0);
    expect(phone.lineShares, isEmpty);
  });

  test(
    'Android separates known airplane and Wi-Fi flags, then refreshes',
    () async {
      final phone = FakePhone()
        ..networkOverride = (
          link: NetworkLink.none,
          airplaneMode: true,
          wifiEnabled: false,
        );
      final assistant = AssistantController(
        phone,
        phoneKnowledge: kb,
        guidePlatform: GuidePlatform.android,
      );
      addTearDown(assistant.dispose);
      await assistant.handle('LINE傳不出去');
      expect(assistant.outcome!.detail, contains('偵測到飛航模式已開啟'));
      expect(
        assistant.outcome!.buttons.map((b) => b.label),
        isNot(contains('有小飛機')),
      );
      phone.networkOverride = (
        link: NetworkLink.none,
        airplaneMode: false,
        wifiEnabled: false,
      );
      await assistant.refreshGuideNetwork();
      expect(assistant.outcome!.detail, contains('Wi-Fi 沒有開啟'));
      phone.networkOverride = (
        link: NetworkLink.wifi,
        airplaneMode: true,
        wifiEnabled: true,
      );
      await assistant.refreshGuideNetwork();
      expect(assistant.outcome!.detail, contains('不代表一定能上網'));
      expect(
        assistant.outcome!.buttons.map((b) => b.label),
        contains('檢查 LINE 訊息'),
      );
      await assistant.press(
        assistant.outcome!.buttons.singleWhere((b) => b.label == '檢查 LINE 訊息'),
      );
      expect(assistant.outcome!.guideProgress, '第 7 / 8 步');
      expect(phone.lineShares, isEmpty);
      expect(phone.opened, isEmpty);
    },
  );

  test('unknown status is not diagnosed as offline and generic app recovery is not LINE', () async {
    final phone = FakePhone()..offline = true;
    final assistant = AssistantController(
      phone,
      phoneKnowledge: kb,
      guidePlatform: GuidePlatform.ios,
    );
    addTearDown(assistant.dispose);
    Future<void> tap(String label) => assistant.press(
      assistant.outcome!.buttons.singleWhere((b) => b.label == label),
    );
    await assistant.handle('打開YouTube');
    await tap('確認');
    await tap('檢查網路');
    phone.networkOverride = unknownNetwork;
    await assistant.refreshGuideNetwork();
    expect(assistant.outcome!.detail, contains('無法確認'));
    phone.networkOverride = (
      link: NetworkLink.cellular,
      airplaneMode: null,
      wifiEnabled: null,
    );
    await assistant.refreshGuideNetwork();
    expect(
      assistant.outcome!.buttons.map((b) => b.label),
      isNot(contains('檢查 LINE 訊息')),
    );
    expect(phone.opened, isEmpty);
  });

  test(
    'browse then select and back; LINE photo teaching does not launch LINE',
    () async {
      final phone = FakePhone();
      final assistant = AssistantController(
        phone,
        phoneKnowledge: kb,
        guidePlatform: GuidePlatform.android,
      );
      addTearDown(assistant.dispose);
      await assistant.handle('手機操作教學');
      final menu = assistant.outcome!;
      expect(menu.buttons.map((b) => b.label), contains('連接 Wi-Fi'));
      await assistant.press(
        menu.buttons.singleWhere((b) => b.label == '用 LINE 傳照片'),
      );
      expect(assistant.outcome!.guideProgress, '第 1 / 4 步');
      expect(phone.opened, isEmpty);
      assistant.backIntent(assistant.outcome!);
      expect(assistant.outcome, same(menu));
      await assistant.handle('LINE怎麼傳相片');
      expect(assistant.outcome!.title, '用 LINE 傳照片');
      expect(phone.opened, isEmpty);
    },
  );
}
