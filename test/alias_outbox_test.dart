import 'package:an_xin_ban/alias_outbox.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'offline requests survive restart and concurrent retries keep delivery IDs',
    () async {
      String? raw;
      var online = false;
      final attempts = <String>[];
      final sent = <String>[];
      AliasOutbox open() => AliasOutbox(
        () async => raw,
        (value) async {
          raw = value;
        },
        (row) async {
          attempts.add(row['p_delivery'] as String);
          if (!online) throw StateError('offline');
          sent.add(row['p_number'] as String);
        },
      );
      final queue = open();
      expect(await queue.submit('a', '阿明', '明', '0912'), false);
      expect(await queue.submit('a', '阿明', '明', '0912'), false);
      expect(await queue.submit('a', '阿明', '明', '0913'), false);
      online = true;
      await Future.wait([open().flush('a'), open().flush('a')]);
      expect(sent.join(','), '0912,0913');
      expect(attempts.toSet().length, 2);
      expect(raw, null);
    },
  );
  test('never forwards pending contacts to a new pairing', () async {
    String? raw;
    var count = 0;
    final queue = AliasOutbox(
      () async => raw,
      (v) async {
        raw = v;
      },
      (row) async {
        count++;
        throw StateError('offline');
      },
    );
    await queue.submit('a', '兒子', null, null);
    await queue.flush('b');
    expect(count, 1);
    await queue.prune('b');
    expect(raw, null);
  });
}
