import 'dart:math';

import 'sound_table.dart';
import 'voice_command.dart';

class ContactEntry {
  const ContactEntry({
    required this.name,
    required this.numbers,
    this.nickname,
    this.aliases = const [],
  });

  final String name;
  final String? nickname;
  final List<String> aliases;
  final List<String> numbers;

  String get number => numbers.first;
}

/// A phone number as it is dialed within Taiwan, so that one number written
/// two ways compares equal: "+886 912-345-678" is "0912345678".
String asDialed(String number) {
  final digits = number.replaceAll(_notDigit, '');
  // Too long to be a number within Taiwan, so 886 is the country.
  if (digits.length < 11 || !digits.startsWith('886')) return digits;
  final local = digits.substring(3);
  return local.startsWith('0') ? local : '0$local';
}

final _notDigit = RegExp('[^0-9]');

/// Contacts that best match a spoken name, best first.
///
/// More than one result means the names tie and the person should pick.
///
/// With [sounds], a name also fits when it only sounds like what was said,
/// because Breeze may write it in other characters: "阿銘" finds 阿明. Such
/// a contact is a guess. Ask before acting on it; [matchContacts] without
/// [sounds] tells whether the name fits as written.
List<ContactEntry> matchContacts(
  String spoken,
  Iterable<ContactEntry> contacts, {
  int limit = 5,
  SoundTable? sounds,
  bool includePhoneticAlternatives = false,
  bool checkTitles = false,
  bool allowNameEdits = false,
  Map<ContactEntry, int>? scores,
}) {
  final query = normalizeTranscript(spoken);
  if (query.isEmpty) return const [];
  final titled = checkTitles && _surnameTitle.hasMatch(query);
  final asked = {
    query: 0,
    for (final word in _sameAs[query] ?? const []) word: _otherWord,
  };
  // A family word heard a little wrong still stands for the others: "阿木"
  // is 阿母, who may be saved as 媽媽. It counts as a name does that only
  // sounds like what was said, so a contact who is called 阿木 comes first.
  final guessed = <String, int>{};
  if (sounds != null) {
    for (final MapEntry(key: word, value: others) in _sameAs.entries) {
      final cost = sounds.alike(query, word);
      if (cost == null) continue;
      final bySound = _bySound + _apart(cost, word);
      for (final other in [word, ...others]) {
        if (asked.containsKey(other)) continue;
        guessed.putIfAbsent(
          other,
          () => other == word ? bySound : bySound + _otherWord,
        );
      }
    }
  }
  // Each contact's best score, and its best score as written.
  final scored = <(int, int, ContactEntry)>[];
  for (final contact in contacts) {
    if (contact.numbers.isEmpty) continue;
    var best = 0;
    var written = 0;
    for (final label in [contact.name, ?contact.nickname, ...contact.aliases]) {
      final name = normalizeTranscript(label);
      if (name.isEmpty) continue;
      for (final MapEntry(key: word, value: penalty) in asked.entries) {
        var score = _score(word, name);
        if (score > 0) written = max(written, score - penalty);
        if (score == 0 && sounds != null) {
          score = _soundScore(word, name, sounds);
        }
        if (score > 0) best = max(best, score - penalty);
      }
      if (sounds == null) continue;
      for (final MapEntry(key: word, value: penalty) in guessed.entries) {
        var score = _score(word, name);
        if (score == 0) score = _soundScore(word, name, sounds);
        if (score > 0) best = max(best, score - penalty);
      }
    }
    if (titled) {
      final surname = normalizeTranscript(contact.name).startsWith(query[0]);
      final labels = [
        contact.name,
        ?contact.nickname,
        ...contact.aliases,
      ].map(normalizeTranscript);
      if (!labels.any((label) => label.contains(query))) {
        if (!surname) continue;
        best = written = 6000;
      }
    }
    if (best > 0) scored.add((best, written, contact));
  }
  // Only recover insertion/deletion errors after every ordinary match
  // has failed. Weak guesses must never displace existing candidates.
  final recovering =
      scored.isEmpty && allowNameEdits && sounds != null && !titled;
  if (recovering) {
    final table = sounds;
    for (final contact in contacts) {
      if (contact.numbers.isEmpty) continue;
      int? best;
      for (final label in [
        contact.name,
        ?contact.nickname,
        ...contact.aliases,
      ]) {
        final cost = table.nameEditCost(query, normalizeTranscript(label));
        if (cost != null && (best == null || cost < best)) best = cost;
      }
      if (best != null) {
        scored.add((_nameEditTop - (best - 5) * 100, 0, contact));
      }
    }
  }
  if (scored.isEmpty) return const [];
  final top = scored.map((entry) => entry.$1).reduce(max);
  final topWritten = scored.map((entry) => entry.$2).reduce(max);
  // Voice commands can offer the strongest sound-only alternatives even
  // when Breeze's transcript exactly matches another contact.
  final topPhonetic = includePhoneticAlternatives
      ? scored.fold(0, (top, entry) => entry.$2 == 0 ? max(top, entry.$1) : top)
      : 0;
  final winners = [
    for (final entry in scored)
      // Names that fit as written tie or do not. Names that fit by sound
      // also tie when their sounds are nearly as close, and they never push
      // out the names that fit best as written.
      if (recovering ||
          top - entry.$1 < _nearly ||
          entry.$2 > 0 && entry.$2 == topWritten ||
          topPhonetic > 0 && entry.$2 == 0 && topPhonetic - entry.$1 < _nearly)
        entry,
  ];
  winners.sort((a, b) {
    final better = b.$1.compareTo(a.$1);
    return better != 0 ? better : a.$3.name.length.compareTo(b.$3.name.length);
  });
  final kept = winners.take(limit).toList();
  // However many sound closer, the last place is for the name that fits
  // best as written.
  bool fitsBest((int, int, ContactEntry) entry) =>
      entry.$2 > 0 && entry.$2 == topWritten;
  if (kept.isNotEmpty && !kept.any(fitsBest)) {
    final written = winners.where(fitsBest).firstOrNull;
    if (written != null) kept.last = written;
  }
  for (final (score, _, contact) in kept) {
    scores?[contact] = score;
  }
  return [for (final (_, _, contact) in kept) contact];
}

