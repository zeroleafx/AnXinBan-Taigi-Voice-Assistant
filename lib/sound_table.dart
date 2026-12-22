/// Fuzzy matching by sound.
///
/// Breeze writes what it hears in whichever characters fit, so the name of
/// 阿明 may arrive as "阿銘", and 手電筒 as "手電桶". This file tells
/// whether two words sound alike, from a table of how each Han character is
/// read.
///
/// People speak Taiwanese to the app, with names and brands often said in
/// Mandarin, so two characters are alike when either language reads them
/// alike. Tones are left out: they change inside a Taiwanese phrase and
/// differ between the two languages, so a character written wrong need not
/// keep its tone.
library;

import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What it costs, in tenths, to take one character for another: nothing for
/// the same character, a little for the same sound (明 and 銘), more for
/// sounds that are easily mistaken (電 tiān and 店 tiàm, 新 xin and 星 xing).
/// Other characters are never taken for each other.
const _sameSound = 1;
const _closeSound = 4;

/// The most a whole word may cost: several characters with the same sound,
/// but only one whose sound is merely close.
const _mostCost = 5;

class SoundTable {
  /// Reads the lines of `assets/fuzzy/char_readings.txt`: T (Taiwanese) or M
  /// (Mandarin), a syllable without its tone, and every character read so.
  SoundTable.parse(String lines) : _sounds = {}, _adaptiveCost = null {
    final readings = <int, List<String>>{};
    final loose = <String, String>{};
    for (final line in lines.split('\n')) {
      final parts = line.trim().split(' ');
      if (parts.length != 3 || !const {'T', 'M'}.contains(parts[0])) continue;
      final [language, syllable, characters] = parts;
      final reading = '$language$syllable';
      loose[reading] = language == 'T'
          ? 'T${looseTaigi(syllable)}'
          : 'M${looseMandarin(syllable)}';
      for (final rune in characters.runes) {
        (readings[rune] ??= []).add(reading);
      }
    }
    // Most characters have one reading and share it with many others, so
    // characters that are read the same share one record.
    final shared = <String, ({List<String> same, List<String> close})>{};
    readings.forEach((rune, same) {
      _sounds[rune] = shared[same.join(' ')] ??= (
        same: same,
        close: {for (final reading in same) loose[reading]!}.toList(),
      );
    });
  }

  static Future<SoundTable?>? _shipped;

  /// The table that comes with the app. Null when it cannot be read; names
  /// are then matched by their characters only, as before.
  static Future<SoundTable?> load() => _shipped ??= _read();

  static Future<SoundTable?> _read() async {
    try {
      // Some twenty thousand characters: away from the thread that draws.
      return await compute(
        SoundTable.parse,
        await rootBundle.loadString('assets/fuzzy/char_readings.txt'),
      );
    } catch (_) {
      return null;
    }
  }

  /// Each character's readings, and the same readings with easily mistaken
  /// sounds folded together.
  final Map<int, ({List<String> same, List<String> close})> _sounds;
  final int? Function(String key)? _adaptiveCost;

  SoundTable._personalized(this._sounds, this._adaptiveCost);

  /// A per-request view of the bundled table. The shared table is never
  /// mutated, and only name matching can consult the learned costs.
  SoundTable withAdaptiveCosts(int? Function(String key) cost) =>
      SoundTable._personalized(_sounds, cost);

  /// A directed phonetic confusion observed in an explicitly edited name.
  /// One changed Han character, with the rest identical, avoids learning
  /// arbitrary aliases or a change of intended contact as an ASR error.
  String? correctionKey(String heard, String corrected) {
    final a = heard.runes.toList(), b = corrected.runes.toList();
    if (a.length != b.length ||
        a.length < 2 ||
        a.length > 12 ||
        [...a, ...b].any((rune) => rune < 0x4e00 || rune > 0x9fff)) {
      return null;
    }
    String? key;
    for (var i = 0; i < a.length; i++) {
      if (a[i] == b[i]) continue;
      if (key != null || _between(a[i], b[i]) != _closeSound) return null;
      key = _confusionKey(a[i], b[i]);
    }
    return key;
  }

