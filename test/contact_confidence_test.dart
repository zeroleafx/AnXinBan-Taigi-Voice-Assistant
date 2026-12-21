import 'package:an_xin_ban/contact_confidence.dart';
import 'package:an_xin_ban/contact_matcher.dart';
import 'package:an_xin_ban/sound_table.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const ming = ContactEntry(name: '阿明', numbers: ['0912']);
  test('thresholds and narrow margins', () {
    expect(decideCall(.85, .70), CallDecision.confirm);
    expect(decideCall(.92, .89), CallDecision.choose);
    expect(decideCall(.60, null), CallDecision.choose);
    expect(decideCall(.599, null), CallDecision.clarify);
  });
  test('missing history is neutral, a verified alias wins', () {
    expect(contactConfidence('阿明', ming, 10000), 1.0);
    expect(contactConfidence('大漢的', ming, 0, confirmedAlias: true), 1.0);
    expect(
      contactConfidence('阿明', ming, 10000, confirmedAlias: false, history: 1) <
          contactConfidence('大漢的', ming, 0, confirmedAlias: true, history: 0),
      true,
    );
  });
  test('history separates equal fuzzy matches without hiding alternatives', () {
    final a = contactConfidence('明哥', ming, 6000, history: 1);
    final b = contactConfidence('明哥', ming, 6000, history: 0);
    expect(a > b, true);
    expect(decideCall(a, b), CallDecision.choose);
  });
  test('a homophone stays close to the written match', () {
    final sounds = SoundTable.parse('M ming 明銘');
    final scores = <ContactEntry, int>{};
    matchContacts('阿銘', [ming], sounds: sounds, scores: scores);
    final score = contactConfidence('阿銘', ming, scores[ming]!, sounds: sounds);
    expect(decideCall(1, score), CallDecision.choose);
  });
}
