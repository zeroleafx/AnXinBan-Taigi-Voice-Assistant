import 'package:an_xin_ban/guide_network.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('network decision policy respects observed signals and uncertainty', () {
    final cases = [
      (
        snapshot: (
          link: NetworkLink.none,
          airplaneMode: true,
          wifiEnabled: false,
        ),
        report: null,
        expected: NetworkAdvice.airplane,
      ),
      (
        snapshot: (
          link: NetworkLink.none,
          airplaneMode: false,
          wifiEnabled: false,
        ),
        report: null,
        expected: NetworkAdvice.wifiOff,
      ),
      (
        snapshot: (
          link: NetworkLink.none,
          airplaneMode: false,
          wifiEnabled: true,
        ),
        report: null,
        expected: NetworkAdvice.noLink,
      ),
      (
        snapshot: (
          link: NetworkLink.none,
          airplaneMode: null,
          wifiEnabled: null,
        ),
        report: null,
        expected: NetworkAdvice.askAirplane,
      ),
      (
        snapshot: (
          link: NetworkLink.none,
          airplaneMode: null,
          wifiEnabled: null,
        ),
        report: true,
        expected: NetworkAdvice.airplane,
      ),
      (
        snapshot: (
          link: NetworkLink.none,
          airplaneMode: null,
          wifiEnabled: null,
        ),
        report: false,
        expected: NetworkAdvice.noLink,
      ),
      (
        snapshot: (
          link: NetworkLink.wifi,
          airplaneMode: true,
          wifiEnabled: true,
        ),
        report: null,
        expected: NetworkAdvice.connected,
      ),
      (
        snapshot: (
          link: NetworkLink.cellular,
          airplaneMode: false,
          wifiEnabled: false,
        ),
        report: null,
        expected: NetworkAdvice.connected,
      ),
      (snapshot: unknownNetwork, report: null, expected: NetworkAdvice.unknown),
      // Native state outranks a stale or mistaken manual answer.
      (
        snapshot: (
          link: NetworkLink.none,
          airplaneMode: false,
          wifiEnabled: true,
        ),
        report: true,
        expected: NetworkAdvice.noLink,
      ),
    ];
    for (final c in cases) {
      expect(
        networkAdvice(c.snapshot, reportedAirplane: c.report),
        c.expected,
        reason: '${c.snapshot}',
      );
    }
  });
}
