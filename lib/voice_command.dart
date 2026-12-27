/// Turns a Breeze transcript into a phone command.
///
/// Breeze-ASR-26 writes Taiwanese speech as Mandarin text (sometimes with
/// Taiwanese Han characters such as 予、欲、敲), so the patterns below accept
/// both, plus a few Simplified forms.
library;

import 'sound_table.dart';

enum PhoneApp { line, youtube, facebook, maps, messages }

extension PhoneAppLabel on PhoneApp {
  String get label => switch (this) {
    PhoneApp.line => 'LINE',
    PhoneApp.youtube => 'YouTube',
    PhoneApp.facebook => 'Facebook',
    PhoneApp.maps => '地圖',
    PhoneApp.messages => '簡訊',
  };
}

sealed class VoiceCommand {
  const VoiceCommand();
}

final class OpenAppCommand extends VoiceCommand {
  const OpenAppCommand(this.app);
  final PhoneApp app;
}

/// Open an app that is not one of [PhoneApp], by the name that was said.
final class OpenNamedAppCommand extends VoiceCommand {
  const OpenNamedAppCommand(this.name, {required this.certain});
  final String name;

  /// False for a bare "開…", which may not be about an app ("開冷氣").
  final bool certain;
}

/// Call someone from the contacts. [name] is empty when no one was named.
final class CallContactCommand extends VoiceCommand {
  const CallContactCommand(this.name);
  final String name;
}

final class DialNumberCommand extends VoiceCommand {
  const DialNumberCommand(this.number);
  final String number;
}

final class FlashlightCommand extends VoiceCommand {
  const FlashlightCommand({this.on});

  /// Null when the words say neither on nor off: the light is switched over.
  final bool? on;
}

final class NavigateCommand extends VoiceCommand {
  const NavigateCommand(this.place);
  final String place;
}

final class WhereAmICommand extends VoiceCommand {
  const WhereAmICommand();
}

/// Send the current location. With no [name] it goes to the emergency
/// contact, or to someone picked in LINE.
final class ShareLocationCommand extends VoiceCommand {
  const ShareLocationCommand({this.name = '', this.viaLine = false});
  final String name;
  final bool viaLine;
}

final class StopLocationSharingCommand extends VoiceCommand {
  const StopLocationSharingCommand();
}

/// Write a text message for the person to send. [body] keeps the wording as
/// it was said.
final class SendMessageCommand extends VoiceCommand {
  const SendMessageCommand({
    this.name = '',
    this.body = '',
    this.viaLine = false,
  });
  final String name;
  final String body;
  final bool viaLine;
}

/// A call for help.
final class EmergencyCommand extends VoiceCommand {
  const EmergencyCommand();
}

/// Choose who is called in an emergency. An empty [name] shows the current
/// choice and offers the contact list.
final class SetEmergencyContactCommand extends VoiceCommand {
  const SetEmergencyContactCommand(this.name);
  final String name;
}

final class ClearEmergencyContactCommand extends VoiceCommand {
  const ClearEmergencyContactCommand();
}

final class VideoSearchCommand extends VoiceCommand {
  const VideoSearchCommand(this.query);
  final String query;
}

final class WeatherCommand extends VoiceCommand {
  const WeatherCommand();
}

final class TimeCommand extends VoiceCommand {
  const TimeCommand();
}

final class DateCommand extends VoiceCommand {
  const DateCommand({this.lunar = false});

  /// The lunar calendar date was asked for.
  final bool lunar;
}

/// "我頭暈", "我胸口痛": offers help and calls no one by itself.
final class UnwellCommand extends VoiceCommand {
  const UnwellCommand({this.urgent = false});

  /// 119 is offered first. This is not a diagnosis.
  final bool urgent;
}

/// "我迷路了", "找不到路回家".
final class LostCommand extends VoiceCommand {
  const LostCommand();
}

enum AccessCommand implements VoiceCommand {
  volumeUp,
  volumeDown,
  brightnessUp,
  brightnessDown,
  brightnessReset,
  textUp,
  textDown,
  textReset,
  magnifier,
}

const homeLabels = {
  '家',
  '我家',
  '家裡',
  '家裏',
  '住家',
  '自宅',
  '住處',
  '厝',
  '阮兜',
  '我兜',
  '厝裡',
};

final class SetHomeCommand extends VoiceCommand {
  const SetHomeCommand();
}

/// Only when it is all that is said, so "傳簡訊給阿明說我頭暈" stays a message
/// and "我昨天頭暈" and "我沒有不舒服" stay what they are.
VoiceCommand? _parseTrouble(String text) {
  if (_unwell.hasMatch(text)) {
    return UnwellCommand(urgent: _urgentSigns.hasMatch(text));
  }
  return _lost.hasMatch(text) ? const LostCommand() : null;
}

const _very = r'(?:真的|真正|真|很|好|非常|有點|有一點|有夠|一直|足|誠|咧|在)*';
const _ache = r'(?:不舒服|無爽快|艱苦|悶|緊|痛|疼)';
const _urgentSign =
    '(?:(?:胸口|胸部|胸坎|胸|心臟|心肝頭)$_very$_ache'
    '|喘不過氣|喘不過來|喘袂過氣|喘袂過來|無法呼吸|不能呼吸|沒辦法呼吸|袂喘氣'
    '|呼吸$_very(?:困難|不過來)|吸不到氣|中風|昏倒|暈倒|昏過去'
    '|嘴巴?歪|(?:半邊|一邊|手腳|手|腳)(?:突然)?(?:沒力|無力|不能動|麻掉)'
    '|(?:流|吐)(?:很多|足濟)?血)';
