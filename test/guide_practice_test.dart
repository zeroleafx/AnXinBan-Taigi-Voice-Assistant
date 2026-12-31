import 'package:an_xin_ban/guide_practice.dart';
import 'package:an_xin_ban/phone_knowledge.dart';
import 'package:an_xin_ban/taigi_sounds.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the voice can read every picture and instruction', () {
    for (final symbol in [...practiceNames.keys, GuideSymbol.slider]) {
      for (final state in [null, ...GuideSwitchState.values]) {
        final words = practiceSpeech(GuideCue(symbol, '', state: state));
        expect(taigiSounds(words), hasLength(1), reason: words);
      }
    }
    // Every picture that can be asked for or offered has a name.
    for (final symbol in GuideSymbol.values) {
      if (symbol == GuideSymbol.slider) continue;
      expect(
        GuidePractice.canPractice([GuideCue(symbol, '')]),
        practiceNames.containsKey(symbol),
        reason: symbol.name,
      );
    }
  });

  testWidgets('each part of the exercise is read aloud', (tester) async {
    final spoken = <String?>[];
    final asked = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: GuidePractice(
              cues: const [
                GuideCue(
                  GuideSymbol.airplane,
                  '飛航模式',
                  state: GuideSwitchState.off,
                ),
                GuideCue(GuideSymbol.slider, '亮度滑桿'),
              ],
              onSpeak: spoken.add,
              onListen: asked.add,
            ),
          ),
        ),
      ),
    );
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pump();
    }

    const airplane = 'Chhiánn kā pue-hâng bô͘-sek koaiⁿ--tiāu.';
    await tap(find.byKey(const Key('guide-practice-open')));
    expect(spoken.removeLast(), endsWith(airplane));
    await tap(find.byTooltip('朗讀練習說明'));
    expect(asked, [airplane]);
    await tap(find.byKey(const ValueKey('guide-practice-wifi')));
    expect(find.textContaining('這是「Wi-Fi」'), findsOneWidget);
    expect(spoken.removeLast(), startsWith('Che sī bô-soàⁿ bāng-lō͘.'));
    await tap(find.byKey(const ValueKey('guide-practice-airplane')));
    expect(spoken.removeLast(), startsWith('Chò tio̍h--ah!'));
    await tap(find.text('練下一個圖案'));
    expect(spoken.removeLast(), 'Chhì kā kut-kán ǹg chiàⁿ-pêng thoa.');
    // Dragging says it once, however far the finger goes on.
    await tester.drag(
      find.byKey(const Key('guide-practice-slider')),
      const Offset(700, 0),
    );
    await tester.pump();
    expect(spoken, hasLength(1));
    expect(spoken.removeLast(), startsWith('Chò tio̍h--ah!'));
    await tap(find.byTooltip('收起練習'));
    expect(spoken, [null]);
  });

  testWidgets('simulated switch starts opposite and gives feedback', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: GuidePractice(
              cues: [
                GuideCue(
                  GuideSymbol.airplane,
                  '飛航模式',
                  state: GuideSwitchState.off,
                ),
                GuideCue(GuideSymbol.wifi, 'Wi-Fi', state: GuideSwitchState.on),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('guide-practice-open')));
    await tester.pump();
    expect(find.text('開啟'), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const ValueKey('guide-practice-wifi')),
    );
    await tester.tap(find.byKey(const ValueKey('guide-practice-wifi')));
    await tester.pump();
    expect(find.textContaining('再試一次'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('guide-practice-airplane')));
    await tester.pump();
    expect(find.text('關閉'), findsOneWidget);
    expect(find.textContaining('做對了'), findsOneWidget);
    await tester.ensureVisible(find.text('練下一個圖案'));
    await tester.tap(find.text('練下一個圖案'));
    await tester.pump();
    expect(find.text('關閉'), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const ValueKey('guide-practice-wifi')),
    );
    await tester.tap(find.byKey(const ValueKey('guide-practice-wifi')));
    await tester.pump();
    expect(find.text('開啟'), findsOneWidget);
  });
}
