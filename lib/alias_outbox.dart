import 'dart:convert';
import 'dart:math';

class AliasQueueFull implements Exception {
  const AliasQueueFull();
}

/// One encrypted queue per account. The caller supplies the storage and RPC.
/// Persist before transmission, and remove only after an acknowledgement.
class AliasOutbox {
  AliasOutbox(this.read, this.write, this.send);
  final Future<String?> Function() read;
  final Future<void> Function(String?) write;
  final Future<void> Function(Map<String, dynamic>) send;

  static Future<void> _pending = Future.value();
  Future<T> _serial<T>(Future<T> Function() work) {
    final result = _pending.then((_) => work());
    _pending = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<List<Map<String, dynamic>>> _load() async {
    final raw = await read();
    if (raw == null) return [];
    return (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
  }

  Future<void> _save(List<Map<String, dynamic>> items) =>
      write(items.isEmpty ? null : jsonEncode(items));

  Future<bool> submit(
    String link,
    String phrase,
    String? name,
    String? number,
  ) async {
    if ((name == null) != (number == null) ||
        phrase.trim().isEmpty ||
        phrase.runes.length > 40 ||
        (name != null && (name.trim().isEmpty || name.runes.length > 120)) ||
        (number != null &&
            (number.length > 50 || !RegExp('[0-9]').hasMatch(number)))) {
      throw ArgumentError('Invalid alias request');
    }
    final id = await _serial(() async {
      final items = await _load();
      for (final row in items.reversed) {
        if (row['p_link'] != link || row['p_phrase'] != phrase) continue;
        if (row['p_name'] == name && row['p_number'] == number) {
          return row['p_delivery'] as String;
        }
        break;
      }
      if (items.length >= 30) throw const AliasQueueFull();
      final random = Random.secure();
      final token = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      items.add({
        'p_delivery': token,
        'p_link': link,
        'p_phrase': phrase,
        'p_name': name,
        'p_number': number,
      });
      await _save(items);
      return token;
    });
    return flush(
      link,
      until: id,
    ).timeout(const Duration(seconds: 5), onTimeout: () => false);
  }

  Future<bool> flush(String link, {String? until}) => _serial(() async {
    final items = await _load();
    if (until != null && !items.any((item) => item['p_delivery'] == until)) {
      return true;
    }
    for (final item in items.toList()) {
      if (item['p_link'] != link) continue;
      try {
        await send(item).timeout(const Duration(seconds: 8));
        items.remove(item);
        await _save(items);
      } catch (_) {
        return false;
      }
      if (item['p_delivery'] == until) return true;
    }
    return true;
  });

  Future<void> prune(String? activeLink) => _serial(() async {
    final items = await _load();
    final before = items.length;
    items.removeWhere((item) => item['p_link'] != activeLink);
    if (items.length != before) await _save(items);
  });
}
