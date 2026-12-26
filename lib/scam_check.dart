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
final _money = RegExp(r'匯款|匯錢|轉帳|轉賬|轉錢|寄錢|借錢|提款機|atm|點數|保證金|寄現金|解除分期|投資|付款|交錢');
final _link = RegExp(r'連結|網址|掃碼|qrcode|安裝|下載|遠端|共享畫面');
final _description = RegExp(r'叫我|要我|要求|對方|有人|伊講|伊叫|伊欲|電話講');

ScamAdvice? checkScam(String transcript, {required bool awaitingDescription}) {
  final words = normalizeTranscript(transcript).toLowerCase();
  final requested = _request.hasMatch(words);
  if (!requested && !awaitingDescription && !_toldToPay(words)) return null;
  if (_secret.hasMatch(words)) return ScamAdvice.secret;
  if (_money.hasMatch(words)) return ScamAdvice.money;
  if (_link.hasMatch(words)) return ScamAdvice.link;
  if (requested && !_description.hasMatch(words)) return ScamAdvice.ask;
  return ScamAdvice.unknown;
}

/// "有人叫我匯款", said without asking whether it is a scam: whoever is being
/// deceived rarely asks. It has to start with who is asking, so "傳簡訊給阿明
/// 說有人叫我匯款" stays a message.
bool _toldToPay(String words) =>
    _stranger.hasMatch(words) &&
        (_money.hasMatch(words) ||
            _secret.hasMatch(words) ||
            _link.hasMatch(words)) ||
    _relative.hasMatch(words) && _moneyFromKin.hasMatch(words);

const _lead = r'^(?:嗯|呃|那個|剛剛|剛才|拄才|今天|現在|我接到電話|接到電話)*';
const _tellsMe = r'(?:叫我|要我|要求我|教我|欲我|催我|跟我要|跟我借|向我要|向我借|共我討|共我借)';
final _stranger = RegExp(
  '$_lead(?:(?:有一?個?人|對方|電話裡|他們|他|她|伊|因|警察|檢察官|法官|銀行|郵局|健保局|'
  '客服|網友|陌生人|不認識的人|詐騙集團).{0,16}?)?$_tellsMe',
);
// Someone posing as family is a common trick, but family also asks for help
// with links and apps, so only money and codes count here.
final _relative = RegExp(
  '$_lead(?:我的?|阮)?(?:兒子|女兒|後生|查某囝|孫子|孫女|孫仔|外甥|姪子|親戚|朋友|同學)'
  '.{0,16}?$_tellsMe',
);
final _moneyFromKin = RegExp(r'匯款|匯錢|轉帳|轉賬|轉錢|寄錢|借錢|點數|驗證碼|密碼');

bool cancelsScamCheck(String transcript) =>
    const {'取消', '結束', '不用了', '毋免矣'}.contains(normalizeTranscript(transcript));
