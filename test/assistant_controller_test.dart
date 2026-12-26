import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:an_xin_ban/assistant_controller.dart';
import 'package:an_xin_ban/contact_matcher.dart';
import 'package:an_xin_ban/call_aliases.dart';
import 'package:an_xin_ban/call_feedback.dart';
import 'package:an_xin_ban/emergency_store.dart';
import 'package:an_xin_ban/place.dart';
import 'package:an_xin_ban/voice_command.dart';

import 'support/fake_phone.dart';
import 'support/sounds.dart';

const daughter = ContactEntry(name: '女兒', numbers: ['0911-111-111']);

void main() {
  late FakePhone phone;
  late MemoryEmergencyStore store;
  late AssistantController assistant;

  AssistantOutcome shown() => assistant.outcome!;
  List<String> buttons() => [for (final b in shown().buttons) b.label];
  Future<void> tap(String label) =>
      assistant.press(shown().buttons.singleWhere((b) => b.label == label));

  setUp(() {
    phone = FakePhone()
      ..contacts = const [
        ContactEntry(name: '阿明', numbers: ['0912 345 678']),
        ContactEntry(name: '王小明', numbers: ['0922']),
        ContactEntry(name: '陳志明', numbers: ['0933']),
      ];
    store = MemoryEmergencyStore();
    assistant = AssistantController(
      phone,
      store: store,
      aliases: CallAliases.memory(),
      feedback: CallFeedback.memory(),
      now: () => DateTime(2026, 11, 10, 15, 5),
    );
  });
  tearDown(() => assistant.dispose());

  test('paired app routes sharing and SOS through family actions', () async {
    var shares = 0;
    Place? sos;
    final paired = AssistantController(
      phone,
      usesPairedFamily: true,
      onShareLocation: () async => shares++,
      onFamilySos: (place) async {
        sos = place;
        return true;
      },
    );
    addTearDown(paired.dispose);
    paired.emergencyContact = daughter;
    for (final phrase in ['分享我的位置', '用LINE傳我的位置', '把我的位置傳給女兒']) {
      await paired.handle(phrase);
    }
    expect(shares, 3);
    await paired.handle('救命');
    expect(paired.outcome!.buttons.map((button) => button.label), [
      '打 119',
      '通知家人我的位置',
    ]);
    expect(phone.dialed, isEmpty);
    await paired.press(
      paired.outcome!.buttons.singleWhere(
        (button) => button.label == '通知家人我的位置',
      ),
    );
    expect(sos, isNull);
    expect(paired.outcome!.title, '要通知家人嗎？');
    await paired.press(
      paired.outcome!.buttons.firstWhere((b) => b.label == '取消'),
    );
    expect(sos, isNull);
    await paired.showEmergency();
    await paired.press(
      paired.outcome!.buttons.firstWhere((b) => b.label == '通知家人我的位置'),
    );
    await paired.press(
      paired.outcome!.buttons.firstWhere((b) => b.label == '確認'),
    );
    expect(sos, isNotNull);
    expect(paired.outcome!.title, '已送出位置通知');
    expect(phone.texts, isEmpty);
    expect(phone.lineShares, isEmpty);
  });

  test(
    'external actions wait for confirmation and cancellation does not launch',
    () async {
      await assistant.handle('幫我開LINE');
      expect(phone.opened, isEmpty);
      expect(buttons(), ['確認', '取消']);
      final stale = shown().buttons.first;
      await tap('取消');
      expect(phone.opened, isEmpty);
      await assistant.press(stale);
      expect(phone.opened, isEmpty);
      await assistant.handle('幫我開LINE');
      final confirm = shown().buttons.first;
      await assistant.press(confirm);
      await assistant.press(confirm);
      expect(phone.opened, [PhoneApp.line]);
    },
  );

  test(
    'contact confirmation shows number and never dials before approval',
    () async {
      await assistant.handle('打給王小明');
      expect(phone.dialed, isEmpty);
      expect(shown().detail, '0922');
      await tap('確認');
      expect(phone.dialed, ['0922']);
    },
  );

  group('apps', () {
    test('"幫我開 LINE" really opens LINE', () async {
      await assistant.handle('幫我開LINE');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.opened, [PhoneApp.line]);
      expect(shown().tone, OutcomeTone.done);
      expect(shown().title, '已打開 LINE');
      expect(shown().heard, '幫我開LINE');
      expect(assistant.working, false);
    });

    test('a missing app is reported instead of failing silently', () async {
      await assistant.handle('開YouTube');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().tone, OutcomeTone.problem);
      expect(shown().title, '手機裡找不到 YouTube');
    });

    test('any installed app opens by its name', () async {
      await assistant.handle('打開相機');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.openedNamed, ['相機']);
      expect(shown().title, '已打開相機');

      await assistant.handle('幫我打開 Instagram');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().title, '已打開 Instagram');
    });

    test('an app that is not there is named in the answer', () async {
      await assistant.handle('打開股票');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().tone, OutcomeTone.problem);
      expect(shown().title, '找不到「股票」');
    });

    test('"開冷氣" is not treated as a missing app', () async {
      await assistant.handle('開冷氣');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().title, '這句我還不會');
      expect(shown().showExamples, true);
    });
  });

  group('calls', () {
    test('calling a unique contact dials their number', () async {
      phone.contacts = phone.contacts.take(1).toList();
      await assistant.handle('打電話給阿明');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.dialed, ['0912 345 678']);
      expect(shown().title, '打給 阿明');
    });

    test('several matches ask which one, then call it', () async {
      phone.contacts = phone.contacts.skip(1).toList();
      await assistant.handle('打給阿明');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.dialed, isEmpty);
      expect(shown().title, '要打給哪一位？');
      expect(names(shown().choices), ['王小明', '陳志明']);

      await assistant.choose(shown().choices.last);
      await tap('只撥這次');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.dialed, ['0933']);
      expect(shown().title, '打給 陳志明');
      expect(shown().choices, isEmpty);
    });

    test('without contacts permission it offers the settings', () async {
      phone.contactsAllowed = false;
      await assistant.handle('打給阿明');
      if (buttons().contains('確認')) await tap('確認');
      expect(buttons(), ['打開設定']);
      await tap('打開設定');
      expect(phone.settingsOpened, 1);
      expect(shown().title, '需要通訊錄權限', reason: 'the card stays');
    });

    test('spoken numbers and emergency services are dialed', () async {
      await assistant.handle('撥一一九');
      if (buttons().contains('確認')) await tap('確認');
      await assistant.handle('叫救護車');
      if (buttons().contains('確認')) await tap('確認');
      await assistant.handle('幫我報警');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.dialed, ['119', '119', '110']);
    });
  });

  group('where am I', () {
    test('shows the address and opens the map', () async {
      await assistant.handle('我在哪裡');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().title, '你在這裡');
      expect(shown().detail, '彰化縣彰化市中山路三段185巷16號');
      expect(buttons(), ['打開地圖']);

      await tap('打開地圖');
      await tap('確認');
      expect(phone.maps.single.latitude, 24.08123);
      expect(shown().title, '你在這裡', reason: 'the card stays');
    });

    test('offers to send it to the emergency contact', () async {
      store.contact = daughter;
      await assistant.initialize();
      await assistant.handle('我在哪裡');
      if (buttons().contains('確認')) await tap('確認');
      expect(buttons(), ['打開地圖', '傳給 女兒']);

      await tap('傳給 女兒');
      await tap('確認');
      final (number, body) = phone.texts.single;
      expect(number, '0911-111-111');
      expect(body, contains('彰化縣彰化市中山路三段185巷16號'));
      expect(body, contains('query=24.08123,120.55861'));
      expect(shown().title, '把位置傳給 女兒');
    });

    test('without an address it shows the coordinates', () async {
      phone.location = const LocationFound(
        Place(latitude: 24.08123, longitude: 120.55861),
      );
      await assistant.handle('我在哪裡');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().detail, '24.0812, 120.5586');
    });

    test('explains what is missing when the location is unavailable', () async {
      phone.location = const LocationDenied();
      await assistant.handle('我在哪裡');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().title, '需要定位權限');
      await tap('打開設定');
      expect(phone.settingsOpened, 1);

      phone.location = const LocationOff();
      await assistant.handle('我在哪裡');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().title, '定位沒有打開');
      await tap('打開定位');
      expect(phone.locationSettingsOpened, 1);

      phone.location = const LocationUnavailable();
      await assistant.handle('我在哪裡');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().title, '現在找不到位置');
    });
  });

  group('sending my location', () {
    test('to a named contact opens a text message to them', () async {
      phone.contacts = [...phone.contacts, daughter];
      await assistant.handle('把我的位置傳給女兒');
      if (buttons().contains('確認')) await tap('確認');
      final (number, body) = phone.texts.single;
      expect(number, '0911-111-111');
      expect(body, startsWith('我在這裡：彰化縣'));
      expect(phone.lineShares, isEmpty);
      expect(shown().title, '把位置傳給 女兒');
    });

    test('a name with several matches asks which one', () async {
      phone.contacts = phone.contacts.skip(1).toList();
      await assistant.handle('傳位置給阿明');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().title, '要傳給哪一位？');
      expect(phone.texts, isEmpty);
      await assistant.choose(shown().choices.first);
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.texts.single.$1, '0922');
    });

    test('with no one named it goes to the emergency contact', () async {
      store.contact = daughter;
      await assistant.initialize();
      await assistant.handle('分享我的位置');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.texts.single.$1, '0911-111-111');
    });

    test('with no one to send to, LINE asks who gets it', () async {
      await assistant.handle('分享我的位置');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.lineShares.single, contains('我在這裡：'));
      expect(phone.texts, isEmpty);
      expect(shown().title, '選一位朋友傳位置');
    });

    test('"用 LINE" always goes through LINE', () async {
      store.contact = daughter;
      await assistant.initialize();
      await assistant.handle('用LINE傳我的位置');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.lineShares, hasLength(1));
      expect(phone.texts, isEmpty);
    });

    test('a phone without LINE falls back to a text message', () async {
      phone.hasLine = false;
      await assistant.handle('分享我的位置');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.texts.single.$1, isNull);
      expect(shown().title, '選一位聯絡人傳位置');
    });

    test('an unknown name is reported', () async {
      await assistant.handle('把位置傳給阿嬤');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().title, '找不到「阿嬤」');
      expect(phone.texts, isEmpty);
    });
  });

  group('help', () {
    test('"救命" calls the emergency contact at once', () async {
      store.contact = daughter;
      await assistant.initialize();
      await assistant.handle('救命！');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.dialed, ['0911-111-111']);
      expect(shown().title, '正在打給 女兒');
      expect(shown().tone, OutcomeTone.problem);
      expect(buttons(), ['打給 女兒', '打 119', '把位置傳給 女兒', '管理緊急聯絡人']);
    });

    test('the SOS button shows the same card without calling', () async {
      store.contact = daughter;
      await assistant.initialize();
      await assistant.showEmergency();
      expect(phone.dialed, isEmpty);
      expect(shown().title, '需要幫忙嗎？');
      expect(shown().heard, isNull);

      await tap('打 119');
      await tap('打給 女兒');
      expect(phone.dialed, ['119', '0911-111-111']);
      expect(shown().title, '需要幫忙嗎？', reason: 'the card stays');
    });

    test('sends an urgent location message to the contact', () async {
      store.contact = daughter;
      await assistant.initialize();
      await assistant.showEmergency();
      await tap('把位置傳給 女兒');
      await tap('確認');
      final (number, body) = phone.texts.single;
      expect(number, '0911-111-111');
      expect(body, startsWith('我需要幫忙。我在這裡：'));
    });

    test('with no contact it never dials by itself', () async {
      await assistant.handle('我跌倒了');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.dialed, isEmpty);
      expect(buttons(), ['打 119', '用 LINE 傳我的位置', '設定緊急聯絡人']);

      await tap('設定緊急聯絡人');
      expect(shown().title, '緊急聯絡人');
      expect(shown().detail, '還沒設定');
      expect(buttons(), ['從通訊錄選']);
    });

    test('a phone that cannot call says so', () async {
      phone.canDial = false;
      await assistant.showEmergency();
      await tap('打 119');
      expect(shown().title, '這支手機沒辦法撥號');
    });
  });

  group('trouble', () {
    test('feeling unwell offers calls and makes none', () async {
      store.contact = daughter;
      await assistant.initialize();
      await assistant.handle('我頭暈');
      expect(phone.dialed, isEmpty);
      expect(shown().title, '要找人幫忙嗎？');
      expect(buttons(), ['打給 女兒', '打 119', '把位置傳給 女兒']);
      await tap('打給 女兒');
      expect(phone.dialed, ['0911-111-111']);

      await assistant.handle('我胸口痛');
      expect(shown().title, '要打 119 嗎？');
      expect(buttons().first, '打 119');
      expect(phone.dialed, hasLength(1));
      await tap('打 119');
      expect(phone.dialed.last, '119');
    });

    test('without an emergency contact family is picked, then asked', () async {
      phone.picked = daughter;
      await assistant.handle('我不舒服');
      await tap('打給家人');
      expect(shown().title, '要打給 女兒 嗎？');
      expect(phone.dialed, isEmpty);
      await tap('確認');
      expect(phone.dialed, ['0911-111-111']);

      phone.picked = null;
      await assistant.handle('我不舒服');
      await tap('打給家人');
      expect(shown().title, '要找人幫忙嗎？', reason: 'the card stays');
    });

    test('a paired phone offers the people the family listed', () async {
      final paired = AssistantController(
        phone,
        usesPairedFamily: true,
        onFamilySos: (_) async => true,
      )..familyContacts = [daughter];
      addTearDown(paired.dispose);
      await paired.handle('我迷路了');
      expect(paired.outcome!.buttons.map((b) => b.label), ['通知家人我的位置', '打給家人']);
      await paired.press(paired.outcome!.buttons.last);
      expect(paired.outcome!.choices, [daughter]);
      await paired.choose(daughter);
      expect(paired.outcome!.title, '要打給 女兒 嗎？');
      expect(phone.dialed, isEmpty);

      paired.familyPlaces = {'家': '彰化市中山路'};
      await paired.handle('我迷路了');
      await paired.press(
        paired.outcome!.buttons.singleWhere((b) => b.label == '帶我回家'),
      );
      expect(paired.outcome!.title, '要開啟導航嗎？');
      expect(paired.outcome!.detail, '彰化市中山路');
    });

    test('someone lost can go home only once a home is saved', () async {
      SharedPreferences.setMockInitialValues({});
      store.contact = daughter;
      await assistant.initialize();
      await assistant.handle('我迷路了');
      expect(buttons(), ['把位置傳給 女兒', '打給 女兒']);
      await tap('把位置傳給 女兒');
      expect(phone.texts, isEmpty, reason: 'asks first');
      await tap('確認');
      expect(phone.texts.single.$2, startsWith('我需要幫忙。'));

      SharedPreferences.setMockInitialValues({
        'solo.home.destination': ['24.1,120.5', '我家的地址'],
      });
      await assistant.handle('我迷路了');
      await tap('帶我回家');
      expect(shown().detail, '我家的地址');
      expect(phone.places, isEmpty);
      await tap('確認');
      expect(phone.places, ['24.1,120.5']);
    });
  });

  group('emergency contact', () {
    test('manual management replaces and removes the saved contact', () async {
      store.contact = daughter;
      await assistant.initialize();
      await assistant.showEmergency();
      await tap('管理緊急聯絡人');
      phone.picked = phone.contacts.first;
      await tap('換一位');
      expect(store.contact, phone.picked);
      await assistant.showEmergency();
      await tap('管理緊急聯絡人');
      await tap('取消緊急聯絡人');
      await tap('保留聯絡人');
      expect(store.contact, phone.picked);
      await tap('取消緊急聯絡人');
      await tap('確認取消');
      expect(store.contact, isNull);
      expect(assistant.emergencyContact, isNull);
      expect(buttons(), ['從通訊錄選']);
      await assistant.showEmergency();
      expect(buttons(), ['打 119', '用 LINE 傳我的位置', '設定緊急聯絡人']);
      expect(phone.dialed, isEmpty);
    });

    test('is set by name and remembered', () async {
      phone.contacts = [...phone.contacts, daughter];
      await assistant.handle('把女兒設成緊急聯絡人');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().title, '緊急聯絡人');
      expect(shown().detail, '女兒 0911-111-111');
      expect(shown().tone, OutcomeTone.done);
      expect(store.contact!.name, '女兒');

      final next = AssistantController(phone, store: store);
      addTearDown(next.dispose);
      await next.initialize();
      expect(next.emergencyContact!.number, '0911-111-111');
    });

    test('several matches ask which one, then save it', () async {
      phone.contacts = phone.contacts.skip(1).toList();
      await assistant.handle('緊急聯絡人改成阿明');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().title, '要設定哪一位？');
      await assistant.choose(shown().choices.last);
      if (buttons().contains('確認')) await tap('確認');
      expect(store.contact!.name, '陳志明');
      expect(phone.dialed, isEmpty, reason: 'choosing here must not call');
    });

    test('can be picked from the contact list', () async {
      await assistant.handle('設定緊急聯絡人');
      if (buttons().contains('確認')) await tap('確認');
      phone.picked = daughter;
      await tap('從通訊錄選');
      expect(shown().detail, '女兒 0911-111-111');
      expect(assistant.emergencyContact, daughter);
    });

    test('cancelling the picker changes nothing', () async {
      store.contact = daughter;
      await assistant.initialize();
      await assistant.handle('我的緊急聯絡人是誰');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().detail, '女兒 0911-111-111');
      await tap('換一位');
      expect(shown().detail, '女兒 0911-111-111');
      expect(assistant.emergencyContact, daughter);
    });

    test('can be removed', () async {
      store.contact = daughter;
      await assistant.initialize();
      await assistant.handle('取消緊急聯絡人');
      if (buttons().contains('確認')) await tap('確認');
      expect(store.contact, isNull);
      expect(assistant.emergencyContact, isNull);
    });
  });

  group('messages', () {
    test('a text message opens to the contact with the words said', () async {
      phone.contacts = phone.contacts.take(1).toList();
      await assistant.handle('傳簡訊給阿明說我晚一點到');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.texts.single, ('0912 345 678', '我晚一點到'));
      expect(shown().title, '傳簡訊給 阿明');
      expect(shown().detail, '「我晚一點到」');
    });

    for (final app in ['LINE', 'YouTube', 'Facebook']) {
      test('opening $app offline shows the network prompt', () async {
        phone.offline = true;
        await assistant.handle('打開$app');
        await tap('確認');
        expect(phone.opened, isEmpty);
        expect(shown().title, '手機目前沒有網路連線');
      });
    }

    test('an offline phone explains why LINE cannot send', () async {
      phone.offline = true;
      await assistant.handle('用LINE跟女兒說我到了');
      await tap('確認');
      expect(phone.lineShares, isEmpty);
      expect(shown().title, '手機目前沒有網路連線');
    });

    test('a LINE message lets the person pick who gets it', () async {
      await assistant.handle('用LINE跟女兒說我到了');
      if (buttons().contains('確認')) await tap('確認');
      expect(phone.lineShares, ['我到了']);
      expect(shown().title, '選一位朋友傳 LINE');
    });

    test('a phone that cannot text says so', () async {
      phone.canText = false;
      phone.contacts = phone.contacts.take(1).toList();
      await assistant.handle('傳簡訊給阿明');
      if (buttons().contains('確認')) await tap('確認');
      expect(shown().title, '這支手機沒辦法傳訊息');
    });
  });

  test('flashlight turns on with a one-tap off button', () async {
    await assistant.handle('開手電筒');
    if (buttons().contains('確認')) await tap('確認');
    expect(phone.torch, true);
    expect(buttons(), ['關掉手電筒']);

    await tap('關掉手電筒');
    expect(phone.torch, false);
    expect(shown().title, '手電筒關了');
    expect(buttons(), isEmpty);
  });

  test('a short "關掉" after switching on turns the light off', () async {
    await assistant.handle('開手電筒');
    if (buttons().contains('確認')) await tap('確認');
    expect(assistant.torchOn, true);
    assistant.clear();

    await assistant.handle('關掉');
    if (buttons().contains('確認')) await tap('確認');
    expect(phone.torch, false);
    expect(assistant.torchOn, false);
    expect(assistant.outcome!.title, '手電筒關了');

    // With the light off, "關掉" alone means nothing yet.
    await assistant.handle('關掉');
    if (buttons().contains('確認')) await tap('確認');
    expect(assistant.outcome!.title, '這句我還不會');
  });

  test('saying just "手電筒" switches it over', () async {
    await assistant.handle('手電筒');
    if (buttons().contains('確認')) await tap('確認');
    expect(phone.torch, true);
    await assistant.handle('手電筒');
    if (buttons().contains('確認')) await tap('確認');
    expect(phone.torch, false);
  });

  test('a light switched off in the control centre updates the card', () async {
    await assistant.handle('開手電筒');
    if (buttons().contains('確認')) await tap('確認');
    expect(assistant.outcome!.title, '手電筒開了');

    phone.torch = false; // switched off outside the app
    await assistant.syncTorch();
    expect(assistant.torchOn, false);
    expect(assistant.outcome!.title, '手電筒關了');
    expect(buttons(), isEmpty, reason: 'no off button left');
    expect(assistant.outcome!.heard, '開手電筒');
  });

  test('a light switched on outside the app is noticed', () async {
    phone.torch = true;
    await assistant.syncTorch();
    expect(assistant.torchOn, true);
    expect(assistant.outcome, isNull);

    await assistant.handle('關掉');
    if (buttons().contains('確認')) await tap('確認');
    expect(phone.torch, false);
  });

  test('when the phone cannot tell, nothing changes', () async {
    await assistant.handle('開手電筒');
    if (buttons().contains('確認')) await tap('確認');
    phone
      ..canReadTorch = false
      ..torch = false;
    await assistant.syncTorch();
    expect(assistant.torchOn, true);
    expect(assistant.outcome!.title, '手電筒開了');
  });

  test('navigation, songs and weather open the right place', () async {
    await assistant.handle('帶我去台北車站');
    if (buttons().contains('確認')) await tap('確認');
    expect(phone.places, ['台北車站']);
    await assistant.handle('我想聽鄧麗君的歌');
    if (buttons().contains('確認')) await tap('確認');
    await assistant.handle('今天會下雨嗎');
    if (buttons().contains('確認')) await tap('確認');
    expect(phone.searches, ['鄧麗君的歌', '今天天氣']);
  });

  test('time and both calendars are answered on screen', () async {
    await assistant.handle('現在幾點');
    if (buttons().contains('確認')) await tap('確認');
    expect(shown().title, '現在是下午 3:05');

    await assistant.handle('今天禮拜幾');
    if (buttons().contains('確認')) await tap('確認');
    expect(shown().title, '今天 11 月 10 日');
    expect(shown().detail, '星期二 · 農曆十月初二');

    await assistant.handle('今天農曆幾號');
    if (buttons().contains('確認')) await tap('確認');
    expect(shown().title, '農曆十月初二');
    expect(shown().detail, '丙午年 · 星期二');
  });

  test('unknown requests explain what can be said', () async {
    await assistant.handle('今天心情不錯');
    if (buttons().contains('確認')) await tap('確認');
    expect(shown().title, '這句我還不會');
    assistant.clear();
    expect(assistant.outcome, isNull);
  });

  test(
    'feedback preserves displayed order and separates cancellation',
    () async {
      await assistant.handle('打給小明');
      await tap('取消');
      phone.contacts = phone.contacts.skip(1).toList();
      await assistant.handle('打給阿明');
      final choices = shown().choices;
      await assistant.choose(choices.last);
      await tap('只撥這次');
      await tap('確認');
      final events = await assistant.feedback!.history();
      expect(events.first['confirmed'], false);
      expect(events.last['confirmed'], true);
      expect(events.last['rank'], choices.length);
      expect(events.last['candidates'].last['score'], isPositive);
    },
  );

  test(
    'repeat confirmed choices reorder calls but explicit aliases win',
    () async {
      phone.contacts = phone.contacts.skip(1).toList();
      for (var i = 0; i < 2; i++) {
        await assistant.handle('打給阿明');
        expect(names(shown().choices), ['王小明', '陳志明']);
        await assistant.choose(shown().choices.last);
        await tap('只撥這次');
        await tap('確認');
      }
      await assistant.handle('打給阿明');
      expect(names(shown().choices), ['陳志明', '王小明']);
      await assistant.aliases!.save('阿明', phone.contacts.first);
      await assistant.handle('打給阿明');
      expect(names(shown().choices), ['王小明', '陳志明']);
      expect(phone.dialed, ['0933', '0933']);
    },
  );

  test('replace a wrong single match and reuse the correction', () async {
    await assistant.handle('可以幫我打給阿明嗎');
    await tap('改選其他人');
    expect(shown().title, '要打給 阿明 嗎？');
    phone.picked = phone.contacts.last;
    await tap('改選其他人');
    await tap('記住稱謂');
    expect(phone.dialed, isEmpty);
    await tap('取消');
    await assistant.handle('打給阿明');
    expect(names(shown().choices), ['陳志明', '阿明']);
    phone.picked = phone.contacts[1];
    await tap('改選其他人');
    await tap('只撥這次');
    expect(phone.dialed, isEmpty);
    await tap('確認');
    expect(phone.dialed, ['0922']);
  });

  test(
    'paired correction stays local until the elder confirms a request',
    () async {
      final sent = <String>[];
      final aliases = CallAliases.memory();
      final history = CallFeedback.memory();
      final paired = AssistantController(
        phone,
        aliases: aliases,
        feedback: history,
        usesPairedFamily: true,
        requestAlias: (word, contact) async {
          sent.add(
            contact == null ? word : '$word ${contact.name} ${contact.number}',
          );
          return true;
        },
      )..learningEnabled = false;
      addTearDown(paired.dispose);
      Future<void> press(String label) => paired.press(
        paired.outcome!.buttons.singleWhere((b) => b.label == label),
      );
      await paired.handle('打給大漢的');
      await press('請家人協助');
      expect(sent, isEmpty);
      await press('取消');
      expect(sent, isEmpty);
      await paired.handle('打給大漢的');
      await press('請家人協助');
      await press('確認');
      expect(sent, ['大漢的']);
      phone.picked = phone.contacts.first;
      await paired.handle('打給大漢的');
      await press('從通訊錄選擇');
      expect(paired.outcome!.aliasPrompt?.family, true);
      await paired.answerAlias(paired.outcome!, '記起來');
      expect(sent, ['大漢的']);
      await press('取消');
      await press('請家人記住');
      await press('送給家人');
      expect(sent.last, '大漢的 阿明 0912 345 678');
      expect(phone.dialed, isEmpty);
      await press('確認');
      expect(await history.history(), isEmpty);
      expect(await aliases.labels(), isEmpty);
      expect(sent.length, 2);
    },
  );

  test('alias answers act only on the current prompt and never dial', () async {
    phone.picked = phone.contacts.first;
    Future<AssistantOutcome> ask() async {
      await assistant.handle('打給大漢的');
      await tap('從通訊錄選擇');
      return shown();
    }

    final first = await ask();
    expect(await assistant.answerAlias(first, '不要記住還是記住'), false);
    expect(await assistant.answerAlias(first, '打給阿明'), false);
    expect(shown(), same(first));
    expect(await assistant.answerAlias(first, '毋免'), true);
    expect(shown().title, '已取消');
    final second = await ask();
    expect(await assistant.answerAlias(first, '記住'), false);
    expect(await assistant.answerAlias(second, '這擺就好'), true);
    expect(shown().title, '要打給 阿明 嗎？');
    expect(await assistant.aliases!.labels(), isEmpty);
    await tap('取消');
    expect(await assistant.answerAlias(await ask(), '好，記起來。'), true);
    expect(await assistant.aliases!.labels(), contains('大漢的'));
    expect(shown().title, '要打給 阿明 嗎？');
    expect(phone.dialed, isEmpty);
  });

  test(
    'follow-up speech is scoped to the active call and cannot dial twice',
    () async {
      phone.contacts = phone.contacts.skip(1).toList();
      await assistant.handle('打給阿明');
      final list = shown();
      expect(await assistant.answerAlias(list, '對'), false);
      expect(await assistant.answerAlias(list, '第三個'), false);
      expect(await assistant.answerAlias(list, '陳志明'), false);
      expect(await assistant.answerAlias(list, '第二個'), false);
      await assistant.choose(list.choices.last);
      expect(await assistant.answerAlias(shown(), '這擺就好'), true);
      final confirmation = shown();
      expect(await assistant.answerAlias(list, '第二位'), false);
      expect(await assistant.answerAlias(confirmation, '對，不要打'), false);
      expect(await assistant.answerAlias(confirmation, '打給王小明'), false);
      expect(phone.dialed, isEmpty);
      expect(await assistant.answerAlias(confirmation, '對。'), false);
      expect(await assistant.answerAlias(confirmation, '取消'), false);
      expect(phone.dialed, isEmpty);
      await tap('確認');
      expect(await assistant.answerAlias(confirmation, '對'), false);
      expect(phone.dialed, ['0933']);
    },
  );

  test(
    'a missing name syllable requires explicit identity and dial confirmation',
    () async {
      assistant.sounds = shippedSounds;
      await assistant.handle('打給王明');
      expect(shown().aliasPrompt?.identify, true);
      expect(phone.dialed, isEmpty);
      await tap('對，是這位');
      await tap('只撥這次');
      expect(await assistant.aliases!.labels(), isEmpty);
      expect(phone.dialed, isEmpty);
      await tap('確認');
      expect(phone.dialed, ['0922']);
    },
  );

  test(
    'only a saved edited alias and a confirmed dial teach phonetics',
    () async {
      final history = CallFeedback.memory();
      final controller = AssistantController(
        phone,
        aliases: CallAliases.memory(),
        feedback: history,
        editAlias: (name) async => name == '阿新' ? '阿星' : name,
        now: () => DateTime.utc(2026, 12, 23),
      )..sounds = shippedSounds;
      addTearDown(controller.dispose);
      phone.contacts = const [
        ContactEntry(name: '阿星', numbers: ['0911']),
      ];
      phone.picked = phone.contacts.single;
      Future<void> press(String label) => controller.press(
        controller.outcome!.buttons.singleWhere(
          (button) => button.label == label,
        ),
      );
      await controller.handle('打給阿新');
      await press('改選其他人');
      await press('修改稱謂');
      await press('記住稱謂');
      expect(phone.dialed, isEmpty);
      await press('取消');
      expect(
        (await history.history()).every((e) => e['phonetic'] == null),
        true,
      );
      await controller.handle('打給阿新');
      await press('改選其他人');
      await press('修改稱謂');
      await press('記住稱謂');
      await press('確認');
      final events = await history.history();
      expect(events.where((e) => e['phonetic'] != null), hasLength(1));
      expect(phone.dialed, ['0911']);
    },
  );

  test(
    'a new adaptive match still requires identity and respects opt-out',
    () async {
      final history = CallFeedback.memory();
      final now = DateTime.utc(2026, 12, 23);
      const target = ContactEntry(name: '王星凌', numbers: ['0918']);
      phone.contacts = [target];
      for (final pair in [
        shippedSounds.correctionKey('阿新', '阿星'),
        shippedSounds.correctionKey('小林', '小凌'),
      ]) {
        for (var i = 0; i < 5; i++) {
          history.record(
            CallAttempt('corrected')
              ..remembered = true
              ..phoneticCorrection = pair,
            target,
            true,
            now,
          );
        }
      }
      final controller = AssistantController(
        phone,
        aliases: CallAliases.memory(),
        feedback: history,
        now: () => now,
      )..sounds = shippedSounds;
      addTearDown(controller.dispose);
      await controller.handle('打給王新林');
      expect(controller.outcome?.aliasPrompt?.identify, true);
      expect(phone.dialed, isEmpty);
      await controller.press(
        controller.outcome!.buttons.singleWhere((b) => b.label == '取消'),
      );
      controller.suspendLearning();
      await controller.handle('打給王新林');
      expect(controller.outcome?.aliasPrompt, isNull);
      expect(controller.outcome?.title, contains('找不到'));
      expect(phone.dialed, isEmpty);
    },
  );

  group('surname and title', () {
    const zhang = ContactEntry(name: '張志豪', numbers: ['0911']);
    setUp(() {
      phone.contacts = [zhang];
    });
    test('identity, saving and dialing are separate decisions', () async {
      await assistant.handle('打給張先生');
      final identity = shown();
      expect(identity.aliasPrompt?.identify, true);
      expect(await assistant.answerAlias(identity, '記住'), false);
      expect(await assistant.answerAlias(identity, '對'), true);
      expect(await assistant.aliases!.labels(), isEmpty);
      expect(await assistant.answerAlias(identity, '對'), false);
      await assistant.answerAlias(shown(), '記起來');
      expect(shown().title, '要打給 張志豪 嗎？');
      await tap('取消');
      await assistant.handle('打給張先生');
      expect(shown().title, '要打給 張志豪 嗎？');
      expect(phone.dialed, isEmpty);
    });
    test('cancelling or calling once does not save the title', () async {
      await assistant.handle('打給張醫生');
      expect(await assistant.answerAlias(shown(), '毋是'), true);
      expect(shown().title, '已取消');
      await assistant.handle('打給張醫生');
      await tap('對，是這位');
      await tap('只撥這次');
      expect(await assistant.aliases!.labels(), isEmpty);
      expect(phone.dialed, isEmpty);
    });
    test(
      'multiple surnames require selection and only saved target is reused',
      () async {
        phone.contacts = [
          zhang,
          const ContactEntry(name: '張雅婷', numbers: ['0912']),
          const ContactEntry(name: '林張明', numbers: ['0913']),
        ];
        await assistant.handle('打給張先生');
        expect(shown().choices.length, 2);
        await assistant.choose(shown().choices.last);
        await tap('記住稱謂');
        await assistant.handle('打給張先生');
        expect(shown().title, '要打給 張雅婷 嗎？');
        expect(phone.dialed, isEmpty);
      },
    );
    test('paired elders can suggest but do not save locally', () async {
      var sent = 0;
      final paired = AssistantController(
        phone,
        aliases: CallAliases.memory(),
        usesPairedFamily: true,
        requestAlias: (name, c) async {
          sent++;
          return true;
        },
      );
      addTearDown(paired.dispose);
      await paired.handle('打給張先生');
      await paired.answerAlias(paired.outcome!, '著');
      expect(paired.outcome!.buttons.map((b) => b.label), contains('請家人記住'));
      expect(await paired.aliases!.labels(), isEmpty);
      expect(sent, 0);
      expect(phone.dialed, isEmpty);
    });
  });

  test('a corrected call alias requires separate dial confirmation', () async {
    phone.picked = phone.contacts.first;
    await assistant.handle('打給大漢的');
    await tap('從通訊錄選擇');
    await tap('記住稱謂');
    expect(phone.dialed, isEmpty);
    await tap('取消');
    await assistant.handle('打給大漢的');
    expect(shown().title, '要打給 阿明 嗎？');
    await tap('確認');
    expect(phone.dialed, ['0912 345 678']);
    phone.contacts = [];
    await assistant.handle('打給大漢的');
    expect(buttons(), contains('從通訊錄選擇'));
  });

  test('one-time selection never creates a call alias', () async {
    await assistant.handle('打給大漢的');
    await tap('從通訊錄選擇');
    phone.picked = phone.contacts.first;
    await tap('從通訊錄選擇');
    await tap('只撥這次');
    await tap('取消');
    await assistant.handle('打給大漢的');
    expect(buttons(), contains('從通訊錄選擇'));
    expect(phone.dialed, isEmpty);
  });

  group('by sound', () {
    setUp(() => assistant.sounds = shippedSounds);

    test('a name written in other characters reaches the person', () async {
      await assistant.handle('打給阿銘');
      expect(shown().title, '要打給 阿明 嗎？');
      expect(shown().detail, '0912 345 678');
      expect(shown().heard, '打給阿銘');
      expect(phone.dialed, isEmpty);
      await tap('確認');
      expect(phone.dialed, ['0912 345 678']);
    });

    test('without the table the name must match as written', () async {
      assistant.sounds = null;
      await assistant.handle('打給阿銘');
      expect(shown().title, '找不到「阿銘」');
      await assistant.handle('我跌到了');
      expect(shown().title, '這句我還不會');
    });

    test('names that are about as close are all offered', () async {
      phone.contacts = const [
        ContactEntry(name: '陳志明', numbers: ['0933']),
        ContactEntry(name: '黃智明', numbers: ['0944']),
      ];
      await assistant.handle('打給志銘');
      expect(shown().title, '要打給哪一位？');
      expect(names(shown().choices), ['陳志明', '黃智明']);
      await assistant.choose(shown().choices.last);
      await tap('只撥這次');
      await tap('確認');
      expect(phone.dialed, ['0944']);
    });

    test(
      'family exact and phone phonetic matches both require selection',
      () async {
        assistant.familyContacts = const [
          ContactEntry(name: '阿銘', numbers: ['0955']),
        ];
        await assistant.handle('打給阿銘');
        expect(names(shown().choices), ['阿銘', '阿明']);
        expect(phone.dialed, isEmpty);
        await assistant.choose(shown().choices.last);
        expect(phone.dialed, isEmpty);
        await tap('確認');
        expect(phone.dialed, ['0912 345 678']);

        phone.contactsAllowed = false;
        await assistant.handle('打給阿銘');
        expect(shown().title, '要打給 阿銘 嗎？');
      },
    );

    test('a contact the family saved is found by sound too', () async {
      assistant.familyContacts = const [
        ContactEntry(name: '美玲', numbers: ['0955']),
      ];
      phone.contactsAllowed = false;
      await assistant.handle('打電話給美齡');
      expect(shown().title, '要打給 美玲 嗎？');
      await assistant.handle('打電話給春嬌');
      expect(shown().title, '需要通訊錄權限');
    });

    test('someone the family also listed is offered once', () async {
      assistant.familyContacts = const [
        ContactEntry(name: '美玲', numbers: ['0955-123-456']),
      ];
      phone.contacts = const [
        ContactEntry(name: '美玲', nickname: '', numbers: ['+886 955 123 456']),
        ContactEntry(name: '阿明', numbers: ['0912 345 678']),
      ];
      await assistant.handle('打給美齡');
      expect(shown().title, '要打給 美玲 嗎？');
      expect(shown().detail, '0955-123-456');
      // A name only the phone book has for her still finds her.
      phone.contacts = const [
        ContactEntry(name: '美玲', nickname: '阿妹', numbers: ['0955-123-456']),
        ContactEntry(name: '陳小姐', numbers: ['0955-123-456']),
      ];
      await assistant.handle('打給阿妹');
      expect(shown().title, '要打給 美玲 嗎？');
      await assistant.handle('打給陳小姐');
      expect(shown().title, '要打給 陳小姐 嗎？');
    });

    test('a name no one has is still not found', () async {
      await assistant.handle('打給阿發');
      expect(shown().title, '找不到「阿發」');
      expect(phone.dialed, isEmpty);
    });

    test('a message goes to the person the name sounds like', () async {
      await assistant.handle('傳簡訊給阿銘說我晚一點到');
      expect(shown().title, '要傳簡訊給 阿明 嗎？');
      await tap('確認');
      expect(phone.texts.single, ('0912 345 678', '我晚一點到'));
    });

    test('the words of a message do not become a command', () async {
      await assistant.handle('傳檢訊給阿明說手店筒沒電了');
      expect(shown().title, '要傳簡訊給 阿明 嗎？');
      expect(phone.torch, isNull);
      await tap('確認');
      expect(phone.texts.single, ('0912 345 678', '手店筒沒電了'));

      await assistant.handle('傳檢訊給阿明說就我一個人在家');
      expect(shown().title, '要傳簡訊給 阿明 嗎？');
    });

    test('a word heard wrong still does what was asked', () async {
      await assistant.handle('開手店筒');
      expect(phone.torch, true);
      expect(shown().title, '手電筒開了');
      expect(shown().heard, '開手店筒');

      await assistant.handle('導行到台北車站');
      expect(shown().title, '要開啟導航嗎？');
      await tap('確認');
      expect(phone.places, ['台北車站']);
    });

    test('an app is opened by the sound of its name', () async {
      await assistant.handle('開來');
      expect(shown().title, '要開啟 LINE 嗎？');
      expect(phone.opened, isEmpty);
      await tap('確認');
      expect(phone.opened, [PhoneApp.line]);
      expect(phone.openedNamed, isEmpty);
    });

    test('a guessed call for help offers help and calls no one', () async {
      store.contact = daughter;
      await assistant.initialize();
      await assistant.handle('我跌到了');
      expect(phone.dialed, isEmpty);
      expect(shown().title, '需要幫忙嗎？');
      expect(buttons(), ['打給 女兒', '打 119', '把位置傳給 女兒', '管理緊急聯絡人']);
      await tap('打給 女兒');
      expect(phone.dialed, ['0911-111-111']);
    });

    test('a guessed call to 119 asks first', () async {
      await assistant.handle('快叫九護車');
      expect(phone.dialed, isEmpty);
      expect(shown().title, '要撥打電話嗎？');
      expect(shown().detail, '119');
      await tap('確認');
      expect(phone.dialed, ['119']);

      // Said as written, it is dialed at once.
      await assistant.handle('快叫救護車');
      expect(phone.dialed, ['119', '119']);
    });

    test('a guessed emergency contact is saved only after a yes', () async {
      await assistant.handle('把阿銘設成緊急聯絡人');
      expect(shown().title, '要把 阿明 設成緊急聯絡人嗎？');
      expect(shown().detail, '0912 345 678');
      expect(store.contact, isNull);
      await tap('取消');
      expect(store.contact, isNull);

      await assistant.handle('把阿銘設成緊急聯絡人');
      await tap('確認');
      expect(store.contact?.name, '阿明');
      expect(assistant.emergencyContact?.name, '阿明');
      expect(shown().title, '緊急聯絡人');
    });

    test('a guessed command asks before saving a contact as written', () async {
      await assistant.handle('把阿明設成緊急連落人');
      expect(shown().title, '要把 阿明 設成緊急聯絡人嗎？');
      expect(store.contact, isNull);
      await tap('確認');
      expect(store.contact?.name, '阿明');
    });

    test('a guessed command never removes the emergency contact', () async {
      store.contact = daughter;
      await assistant.initialize();
      await assistant.handle('取消緊急連落人');
      expect(store.contact, daughter);
      expect(shown().title, '緊急聯絡人');
      expect(shown().detail, '女兒 0911-111-111');
      expect(buttons(), ['換一位', '取消緊急聯絡人']);
    });

    test(
      'solo home is confirmed, persisted, editable and separate from family',
      () async {
        SharedPreferences.setMockInitialValues({});
        assistant.dispose();
        assistant = AssistantController(
          phone,
          enterHomeAddress: () async => '測試路1號',
        );
        await assistant.handle('帶我回家');
        expect(buttons(), ['使用目前位置', '輸入住址', '取消']);
        await tap('使用目前位置');
        expect(shown().detail, home.address);
        await tap('取消');
        await assistant.handle('回家導航');
        await tap('輸入住址');
        await tap('確認');
        expect(shown().title, '要開啟導航嗎？');
        expect(phone.places, isEmpty);
        await tap('取消');
        assistant.dispose();
        assistant = AssistantController(phone);
        await assistant.handle('轉厝');
        expect(shown().detail, '測試路1號');
        await tap('確認');
        expect(phone.places, ['測試路1號']);
        await assistant.handle('修改住家地址');
        await tap('使用目前位置');
        await tap('確認');
        expect(shown().title, '已儲存住家地址');
        await assistant.handle('我要回家');
        await tap('確認');
        expect(phone.places.last, '24.08123,120.55861');
        assistant.dispose();
        assistant = AssistantController(phone, usesPairedFamily: true);
        await assistant.handle('我要回家');
        expect(shown().title, '還沒設定住家地址');
      },
    );

    test('home needs an explicit address and a tap', () async {
      assistant.dispose();
      assistant = AssistantController(phone, usesPairedFamily: true)
        ..sounds = shippedSounds;
      assistant.familyPlaces = {'阿明家': '地址一'};
      await assistant.handle('帶我回家');
      expect(shown().title, '還沒設定住家地址');
      assistant.familyPlaces = {'我家': '地址二', '厝': '地址二'};
      await assistant.handle('導航回家');
      expect(shown().detail, '地址二');
      expect(phone.places, isEmpty);
      await tap('確認');
      expect(phone.places, ['地址二']);
      assistant.homeAddresses.add('地址三');
      await assistant.handle('我想回家');
      expect(buttons(), unorderedEquals(['地址二', '地址三']));
      await tap('地址三');
      await tap('取消');
      expect(phone.places, ['地址二']);
    });

    test('a place the family saved is found by sound', () async {
      assistant.familyPlaces = {'診所': '彰化市中山路二段1號'};
      await assistant.handle('帶我去診鎖');
      expect(shown().title, '要開啟導航嗎？');
      expect(shown().detail, '彰化市中山路二段1號');
      await tap('確認');
      expect(phone.places, ['彰化市中山路二段1號']);

      await assistant.handle('帶我去郵局');
      await tap('確認');
      expect(phone.places.last, '郵局');
    });

    test('equally close place names are offered before navigating', () async {
      assistant.familyPlaces = {'阿明家': '地址一', '阿銘家': '地址二'};
      await assistant.handle('帶我去阿名家');
      expect(shown().title, '要去哪一個地點？');
      expect(buttons(), ['阿明家', '阿銘家']);
      expect(phone.places, isEmpty);
      await tap('阿銘家');
      expect(shown().detail, '地址二');
      await tap('確認');
      expect(phone.places, ['地址二']);
    });

    test('what is understood as written works as before', () async {
      await assistant.handle('打給王小明');
      expect(shown().title, '要打給 王小明 嗎？');
      await assistant.handle('今天心情不錯');
      expect(shown().title, '這句我還不會');
      await assistant.handle('開冷氣');
      await tap('確認');
      expect(shown().title, '這句我還不會');
    });
  });

  test('a failing phone action becomes a readable problem', () async {
    final broken = AssistantController(_Broken());
    addTearDown(broken.dispose);
    await broken.handle('幫我開LINE');
    await broken.press(broken.outcome!.buttons.first);
    expect(broken.outcome!.title, '這件事沒有做成');
    expect(broken.working, false);
  });
}

class _Broken extends FakePhone {
  @override
  Future<bool> openApp(PhoneApp app) => throw StateError('no platform');
}
