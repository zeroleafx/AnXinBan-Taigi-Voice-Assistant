import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'contact_matcher.dart';

class CallAliases {
  CallAliases.memory() : _key = null;
  CallAliases.device(String profile) : _key = 'call_aliases_v1.$profile';

  static const _storage = FlutterSecureStorage();
  final String? _key;
  final _memory = <String, dynamic>{};

  Future<Map<String, dynamic>> _read() async {
    if (_key == null) return _memory;
    final raw = await _storage.read(key: _key);
    return raw == null
        ? <String, dynamic>{}
        : jsonDecode(raw) as Map<String, dynamic>;
  }

  Future<Map<String, String>> labels() async {
    final entries = await _read();
    return {for (final e in entries.entries) e.key: e.value[0] as String};
  }

  Future<void> remove(String alias) async {
    final entries = await _read();
    if (entries.remove(alias) == null || _key == null) return;
    if (entries.isEmpty) {
      await _storage.delete(key: _key);
    } else {
      await _storage.write(key: _key, value: jsonEncode(entries));
    }
  }

  Future<void> rename(String old, String next) async {
    final entries = await _read();
    if (!entries.containsKey(old) ||
        next.isEmpty ||
        entries.containsKey(next)) {
      throw StateError('Invalid alias');
    }
    entries[next] = entries.remove(old);
    if (_key != null) {
      await _storage.write(key: _key, value: jsonEncode(entries));
    }
  }

  Future<void> save(String alias, ContactEntry contact) async {
    final entries = await _read();
    entries[alias] = [contact.name, asDialed(contact.number)];
    if (_key != null) {
      await _storage.write(key: _key, value: jsonEncode(entries));
    }
  }

  // Never dial a stale number from storage.
  Future<ContactEntry?> find(String alias, List<ContactEntry> contacts) async {
    try {
      final saved = (await _read())[alias];
      if (saved is! List || saved.length != 2) return null;
      for (final contact in contacts) {
        if (contact.name == saved.first &&
            contact.numbers.isNotEmpty &&
            asDialed(contact.number) == saved.last) {
          return contact;
        }
      }
    } catch (_) {
      // Keep ordinary matching available when storage is locked.
    }
    return null;
  }
}