final _urgentSigns = RegExp(_urgentSign);
const _mildSign =
    '(?:(?:人|身體|身軀|全身)?$_very(?:不舒服|無爽快|艱苦)'
    '|頭$_very(?:暈|眩|痛|疼)|頭殼$_very(?:暈|眩|痛|疼)'
    '|(?:肚子|腹肚|胃)$_very(?:痛|疼|不舒服)'
    '|想欲?吐|想要吐|欲吐|發燒|沒力氣|全身無力)';
const _kin = '(?:我的?|阮)?(?:先生|太太|老公|老婆|翁|某|爸爸|媽媽|阿爸|阿母|阿公|阿嬤|爺爺|奶奶)';
const _justNow = r'(?:現在|這馬|突然|忽然|雄雄|覺得|感覺|好像|人)*';
const _whatNow = r'(?:了|怎麼辦|按怎辦|欲按怎|救救我)*';
final _unwell = RegExp(
  '^(?:$_kin|我|阮)?的?$_justNow$_very'
  '(?:$_urgentSign|$_mildSign)'
  '(?:(?:而且|又|還|也|和|跟|我)?$_justNow$_very(?:$_urgentSign|$_mildSign))*'
  '$_whatNow\$',
);

const _notKnow = r'(?:不知道|不曉得|不會|毋知影|毋知|袂曉)';
const _homeward = r'(?:回家|回去|轉厝|轉去)';
final _lost = RegExp(
  '^(?:$_kin|我|阮)?$_justNow(?:'
  '迷路|走丟|走失|拍毋見路'
  '|(?:找不到|找無|揣無|不認得|袂認得)(?:$_homeward的)?路(?:可以)?$_homeward?'
  '|(?:找不到|找無|揣無)(?:我家|家|厝)'
  '|$_notKnow(?:路|(?:要|欲)?(?:怎麼|按怎|怎樣)?$_homeward)'
  '|$_notKnow(?:我|阮)?(?:現在|這馬)?(?:人)?(?:在|佇)(?:哪裡|哪|佗位)'
  ')$_whatNow(?:(?:請|幫我)*(?:帶我|𤆬我)$_homeward)?\$',
);

const _cannot = r'(?:不太|不|袂|未|無法度|沒辦法|沒法)';
const _saidBy = r'(?:我|阮)?(?:都|攏|還是|猶原)?';

/// "聽不到聲音", "手機沒聲音". "電話聽不到聲音" is left out: this turns up the
/// media volume, not a call's.
final _cannotHear = RegExp(
  '^(?:'
  '$_saidBy(?:手機|聲音)?$_saidBy聽(?:$_cannot(?:到|著|見|清楚|清)|沒有|沒|無)'
  '(?:手機的?|你的?)?(?:聲音|聲|說話|講話)?'
  '|(?:手機|這支手機)?(?:怎麼|哪會)?(?:都|攏)?(?:沒有|沒|無)(?:聲音|聲)'
  '|(?:聲音|聲)傷(?:細|小)|傷細聲'
  r')(?:(?:再|較|調)?大聲)?$',
);

/// "字看不清楚". The writing has to be named: "看不清楚" may be about a dark
/// screen, and "我看不到了" about the eyes.
final _cannotReadText = RegExp(
  '^(?:'
  '$_saidBy(?:手機的?|螢幕上?的?|上面的?|這個|這)?(?:字體|字型|字)$_saidBy'
  '看(?:$_cannot(?:到|著|見|清楚|清)|無)'
  '|$_saidBy看(?:$_cannot(?:到|著|見|清楚|清)|無)'
  '(?:手機的?|螢幕上?的?|上面的?|這個|這些|這)?(?:字體|字型|字)'
  '|(?:字體|字型|字)傷(?:細|小)'
  r')(?:(?:再|較|調|放|變)?大)?$',
);

VoiceCommand? _accessCommand(String request) {
  // Strip conversational wording only for these whole-utterance commands.
  final text = request
      .replaceFirst(RegExp(r'^(可不可以|可以|能不能|能否|能)(幫我)?'), '')
      .replaceFirst(RegExp(r'了$'), '');
  if (RegExp(r'^(設定|修改|更改|重新設定)(住家地址|家裡地址|我家地址|家的地址|住址)$').hasMatch(text)) {
    return const SetHomeCommand();
  }
  if (RegExp(r'^(我想要|我要|我想|我欲|欲|想要|帶我|載我|送我|導航到?|帶我導航)?(回家|回我家|轉厝|返厝)(導航)?$')
      .hasMatch(text)) {
    return const NavigateCommand('家');
  }
  if (RegExp(r'^(導航到?|帶我去|送我到)(我家|家|住家|厝|阮兜)$').hasMatch(text)) {
    return const NavigateCommand('家');
  }
  if (RegExp(r'^(開啟|開|打開|啟動|使用|我要用)?(語音)?放大鏡$').hasMatch(text)) {
    return AccessCommand.magnifier;
  }
  final value = text
      .replaceFirst(RegExp(r'^(把|將|共|調整|幫我把)'), '')
      .replaceFirst(RegExp(r'(一點點|一點|一寡|一屑仔|一些|一級|點)$'), '');
  if (RegExp(r'^(恢復|重設)(螢幕)?亮度$|^(螢幕)?亮度恢復(預設)?$').hasMatch(value)) {
    return AccessCommand.brightnessReset;
  }
  if (RegExp(r'^(恢復|重設)(字體|字型)(大小)?$|^字體恢復(預設)?$').hasMatch(value)) {
    return AccessCommand.textReset;
  }
  if (_cannotHear.hasMatch(value)) return AccessCommand.volumeUp;
  if (_cannotReadText.hasMatch(value)) return AccessCommand.textUp;
  if (RegExp(r'^((音量|聲音)(再|調|開)?(大|高|大聲|提高|放大|太小)|(再|較|調)?大聲|太小聲|調高音量)$')
      .hasMatch(value)) {
    return AccessCommand.volumeUp;
  }
  if (RegExp(r'^((音量|聲音)(再|調|關)?(小|低|小聲|降低|太大)|(再|較|調)?小聲|太大聲|調低音量)$')
      .hasMatch(value)) {
    return AccessCommand.volumeDown;
  }
  if (RegExp(r'^((螢幕|屏幕|畫面)?(亮度)?(再|調|較)?(亮|太暗)|(螢幕)?亮度調高|調高亮度)$')
      .hasMatch(value)) {
    return AccessCommand.brightnessUp;
  }
  if (RegExp(r'^((螢幕|屏幕|畫面)?(亮度)?(再|調|較)?(暗|太亮)|(螢幕)?亮度調低|調低亮度)$')
      .hasMatch(value)) {
    return AccessCommand.brightnessDown;
  }
  if (RegExp(r'^(字(體|型)?(再|調|放|較|變)?(大|太小)|放大字(體|型)?|大字)$').hasMatch(value)) {
    return AccessCommand.textUp;
  }
  if (RegExp(r'^(字(體|型)?(再|調|縮|較|變)?(小|太大)|縮小字(體|型)?)$').hasMatch(value)) {
    return AccessCommand.textDown;
  }
  return null;
}

