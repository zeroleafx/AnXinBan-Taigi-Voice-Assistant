import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'contact_matcher.dart';
import 'voice_command.dart';

class CallAttempt {
  CallAttempt(this.name);
  final String name;
  final scores = <ContactEntry, int>{};
  List<ContactEntry> shown = const [];
  bool manual = false;
  bool remembered = false;

  Map<String, dynamic> event(
    ContactEntry selected,
    bool confirmed,
    DateTime time,
    String Function(String) id,
  ) {
    String contactId(ContactEntry c) => id('number:${asDialed(c.number)}');
    final selectedId = contactId(selected);
    final rank = shown.indexWhere((c) => contactId(c) == selectedId);
    return {
      'time': time.toUtc().toIso8601String(),
      'query': id('name:${normalizeTranscript(name)}'),
      'candidates': [
        for (final c in shown) {'id': contactId(c), 'score': scores[c]},
      ],
      'selected': selectedId,
      'rank': rank < 0 ? null : rank + 1,
      'confirmed': confirmed,
      'manual': manual,
      'remembered': remembered,
    };
  }
}

/// One bounded JSON value per profile. Array order is the displayed ranking.
class CallFeedback {
  CallFeedback.memory() : _key = null;
  CallFeedback.device(String profile) : _key = 'call_feedback_v1.$profile';
  final String? _key;
  static const _storage = FlutterSecureStorage();
  static const maxEvents = 100;
  static const maxBytes = 64 * 1024;
  Future<void> _pending = Future.value();
  String? _memory;

  Future<String?> _read() async =>
      _key == null ? _memory : _storage.read(key: _key);

  // Queue deletion after previous writes so they cannot restore cleared history.
  Future<void> clear() {
    final deletion = _pending.then((_) async {
      if (_key == null) {
        _memory = null;
      } else {
        await _storage.delete(key: _key);
      }
    });
    _pending = deletion.catchError((Object _) {});
    return deletion;
  }

  Future<List<dynamic>> history() async {
    await _pending;
    final raw = await _read();
    return raw == null ? [] : jsonDecode(raw)['events'] as List;
  }

  static String Function(String) _identifier(String key) {
    final mac = Hmac(sha256, base64Decode(key));
    return (value) => base64UrlEncode(mac.convert(utf8.encode(value)).bytes);
  }

  /// Rank only current candidates. Each confirmation loses half its weight
  /// every 30 days. A single choice cannot change the original ordering.
  Future<List<ContactEntry>> rank(
    String name,
    List<ContactEntry> contacts,
    DateTime now,
  ) async {
    if (contacts.length < 2) return contacts;
    try {
      await _pending.timeout(const Duration(milliseconds: 250));
      final raw = await _read().timeout(const Duration(milliseconds: 250));
      if (raw == null) return contacts;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final id = _identifier(data['key'] as String);
      final query = id('name:${normalizeTranscript(name)}');
      final weights = <String, double>{};
      for (final event in data['events'] as List) {
        if (event['query'] != query ||
            event['confirmed'] != true ||
            (event['manual'] == true && event['remembered'] != true)) {
          continue;
        }
        final time = DateTime.tryParse(event['time'] as String);
        if (time == null || time.isAfter(now)) continue;
        final age = now.difference(time).inSeconds;
        final vote = pow(
          0.5,
          age / const Duration(days: 30).inSeconds,
        ).toDouble();
        final selected = event['selected'] as String;
        weights[selected] = (weights[selected] ?? 0) + vote;
      }
      // Preserve fuzzy order for ties and weak evidence.
      final scores = [
        for (final contact in contacts)
          max(
            0.0,
            (weights[id('number:${asDialed(contact.number)}')] ?? 0) - 1.0,
          ),
      ];
      final order = List.generate(contacts.length, (i) => i);
      order.sort((a, b) {
        final byWeight = scores[b].compareTo(scores[a]);
        return byWeight == 0 ? a.compareTo(b) : byWeight;
      });
      return [for (final i in order) contacts[i]];
    } catch (_) {
      // History is optional, including when secure storage is locked.
      return contacts;
    }
  }

  // Serialize writes without delaying the dialer.
  void record(
    CallAttempt attempt,
    ContactEntry selected,
    bool confirmed,
    DateTime time,
  ) {
    _pending = _pending
        .then((_) async {
          final raw = await _read();
          final data = raw == null
              ? <String, dynamic>{}
              : jsonDecode(raw) as Map<String, dynamic>;
          final random = Random.secure();
          final salt = data['key'] ??= base64Encode(
            List.generate(32, (_) => random.nextInt(256)),
          );
          final id = _identifier(salt);
          final events = (data['events'] ??= <dynamic>[]) as List;
          events.add(attempt.event(selected, confirmed, time, id));
          if (events.length > maxEvents) {
            events.removeRange(0, events.length - maxEvents);
          }
          var encoded = jsonEncode(data);
          while (utf8.encode(encoded).length > maxBytes && events.isNotEmpty) {
            events.removeAt(0);
            encoded = jsonEncode(data);
          }
          if (_key == null) {
            _memory = encoded;
          } else {
            await _storage.write(key: _key, value: encoded);
          }
        })
        .catchError((Object _) {
          // Optional history must never prevent a call or block later writes.
        });
  }
}
