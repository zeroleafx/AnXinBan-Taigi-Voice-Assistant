/// The home-screen widget (快速小工具): one large button that opens the app
/// listening, and one for help. Not a Flutter widget; it is drawn by the
/// phone's launcher (android/…/QuickTalkWidget.kt, ios/QuickTalkWidget/).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'family_demo_store.dart';

/// Which of the widget's buttons was tapped.
enum WidgetTap { listen, help }

class HomeScreenWidgetStatus {
  const HomeScreenWidgetStatus({
    this.supported = false,
    this.canPin = false,
    this.placed = false,
    this.removed = false,
  });

  /// The widget can be put on this phone's home screen.
  final bool supported;

  /// The app can ask the launcher to add it. Otherwise the person adds it
  /// from the launcher's own list (always on iOS).
  final bool canPin;

  /// The widget is on the home screen now.
  final bool placed;

  /// It was on the home screen and the last one has been taken off since.
  final bool removed;
}

abstract interface class HomeScreenWidget {
  Future<HomeScreenWidgetStatus> status();

  /// Asks the launcher to add the widget; the launcher asks the person. False
  /// when the launcher cannot.
  Future<bool> requestPin();

  /// The removal has been dealt with; [HomeScreenWidgetStatus.removed] is
  /// false until the widget is added and taken off again.
  Future<void> forgetRemoval();

  /// Whether a tap on the widget is waiting for the app, without taking it.
  Future<bool> hasTap();

  /// The tap that opened the app or brought it back, once. Null for none.
  Future<WidgetTap?> takeTap();

  /// Fires when the widget is tapped while the app is already running.
  Stream<void> get tapped;
}

/// The widget on this phone, or null where there is none (web, desktop).
HomeScreenWidget? createHomeScreenWidget() =>
    !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS)
    ? DeviceHomeScreenWidget()
    : null;

class DeviceHomeScreenWidget implements HomeScreenWidget {
  static const _channel = MethodChannel('anxinban/home_widget');
  static final _tapped = StreamController<void>.broadcast();
  static var _listening = false;

  @override
  Stream<void> get tapped {
    if (!_listening) {
      _listening = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'tapped') _tapped.add(null);
      });
    }
    return _tapped.stream;
  }

  @override
  Future<HomeScreenWidgetStatus> status() async {
    final status = await _call<Map<Object?, Object?>>('status');
    return HomeScreenWidgetStatus(
      supported: status?['supported'] == true,
      canPin: status?['canPin'] == true,
      placed: status?['placed'] == true,
      removed: status?['removed'] == true,
    );
  }

  @override
  Future<bool> requestPin() async => await _call<bool>('requestPin') ?? false;

  @override
  Future<void> forgetRemoval() => _call<void>('forgetRemoval');

  @override
  Future<bool> hasTap() async => await _call<bool>('hasTap') ?? false;

  @override
  Future<WidgetTap?> takeTap() async =>
      switch (await _call<String>('takeTap')) {
        'listen' => WidgetTap.listen,
        'help' => WidgetTap.help,
        _ => null,
      };

  static Future<String?> takeFamilyTap({bool take = true}) =>
      _call<String>(take ? 'takeFamilyTap' : 'peekFamilyTap');

  static Future<void> setFamilyWidget(List<Map<String, String>>? elders) async {
    try {
      await _channel.invokeMethod<void>('setFamilyWidget', elders);
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  /// Null when the phone has no widget to talk to, as in tests.
  static Future<T?> _call<T>(String method) async {
    try {
      return await _channel.invokeMethod<T>(method);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

const _askedKey = 'home_widget_asked';

/// What to say now about putting the widget on the home screen.
class WidgetOffer {
  const WidgetOffer({this.again = false, this.canPin = true});

  /// It was on the home screen and has been taken off; otherwise it was
  /// never asked about.
  final bool again;

  /// "放到桌面" asks the launcher to add it. Otherwise the card says how to
  /// add it (iOS, and launchers that cannot be asked).
  final bool canPin;
}

/// Whether to offer the widget now: the first time, and again after it was
/// there and has been taken off. Null after "不用了" or "知道了", and while it
/// is there.
Future<WidgetOffer?> homeScreenWidgetOffer(HomeScreenWidget widget) async {
  final status = await widget.status();
  if (!status.supported || status.placed) return null;
  if (status.removed) return WidgetOffer(again: true, canPin: status.canPin);
  return await DemoPreferences().getInt(_askedKey) == 1
      ? null
      : WidgetOffer(canPin: status.canPin);
}

/// Remembers the answer and, for [place], asks the launcher to add the
/// widget. False when nothing could be asked of the launcher.
Future<bool> answerHomeScreenWidgetOffer(
  HomeScreenWidget widget, {
  required bool place,
}) async {
  await DemoPreferences().setInt(_askedKey, 1);
  await widget.forgetRemoval();
  return place && await widget.requestPin();
}
