import 'package:an_xin_ban/accessibility_controls.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:an_xin_ban/assistant_controller.dart';
import 'package:an_xin_ban/contact_matcher.dart';
import 'package:an_xin_ban/call_aliases.dart';
import 'package:an_xin_ban/emergency_store.dart';
import 'package:an_xin_ban/home_page.dart';
import 'package:an_xin_ban/intent_learning.dart';
import 'package:an_xin_ban/home_screen_widget.dart';
import 'package:an_xin_ban/main.dart';
import 'package:an_xin_ban/mic_button.dart';
import 'package:an_xin_ban/phone_knowledge.dart';
import 'package:an_xin_ban/place.dart';
import 'package:an_xin_ban/recording_controller.dart';
import 'package:an_xin_ban/speech_model.dart';
import 'package:an_xin_ban/taigi_voice.dart';
import 'package:an_xin_ban/voice_command.dart';

import 'support/fake_home_screen_widget.dart';
import 'support/fake_phone.dart';
import 'support/fake_voice.dart';

/// Read here because loading an asset this large waits for real time, which
/// never passes inside testWidgets.
final guides = PhoneKnowledgeBase.parse(
  File('assets/phone_knowledge/guides.json').readAsStringSync(),
);

const daughter = ContactEntry(name: '女兒', numbers: ['0911-111-111']);

class QuietBackend implements RecordingBackend {
  @override
  Stream<double> get decibels => const Stream.empty();
  final _states = StreamController<RecordState>.broadcast();
  @override
  Future<String?> retainLatest({String? keepPath}) async => keepPath;
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<void> start() async {}
  @override
  Future<String?> stop() async => '/latest.m4a';
  @override
  Future<void> cancel() async {}
  @override
  Stream<RecordState> get states => _states.stream;
  @override
  Future<void> dispose() async {
    await _states.close();
  }
}

/// An Android phone whose speech model is not downloaded yet.
class ModelStore implements SpeechModelBackend {
  ModelStore(this.network);
  ModelNetwork network;
  int downloadedBytes = 0;
  bool ready = false;
  String? failWith;

  /// Reports this much, then waits for [finish].
  int reaches = 37;
  Completer<void> finish = Completer<void>();

  @override
  Future<ModelStatus?> status() async => ModelStatus(
    ready: ready,
    totalBytes: 1080732108,
    downloadedBytes: downloadedBytes,
    network: network,
  );

  @override
  Future<void> download(void Function(int percent) onPercent) async {
    onPercent(reaches);
    await finish.future;
    finish = Completer<void>();
    final message = failWith;
    if (message != null) {
      throw PlatformException(code: 'download', message: message);
    }
    ready = true;
  }
}