  /// Generalize across characters with the same unambiguous pronunciation
  /// pair. Polyphonic/dual-language matches use the actual character pair
  /// instead of guessing which reading the elder used.
  String _confusionKey(int heard, int word) {
    final pairs = <String>{};
    String folded(String reading) => reading[0] == 'T'
        ? 'T${looseTaigi(reading.substring(1))}'
        : 'M${looseMandarin(reading.substring(1))}';
    for (final a in _sounds[heard]!.same) {
      for (final b in _sounds[word]!.same) {
        if (a != b && folded(a) == folded(b)) pairs.add('$a>$b');
      }
    }
    return pairs.length == 1 ? 'sound:${pairs.single}' : 'han:$heard>$word';
  }

  /// What it costs to take [heard] for [word], or null when they do not
  /// sound alike. 0 means they are written the same.
  ///
  /// They are compared character by character, so they must be equally
  /// long. An everyday word may differ in one character, or in up to half
  /// of them from four characters on: 手電桶 is 手電筒, 首店桶 is not. Set
  /// [name] for the name of a person, whose characters Breeze can only
  /// guess: 智銘 may be 志明.
  int? alike(String heard, String word, {bool name = false}) {
    final a = heard.runes.toList();
    final b = word.runes.toList();
    return a.length == b.length ? _alike(a, 0, b, name) : null;
  }

  /// The least [alike] cost between [part] and any stretch of [whole] that
  /// is as long, or null: "美齡" is within 陳美玲.
  int? within(
    String part,
    String whole, {
    bool name = false,
    bool heardIsPart = false,
  }) {
    final a = whole.runes.toList();
    final b = part.runes.toList();
    int? least;
    for (var start = 0; start + b.length <= a.length; start++) {
      final cost = _alike(a, start, b, name, reverse: heardIsPart);
      if (cost != null && (least == null || cost < least)) least = cost;
    }
    return least;
  }

  /// A conservative edit-distance fallback for contact names. Allow one
  /// inserted/omitted character and require at least two matching sound
  /// anchors. Other characters must be exact or homophones; near-sound
  /// substitutions combined with a missing character are too ambiguous.
  /// The original [alike] and [within] rules remain unchanged for commands.
  int? nameEditCost(String heard, String word) {
    final a = heard.runes.toList(), b = word.runes.toList();
    final shortest = min(a.length, b.length);
    if (shortest < 2 ||
        max(a.length, b.length) > 12 ||
        (a.length - b.length).abs() != 1 ||
        [...a, ...b].any((rune) => rune < 0x4e00 || rune > 0x9fff)) {
      return null;
    }
    const gap = 5;
    const blocked = 1000;
    // With a length difference of one, only one insertion/deletion is
    // permitted. Use a two-row DP to find the cheapest alignment.
    var previous = List.generate(
      b.length + 1,
      (j) => j <= 1 ? j * gap : blocked,
    );
    for (var i = 1; i <= a.length; i++) {
      final row = List.filled(b.length + 1, blocked);
      if (i == 1) row[0] = gap;
      for (var j = max(1, i - 1); j <= min(b.length, i + 1); j++) {
        final step = a[i - 1] == b[j - 1] ? 0 : _between(a[i - 1], b[j - 1]);
        // A diagonal step preserves the edit count. A gap is allowed
        // only when moving from equal-length prefixes to the offset
        // dictated by the final length difference.
        if (step != null && step <= _sameSound) {
          row[j] = previous[j - 1] + step;
        }
        if (a.length > b.length && i == j + 1) {
          row[j] = min(row[j], previous[j] + gap);
        }
        if (b.length > a.length && j == i + 1) {
          row[j] = min(row[j], row[j - 1] + gap);
        }
      }
      previous = row;
    }
    final cost = previous.last;
    return cost <= gap + 2 ? cost : null;
  }