final class UnknownCommand extends VoiceCommand {
  const UnknownCommand();
}

/// [torchOn] says whether this app has the flashlight on, so that a short
/// "關掉" or "關燈" right after switching it on still reaches the light.
VoiceCommand parseVoiceCommand(String transcript, {bool torchOn = false}) {
  final spoken = _Spoken(transcript);
  final text = spoken.text;
  if (text.isEmpty) return const UnknownCommand();

  // Help comes first, so nothing below can swallow it.
  final contact = _parseEmergencyContact(text);
  if (contact != null) return contact;
  if (_emergencyWords.hasMatch(text)) return const EmergencyCommand();
  final bare = _bare(text);
  final trouble = _parseTrouble(bare);
  if (trouble != null) return trouble;
  final access = _accessCommand(bare);
  if (access != null) return access;
  final place = _parsePlace(text);
  if (place == null) {
    // "帶我去消防隊" is a trip; "叫救護車" is a call.
    for (final MapEntry(key: words, value: number)
        in _emergencyNumbers.entries) {
      if (words.hasMatch(text)) return DialNumberCommand(number);
    }
    if (_callPolice.hasMatch(_bare(text))) {
      return const DialNumberCommand('110');
    }
  }

  if (_torchWords.any(text.contains)) {
    return FlashlightCommand(on: _switchTo(text));
  }

  if (_stopLocationSharing.hasMatch(bare)) {
    return const StopLocationSharingCommand();
  }
  if (_startLocationSharing.hasMatch(bare)) {
    return const ShareLocationCommand();
  }
  final share = _parseShareLocation(text);
  if (share != null) return share;
  if (_whereAmI.any((pattern) => pattern.hasMatch(bare))) {
    return const WhereAmICommand();
  }
  final message = _parseMessage(spoken);
  if (message != null) return message;

  // Apps first, so "用 LINE 打給阿明" opens LINE instead of the phone dialer.
  final app = _findApp(text, _apps.keys.where((a) => a != PhoneApp.maps));
  if (app != null) return OpenAppCommand(app);

  final call = _parseCall(text);
  if (call != null) return call;

  if (place != null) {
    return place.isEmpty
        ? const OpenAppCommand(PhoneApp.maps)
        : NavigateCommand(place);
  }
  if (_findApp(text, const [PhoneApp.maps]) != null) {
    return const OpenAppCommand(PhoneApp.maps);
  }
  if (_lunarWords.hasMatch(text)) return const DateCommand(lunar: true);
  if (_timeWords.hasMatch(text)) return const TimeCommand();
  if (_dateWords.hasMatch(text)) return const DateCommand();
  if (_weatherWords.hasMatch(text)) return const WeatherCommand();

  final video = _video.firstMatch(text);
  if (video != null) {
    final query = _trim(video.group(1)!, leading: _videoLead);
    if (query.isNotEmpty) return VideoSearchCommand(query);
  }

  // A known app followed by additional statement context is not the name
  // of a different app. Let semantic retrieval handle the unresolved text.
  if (_knownAppMentionAtStart(text)) return const UnknownCommand();
  for (final (pattern, certain) in _openNamed) {
    final name = pattern.firstMatch(bare)?.group(1);
    if (name != null) return OpenNamedAppCommand(name, certain: certain);
  }
  if (torchOn && _switchOffWords.any(text.contains)) {
    return const FlashlightCommand(on: false);
  }
  return const UnknownCommand();
}

