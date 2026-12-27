import 'package:an_xin_ban/guide_practice.dart';
import 'package:an_xin_ban/phone_knowledge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
