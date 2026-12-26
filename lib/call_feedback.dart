import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'contact_matcher.dart';
import 'sound_table.dart';
import 'voice_command.dart';

class CallAttempt {
  CallAttempt(this.name);
  final String name;
  final scores = <ContactEntry, int>{};
  List<ContactEntry> shown = const [];
  bool manual = false;
  bool remembered = false;
  // Set only when a user edits a plausible one-character transcription
  // error and explicitly saves the correction. The raw pair stays in RAM.
  String? phoneticCorrection;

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
      if (confirmed && remembered && phoneticCorrection != null)
        'phonetic': id('phonetic:$phoneticCorrection'),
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
  static Future<void> _devicePending = Future.value();
  Future<void> _memoryPending = Future.value();
  Future<void> get _pending => _key == null ? _memoryPending : _devicePending;
  set _pending(Future<void> value) {
    if (_key == null) {
      _memoryPending = value;
    } else {
      _devicePending = value;
    }
  }

  String? _memory;

  Future<String?> _read() async =>
      _key == null ? _memory : _storage.read(key: _key);

  // Queue deletion after previous writes so they cannot restore cleared history.
  Future<void> clear() {
    final deletion = _pending.then((_) async {
      // Retain only the delivery watermark (no learning data). A lost
      // acknowledgement must not resurrect cleared evidence.
      final raw = await _read();
      final cursor = raw == null ? null : jsonDecode(raw)['family_cursor'];
      if (cursor != null) {
        await _save({'family_cursor': cursor, 'events': []});
      } else if (_key == null) {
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

  /// Reuse the bounded, per-profile encrypted-storage history. Two distinct
  /// saved corrections are required, and old evidence loses weight. The
  /// profile's HMAC protects the confusion keys just like contact identifiers.
  Future<SoundTable?> adaptiveSounds(SoundTable? base, DateTime now) async {
    if (base == null) return null;
    try {
      await _pending.timeout(const Duration(milliseconds: 250));
      final raw = await _read().timeout(const Duration(milliseconds: 250));
      if (raw == null) return base;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['key'] == null) return base;
      final id = _identifier(data['key'] as String);
      final weights = <String, double>{};
      final counts = <String, int>{};
      for (final event in data['events'] as List) {
        final pair = event['phonetic'];
        if (pair is! String ||
            (event['family_approved'] != true &&
                (event['confirmed'] != true || event['remembered'] != true))) {
          continue;
        }
        final time = DateTime.tryParse(event['time'] as String);
        if (time == null || time.isAfter(now)) continue;
        final age = now.difference(time).inSeconds;
        final vote = pow(
          0.5,
          age / const Duration(days: 30).inSeconds,
        ).toDouble();
        weights[pair] = (weights[pair] ?? 0) + vote;
        counts[pair] = (counts[pair] ?? 0) + 1;
      }
      final costs = {
        for (final entry in weights.entries)
          if (counts[entry.key]! >= 2 && entry.value >= 1.5)
            entry.key: max(
              2,
              4 - (3 * entry.value / (entry.value + 3)).round(),
            ),
      };
      if (costs.isEmpty) return base;
      final cache = <String, int?>{};
      return base.withAdaptiveCosts(
        (key) => cache.putIfAbsent(key, () => costs[id('phonetic:$key')]),
      );
    } catch (_) {
      return base;
    }
  }

  /// A single confirmation cannot influence a decision. Older confirmations
  /// lose half their weight every 30 days. Missing history is not a zero vote.
  Future<Map<ContactEntry, double>> evidence(
    String name,
    List<ContactEntry> contacts,
    DateTime now,
  ) async {
    if (contacts.length < 2) return {};
    try {
      await _pending.timeout(const Duration(milliseconds: 250));
      final raw = await _read().timeout(const Duration(milliseconds: 250));
      if (raw == null) return {};
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['key'] == null) return {};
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
      final total = scores.reduce((a, b) => a + b);
      if (total == 0) return {};
      return {for (final (i, c) in contacts.indexed) c: scores[i] / total};
    } catch (_) {
      // History is optional, including when secure storage is locked.
      return {};
    }
  }

  Future<Map<String, dynamic>> _load() async {
    final raw = await _read();
    return raw == null ? {} : jsonDecode(raw) as Map<String, dynamic>;
  }

  String Function(String) _eventId(Map<String, dynamic> data) {
    final random = Random.secure();
    final salt = data['key'] ??= base64Encode(
      List.generate(32, (_) => random.nextInt(256)),
    );
    return _identifier(salt);
  }

  Future<void> _save(Map<String, dynamic> data) async {
    final events = (data['events'] ??= <dynamic>[]) as List;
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
  }

  /// Consume ordered family-approved corrections once, atomically with the
  /// delivery watermark. Only the HMAC pair survives on the device; no call
  /// or ranking confirmation is fabricated from a family correction.
  Future<int> importFamilyCorrections(
    List<Map<String, dynamic>> rows,
    SoundTable? base,
    DateTime now, {
    required bool Function() enabled,
  }) {
    final result = _pending.then((_) async {
      final data = await _load();
      var cursor = (data['family_cursor'] as num?)?.toInt() ?? 0;
      final initial = cursor;
      final events = (data['events'] ??= <dynamic>[]) as List;
      final ordered = [...rows]
        ..sort((a, b) => (a['id'] as num).compareTo(b['id'] as num));
      for (final row in ordered) {
        final delivery = (row['id'] as num).toInt();
        if (delivery <= cursor) continue;
        cursor = delivery;
        if (!enabled() || base == null) continue;
        final time = DateTime.tryParse(row['approved_at'] as String);
        if (time == null ||
            time.isAfter(now) ||
            now.difference(time) > const Duration(days: 90)) {
          continue;
        }
        final pair = base.correctionKey(
          normalizeTranscript(row['heard'] as String),
          normalizeTranscript(row['corrected'] as String),
        );
        if (pair == null) continue;
        events.add({
          'time': time.toUtc().toIso8601String(),
          'family_approved': true,
          'phonetic': _eventId(data)('phonetic:$pair'),
        });
      }
      if (cursor != initial) {
        data['family_cursor'] = cursor;
        await _save(data);
      }
      // The server only acknowledges the batch actually fetched (not a
      // global watermark left over from another link).
      return ordered.isEmpty ? 0 : (ordered.last['id'] as num).toInt();
    });
    _pending = result.then<void>((_) {}, onError: (Object _) {});
    return result;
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
          final data = await _load();
          final events = (data['events'] ??= <dynamic>[]) as List;
          events.add(attempt.event(selected, confirmed, time, _eventId(data)));
          await _save(data);
        })
        .catchError((Object _) {
          // Optional history must never prevent a call or block later writes.
        });
  }
}