void main() {
  late FakePhone phone;
  late MemoryEmergencyStore store;
  late AssistantController assistant;
  late RecordingController recording;
  SpeechModelController? model;
  var heard = '';

  setUp(() {
    heard = '';
    phone = FakePhone();
    store = MemoryEmergencyStore();
    assistant = AssistantController(
      phone,
      store: store,
      phoneKnowledge: guides,
    );
    recording = RecordingController(
      QuietBackend(),
      transcribe: (_) async => heard,
    );
    model = null;
  });
  tearDown(() {
    assistant.dispose();
    recording.dispose();
    model?.dispose();
  });

  Future<void> open(
    WidgetTester tester,
    Size size, {
    double text = 1,
    TaigiVoice? voice,
    HomeScreenWidget? homeWidget,
  }) async {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      AnXinBanApp(
        home: HomePage(
          recording: recording,
          assistant: assistant,
          model: model,
          voice: voice,
          homeScreenWidget: homeWidget,
        ),
      ),
    );
    await tester.pump();
  }

  /// Taps and lets the card that follows finish appearing.
  Future<void> press(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> say(WidgetTester tester, String words) async {
    heard = words;
    await tester.tap(find.bySemanticsLabel('開始錄音'));
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('停止錄音'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('practice is read aloud only when reading is on', (tester) async {
    final player = FakePlayer();
    final voice = TaigiVoice(assistant, FakeSynthesizer(), player);
    addTearDown(voice.dispose);
    model = SpeechModelController(ModelStore(ModelNetwork.none)..ready = true);
    await open(tester, const Size(320, 568), text: 1.5, voice: voice);
    await assistant.handle('Wi-Fi 怎麼連');
    await tester.pumpAndSettle();
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await press(tester, finder);
      await tester.pumpAndSettle();
    }

    const instruction = 'Chhiánn tiám siat-tēng ê tô͘-sī.';
    voice.setEnabled(false);
    await tap(find.byKey(const Key('guide-practice-open')));
    expect(player.played, isEmpty);
    // The speaker button works either way.
    await tap(find.byTooltip('朗讀練習說明'));
    expect(player.played, [instruction]);
    await tap(find.byTooltip('收起練習'));
    voice.setEnabled(true);
    await tap(find.byKey(const Key('guide-practice-open')));
    expect(player.played.last, endsWith(instruction));
    await tap(find.byKey(const ValueKey('guide-practice-settings')));
    expect(player.played.last, startsWith('Chò tio̍h--ah!'));
    await tap(find.byTooltip('收起練習'));
    expect(player.events.last, 'stop');
  });

  testWidgets(
    'intent picker uses large scrollable text, separate audio and back',
    (tester) async {
      assistant.dispose();
      assistant = AssistantController(
        phone,
        phoneKnowledge: guides,
        intentLearning: IntentLearning.memory(),
      );
      final synthesizer = FakeSynthesizer();
      final player = FakePlayer();
      final voice = TaigiVoice(assistant, synthesizer, player);
      addTearDown(voice.dispose);
      model = SpeechModelController(
        ModelStore(ModelNetwork.none)..ready = true,
      );
      await open(tester, const Size(320, 568), text: 1.5, voice: voice);
      await tester.pumpAndSettle();
      await assistant.handle('弄光一點');
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('選擇其他操作'));
      await press(tester, find.text('選擇其他操作'));
      await tester.ensureVisible(find.text('螢幕與文字'));
      await press(tester, find.text('螢幕與文字'));
      final options = assistant.outcome;
      final brightness = find.text('調高亮度');
      await tester.ensureVisible(brightness);
      expect(tester.widget<Text>(brightness).style?.fontSize, 24);
      await tester.ensureVisible(find.byTooltip('朗讀調高亮度'));
      await press(tester, find.byTooltip('朗讀調高亮度'));
      expect(player.played, contains('Kā pîn-bō͘ tiâu khah kng'));
      expect(voice.enabled, isFalse);
      expect(assistant.outcome, same(options));
      await press(tester, brightness);
      expect(assistant.outcome!.title, '要調高亮度嗎？');
      await press(tester, find.text('返回'));
      expect(assistant.outcome, same(options));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('font steps persist, fit a small phone, and reset', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => AccessibilityControls.textStep.value = 0);
    await open(tester, const Size(320, 568), text: 1.6);
    for (var i = 0; i < 3; i++) {
      await say(tester, '字太小了');
    }
    expect(AccessibilityControls.textStep.value, 3);
    AccessibilityControls.textStep.value = 0;
    await AccessibilityControls.restore();
    expect(AccessibilityControls.textStep.value, 3);
    await say(tester, '字大一點');
    expect(assistant.outcome!.title, '已經調到極限了');
    await say(tester, '恢復字體');
    expect(AccessibilityControls.textStep.value, 0);
  });

  testWidgets('controls handle platform responses', (tester) async {
    const channel = MethodChannel('anxinban/controls');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => switch (call.method) {
        'volumeUp' => 'slider',
        'brightnessDown' => 'ok',
        'magnifier' => 'denied',
        _ => 'error',
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await open(tester, const Size(375, 667));
    await say(tester, '好 大聲一點');
    expect(assistant.outcome!.title, '請滑動調整音量');
    await say(tester, '可以大聲一點嗎');
    expect(assistant.outcome!.title, '請滑動調整音量');
    await say(tester, '螢幕暗一點');
    expect(assistant.outcome!.title, '已調整螢幕亮度');
    await say(tester, '打開放大鏡');
    expect(assistant.outcome!.title, '請允許使用相機');
  });

  // Overflow is reported as a test failure, so these also prove that every
  // state fits on one screen without scrolling.
  for (final (name, size) in [
    ('small phone', const Size(320, 568)),
    ('iPhone SE', const Size(375, 667)),
    ('iPhone 16', const Size(393, 852)),
  ]) {
    testWidgets('every state fits on a $name, even with large text', (
      tester,
    ) async {
      await open(tester, size, text: 1.6);
      expect(find.text('有啥物需要幫忙？'), findsOneWidget);
      expect(find.text('可以這樣講'), findsOneWidget);
      expect(find.byType(Scrollable), findsNothing);

      await tester.tap(find.bySemanticsLabel('開始錄音'));
      await tester.pump();
      expect(find.text('正在聽…'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('停止錄音'));
      await tester.pump(const Duration(seconds: 1));

      await say(tester, '打給阿明');
      expect(find.text('要打給哪一位？'), findsOneWidget);
      await say(tester, '今天心情不錯');
      expect(find.text('這句我還不會'), findsOneWidget);
      await say(tester, '開手電筒');
      expect(find.text('關掉手電筒'), findsOneWidget);

      await say(tester, '我在哪裡');
      expect(find.text('你在這裡'), findsOneWidget);
      expect(find.text('彰化縣彰化市中山路三段185巷16號'), findsOneWidget);

      await press(tester, find.text('求助'));
      expect(find.text('需要幫忙嗎？'), findsOneWidget);
      expect(find.text('設定緊急聯絡人'), findsOneWidget);

      store.contact = daughter;
      await assistant.initialize();
      await say(tester, '救命');
      expect(find.text('正在打給 女兒'), findsOneWidget);
      expect(find.text('把位置傳給 女兒'), findsOneWidget);
    });
  }

  testWidgets('after asking what the caller wants, it listens for the answer', (
    tester,
  ) async {
    await open(tester, const Size(393, 852));
    await say(tester, '這是不是騙人的');
    await tester.pump(const Duration(milliseconds: 300));
    expect(recording.isRecording, isTrue);
    heard = '對方叫我匯款';
    await tester.tap(find.bySemanticsLabel('停止錄音'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('先不要匯款'), findsOneWidget);
    expect(recording.isRecording, isFalse, reason: 'the advice ends it');
  });

  testWidgets('the SOS button offers help without any speech', (tester) async {
    store.contact = daughter;
    await assistant.initialize();
    await open(tester, const Size(393, 852));
    await press(tester, find.text('求助'));
    expect(phone.dialed, isEmpty, reason: 'a tap alone calls no one');

    await press(tester, find.text('打給 女兒'));
    expect(phone.dialed, ['0911-111-111']);

    await press(tester, find.text('把位置傳給 女兒'));
    await press(tester, find.text('確認'));
    expect(phone.texts.single.$2, startsWith('我需要幫忙。我在這裡：'));
    expect(find.text('把位置傳給 女兒'), findsOneWidget);
  });

  testWidgets('pressing SOS drops what was being said', (tester) async {
    final slow = Completer<String>();
    recording.dispose();
    recording = RecordingController(
      QuietBackend(),
      transcribe: (_) => slow.future,
    );
    await open(tester, const Size(393, 852));

    // While still recording: the recording is thrown away.
    await tester.tap(find.bySemanticsLabel('開始錄音'));
    await tester.pump();
    await press(tester, find.text('求助'));
    expect(recording.isRecording, false);
    expect(find.text('需要幫忙嗎？'), findsOneWidget);
    await press(tester, find.byTooltip('關閉'));

    // While the words are being recognized: their result is ignored.
    await tester.tap(find.bySemanticsLabel('開始錄音'));
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('停止錄音'));
    await tester.pump();
    await press(tester, find.text('求助'));
    slow.complete('幫我開LINE');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('需要幫忙嗎？'), findsOneWidget);
    expect(phone.opened, isEmpty);
  });

  testWidgets('help is there before the speech model is, and can be closed', (
    tester,
  ) async {
    model = SpeechModelController(ModelStore(ModelNetwork.unmetered));
    await open(tester, const Size(393, 852));
    expect(find.text('先下載語音模型'), findsOneWidget);

    await press(tester, find.text('求助'));
    expect(find.text('打 119'), findsOneWidget);
    await press(tester, find.text('打 119'));
    expect(phone.dialed, ['119']);

    await press(tester, find.byTooltip('關閉'));
    expect(find.text('先下載語音模型'), findsOneWidget);
  });

  testWidgets('sending my location to one of several matches', (tester) async {
    await open(tester, const Size(393, 852));
    await say(tester, '把位置傳給阿明');
    expect(find.text('要傳給哪一位？'), findsOneWidget);
    await press(tester, find.text('陳志明'));
    await press(tester, find.text('確認'));
    expect(phone.texts.single.$1, '0933-222-111');
    expect(phone.dialed, isEmpty);
    expect(find.text('把位置傳給 陳志明'), findsOneWidget);
  });

  testWidgets('a location problem offers the way to fix it', (tester) async {
    phone.location = const LocationOff();
    await open(tester, const Size(393, 852));
    await say(tester, '我在哪裡');
    await press(tester, find.text('打開定位'));
    expect(phone.locationSettingsOpened, 1);
  });

  for (final (name, size) in [
    ('small phone', const Size(320, 568)),
    ('iPhone 16', const Size(393, 852)),
  ]) {
    testWidgets('the model download fits on a $name with large text', (
      tester,
    ) async {
      final store = ModelStore(ModelNetwork.metered);
      model = SpeechModelController(store);
      await open(tester, size, text: 1.6);
      expect(find.text('先下載語音模型'), findsOneWidget);
      expect(find.textContaining('不是 Wi-Fi'), findsOneWidget);

      await tester.tap(find.text('用行動數據下載'));
      await tester.pump();
      expect(find.text('下載中 37%'), findsOneWidget);

      store.failWith = '下載中斷，再試一次會接著下載。';
      store.downloadedBytes = 400000000;
      store.finish.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('下載沒有成功'), findsOneWidget);
      expect(find.textContaining('中斷'), findsOneWidget);
    });
  }

  testWidgets('speech stays off until the model is downloaded', (tester) async {
    final store = ModelStore(ModelNetwork.unmetered);
    model = SpeechModelController(store);
    await open(tester, const Size(393, 852));
    expect(find.text('1.1 GB，只要下載一次'), findsOneWidget);

    expect(find.bySemanticsLabel('開始錄音'), findsNothing);
    await tester.pump();
    expect(find.text('正在聽…'), findsNothing);

    store.reaches = 100;
    await tester.tap(find.text('開始下載'));
    await tester.pump();
    expect(find.text('檢查檔案中'), findsOneWidget);

    store.finish.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('可以這樣講'), findsOneWidget);
    await say(tester, '幫我開LINE');
    await press(tester, find.text('確認'));
    expect(find.text('已打開 LINE'), findsOneWidget);
  });

  testWidgets('download can be deferred to record and reopened later', (
    tester,
  ) async {
    final store = ModelStore(ModelNetwork.unmetered);
    model = SpeechModelController(store);
    await open(tester, const Size(393, 852));
    await tester.tap(find.text('稍後下載，先使用錄音'));
    await tester.pump();
    expect(find.bySemanticsLabel('開始錄音'), findsOneWidget);
    await tester.tap(find.text('下載語音模型以啟用辨識'));
    await tester.pump();
    expect(find.text('開始下載'), findsOneWidget);
    expect(model!.phase, ModelPhase.missing);
  });

  testWidgets('an interrupted download offers to continue', (tester) async {
    final store = ModelStore(ModelNetwork.unmetered)
      ..downloadedBytes = 540366054;
    model = SpeechModelController(store);
    await open(tester, const Size(393, 852));
    expect(find.text('繼續下載語音模型'), findsOneWidget);
    expect(find.text('已經下載 50%'), findsOneWidget);
    expect(find.text('繼續下載'), findsOneWidget);
  });

  testWidgets('returning to the app notices a model installed meanwhile', (
    tester,
  ) async {
    final store = ModelStore(ModelNetwork.none);
    model = SpeechModelController(store);
    await open(tester, const Size(393, 852));
    expect(find.text('現在沒有網路'), findsOneWidget);

    store.ready = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('可以這樣講'), findsOneWidget);
  });

  testWidgets('saying "開 LINE" opens LINE and says so', (tester) async {
    await open(tester, const Size(393, 852));
    await say(tester, '幫我開LINE');
    await press(tester, find.text('確認'));
    expect(phone.opened, [PhoneApp.line]);
    expect(find.text('已打開 LINE'), findsOneWidget);
    expect(find.text('「幫我開LINE」'), findsOneWidget);
  });

  testWidgets('tapping a contact choice calls that person', (tester) async {
    await open(tester, const Size(393, 852));
    await say(tester, '打給阿明');
    await tester.tap(find.text('陳志明'));
    await tester.pump();
    expect(phone.dialed, isEmpty);
    await press(tester, find.text('確認'));
    expect(phone.dialed, ['0933-222-111']);
    expect(find.text('打給 陳志明'), findsOneWidget);
  });

  testWidgets('a new recording clears the previous result', (tester) async {
    await open(tester, const Size(393, 852));
    await say(tester, '幫我開LINE');
    await press(tester, find.text('確認'));
    await tester.tap(find.bySemanticsLabel('開始錄音'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('已打開 LINE'), findsNothing);
    expect(find.text('可以這樣講'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('停止錄音'));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the flashlight keeps its off button after its card is gone', (
    tester,
  ) async {
    await open(tester, const Size(393, 852));
    await say(tester, '開手電筒');
    expect(phone.torch, true);
    expect(find.text('手電筒開了'), findsOneWidget);

    // A new recording clears the result, but the light is still on.
    await tester.tap(find.bySemanticsLabel('開始錄音'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('手電筒開了'), findsNothing);
    expect(find.text('手電筒開著'), findsOneWidget);

    await tester.tap(find.text('關掉手電筒'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(phone.torch, false);
    expect(find.text('手電筒關了'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('停止錄音'));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('coming back after the control centre switched the light off', (
    tester,
  ) async {
    await open(tester, const Size(393, 852));
    await say(tester, '開手電筒');
    expect(find.text('手電筒開了'), findsOneWidget);

    phone.torch = false; // pulled down the control centre and switched it off
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('手電筒開了'), findsNothing);
    expect(find.text('手電筒關了'), findsOneWidget);
    expect(find.text('關掉手電筒'), findsNothing);
  });

  testWidgets('reply waveform responds to the shared meter and unsubscribes', (
    tester,
  ) async {
    final meter = StreamController<double>.broadcast();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(child: ReplyWaveform(levels: meter.stream)),
      ),
    );
    final bars = find.descendant(
      of: find.byType(ReplyWaveform),
      matching: find.byType(AnimatedContainer),
    );
    expect(tester.getSize(bars.at(12)).height, 4);
    meter.add(-10);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.getSize(bars.at(12)).height, greaterThan(30));
    await tester.pumpWidget(const SizedBox());
    expect(meter.hasListener, isFalse);
    await meter.close();
  });

  group('the Taiwanese voice', () {
    late FakeSynthesizer synthesizer;
    late FakePlayer player;
    late TaigiVoice voice;

    setUp(() {
      synthesizer = FakeSynthesizer();
      player = FakePlayer();
      voice = TaigiVoice(assistant, synthesizer, player);
    });
    // Runs before the outer tearDown disposes the assistant.
    tearDown(() => voice.dispose());

    /// Lets async work finish and cards change: the card switch starts on
    /// the frame after the voice reports, then fades for 250 ms.
    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> openOn(
      WidgetTester tester,
      ModelNetwork network, {
      bool speechModel = true,
    }) async {
      model = SpeechModelController(ModelStore(network)..ready = speechModel);
      await open(tester, const Size(393, 852), voice: voice);
      await settle(tester);
    }

    testWidgets('turns on without a download or a connection', (tester) async {
      await openOn(tester, ModelNetwork.none);
      expect(synthesizer.prepared, 0);
      expect(voice.enabled, isFalse);

      await press(tester, find.byTooltip('開啟語音模式'));
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byTooltip('關閉語音模式'), findsOneWidget);
      expect(voice.enabled, isTrue);
    });

    testWidgets('says so when the voice cannot be loaded', (tester) async {
      synthesizer.works = false;
      await openOn(tester, ModelNetwork.none);
      await press(tester, find.byTooltip('開啟語音模式'));
      expect(find.text('台語朗讀準備失敗，請再試一次。'), findsOneWidget);
      expect(voice.enabled, isFalse);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('voice can be turned on after deferring the recognizer', (
      tester,
    ) async {
      await openOn(tester, ModelNetwork.metered, speechModel: false);
      expect(find.text('先下載語音模型'), findsOneWidget);
      expect(find.byTooltip('開啟語音模式'), findsNothing);
      await press(tester, find.text('稍後下載，先使用錄音'));
      await press(tester, find.byTooltip('開啟語音模式'));
      expect(voice.enabled, isTrue);
    });

    testWidgets('alias reply waits for speech and requires dial confirmation', (
      tester,
    ) async {
      voice.dispose();
      assistant.dispose();
      assistant = AssistantController(
        phone,
        phoneKnowledge: guides,
        store: store,
        aliases: CallAliases.memory(),
      );
      voice = TaigiVoice(assistant, synthesizer, player);
      phone.picked = daughter;
      await openOn(tester, ModelNetwork.unmetered);
      voice.setEnabled(true);
      await assistant.handle('打給大漢的');
      await settle(tester);
      player.hold = true;
      await assistant.press(
        assistant.outcome!.buttons.firstWhere((b) => b.label == '從通訊錄選擇'),
      );
      await settle(tester);
      expect(player.played.last, contains('kì khí-lâi'));
      expect(recording.isRecording, isFalse);
      player.finishPlaying();
      await settle(tester);
      expect(recording.isRecording, isTrue);
      await tester.pump(const Duration(seconds: 13));
      await settle(tester);
      expect(recording.isRecording, isFalse);
      expect(await assistant.aliases!.labels(), isEmpty);
      await press(tester, find.text('用說的'));
      expect(recording.isRecording, isTrue);
      heard = '記起來';
      player.hold = false;
      await recording.stop();
      await settle(tester);
      expect(assistant.outcome!.title, '要打給 女兒 嗎？');
      expect(phone.dialed, isEmpty);
      expect(recording.isRecording, isFalse);
      expect(find.byType(ReplyWaveform), findsNothing);
      await press(tester, find.text('取消'));
      expect(recording.isRecording, isFalse);
    });

    testWidgets(
      'spoken identity starts a separate alias turn before confirmation',
      (tester) async {
        voice.dispose();
        assistant.dispose();
        assistant = AssistantController(
          phone,
          phoneKnowledge: guides,
          store: store,
          aliases: CallAliases.memory(),
        );
        voice = TaigiVoice(assistant, synthesizer, player);
        phone.contacts = const [
          ContactEntry(name: '張志豪', numbers: ['0911']),
        ];
        await openOn(tester, ModelNetwork.unmetered);
        voice.setEnabled(true);
        await say(tester, '打給張先生');
        await settle(tester);
        expect(find.text('你說的是這位嗎？'), findsOneWidget);
        expect(recording.isRecording, isTrue);
        heard = '對';
        await recording.stop();
        await settle(tester);
        expect(await assistant.aliases!.labels(), isEmpty);
        expect(find.text('要記住這個稱謂嗎？'), findsOneWidget);
        expect(recording.isRecording, isTrue);
        heard = '記起來';
        await recording.stop();
        await settle(tester);
        expect(assistant.outcome!.title, '要打給 張志豪 嗎？');
        expect(phone.dialed, isEmpty);
        expect(recording.isRecording, isFalse);
        expect(find.byType(ReplyWaveform), findsNothing);
        await press(tester, find.text('取消'));
        expect(recording.isRecording, isFalse);
      },
    );

    testWidgets(
      'tap selection allows voice alias learning and tap-only dialing',
      (tester) async {
        voice.dispose();
        assistant.dispose();
        assistant = AssistantController(
          phone,
          phoneKnowledge: guides,
          store: store,
          aliases: CallAliases.memory(),
        );
        voice = TaigiVoice(assistant, synthesizer, player);
        await openOn(tester, ModelNetwork.unmetered);
        voice.setEnabled(true);
        await say(tester, '打給阿明');
        await settle(tester);
        expect(find.byType(ReplyWaveform), findsNothing);
        expect(find.text('2'), findsOneWidget);
        expect(recording.isRecording, isFalse);
        await tester.pump(const Duration(seconds: 30));
        expect(find.text('陳志明'), findsOneWidget);
        expect(recording.isRecording, isFalse);
        await press(tester, find.text('陳志明'));
        await settle(tester);
        expect(find.text('要記住這個稱謂嗎？'), findsOneWidget);
        expect(player.played.last, contains('kì khí-lâi'));
        expect(find.byType(ReplyWaveform), findsOneWidget);
        heard = '記起來';
        await recording.stop();
        await settle(tester);
        expect((await assistant.aliases!.labels())['阿明'], '陳志明');
        expect(assistant.outcome!.title, '要打給 陳志明 嗎？');
        expect(phone.dialed, isEmpty);
        expect(recording.isRecording, isFalse);
        expect(find.byType(ReplyWaveform), findsNothing);
        await press(tester, find.text('確認'));
        expect(phone.dialed, ['0933-222-111']);
        expect(find.byType(ReplyWaveform), findsNothing);
      },
    );

    testWidgets(
      'mic starts a new command instead of answering a pending call',
      (tester) async {
        await openOn(tester, ModelNetwork.unmetered);
        voice.setEnabled(true);
        await say(tester, '打給王小明');
        await settle(tester);
        final old = assistant.outcome!;
        expect(old.callTurn, CallTurn.confirm);
        expect(recording.isRecording, isFalse);
        await say(tester, '開手電筒');
        await settle(tester);
        expect(find.text('手電筒開了'), findsOneWidget);
        await assistant.press(old.buttons.first);
        expect(phone.dialed, isEmpty);
      },
    );

    testWidgets(
      'mic starts a fresh command from a contact list in voice mode',
      (tester) async {
        await openOn(tester, ModelNetwork.unmetered);
        voice.setEnabled(true);
        await say(tester, '打給阿明');
        await settle(tester);
        expect(assistant.outcome!.callTurn, CallTurn.select);
        expect(recording.isRecording, isFalse);
        await say(tester, '開手電筒');
        await settle(tester);
        expect(find.text('手電筒開了'), findsOneWidget);
        expect(phone.dialed, isEmpty);
      },
    );

    testWidgets('listens for the scam answer only after the question is read', (
      tester,
    ) async {
      player.hold = true;
      await openOn(tester, ModelNetwork.unmetered);
      voice.setEnabled(true);
      await say(tester, '這是不是騙人的');
      await settle(tester);
      expect(find.text('對方要求你做什麼？'), findsOneWidget);
      expect(player.played.last, 'I kiò lí chò siáⁿ? Mài kóng bi̍t-bé.');
      expect(recording.isRecording, isFalse, reason: 'not while it is read');
      player.finishPlaying();
      await settle(tester);
      expect(recording.isRecording, isTrue);
      heard = '取消';
      await tester.tap(find.bySemanticsLabel('停止錄音'));
      await settle(tester);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('does not listen for the scam answer once the app was left', (
      tester,
    ) async {
      player.hold = true;
      await openOn(tester, ModelNetwork.unmetered);
      voice.setEnabled(true);
      await say(tester, '這是不是騙人的');
      await settle(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      player.finishPlaying();
      await settle(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(recording.isRecording, isFalse);
    });

    testWidgets('a recording that was not understood is read aloud', (
      tester,
    ) async {
      await openOn(tester, ModelNetwork.unmetered);
      await press(tester, find.byTooltip('開啟語音模式'));
      expect(find.byTooltip('關閉語音模式'), findsOneWidget);
      await say(tester, '');
      await settle(tester);
      expect(find.text('沒有聽清楚'), findsOneWidget);
      expect(player.played, ['Bô lio̍k tio̍h lí ê ōe, koh kóng chi̍t pái']);

      // Starting the next recording silences the voice.
      await tester.tap(find.bySemanticsLabel('開始錄音'));
      await tester.pump();
      expect(player.events.last, 'stop');
      await tester.tap(find.bySemanticsLabel('停止錄音'));
      await settle(tester);
    });

    testWidgets('turning voice off stops playback', (tester) async {
      await openOn(tester, ModelNetwork.none);
      await press(tester, find.byTooltip('開啟語音模式'));
      expect(find.byTooltip('關閉語音模式'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      await say(tester, '開手電筒');
      expect(player.played, hasLength(1));

      await press(tester, find.byTooltip('關閉語音模式'));
      expect(player.events.last, 'stop');
      await say(tester, '手電筒關掉');
      expect(find.text('手電筒關了'), findsOneWidget);
      expect(player.played, hasLength(1));

      await press(tester, find.byTooltip('開啟語音模式'));
      expect(find.byTooltip('關閉語音模式'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
    });

    for (final enabled in [false, true]) {
      testWidgets('SOS keeps voice enabled=$enabled without a toggle', (
        tester,
      ) async {
        await openOn(tester, ModelNetwork.unmetered);
        if (enabled) await press(tester, find.byTooltip('開啟語音模式'));
        await press(tester, find.text('求助'));
        expect(find.text('需要幫忙嗎？'), findsOneWidget);
        expect(find.byTooltip('開啟語音模式'), findsNothing);
        expect(find.byTooltip('關閉語音模式'), findsNothing);
        expect(player.played.isNotEmpty, enabled);
        await press(tester, find.byTooltip('關閉'));
        expect(find.byTooltip(enabled ? '關閉語音模式' : '開啟語音模式'), findsOneWidget);
      });
    }
  });
  group('the home-screen widget', () {
    late FakeHomeScreenWidget launcher;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      launcher = FakeHomeScreenWidget();
    });

    const offer = '要在桌面放快速小工具嗎？';
    const again = '桌面的小工具不見了，要再放一個嗎？';

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> stop(WidgetTester tester) async {
      await tester.tap(find.bySemanticsLabel('停止錄音'));
      await settle(tester);
    }

    testWidgets('is offered after the speech model download', (tester) async {
      final store = ModelStore(ModelNetwork.unmetered);
      model = SpeechModelController(store);
      await open(tester, const Size(393, 852), homeWidget: launcher);
      expect(find.text(offer), findsNothing);

      await tester.tap(find.text('開始下載'));
      await tester.pump();
      store.finish.complete();
      await settle(tester);
      expect(find.text(offer), findsOneWidget);
      expect(find.text('可以這樣講'), findsNothing);

      await press(tester, find.text('放到桌面'));
      expect(launcher.pins, 1);
      expect(find.text(offer), findsNothing);
      expect(find.text('可以這樣講'), findsOneWidget);
    });

    testWidgets('"不用了" is remembered', (tester) async {
      await open(tester, const Size(393, 852), homeWidget: launcher);
      await settle(tester);
      await press(tester, find.text('不用了'));
      expect(launcher.pins, 0);
      expect(find.text(offer), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await open(tester, const Size(393, 852), homeWidget: launcher);
      await settle(tester);
      expect(find.text(offer), findsNothing);
      expect(find.text('可以這樣講'), findsOneWidget);
    });

    testWidgets('is not offered while it is on the home screen', (
      tester,
    ) async {
      launcher.place();
      await open(tester, const Size(393, 852), homeWidget: launcher);
      await settle(tester);
      expect(find.text(offer), findsNothing);
    });

    testWidgets('is offered again when it was taken off the home screen', (
      tester,
    ) async {
      await open(tester, const Size(393, 852), homeWidget: launcher);
      await settle(tester);
      await press(tester, find.text('放到桌面'));
      launcher.place();

      // Taken off while the app was in the background.
      launcher.remove();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(find.text(again), findsOneWidget);
      await press(tester, find.text('放到桌面'));
      expect(launcher.pins, 2);
      expect(find.text(again), findsNothing);
    });

    testWidgets(
      'on iPhone it says how to add it, also after it was taken off',
      (tester) async {
        // iOS cannot add a widget for the person.
        launcher.current = const HomeScreenWidgetStatus(supported: true);
        await open(tester, const Size(393, 852), homeWidget: launcher);
        await settle(tester);
        expect(find.text('可以在桌面放快速小工具'), findsOneWidget);
        expect(find.textContaining('「編輯」→「加入小工具」'), findsOneWidget);
        expect(find.text('放到桌面'), findsNothing);

        await press(tester, find.text('知道了'));
        expect(launcher.pins, 0);
        expect(find.text('可以在桌面放快速小工具'), findsNothing);
        expect(find.text('可以這樣講'), findsOneWidget);

        // Added from the home screen, then taken off.
        launcher.place();
        launcher.remove();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await settle(tester);
        expect(find.text('桌面的小工具不見了，可以再放一個'), findsOneWidget);
        await press(tester, find.text('知道了'));
        expect(find.text('桌面的小工具不見了，可以再放一個'), findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets('says how to add it where the launcher cannot be asked', (
      tester,
    ) async {
      launcher.current = const HomeScreenWidgetStatus(supported: true);
      await open(tester, const Size(393, 852), homeWidget: launcher);
      await settle(tester);
      expect(find.textContaining('點「小工具」'), findsOneWidget);
      expect(find.text('知道了'), findsOneWidget);
    });

    testWidgets('its speak button starts listening', (tester) async {
      await open(tester, const Size(393, 852), homeWidget: launcher);
      await settle(tester);
      launcher.tap(WidgetTap.listen);
      await settle(tester);
      expect(recording.isRecording, isTrue);
      expect(find.text('正在聽…'), findsOneWidget);
      await stop(tester);
    });

    testWidgets('a tap from the background listens once the app is back', (
      tester,
    ) async {
      await open(tester, const Size(393, 852), homeWidget: launcher);
      await settle(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await settle(tester);
      // Android hands the tap over before the app is on screen again.
      launcher.tap(WidgetTap.listen);
      await settle(tester);
      expect(recording.isRecording, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(recording.isRecording, isTrue);
      await stop(tester);
    });

    testWidgets('a tap that opened the app listens once speech is ready', (
      tester,
    ) async {
      launcher.waiting = WidgetTap.listen;
      await open(tester, const Size(393, 852), homeWidget: launcher);
      await settle(tester);
      expect(recording.isRecording, isTrue);
      expect(launcher.waiting, isNull);
      await stop(tester);
    });

    testWidgets('its speak button does nothing before the model is there', (
      tester,
    ) async {
      model = SpeechModelController(ModelStore(ModelNetwork.unmetered));
      launcher.waiting = WidgetTap.listen;
      await open(tester, const Size(393, 852), homeWidget: launcher);
      await settle(tester);
      expect(recording.isRecording, isFalse);
      expect(find.text('開始下載'), findsOneWidget);
    });

    testWidgets('its help button shows the help card and calls no one', (
      tester,
    ) async {
      store.contact = daughter;
      await assistant.initialize();
      await open(tester, const Size(393, 852), homeWidget: launcher);
      await settle(tester);
      launcher.tap(WidgetTap.help);
      await settle(tester);
      expect(find.text('需要幫忙嗎？'), findsOneWidget);
      expect(phone.dialed, isEmpty);
    });

    testWidgets('its help button works before the model is there', (
      tester,
    ) async {
      model = SpeechModelController(ModelStore(ModelNetwork.unmetered));
      launcher.waiting = WidgetTap.help;
      await open(tester, const Size(393, 852), homeWidget: launcher);
      await settle(tester);
      expect(find.text('需要幫忙嗎？'), findsOneWidget);
    });
  });
}
