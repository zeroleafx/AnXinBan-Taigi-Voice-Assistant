import 'package:an_xin_ban/confirmation_dialog.dart';
import 'package:an_xin_ban/family_cloud.dart';
import 'package:an_xin_ban/live_location.dart';
import 'package:an_xin_ban/app_theme.dart';
import 'package:an_xin_ban/privacy_page.dart';
import 'package:an_xin_ban/call_feedback.dart';
import 'package:an_xin_ban/intent_learning.dart';
import 'package:an_xin_ban/assistant_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_phone.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    allowLearning.value = false;
  });
  test('only matching account types can be deleted from mode settings', () {
    for (final anonymous in [true, false]) {
      expect(PrivacyRole.standalone.canDelete(anonymous: anonymous), isFalse);
      expect(PrivacyRole.family.canDelete(anonymous: anonymous), !anonymous);
      expect(PrivacyRole.elder.canDelete(anonymous: anonymous), anonymous);
    }
  });
  for (final role in PrivacyRole.values) {
    testWidgets('privacy controls for ${role.name}', (tester) async {
      final location = LiveLocation(FamilyCloud());
      addTearDown(location.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: PrivacyPage(
            role: role,
            location: location,
            feedback: CallFeedback.memory(),
            intentLearning: IntentLearning.memory(),
          ),
        ),
      );
      final learning =
          role == PrivacyRole.elder || role == PrivacyRole.standalone;
      expect(find.byType(Switch), learning ? findsOneWidget : findsNothing);
      expect(find.text('清除本機排序學習紀錄'), learning ? findsOneWidget : findsNothing);
      expect(
        find.text('未共享即時位置'),
        role == PrivacyRole.elder ? findsOneWidget : findsNothing,
      );
      expect(find.text('資料如何使用'), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -1200));
      await tester.pumpAndSettle();
      expect(find.text('聯絡團隊'), findsOneWidget);
    });
  }
  testWidgets(
    'both deletion steps use the shared dialog and require typed confirmation',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final permanent in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Scaffold(
              body: AccountDeletionDialog(
                name: 'test@example.com',
                permanent: permanent,
              ),
            ),
          ),
        );
        expect(
          tester
              .widget<ConfirmationDialog>(find.byType(ConfirmationDialog))
              .destructive,
          isTrue,
        );
        final button = find.widgetWithText(
          FilledButton,
          permanent ? '永久刪除' : '下一步',
        );
        bool enabled() => tester.widget<FilledButton>(button).onPressed != null;
        expect(enabled(), !permanent);
        if (permanent) {
          for (final value in ['刪', '刪除', '刪除帳號']) {
            await tester.enterText(find.byType(TextField), value);
            await tester.pump();
            expect(enabled(), value == '刪除');
          }
        }
        expect(tester.takeException(), isNull);
      }
    },
  );
  test('account cleanup keeps unrelated preferences and drafts', () {
    expect(isProfilePreference('elder_draft_u1_link', 'u1', null), isTrue);
    expect(isProfilePreference('elder_draft_u12_link', 'u1', null), isFalse);
    expect(isProfilePreference('learning_enabled.u2', 'u1', null), isFalse);
    expect(isProfilePreference('solo.home.destination', 'u1', null), isTrue);
    expect(
      isProfilePreference('privacy.pendingLocalCleanup', 'u1', null),
      isFalse,
    );
  });
  test('family settings cannot override elder learning consent', () {
    final app = AssistantController(FakePhone(), usesPairedFamily: true);
    addTearDown(app.dispose);
    app.learningPermitted = false;
    app.learningEnabled = true;
    expect(app.learningEnabled, isFalse);
    app.learningPermitted = true;
    expect(app.learningEnabled, isTrue);
    app.suspendLearning();
    expect(app.learningEnabled, isFalse);
  });
  for (final first in [true, false]) {
    testWidgets('small phone with enlarged text, onboarding=$first', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      var accepted = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: PrivacyPage(
            role: PrivacyRole.standalone,
            accept: first ? () => accepted = true : null,
            feedback: CallFeedback.memory(),
            intentLearning: IntentLearning.memory(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final topic = find.text('位置與求助');
      await tester.scrollUntilVisible(
        topic,
        140,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(topic);
      await tester.pumpAndSettle();
      expect(find.textContaining('單次通知只分享一次位置'), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, -1600));
      await tester.pumpAndSettle();
      expect(find.text('聯絡團隊').hitTestable(), findsOneWidget);
      if (first) {
        expect(find.text('暫不連接雲端，使用單人模式').hitTestable(), findsOneWidget);
        await tester.tap(find.text('我已閱讀並同意，開始使用'));
        expect(accepted, isTrue);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('first run offers a local option before cloud login', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: PrivacyStart()));
    await tester.pumpAndSettle();
    expect(find.text('安心 BAN 隱私權政策'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('暫不連接雲端，使用單人模式'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('我已閱讀並同意，開始使用'), findsOneWidget);
    expect(allowLearning.value, isFalse);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });
  testWidgets('large text keeps both history actions available', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: PrivacyPage(
          role: PrivacyRole.standalone,
          feedback: CallFeedback.memory(),
          intentLearning: IntentLearning.memory(),
        ),
      ),
    );
    await tester.tap(find.text('清除本機排序學習紀錄'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ConfirmationDialog), findsOneWidget);
    await tester.ensureVisible(find.text('確認'));
    await tester.pump();
    expect(find.text('取消').hitTestable(), findsOneWidget);
    await tester.tap(find.text('確認'));
    await tester.pumpAndSettle();
    expect(find.text('已清除學習紀錄'), findsOneWidget);
  });

  testWidgets('learning opt-in persists and clearing can be cancelled', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PrivacyPage(
          role: PrivacyRole.standalone,
          feedback: CallFeedback.memory(),
          intentLearning: IntentLearning.memory(),
        ),
      ),
    );
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(allowLearning.value, isTrue);
    expect(
      (await SharedPreferences.getInstance()).getBool('privacy.learning.v1'),
      isTrue,
    );
    await tester.tap(find.text('清除本機排序學習紀錄'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final cancel = tester.getRect(find.widgetWithText(TextButton, '取消'));
    final clear = tester.getRect(find.widgetWithText(FilledButton, '確認'));
    expect(cancel.width, clear.width);
    expect(cancel.top, clear.top);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('已清除學習紀錄'), findsNothing);
    expect(find.text('刪除帳號與相關資料'), findsNothing);
    allowLearning.value = false;
  });
}
