/// Turns Pe̍h-ōe-jī (POJ) into what the Guā-hâng voice reads.
///
/// The voice knows Tâi-lô sounds: an initial ("tsh") and a final ("iah"),
/// each with the tone as written, whether the syllable is light (after "--")
/// and whether it starts a word. It learned the tone changes itself. Each
/// combination is one character here, listed in assets/taigi/gua_hang_tokens.txt;
/// tool/build_gua_hang.py makes that list and explains the numbers.
library;

/// Raised for a word that is not a Taiwanese syllable.
class NotTaigi implements Exception {
  const NotTaigi(this.syllable);
  final String syllable;

  @override
  String toString() => 'not a Taiwanese syllable: "$syllable"';
}

/// [words] as the voice's characters, one string for each sentence.
List<String> taigiSounds(String words) {
  final sentences = <String>[];
  var sounds = StringBuffer();
  int? pause;
  void end(int mark) {
    if (sounds.isEmpty) return;
    sentences.add('$sounds${_character(mark)}');
    sounds = StringBuffer();
    pause = null;
  }

  // A light syllable belongs to the word before it.
  final text = words.replaceAll(RegExp(r'\s+--'), '--');
  for (final match in RegExp(
    r'[,.?!;:，。？！；：、]|[^\s,.?!;:，。？！；：、]+',
  ).allMatches(text)) {
    final piece = match[0]!;
    switch (piece) {
      case '.' || '。':
        end(_fullStop);
      case '?' || '？':
        end(_question);
      case '!' || '！':
        end(_exclamation);
      case ',' || '，' || ';' || '；' || ':' || '：' || '、':
        if (sounds.isNotEmpty) pause = _comma;
      default:
        if (pause case final mark?) sounds.write(_character(mark));
        pause = null;
        _word(piece, sounds);
    }
  }
  end(_fullStop);
  return sentences;
}

void _word(String word, StringBuffer sounds) {
  var first = true;
  var light = false;
  for (final part in word.split('-')) {
    if (part.isEmpty) {
      // "--" splits into an empty part.
      light = true;
      continue;
    }
    final (initial, last, tone) = _syllable(part);
    void add(int sound) => sounds.write(
      _character(
        _firstSound +
            // Light syllables all have the one tone in the voice's training.
            (sound * 10 + (light ? 1 : tone)) * 4 +
            (light ? 2 : 0) +
            (first ? 1 : 0),
      ),
    );
    if (initial >= 0) add(initial);
    add(_initials.length + last);
    first = false;
  }
}

/// The initial (-1 for none), the final and the tone of a POJ syllable.
(int, int, int) _syllable(String written) {
  var tone = 0;
  final letters = StringBuffer();
  for (final rune in written.toLowerCase().runes) {
    final letter = String.fromCharCode(rune);
    for (final c in (_marked[letter] ?? letter).split('')) {
      final mark = _marks[c];
      if (mark == null) {
        letters.write(c);
      } else if (tone == 0) {
        tone = mark;
      } else {
        throw NotTaigi(written);
      }
    }
  }
  var base = letters
      .toString()
      .replaceAll('o\u0358', 'oo')
      // The nasal mark goes before a final h in Tâi-lô: ahⁿ is annh.
      .replaceAll('hⁿ', 'nnh')
      .replaceAll('ⁿ', 'nn')
      .replaceAll('ch', 'ts')
      .replaceAll('oa', 'ua')
      .replaceAll('oe', 'ue');
  if (base.endsWith('eng')) base = '${base.substring(0, base.length - 3)}ing';
  if (base.endsWith('ek')) base = '${base.substring(0, base.length - 2)}ik';

  // The longest initial that leaves a final: "ng" alone is a final.
  for (var length = 3; length >= 0; length--) {
    if (length >= base.length) continue;
    final initial = length == 0
        ? -1
        : _initials.indexOf(base.substring(0, length));
    if (length > 0 && initial < 0) continue;
    final last = _finals.indexOf(base.substring(length));
    if (last < 0) continue;
    if (tone == 0) tone = RegExp(r'[ptkh]$').hasMatch(base) ? 4 : 1;
    return (initial, last, tone);
  }
  throw NotTaigi(written);
}

const _comma = 2, _fullStop = 3, _question = 4, _exclamation = 5;
const _firstSound = 6;

String _character(int id) => String.fromCharCode(0x4E00 + id);

const _marks = {
  '\u0301': 2, '\u0300': 3, '\u0302': 5, '\u030C': 6, //
  '\u0304': 7, '\u030D': 8, '\u030B': 9, '\u0306': 9,
};

/// Letters with their tone mark built in.
const _marked = {
  'á': 'a\u0301',
  'à': 'a\u0300',
  'â': 'a\u0302',
  'ǎ': 'a\u030C',
  'ā': 'a\u0304',
  'ă': 'a\u0306', //
  'é': 'e\u0301',
  'è': 'e\u0300',
  'ê': 'e\u0302',
  'ě': 'e\u030C',
  'ē': 'e\u0304',
  'ĕ': 'e\u0306', //
  'í': 'i\u0301',
  'ì': 'i\u0300',
  'î': 'i\u0302',
  'ǐ': 'i\u030C',
  'ī': 'i\u0304',
  'ĭ': 'i\u0306', //
  'ó': 'o\u0301',
  'ò': 'o\u0300',
  'ô': 'o\u0302',
  'ǒ': 'o\u030C',
  'ō': 'o\u0304',
  'ŏ': 'o\u0306',
  'ő': 'o\u030B', //
  'ú': 'u\u0301',
  'ù': 'u\u0300',
  'û': 'u\u0302',
  'ǔ': 'u\u030C',
  'ū': 'u\u0304',
  'ŭ': 'u\u0306',
  'ű': 'u\u030B', //
  'ḿ': 'm\u0301', //
  'ń': 'n\u0301', 'ǹ': 'n\u0300', 'ň': 'n\u030C', //
};

final _initials = ('b g h j k kh l m n ng p ph s t th ts tsh ').trim().split(
  ' ',
);

final _finals =
    ('a ah ai aih ainn ainnh ak am amh an ang angh anh ann annh ap at au '
            'auh aunn aunnh e ee eeh eek eep eet eh ek enn ennh ep er ere ereh '
            'erh et i ia iah iak iam iamh ian iang iangh ianh iann iannh iap '
            'iat iau iauh iaunn iaunnh ih ik im imh in ing ingh inh inn innh io '
            'ioh iok iong iongh ionn ionnh iop iot ip ir irh irinn irinnh irk '
            'irn irnh irp irt it iu iuh iunn iunnh m mh ng ngh o oh ok om omh '
            'ong ongh onn onnh oo ooh oonn oonnh op or orh ot u ua uah uai uaih '
            'uainn uainnh uak uan uang uangh uanh uann uannh uap uat ue uee '
            'ueeh ueh uek uenn uennh uep uet uh ui uih uinn uinnh uk un unh unn '
            'unnh up ut ')
        .trim()
        .split(' ');
