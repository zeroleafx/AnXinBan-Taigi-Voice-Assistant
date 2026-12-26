import 'dart:convert';

import 'package:an_xin_ban/call_feedback.dart';
import 'package:an_xin_ban/contact_confidence.dart';
import 'package:an_xin_ban/contact_matcher.dart';
import 'package:an_xin_ban/sound_table.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/sounds.dart';

void main() {
  // Isolate the phonetic pattern from aliases and the rest of the dictionary.
  final base = SoundTable.parse('M xin 新薪\nM xing 星興\nM lin 林\nM ling 凌\n');
  final now = DateTime.utc(2026, 12, 23);
  const contact = ContactEntry(name: '興凌', numbers: ['0912345678']);

  void correction(
    CallFeedback feedback,
    String heard,
    String edited, {
    bool confirmed = true,
    bool remembered = true,
    DateTime? time,
  }) {
    feedback.record(
      CallAttempt(edited)
        ..manual = true
        ..remembered = remembered
        ..phoneticCorrection = base.correctionKey(heard, edited),
      contact,
      confirmed,
      time ?? now,
    );
  }

  test('corrections extract only a single plausible directional sound', () {
    final key = base.correctionKey('阿新', '阿星');
    expect(key, isNotNull);
    expect(base.correctionKey('老薪', '老興'), key);
    expect(base.correctionKey('阿星', '阿新'), isNot(key));
    expect(base.correctionKey('新林', '星凌'), isNull);
    expect(base.correctionKey('阿爸', '阿星'), isNull);
    expect(base.correctionKey('新', '星'), isNull);
    expect(base.correctionKey('阿新', '阿小星'), isNull);
  });

  test('only repeated saved and confirmed corrections affect names', () async {
    final feedback = CallFeedback.memory();
    correction(feedback, '阿新', '阿星');
    correction(feedback, '阿新', '阿星', confirmed: false);
    correction(feedback, '阿新', '阿星', remembered: false);
    var table = (await feedback.adaptiveSounds(base, now))!;
    expect(table.alike('老薪', '老興', name: true), 4);
    correction(feedback, '老薪', '老興');
    table = (await feedback.adaptiveSounds(base, now))!;
    expect(table.alike('老薪', '老興', name: true), 3);
    expect(table.alike('老興', '老薪', name: true), 4);
    expect(table.alike('老薪', '老興'), 4);
    expect(table.alike('薪', '興', name: true), isNull);
    expect(table.within('老薪', '王老興', name: true, heardIsPart: true), 3);
    expect(table.within('老興', '王老薪', name: true, heardIsPart: true), 4);
    expect(base.alike('老薪', '老興', name: true), 4);
    final events = await feedback.history();
    final encoded = jsonEncode(events);
    expect(encoded, isNot(contains('阿星')));
    expect(encoded, isNot(contains('sound:Mxin>Mxing')));
    expect(events.where((e) => e['phonetic'] != null).length, 2);
  });

  test(
    'learned phonetics generalize to an unseen contact; decay and clear',
    () async {
      final feedback = CallFeedback.memory();
      for (var i = 0; i < 5; i++) {
        correction(feedback, '阿新', '阿星');
        correction(feedback, '阿林', '阿凌');
      }
      final adapted = (await feedback.adaptiveSounds(base, now))!;
      expect(matchContacts('薪林', [contact], sounds: base), isEmpty);
      expect(adapted.alike('薪林', '興凌', name: true), 4);
      expect(matchContacts('薪林', [contact], sounds: adapted), [contact]);
      // Unrelated sounds, commands, and the edit-distance safety budget stay
      // unchanged. A separate profile never sees this feedback.
      expect(adapted.alike('薪林', '興凌'), isNull);
      expect(adapted.nameEditCost('薪林', '王興凌'), isNull);
      expect(
        (await CallFeedback.memory().adaptiveSounds(base, now)),
        same(base),
      );
      final expired = (await feedback.adaptiveSounds(
        base,
        now.add(const Duration(days: 180)),
      ))!;
      expect(expired.alike('薪林', '興凌', name: true), isNull);
      await feedback.clear();
      expect(await feedback.adaptiveSounds(base, now), same(base));
    },
  );

  test(
    'family approvals train once without fabricating ranking feedback',
    () async {
      final feedback = CallFeedback.memory();
      Map<String, dynamic> approval(int id, String heard, String corrected) => {
        'id': id,
        'heard': heard,
        'corrected': corrected,
        'approved_at': now.toIso8601String(),
      };
      final first = approval(10, '阿新', '阿星');
      final second = approval(11, '老薪', '老興');
      Future<int> ingest(
        List<Map<String, dynamic>> rows, {
        bool enabled = true,
      }) => feedback.importFamilyCorrections(
        rows,
        base,
        now,
        enabled: () => enabled,
      );
      expect(await ingest([first]), 10);
      expect(await ingest([first]), 10);
      expect(
        (await feedback.adaptiveSounds(
          base,
          now,
        ))!.alike('老薪', '老興', name: true),
        4,
      );
      expect(await ingest([second, first]), 11);
      expect(
        (await feedback.adaptiveSounds(
          base,
          now,
        ))!.alike('老薪', '老興', name: true),
        3,
      );
      final events = await feedback.history();
      expect(events.length, 2);
      expect(
        events.every(
          (e) => e['family_approved'] == true && e['selected'] == null,
        ),
        true,
      );
      expect(jsonEncode(events), isNot(contains('阿新')));
      expect(
        await feedback.evidence('阿新', [
          contact,
          const ContactEntry(name: '阿明', numbers: ['0912']),
        ], now),
        isEmpty,
      );
      await feedback.clear();
      await ingest([first, second]);
      expect(await feedback.history(), isEmpty);
      await ingest([approval(12, '阿新', '阿星')], enabled: false);
      await ingest([approval(12, '阿新', '阿星')]);
      await ingest([approval(13, '阿爸', '阿星')]);
      expect(await feedback.history(), isEmpty);
      await ingest([approval(14, '阿新', '阿星'), approval(15, '老薪', '老興')]);
      expect(
        (await feedback.adaptiveSounds(
          base,
          now,
        ))!.alike('老薪', '老興', name: true),
        3,
      );
    },
  );

  test('held-out name recovery with the bundled dictionary', () async {
    final feedback = CallFeedback.memory();
    final knownPairs = [
      shippedSounds.correctionKey('阿新', '阿星'),
      shippedSounds.correctionKey('小林', '小凌'),
    ];
    expect(knownPairs, everyElement(isNotNull));
    for (final pair in knownPairs) {
      for (var i = 0; i < 5; i++) {
        feedback.record(
          CallAttempt('corrected')
            ..manual = true
            ..remembered = true
            ..phoneticCorrection = pair,
          contact,
          true,
          now.subtract(Duration(days: i)),
        );
      }
    }
    final adapted = (await feedback.adaptiveSounds(shippedSounds, now))!;
    const known = [
      ('王新林', '王星凌'),
      ('陳新林', '陳星凌'),
      ('李新林', '李星凌'),
      ('林新林', '林星凌'),
    ];
    const negatives = [
      ('王新林', '黃星凌'),
      ('陳新林', '陳星明'),
      ('張新林', '張星凌'), // Unknown real person with a similar name.
      ('周新林', '周星凌'), // The transcript cannot establish identity.
    ];
    for (final table in [shippedSounds, adapted]) {
      var recovered = 0, unknownOffered = 0;
      List<ContactEntry> choices(String query, ContactEntry entry) {
        final scores = <ContactEntry, int>{};
        final candidates = matchContacts(
          query,
          [entry],
          sounds: table,
          scores: scores,
        );
        return confidenceChoices(query, candidates, scores, sounds: table);
      }

      for (final (query, label) in known) {
        final entry = ContactEntry(name: label, numbers: ['0912']);
        if (choices(query, entry).contains(entry)) {
          recovered++;
        }
      }
      for (final (query, label) in negatives) {
        final entry = ContactEntry(name: label, numbers: ['0912']);
        if (choices(query, entry).isNotEmpty) {
          unknownOffered++;
        }
      }
      final enabled = identical(table, adapted);
      // ignore: avoid_print
      print(
        'adaptive=$enabled recovered=$recovered/4 unknownOffered=$unknownOffered/4',
      );
      expect(recovered, enabled ? 4 : 0);
      expect(unknownOffered, enabled ? 2 : 0);
    }
  });
}