/// What a transcript that [parseVoiceCommand] cannot place most likely
/// meant, or null. A word that sounds like one the assistant listens for is
/// read as that word: "開手店筒" is 開手電筒, "我跌到了" is 我跌倒了, and
/// "開來" is 開賴.
///
/// The result is a guess. Ask before calling anyone or changing a setting
/// on it.
VoiceCommand? guessVoiceCommand(
  String transcript,
  SoundTable sounds, {
  bool torchOn = false,
}) {
  bool unplaced(VoiceCommand command) =>
      command is UnknownCommand || command is OpenNamedAppCommand;

  final spoken = _Spoken(transcript);
  final heard = spoken.text;
  final asWritten = parseVoiceCommand(heard, torchOn: torchOn);
  // The broad video verb 放 can also start 放大鏡 or 放大字體.
  if (asWritten is VideoSearchCommand && !heard.contains('播')) {
    final short = _guessShortRequest(heard, sounds);
    return short is AccessCommand ? short : null;
  }
  if (!unplaced(asWritten)) return null;
  final short = _guessShortRequest(heard, sounds);
  if (short != null) return short;
  // An app's own name, however short.
  if (asWritten case OpenNamedAppCommand(:final name)) {
    for (final MapEntry(key: app, value: names) in _apps.entries) {
      if (names.any((known) => sounds.alike(name, known) != null)) {
        return OpenAppCommand(app);
      }
    }
  }

  final said = heard.runes.toList();
  final fixes = <_Fix>[];
  final written = <({int start, int end})>[];
  for (final known in _soundWords) {
    final word = known.runes.toList();
    for (var start = 0; start + word.length <= said.length; start++) {
      final end = start + word.length;
      final stretch = String.fromCharCodes(said, start, end);
      if (stretch == known) {
        written.add((start: start, end: end));
        continue;
      }
      // A word does not run across a pause: "住得久，我看" has no 救我.
      if (spoken.pauses.any((pause) => start < pause && pause < end)) continue;
      final cost = sounds.alike(stretch, known);
      if (cost != null) {
        fixes.add((start: start, end: end, word: word, cost: cost));
      }
    }
  }
  // Nor is a word that is there as written pulled apart to make another:
  // "我看見訊息了" has 訊息, so its 見訊 is not 簡訊. A fix may take such a
  // word whole, as 大電話 takes 電話.
  fixes.removeWhere(
    (fix) => written.any(
      (word) =>
          fix.start < word.end &&
          word.start < fix.end &&
          (word.start < fix.start || fix.end < word.end),
    ),
  );
  // The surest fixes first, and of those the longest words.
  fixes.sort((a, b) {
    final surer = a.cost.compareTo(b.cost);
    return surer != 0 ? surer : b.word.length.compareTo(a.word.length);
  });

  // Of [some], each fix that fits beside the surer ones.
  List<_Fix> beside(Iterable<_Fix> some) {
    final kept = <_Fix>[];
    for (final fix in some) {
      final taken = kept.any(
        (other) => fix.start < other.end && other.start < fix.end,
      );
      if (!taken) kept.add(fix);
    }
    return kept;
  }

  VoiceCommand read(List<_Fix> attempt) {
    final mended = [...said];
    for (final fix in attempt) {
      mended.setRange(fix.start, fix.end, fix.word);
    }
    final command = parseVoiceCommand(
      String.fromCharCodes(mended),
      torchOn: torchOn,
    );
    // The message itself stays as it was said, capitals and commas too.
    return command is SendMessageCommand
        ? SendMessageCommand(
            name: command.name,
            body: spoken.tail(command.body.length),
            viaLine: command.viaLine,
          )
        : command;
  }

  // A message's words are the person's own, whatever they sound like:
  // "傳檢訊給阿明說就我一個人在家" is no call for help. So first only what
  // comes before 說 is put right.
  for (var at = 0; at < said.length; at++) {
    if (!_says.contains(said[at])) continue;
    final lead = beside(fixes.where((fix) => fix.end <= at));
    if (lead.isEmpty) continue;
    final command = read(lead);
    if (command is SendMessageCommand) return command;
  }
  // Then every fix that fits beside the surer ones, then each one alone.
  final together = beside(fixes);
  for (final attempt in [
    if (together.length > 1) together,
    for (final fix in fixes) [fix],
  ]) {
    final command = read(attempt);
    if ((command is ShareLocationCommand ||
            command is StopLocationSharingCommand) &&
        heard.contains('訂位')) {
      continue;
    }
    if (!unplaced(command)) return command;
  }
  return null;
}

// Only match complete requests here. Never rewrite a name, address, or SMS
// to fit a short command. Keep the direction of adjustments unambiguous.
const _shortRequests = [
  '大聲一點',
  '小聲一點',
  '大聲一寡',
  '小聲一寡',
  '音量調大',
  '音量調小',
  '聲音太小',
  '聽不到聲音',
  '聽不清楚',
  '聲音太大',
  '太大聲',
  '太小聲',
  '螢幕太暗',
  '螢幕太亮',
  '亮一點',
  '暗一點',
  '調高亮度',
  '調低亮度',
  '恢復亮度',
  '字太小',
  '字看不清楚',
  '字太大',
  '字大一點',
  '字小一點',
  '放大字體',
  '縮小字體',
  '恢復字體',
  '放大鏡',
  '打開放大鏡',
  '開啟放大鏡',
  '帶我回家',
  '我要回家',
  '回家導航',
  '帶我轉厝',
  '現在幾點',
  '今天幾號',
  '今天星期幾',
  '今天天氣',
  '我在哪裡',
  '這裡是哪裡',
];

VoiceCommand? _guessShortRequest(String heard, SoundTable sounds) {
  final text = _bare(heard).replaceFirst(RegExp(r'了$'), '');
  if (text.length < 3 ||
      text.length > 8 ||
      RegExp(r'不要|不用|不想|別|毋|莫|免|取消|停止').hasMatch(text)) {
    return null;
  }
  // Allow a hesitation between words, but never skip an arbitrary syllable.
  final compact = text.replaceFirst(RegExp(r'嗯+|呃+|那個'), '');
  String? best;
  int? cost;
  var tied = false;
  for (final phrase in _shortRequests) {
    if (phrase.length != compact.length) continue;
    final score = sounds.alike(compact, phrase);
    if (score == null || (cost != null && score > cost)) continue;
    if (score == cost) {
      tied = true;
    } else {
      best = phrase;
      cost = score;
      tied = false;
    }
  }
  if (best == null || tied) return null;
  final match = parseVoiceCommand(best);
  return match is UnknownCommand ? null : match;
}