  /// Compares [b] with as many characters of [a] from [start] on.
  int? _alike(
    List<int> a,
    int start,
    List<int> b,
    bool name, {
    bool reverse = false,
  }) {
    if (b.isEmpty) return null;
    final mayDiffer = name ? b.length : max(1, b.length ~/ 2);
    // One character alone is too little to go on for a sound that is only
    // close.
    final farthest = b.length == 1 ? _sameSound : _closeSound;
    var differ = 0;
    var cost = 0;
    for (var i = 0; i < b.length; i++) {
      if (a[start + i] == b[i]) continue;
      final heard = reverse ? b[i] : a[start + i];
      final word = reverse ? a[start + i] : b[i];
      var step = _between(heard, word);
      // Never turn a close pronunciation into a homophone or extend it
      // to single-character queries or unrelated sounds.
      if (name &&
          b.length >= 2 &&
          step == _closeSound &&
          _adaptiveCost != null) {
        final learned = _adaptiveCost(_confusionKey(heard, word));
        if (learned != null) step = learned.clamp(2, _closeSound);
      }
      if (step == null || step > farthest) return null;
      cost += step;
      if (++differ > mayDiffer || cost > _mostCost) return null;
    }
    return cost;
  }

  /// Null when the two characters share no sound, or either has none on
  /// record, such as a Latin letter.
  int? _between(int a, int b) {
    final one = _sounds[a];
    final other = _sounds[b];
    if (one == null || other == null) return null;
    if (one.same.any(other.same.contains)) return _sameSound;
    if (one.close.any(other.close.contains)) return _closeSound;
    return null;
  }
}

/// Folds together the Taiwanese sounds that are easily mistaken: with and
/// without a puff of air (p and ph), the voiced and nasal pairs (b and m, l
/// and n, g and ng), j said as l, nasal vowels, the glottal stop, and the
/// endings -m, -n, -ng and -p, -t, -k.
///
/// In the table N marks a nasal vowel (ⁿ) and O the open o (o͘).
@visibleForTesting
String looseTaigi(String syllable) {
  var initial = '';
  // "ng" and "m" are whole syllables too, also as "ngh" and "mh".
  if (!const {'ng', 'ngh', 'm', 'mh'}.contains(syllable)) {
    for (final candidate in _taigiInitials) {
      if (syllable.length > candidate.length &&
          syllable.startsWith(candidate)) {
        initial = candidate;
        break;
      }
    }
  }
  var rime = syllable
      .substring(initial.length)
      .replaceAll('N', '')
      .replaceAll('O', 'o');
  String cut(int letters) => rime.substring(0, rime.length - letters);
  if (rime.length > 1 && rime.endsWith('h')) rime = cut(1);
  if (rime != 'ng' && rime != 'm') {
    if (rime.endsWith('ng')) {
      rime = '${cut(2)}n';
    } else if (rime.endsWith('m')) {
      rime = '${cut(1)}n';
    } else if (rime.endsWith('p') || rime.endsWith('k')) {
      rime = '${cut(1)}t';
    }
  }
  return '${_looseTaigiInitials[initial] ?? initial}$rime';
}

/// Longest first, so "chh" is not read as "ch".
const _taigiInitials = [
  'chh', 'ch', 'kh', 'ph', 'th', 'ng', //
  'p', 'b', 'm', 't', 'n', 'l', 'k', 'g', 'h', 's', 'j',
];
const _looseTaigiInitials = {
  'ph': 'p', 'th': 't', 'kh': 'k', 'chh': 'ch', //
  'm': 'b', 'n': 'l', 'ng': 'g', 'j': 'l',
};

/// Folds together the Mandarin sounds that run together in Taiwan: zh and
/// z, ch and c, sh and s; n, r and l; -ng and -n after a, e and i; and ü
/// said as i (written v in the table, or u after j, q, x and y).
@visibleForTesting
String looseMandarin(String syllable) {
  var text = syllable;
  if (text.length > 2 && text[1] == 'h' && 'zcs'.contains(text[0])) {
    text = text[0] + text.substring(2);
  } else if (text.length > 1 && 'nr'.contains(text[0]) && text != 'ng') {
    text = 'l${text.substring(1)}';
  }
  text = text.replaceAll('v', 'i');
  if (text.length > 1 && text[1] == 'u') {
    final rest = text.substring(2);
    if ('jqx'.contains(text[0])) {
      text = '${text[0]}i$rest';
    } else if (text[0] == 'y') {
      // yu, yue, yuan, yun: yi, ye, yan, yin.
      text = rest.isEmpty || rest == 'n' ? 'yi$rest' : 'y$rest';
    }
  }
  if (text.endsWith('ang') || text.endsWith('eng') || text.endsWith('ing')) {
    text = text.substring(0, text.length - 1);
  }
  return text;
}
