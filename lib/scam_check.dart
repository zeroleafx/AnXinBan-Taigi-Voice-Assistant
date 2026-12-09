import 'voice_command.dart';

enum ScamAdvice {
  ask('對方要求你做什麼？', '請直接說對方的要求。不用說出密碼、驗證碼和帳號。'),
  money('先不要匯款', '先掛電話，請信任的家人幫忙確認。'),
  secret('先不要給驗證碼或密碼', '先掛電話。請用你原本知道的電話查證。'),
  link('先不要點連結或裝程式', '先停下來，請信任的家人幫忙確認。'),
  unknown('目前無法判斷', '先不要照對方的要求操作。可以請信任的家人幫忙確認。');

  const ScamAdvice(this.title, this.detail);
  final String title;
  final String detail;
}

final _request = RegExp(
  r'是不是詐騙|是詐騙嗎|係毋係詐騙|敢是詐騙|敢是咧騙|甘是詐騙|幫我查詐騙|幫我看.*詐騙|防詐檢查|我遇到詐騙'
  r'|是不是騙人|是騙人的嗎|係毋係騙人|是毋是騙人|敢是騙人|甘是騙人',
);
final _secret = RegExp(r'驗證碼|簡訊碼|一次性密碼|密碼|銀行帳號|信用卡號');
final _money = RegExp(r'匯款|轉帳|轉賬|提款機|atm|點數|保證金|寄現金|解除分期|投資|付款|交錢');
final _link = RegExp(r'連結|網址|掃碼|qrcode|安裝|下載|遠端|共享畫面');
final _description = RegExp(r'叫我|要我|要求|對方|有人|伊講|伊叫|伊欲|電話講');

ScamAdvice? checkScam(String transcript, {required bool awaitingDescription}) {
  final words = normalizeTranscript(transcript).toLowerCase();
  final requested = _request.hasMatch(words);
  if (!requested && !awaitingDescription) return null;
  if (_secret.hasMatch(words)) return ScamAdvice.secret;
  if (_money.hasMatch(words)) return ScamAdvice.money;
  if (_link.hasMatch(words)) return ScamAdvice.link;
  if (requested && !_description.hasMatch(words)) return ScamAdvice.ask;
  return ScamAdvice.unknown;
}

bool cancelsScamCheck(String transcript) =>
    const {'取消', '結束', '不用了', '毋免矣'}.contains(normalizeTranscript(transcript));