/// A stretch of what was heard, and the known word it sounds like.
typedef _Fix = ({int start, int end, List<int> word, int cost});

/// Off wins over on, so "不要開" switches off. Null when neither is said.
bool? _switchTo(String text) {
  // "開關" is the switch itself, not a wish to turn it off.
  text = text.replaceAll('開關', '');
  if (_switchOffWords.any(text.contains)) return false;
  if (_switchOnWords.any(text.contains)) return true;
  return null;
}

/// Lower-cases, folds full-width ASCII and a few Simplified characters, and
/// drops spaces and punctuation.
String normalizeTranscript(String text) => _Spoken(text).text;

/// A transcript with its normalized form, and the way back from a place in
/// the normalized text to the words as they were said.
class _Spoken {
  _Spoken(this.original) {
    final out = StringBuffer();
    var offset = 0;
    var characters = 0;
    for (var rune in original.runes) {
      final start = offset;
      offset += rune > 0xFFFF ? 2 : 1;
      if (rune >= 0xFF01 && rune <= 0xFF5E) rune -= 0xFEE0;
      final char = String.fromCharCode(rune);
      if (_dropped.hasMatch(char)) {
        if (characters > 0) pauses.add(characters);
        continue;
      }
      final folded = (_simplified[char] ?? char).toLowerCase();
      out.write(folded);
      characters += folded.runes.length;
      for (var i = 0; i < folded.length; i++) {
        _offsets.add(start);
      }
    }
    text = out.toString();
  }

  final String original;
  late final String text;
  final _offsets = <int>[];

  /// Where a space or a punctuation mark was dropped, counted in characters
  /// of [text]: 4 for "我剛進門，電話就來了".
  final pauses = <int>{};

  /// The original wording of the last [length] normalized characters.
  String tail(int length) => length <= 0 || length > text.length
      ? ''
      : original.substring(_offsets[text.length - length]).trim();
}

/// Converts digit-by-digit numbers ("零九一二…", "一一九") to ASCII digits.
String? spokenDigits(String text) {
  final out = StringBuffer();
  for (final char in text.split('')) {
    final digit = _asciiDigit.hasMatch(char) ? char : _digitWords[char];
    if (digit == null) return null;
    out.write(digit);
  }
  return out.length >= 3 ? out.toString() : null;
}

String _appRequest(String text) =>
    _bare(text).replaceFirst(RegExp(r'^(?:我想要|我想欲|我想|我要|我欲|想要|想欲|欲|要)'), '');

bool _knownAppMentionAtStart(String text) {
  final request = _appRequest(text);
  for (final aliases in _apps.values) {
    for (final alias in aliases) {
      final name = RegExp.escape(alias);
      if (RegExp('^(?:$_openVerbs)(?:一下)?(?:我的)?$name').hasMatch(request)) {
        return true;
      }
    }
  }
  return false;
}

PhoneApp? _findApp(String text, Iterable<PhoneApp> apps) {
  // A mention inside a longer statement is not an open-app request.
  // Strip conversational wrappers, then require whole-command coverage.
  final request = _appRequest(text);
  for (final app in apps) {
    for (final alias in _apps[app]!) {
      final name = RegExp.escape(alias);
      if (request == alias ||
          RegExp('^(?:$_openVerbs)(?:一下)?(?:我的)?$name(?:一下)?\$')
              .hasMatch(request) ||
          RegExp('^$name(?:打開|開啟|開起來|開)(?:一下)?\$').hasMatch(request)) {
        return app;
      }
      // Preserve explicit LINE call requests, rather than dialing the person
      // through the regular phone app.
      if (app == PhoneApp.line &&
          RegExp(
            '^(?:$_openVerbs)(?:一下)?(?:我的)?$name'
            r'(?:(?:打給|打予|打電話給|打電話予).+|(?:跟|和|佮|給|予).+(?:講|說|打|通)電話|(?:講|說|打|通)電話)$',
          ).hasMatch(request)) {
        return app;
      }
    }
  }
  return null;
}

VoiceCommand? _parseEmergencyContact(String raw) {
  final text = raw.replaceAll('連絡', '聯絡');
  if (!text.contains(_contactWord)) return null;
  if (_clearContact.hasMatch(text)) return const ClearEmergencyContactCommand();
  for (final pattern in _setContact) {
    final match = pattern.firstMatch(text);
    if (match == null) continue;
    final name = _trimName(match.group(1)!);
    return SetEmergencyContactCommand(_whoWords.contains(name) ? '' : name);
  }
  // "打給緊急聯絡人" is a call for help.
  if (_callWords.hasMatch(text.replaceAll(_contactWord, ''))) {
    return const EmergencyCommand();
  }
  return const SetEmergencyContactCommand('');
}

VoiceCommand? _parseShareLocation(String text) {
  for (final pattern in _shareLocation) {
    final match = pattern.firstMatch(text);
    if (match == null) continue;
    final who = match.group(1) ?? '';
    // "告訴我我在哪裡" asks; it does not send anything.
    if (_people.contains(who)) return null;
    // LINE cannot be opened to one person, so a name is of no use there.
    if (_lineWords.hasMatch(text)) {
      return const ShareLocationCommand(viaLine: true);
    }
    final name = _trimName(who);
    return ShareLocationCommand(name: _anyone.contains(name) ? '' : name);
  }
  return null;
}