/// Taken off the score of another word for the person who was named.
const _otherWord = 1000;

/// Taken off the score of a family word that only sounds like what was
/// said, which leaves it what [_soundScore] gives a name that does.
const _bySound = 2000;

/// What comes off for how far the sounds of [word] are from what was said.
int _apart(int cost, String word) => cost * 100 ~/ word.length;

/// Scores this close together are a tie.
const _nearly = 100;

const _nameEditTop = 6500;

/// Reserved score range for weak insertion/deletion recovery candidates.
bool isNameEditScore(int? score) =>
    score != null && score >= 6300 && score <= _nameEditTop;

int _score(String query, String name) {
  if (name == query) return 10000;
  if (name.contains(query) || (name.length >= 2 && query.contains(name))) {
    return 8000;
  }
  final core = _core(query);
  if (core != query && (name.contains(core) || _core(name) == core)) {
    return 6000;
  }
  return 0;
}

/// The same three kinds of fit as [_score], by sound. Each scores under its
/// written kind, and the whole name by sound ("美齡" for 美玲) nearly as
/// much as part of a name as written (陳美齡). Up to 250 comes off for how
/// far the sounds are apart.
int _soundScore(String query, String name, SoundTable sounds) {
  final whole = sounds.alike(query, name, name: true);
  if (whole != null) return 8000 - _apart(whole, query);
  // "美齡" for 陳美玲, or "美齡阿姨" for 美玲.
  final (part, of) = query.length < name.length ? (query, name) : (name, query);
  if (part.length >= 2) {
    final cost = sounds.within(
      part,
      of,
      name: true,
      heardIsPart: query.length < name.length,
    );
    if (cost != null) return 7000 - _apart(cost, part);
  }
  // "銘哥" for 阿明.
  final core = _core(query);
  if (core == query) return 0;
  final cost =
      sounds.within(core, name, name: true, heardIsPart: true) ??
      sounds.alike(core, _core(name), name: true);
  return cost == null ? 0 : 5000 - _apart(cost, core);
}

/// "阿明" and "明哥" both come down to "明".
String _core(String name) {
  var core = name;
  for (final prefix in const ['阿', '小', '老']) {
    if (core.length > prefix.length && core.startsWith(prefix)) {
      core = core.substring(prefix.length);
      break;
    }
  }
  for (final suffix in _titles) {
    if (core.length > suffix.length && core.endsWith(suffix)) {
      return core.substring(0, core.length - suffix.length);
    }
  }
  return core;
}

const _titles = [
  '先生', '小姐', '太太', '女士', '老師', '醫生', '哥哥', '姊姊', '姐姐', //
  '阿姨', '伯伯', '叔叔', '哥', '姊', '姐', '仔', '伯', '叔', '姨', '嬸',
];

/// A surname plus a title can suggest a person, but a surname alone
/// cannot establish identity. Exact labels and saved aliases take priority.
final _surnameTitle = RegExp(r'^[一-鿿](先生|小姐|女士|太太|老師|醫生|醫師)$');
bool needsTitleCheck(String query, List<ContactEntry> candidates) {
  if (candidates.isEmpty || !_surnameTitle.hasMatch(query)) {
    return false;
  }
  return !candidates.any(
    (c) => [
      c.name,
      ?c.nickname,
      ...c.aliases,
    ].any((label) => normalizeTranscript(label).contains(query)),
  );
}

/// Family words Breeze may write differently from how they are saved.
const _sameAs = {
  '阿母': ['媽媽', '老媽', '母親', '媽'],
  '媽媽': ['阿母', '老媽', '母親', '媽'],
  '阿爸': ['爸爸', '老爸', '父親', '爸'],
  '爸爸': ['阿爸', '老爸', '父親', '爸'],
  '後生': ['兒子'],
  '兒子': ['後生'],
  '查某囝': ['女兒'],
  '女兒': ['查某囝'],
  '阿公': ['爺爺', '外公'],
  '阿嬤': ['奶奶', '外婆'],
  '牽手': ['老婆', '太太', '老公', '先生'],
};
