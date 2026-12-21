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

  test('lost acknowledgement retries the same receipt after restart', () async {
    String? raw;
    final receipts = <String>{};
    var attempts = 0;
    AliasOutbox open() => AliasOutbox(
      () async => raw,
      (v) async {
        raw = v;
      },
      (row) async {
        attempts++;
        if (receipts.add(row['p_delivery'] as String)) {
          throw StateError('ack lost');
        }
      },
    );
    expect(await open().submit('a', '大漢的', null, null), false);
    expect(raw != null, true);
    expect(await open().flush('a'), true);
    expect(receipts.length, 1);
    expect(attempts, 2);
    expect(raw, null);
  });
  test(
    'capacity preserves pending items and allows duplicate retries',
    () async {
      String? raw;
      var online = false;
      final sent = <String>[];
      final queue = AliasOutbox(
        () async => raw,
        (v) async {
          raw = v;
        },
        (row) async {
          if (!online) throw StateError('offline');
          sent.add(row['p_phrase'] as String);
        },
      );
      for (var i = 0; i < 30; i++) {
        await queue.submit('a', '稱謂$i', null, null);
      }
      final full = raw;
      var rejected = false;
      try {
        await queue.submit('a', '新稱謂', null, null);
      } on AliasQueueFull {
        rejected = true;
      }
      expect(rejected, true);
      expect(raw, full);
      expect(await queue.submit('a', '稱謂0', null, null), false);
      expect(raw, full);
      online = true;
      expect(await queue.flush('a'), true);
      expect(sent.length, 30);
      expect(await queue.submit('a', '新稱謂', null, null), true);
      expect(sent.last, '新稱謂');
      expect(raw, null);
    },
  );
}