VoiceCommand? _parseMessage(_Spoken spoken) {
  final text = spoken.text;
  final sms = _sms.firstMatch(text);
  if (sms != null) {
    return SendMessageCommand(
      name: _trimName(sms.group(1)!),
      body: spoken.tail(sms.group(2)?.length ?? 0),
    );
  }
  final line = _lineMessage.firstMatch(text);
  if (line != null && !_notMessages.contains(line.group(1))) {
    return SendMessageCommand(
      body: spoken.tail(line.group(1)!.length),
      viaLine: true,
    );
  }
  return null;
}

VoiceCommand? _parseCall(String text) {
  String? target;
  for (final pattern in _callPatterns) {
    final match = pattern.firstMatch(text);
    if (match != null) {
      target = match.group(1)!;
      break;
    }
  }
  if (target == null) {
    final who = _talkTo.firstMatch(_bare(text))?.group(1);
    if (who != null && !_people.contains(who)) {
      target = _whoWords.contains(who) ? '' : who;
    }
  }
  final digits = _dialDigits.firstMatch(text);
  if (target == null && digits != null) target = digits.group(1)!;
  if (target == null) return null;

  final name = _trimName(target);
  final number = spokenDigits(name);
  return number != null ? DialNumberCommand(number) : CallContactCommand(name);
}

/// Returns the destination, an empty string for "open navigation", or null
/// when the text is not about going somewhere.
String? _parsePlace(String text) {
  final request = _bare(text);
  final match =
      _navigateTo.firstMatch(request) ?? _howToGet.firstMatch(request);
  if (match == null) return null;
  final place = _trim(match.group(1)!, leading: _placeLead);
  if (_notPlaces.any(place.startsWith)) return null;
  // "我在哪裡" asks where the speaker is; it is not a trip to "我".
  if (_people.contains(place) || _unspecifiedDestinations.contains(place)) {
    return null;
  }
  // "音量鍵在哪" and "愛按佗位" look for something on the phone.
  if (_onThePhone.hasMatch(place)) return null;
  return place;
}

String _trimName(String value) =>
    _trim(value, leading: _nameLead, endings: _nameEndings);

String _trim(
  String value, {
  required List<String> leading,
  List<String> endings = _fillers,
}) {
  var text = value;
  var changed = true;
  while (changed) {
    changed = false;
    for (final word in endings) {
      if (text.length > word.length && text.endsWith(word)) {
        text = text.substring(0, text.length - word.length);
        changed = true;
      }
    }
    for (final word in leading) {
      if (text.length > word.length && text.startsWith(word)) {
        text = text.substring(word.length);
        changed = true;
      }
    }
  }
  return endings.contains(text) || leading.contains(text) ? '' : text;
}

/// Drops polite openings and sentence-final particles: "請問我在哪裡啊" is
/// "我在哪裡".
String _bare(String value) {
  var text = value;
  var changed = true;
  while (changed) {
    changed = false;
    for (final word in _politeLead) {
      if (text.length > word.length && text.startsWith(word)) {
        text = text.substring(word.length);
        changed = true;
      }
    }
    for (final word in _politeTail) {
      if (text.length > word.length && text.endsWith(word)) {
        text = text.substring(0, text.length - word.length);
        changed = true;
      }
    }
  }
  return text;
}

const _apps = {
  PhoneApp.line: ['line', '賴', '萊恩'],
  PhoneApp.youtube: ['youtube', '油管', '優兔'],
  PhoneApp.facebook: ['facebook', 'fb', '臉書', '臉冊'],
  PhoneApp.messages: ['簡訊', '短信', '訊息'],
  PhoneApp.maps: ['googlemaps', 'googlemap', 'google地圖', '谷歌地圖', '地圖'],
};
const _openVerbs = '打開|開啟|開|啟動|進入|叫出|點開|用|看|上';

/// Any other app: (pattern, whether it is surely about an app).
final _openNamed = [
  (RegExp(r'^(?:打開|開啟|啟動|點開|進入|叫出)(?:一下)?(?:我的|手機的)?(.{1,12})$'), true),
  (RegExp(r'^(.{1,12}?)(?:打開|開啟|開起來)$'), true),
  (RegExp(r'^開(?:一下)?(?:我的)?(.{1,12})$'), false),
];

/// Words [guessVoiceCommand] knows by sound. Only words that are unlikely to
/// come up by chance: 天氣 is left out because "明天起床" has "天起" in
/// it, which sounds the same, 定位 because of 訂位, and 帶我去 and 載我去
/// because of "帶我起來" and "在我去之前".
final _soundWords = [
  // Missing a call for help is worse than asking once too often.
  '救命', '救我', '救人', '求救', '跌倒', '摔倒', '跋倒', '爬不起來', '站不起來', //
  '很緊急', '緊急狀況', '緊急情況', '緊急事件', _contactWord,
  '不舒服', '胸口痛', '喘不過氣', '迷路',
  '救護車', '報警', '打給警察', '打予警察', '叫警察', '找警察', '警察局', '派出所',
  '手電筒', '手電仔', '閃光燈',
  '打電話', '電話', '位置', '導航',
  '開定位', '開位置', '開啟定位', '打開定位', '共享定位', '共享位置',
  '分享定位', '分享位置', '關定位', '關位置', '關閉定位', '關閉位置',
  '停止共享', '停止分享', '停止定位', '停止位置',
  '農曆', '舊曆', '陰曆', '農民曆', '禮拜幾', '星期幾',
  for (final names in _apps.values) ...names.where((name) => name.length > 1),
];

