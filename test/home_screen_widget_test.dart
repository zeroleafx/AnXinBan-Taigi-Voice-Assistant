import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:an_xin_ban/home_screen_widget.dart';

import 'support/fake_home_screen_widget.dart';

void main() {
  late FakeHomeScreenWidget launcher;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    launcher = FakeHomeScreenWidget();
  });

  /// What is offered now, by name.
  Future<String> offer() async =>
      switch (await homeScreenWidgetOffer(launcher)) {
        null => 'none',
        WidgetOffer(again: true) => 'again',
        _ => 'first',
      };

  group('offering the widget', () {
    test('is asked the first time, and not after "不用了"', () async {
      expect(await offer(), 'first');
      expect((await homeScreenWidgetOffer(launcher))!.canPin, isTrue);
      expect(
        await answerHomeScreenWidgetOffer(launcher, place: false),
        isFalse,
      );
      expect(launcher.pins, 0);
      expect(await offer(), 'none');
    });

    test('placing it asks the launcher, and then it is not asked', () async {
      expect(await answerHomeScreenWidgetOffer(launcher, place: true), isTrue);
      expect(launcher.pins, 1);
      launcher.place();
      expect(await offer(), 'none');
    });

    test('is asked again once it is taken off the home screen', () async {
      await answerHomeScreenWidgetOffer(launcher, place: true);
      launcher.place();
      launcher.remove();
      expect(await offer(), 'again');

      // Answered, the removal is dealt with until it happens again.
      await answerHomeScreenWidgetOffer(launcher, place: false);
      expect(await offer(), 'none');
      launcher.remove();
      expect(await offer(), 'again');
    });

    test('a removal counts even after "不用了"', () async {
      await answerHomeScreenWidgetOffer(launcher, place: false);
      // Added later from the launcher's own list, then taken off.
      launcher.remove();
      expect(await offer(), 'again');
    });

    test('says how to add it where the app cannot (iOS)', () async {
      launcher.current = const HomeScreenWidgetStatus(supported: true);
      expect(await offer(), 'first');
      expect((await homeScreenWidgetOffer(launcher))!.canPin, isFalse);

      await answerHomeScreenWidgetOffer(launcher, place: false);
      expect(await offer(), 'none');
      launcher.remove();
      expect(await offer(), 'again');
      expect((await homeScreenWidgetOffer(launcher))!.canPin, isFalse);
    });

    test('is not offered where there is no widget', () async {
      launcher.current = const HomeScreenWidgetStatus(removed: true);
      expect(await offer(), 'none');
    });

    test('a launcher that refuses still keeps the answer', () async {
      launcher.pinWorks = false;
      expect(await answerHomeScreenWidgetOffer(launcher, place: true), isFalse);
      expect(await offer(), 'none');
    });
  });

  group('the phone', () {
    const channel = MethodChannel('anxinban/home_widget');
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('reads what the launcher says', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return switch (call.method) {
          'status' => {
            'supported': true,
            'canPin': true,
            'placed': false,
            'removed': true,
          },
          'requestPin' => true,
          'hasTap' => true,
          'takeTap' => 'help',
          _ => null,
        };
      });
      final phone = DeviceHomeScreenWidget();
      final status = await phone.status();
      expect(
        (status.supported, status.canPin, status.placed, status.removed),
        (true, true, false, true),
      );
      expect(await phone.requestPin(), isTrue);
      expect(await phone.hasTap(), isTrue);
      expect(await phone.takeTap(), WidgetTap.help);
      await phone.forgetRemoval();
      expect(calls, [
        'status',
        'requestPin',
        'hasTap',
        'takeTap',
        'forgetRemoval',
      ]);
    });

    test('without the widget on the phone, nothing is there', () async {
      final phone = DeviceHomeScreenWidget();
      final status = await phone.status();
      expect((status.supported, status.canPin), (false, false));
      expect(await phone.requestPin(), isFalse);
      expect(await phone.hasTap(), isFalse);
      expect(await phone.takeTap(), isNull);
    });

    test('a tap while the app runs is passed on', () async {
      final phone = DeviceHomeScreenWidget();
      final tapped = phone.tapped.first;
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(const MethodCall('tapped')),
        (_) {},
      );
      await tapped;
    });
  });
}
