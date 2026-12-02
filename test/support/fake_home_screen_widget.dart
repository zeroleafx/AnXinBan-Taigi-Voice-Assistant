import 'dart:async';

import 'package:an_xin_ban/home_screen_widget.dart';

/// A launcher that can add the widget, without a phone.
class FakeHomeScreenWidget implements HomeScreenWidget {
  var current = const HomeScreenWidgetStatus(supported: true, canPin: true);
  var pinWorks = true;
  var pins = 0;
  WidgetTap? waiting;
  final _tapped = StreamController<void>.broadcast();

  /// The widget is put on the home screen.
  void place() => current = HomeScreenWidgetStatus(
    supported: current.supported,
    canPin: current.canPin,
    placed: true,
  );

  /// The person takes the last widget off the home screen.
  void remove() => current = HomeScreenWidgetStatus(
    supported: current.supported,
    canPin: current.canPin,
    removed: true,
  );

  /// The widget is tapped while the app is running.
  void tap(WidgetTap tap) {
    waiting = tap;
    _tapped.add(null);
  }

  @override
  Future<HomeScreenWidgetStatus> status() async => current;

  @override
  Future<bool> requestPin() async {
    pins++;
    return pinWorks;
  }

  @override
  Future<void> forgetRemoval() async => current = HomeScreenWidgetStatus(
    supported: current.supported,
    canPin: current.canPin,
    placed: current.placed,
  );

  @override
  Future<bool> hasTap() async => waiting != null;

  @override
  Future<WidgetTap?> takeTap() async {
    final tap = waiting;
    waiting = null;
    return tap;
  }

  @override
  Stream<void> get tapped => _tapped.stream;
}