const _contactWord = '緊急聯絡人';
final _clearContact = RegExp(r'(?:取消|刪除|刪掉|清除|清掉|移除|不要)(?:我的)?緊急聯絡人');
final _setContact = [
  // 把女兒設成緊急聯絡人
  RegExp(r'把(.+?)(?:設定成|設定為|設定做|設成|設為|設做|當作|當成|當做|加到|加入|設定|當|設|做)(?:我的)?緊急聯絡人'),
  // 設女兒為緊急聯絡人
  RegExp(r'(?:設定|設|選|改|換|加)(?:成|為)?(.+?)(?:當作|當成|當做|做|當|為|成)(?:我的)?緊急聯絡人'),
  // 緊急聯絡人改成女兒
  RegExp(r'緊急聯絡人(?:設定成|設定為|設成|設為|改成|改為|換成|就是|設定|是|換|改|設|用)(.+)$'),
];
final _callWords = RegExp(r'打|撥|敲|聯絡|call|找|叫');
const _whoWords = {'', '誰', '哪位', '哪一位', '啥人', '什麼人'};

final _emergencyWords = RegExp(
  r'救命|救我|救人|求救|sos|緊急狀況|緊急情況|緊急事件|很緊急|跌倒|摔倒|跋倒|爬不起來|站不起來',
);
final _emergencyNumbers = {
  RegExp(r'救護車|消防|火災|失火|著火'): '119',
  RegExp(r'報警|叫警察|找警察|警察局|派出所'): '110',
};

/// "打給警察" when that is all that is said. 110 is dialed without asking,
/// and in a longer sentence the words may be part of a message ("…說我已經
/// 打給警察了") or the start of a name ("打給警察伯伯").
final _callPolice = RegExp(
  r'^(?:快|趕快|趕緊)?(?:我要|我想要|我想|我欲)?(?:打|撥)(?:電話)?[給予]警察$',
);

const _torchWords = ['手電筒', '手電仔', '手電', '電筒', '閃光燈', '電火'];
// Taiwanese switches a light off with 禁 ("電火禁掉"). 暗 is not here:
// "好暗，開手電筒" asks for light.
const _switchOffWords = [
  '關', '熄', '禁', '滅', '不要', '不用', '免', '收起', '拿掉', '切掉', '夠了', //
];
const _switchOnWords = ['開', '亮', '點', '照'];

const _place = r'(?:位置|定位|地點)';
final _startLocationSharing = RegExp(
  r'^(?:(?:開啟|開始|開|打開|啟用)?(?:共享|分享)|開啟|開|打開|啟用)'
  r'(?:我的|即時)?(?:位置|定位|地點)$',
);
final _stopLocationSharing = RegExp(
  r'^(?:關掉?|關閉|停止|取消|結束)(?:共享|分享)?'
  r'(?:我的|即時)?(?:位置|定位)$',
);
const _send = r'(?:傳|分享|送|寄|發|報)';
const _toWhom = r'(?:給|予|乎|互)';
const _where = r'(?:在|佇)(?:哪裡|哪兒|哪|佗位|叨位)';
const _now = r'(?:現在|這馬|目前)?(?:人)?';
final _shareLocation = [
  // 把我的位置傳給女兒
  RegExp('$_place$_send(?:$_toWhom(.+)|(?:出去|一下)?)\$'),
  // 傳位置給阿明、分享我的位置
  RegExp('$_send(?:一下)?(?:我現在的|我目前的|現在的|目前的|我的|我)?$_place(?:$_toWhom(.+))?\$'),
  // 跟女兒說我在哪裡
  RegExp('(?:跟|和|佮|給|予|向)(.+?)(?:說|講|報告|報)(?:一下)?我(?:的位置|$_now$_where)'),
  // 告訴女兒我在哪裡
  RegExp('(?:告訴|通知)(.+?)我(?:的位置|$_now$_where)'),
];
final _lineWords = RegExp(r'line|用賴|傳賴|賴傳');
const _anyone = {'', '家人', '家裡的人', '厝內的人', '大家', '別人', '朋友'};

const _whereWords = r'(?:哪裡|哪兒|哪|佗位|叨位|什麼地方|甚麼地方|啥物所在)';
final _whereAmI = [
  RegExp('^(?:我|我們|阮|咱)?$_now(?:是)?(?:在|佇|踮)$_whereWords\$'),
  RegExp('^(?:這裡|這邊|這個地方|這|遮)(?:是|在)$_whereWords\$'),
  RegExp(r'^(?:看|查|找)?(?:我的位置|我現在的位置|現在位置|目前位置|我的定位|定位)(?:在哪裡|在哪)?$'),
];

final _sms = RegExp(
  r'(?:傳|發|寄|送|寫)(?:一?[個封則通條])?(?:簡訊|訊息|短信)(?:給|予|乎|互)(.+?)(?:(?:說|講|寫)(.+))?$',
);
// "用 LINE 講電話" is not a message, so "用" needs someone to tell.
final _lineMessage = RegExp(
  r'(?:(?:傳|發)(?:line|賴)(?:訊息)?(?:給|予|跟|和|佮)?.*?|'
  r'用(?:line|賴)(?:傳訊息|傳)?(?:給|予|跟|和|佮).+?)(?:說|講)(.+)$',
);
const _notMessages = {'電話', '視訊', '話', '一下'};

/// What the words of a message come after.
final _says = '說講寫'.runes.toSet();

const _callVerb = r'(?:打|撥|敲)';
const _callSize = r'(?:一通|一個|個|通)?';
const _to = r'(?:給|予|乎|互|去|到)';
final _callPatterns = [
  // 給阿明打電話
  RegExp('(?:給|予|乎|互|跟|和|佮)(.+?)$_callVerb$_callSize電話'),
  // 打電話給阿明
  RegExp('$_callVerb$_callSize電話$_to?(.*)\$'),
  // 打給阿明
  RegExp('(?:$_callVerb|call)$_to(.+)\$'),
  // 聯絡阿明
  RegExp(r'(?:聯絡|連絡)(.+)$'),
];

