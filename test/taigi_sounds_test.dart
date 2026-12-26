import 'dart:convert';
import 'dart:io';

import 'package:an_xin_ban/taigi_phrases.dart';
import 'package:an_xin_ban/taigi_sounds.dart';
import 'package:an_xin_ban/taigi_tts_native.dart';
import 'package:flutter_test/flutter_test.dart';

/// The numbers the voice gets, one list for each sentence.
List<List<int>> _ids(String words) => [
  for (final sentence in taigiSounds(words))
    [for (final rune in sentence.runes) rune - 0x4E00],
];

void main() {
  // Made with the front end of Guā-hâng TTS itself.
  test('sounds, tones, light syllables and pauses', () {
    expect(_ids('Chhiú-tiān-tâng í-keng phah-khui--ah'), [
      [
        655,
        4095,
        554,
        2434,
        546,
        1106,
        2175,
        170,
        3090,
        463,
        743,
        210,
        6130,
        732,
        3,
      ],
    ]);
    expect(_ids('Hiān-chāi sī ē-po͘ saⁿ tiám jī-cha̍p-gō͘ hun'), [
      [
        115,
        2435,
        634,
        794,
        515,
        2195,
        1555,
        410,
        4770,
        491,
        1211,
        535,
        2335,
        155,
        2195,
        638,
        1318,
        74,
        4794,
        91,
        6331,
        3,
      ],
    ]);
    expect(_ids('Mài hō͘ i chîⁿ, tāi-seng mn̄g ka-jîn'), [
      [
        299,
        779,
        115,
        4795,
        2171,
        627,
        3227,
        2,
        555,
        795,
        490,
        3090,
        315,
        4355,
        171,
        691,
        146,
        3066,
        3,
      ],
    ]);
    expect(_ids('Lí beh khà tiān-ōe hō͘ i bô?'), [
      [
        255,
        2175,
        23,
        1783,
        219,
        699,
        555,
        2435,
        5754,
        115,
        4795,
        2171,
        27,
        4427,
        4,
      ],
    ]);
  });

  test('writing that means the same gives the same sounds', () {
    expect(taigiSounds('Phah-khui--ah.'), taigiSounds('phah-khui --ah'));
    // One letter with its mark, or the letter and then the mark.
    expect(taigiSounds('\u00E1'), taigiSounds('a\u0301'));
    expect(taigiSounds('o\u0304\u0358'), taigiSounds('\u014D\u0358'));
    expect(taigiSounds('hahⁿ'), taigiSounds('hannh'));
    expect(taigiSounds('chheng'), taigiSounds('tshing'));
  });

  test('sentences are said one by one', () {
    expect(taigiSounds('Lí hó. Lí hó? Lí hó'), hasLength(3));
    expect(taigiSounds(' ,. '), isEmpty);
  });

  test('a word that is not Taiwanese is refused', () {
    for (final word in ['LINE', '119', '你好', 'xyz']) {
      expect(() => taigiSounds(word), throwsA(isA<NotTaigi>()), reason: word);
    }
  });

  test('the voice knows every sound of the app and of reminders', () {
    final known = {
      for (final line in File(
        'assets/taigi/gua_hang_tokens.txt',
      ).readAsLinesSync())
        line.split(' ').first,
    };
    final readings = jsonDecode(
      File('assets/taigi/reminder_readings.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    for (final words in [...fixedTaigiPhrases, ...readings.values]) {
      for (final sentence in taigiSounds(words as String)) {
        expect(known.containsAll(sentence.split('')), isTrue, reason: words);
      }
    }
  });

  test('the sizes of the voice files are the ones the app checks', () {
    for (final MapEntry(key: name, value: bytes) in voiceFiles.entries) {
      expect(File('assets/taigi/$name').lengthSync(), bytes, reason: name);
    }
  });
}