/// "我要找阿明講電話", when that is all that is said. Without 要 or 想,
/// "我跟阿明講電話" tells what happened, so 我 needs one of them.
final _talkTo = RegExp(
  r'^(?:我?(?:想要|想欲|想|要|欲))?(?:幫我)?(?:找|揣|跟|和|佮)'
  r'(?!時間|機會|人(?:講|說|通))(.{1,12}?)'
  r'(?:(?:講|說|通)(?:一下|一通|一個|個|通)?電話|通話)$',
);
final _dialDigits = RegExp(r'(?:打|撥)(?:一下)?([0-9零〇○洞一么幺二兩三四五六七八九]{3,})');

/// Words before a person's name that are not part of it: "打給我女兒".
const _nameLead = ['給', '予', '乎', '互', '一下', '我們的', '我的', '我們', '我'];

// A travel command must start at the beginning of the request (after the
// polite wrapper), not at an embedded "要去" inside a phone-help question.
final _navigateTo = RegExp(
  r'^(?:(?:打開|開啟|開|用|使用)(?:google地圖|googlemaps|地圖)(?:再)?)?'
  r'(?:帶我去|帶我到|載我去|載我到|(?:打開|開啟|開)?導航(?:到|去|至)?|我想要去|我想欲去|我要去|我欲去|我想去|欲去|要去)(.*)$',
);
const _unspecifiedDestinations = {
  '哪裡',
  '哪兒',
  '哪',
  '哪個地方',
  '佗位',
  '叨位',
  '什麼地方',
  '啥物所在',
};
final _howToGet = RegExp(
  r'(.+?)(?:要)?(?:怎麼走|怎麼去|怎樣走|怎樣去|按怎行|按怎去|在哪裡|在哪|佇佗位|佗位)$',
);
final _onThePhone = RegExp(
  r'(?:按|撳|開關|按鈕|按鍵|鍵|圖案|設定|音量|亮度|字體|手電筒|藍牙|飛航模式|截圖|'
  r'相簿|相片|照片|檔案|空間|麥克風|視訊|app|line|wifi)$',
);
const _placeLead = ['去', '到', '我要', '我想', '請問', '請', '幫我'];
const _notPlaces = [
  '睡覺', '睏', '洗澡', '洗身軀', '吃飯', '食飯', '上廁所', '便所', '運動', '散步', //
  '看醫生', '工作', '上班', '上課', '我的', '你的',
];

const _people = {'我', '我們', '你', '你們', '他', '她', '咱', '阮', '這', '這裡', '這邊'};

final _lunarWords = RegExp(r'農曆|舊曆|陰曆|農民曆|初幾');
final _timeWords = RegExp(r'幾點|時間|時陣|幾點鐘');
final _dateWords = RegExp(r'幾號|日期|禮拜幾|星期幾|拜幾|今天是|今仔日是');
final _weatherWords = RegExp(r'天氣|下雨|落雨|氣溫|溫度|幾度|會冷|會熱');

final _video = RegExp(
  r'(?:我想要聽|我想聽|我要聽|我欲聽|想欲聽|我想要看|我想看|我要看|我欲看|想欲看|播放|播|放|唱)(.+)$',
);
const _videoLead = ['一首', '一條', '一下', '一些', '幾首', '點'];

const _fillers = [
  '好不好', '好嗎', '可以嗎', '可不可以', '謝謝你', '謝謝', '一下', //
  '的手機', '的電話', '手機', '電話', '拜託', //
  '啦', '啊', '喔', '哦', '呢', '吧', '嘛', '欸', '耶', '唷', '咧', '矣',
];
const _nameEndings = [..._fillers, '嗎'];
const _politeLead = [
  '嗯', '呃', '那個', '好啊', '好啦', '好喔', '好',
  '請問', '請你', '請', '麻煩你', '麻煩', '拜託', //
  '可不可以幫我', '可以幫我', '可不可以', '可以', '幫我', '幫忙', '你知道', '告訴我', '跟我說',
];
const _politeTail = [
  '好不好', '好嗎', '可以嗎', '可不可以', '謝謝你', '謝謝', '拜託', //
  '啦', '啊', '喔', '哦', '呢', '吧', '嘛', '欸', '耶', '唷', '咧', '矣', '嗎',
];

final _dropped = RegExp(r'[\s\p{P}\p{S}]', unicode: true);

final _asciiDigit = RegExp(r'^[0-9]$');
const _digitWords = {
  '零': '0', '〇': '0', '○': '0', '洞': '0', //
  '一': '1', '么': '1', '幺': '1', '二': '2', '兩': '2', '三': '3', //
  '四': '4', '五': '5', '六': '6', '七': '7', '八': '8', '九': '9',
};

const _simplified = {
  '电': '電', '话': '話', '给': '給', '开': '開', '导': '導', '带': '帶', //
  '关': '關', '闪': '閃', '灯': '燈', '脸': '臉', '书': '書', '简': '簡', //
  '讯': '訊', '图': '圖', '听': '聽', '几': '幾', '点': '點', '号': '號', //
  '气': '氣', '时': '時', '间': '間', '拨': '撥', '联': '聯', '络': '絡', //
  '启': '啟', '进': '進', '载': '載', '样': '樣', '这': '這', '灭': '滅', //
  '帮': '幫', '请': '請', '礼': '禮', '温': '溫', '妈': '媽', '儿': '兒', //
  '传': '傳', '说': '說', '讲': '講', '紧': '緊', '护': '護', '车': '車', //
  '农': '農', '历': '曆', '设': '設', '发': '發', '诉': '訴',
};
