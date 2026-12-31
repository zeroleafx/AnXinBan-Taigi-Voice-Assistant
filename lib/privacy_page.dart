import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'accessibility_controls.dart';
import 'app_theme.dart';
import 'call_feedback.dart';
import 'intent_learning.dart';
import 'confirmation_dialog.dart';
import 'emergency_store.dart';
import 'family_cloud.dart';
import 'home_screen_widget.dart';
import 'home_page.dart';
import 'live_location.dart';
import 'recording_storage.dart';
import 'reminder_notifications.dart';
import 'startup_page.dart';

const privacyEmail = 'kevin.taiwan546@gmail.com';
const _consent = 'privacy.notice.v1';
const _pending = 'privacy.pendingLocalCleanup';
const _learning = 'privacy.learning.v1';
final allowLearning = ValueNotifier(false);

const policy = <String, String>{
  '語音與相機': '安心 BAN 在手機辨識語音，保留最近一段錄音供重播或重新辨識。放大鏡只做即時預覽。下載語音模型時會連線至模型供應站。',
  '通訊錄與撥號': '查找聯絡人時會讀取通訊錄。手動記住的稱謂存在手機。開啟學習後，本機最多保留 100 筆撥號選擇與確認紀錄，用來排序候選人及改善發音比對。明確修改並儲存或家人核准的發音誤差以金鑰雜湊識別碼記錄，關閉不會清除歷史。明確選擇記住操作時，最多保存 80 筆短語與本機意圖分類權重於安全儲存空間，不上傳雲端。',
  '帳號與配對': '家人用 Google 登入，配對的長輩使用匿名帳號。Supabase 處理登入識別資料、配對、家人發布的聯絡人、地址、提醒、偏好與你送出的稱謂請求（含姓名和電話）。家人修正並發布的稱謂暫存於 Supabase，長輩端確認交付後刪除，每個配對最多 100 筆，超過 90 天不納入學習。配對裝置會保留同步副本。',
  '位置與求助': '單次通知只分享一次位置，家人可查看最近 24 小時的通知。另行開啟即時共享後，安心 BAN 會在背景或鎖定時持續把位置傳到 Supabase，供已配對家人查看，直到時間到或你停止。斷線時雲端可能仍有最後位置。家人未必即時看到通知，本服務不會派遣救援。',
  '其他應用程式': '地圖圖磚由 OpenStreetMap 提供。使用地圖、簡訊、LINE 或搜尋時，目的地、位置、收件人或查詢內容可能交由你開啟的服務處理。你可在系統設定撤回相機、定位、麥克風和通訊錄權限。',
  '保存與刪除': '帳號和設定保留至刪除或解除相關配對。可清除本機學習紀錄或要求刪除帳號。其他裝置離線副本、已送出的訊息與外部服務紀錄不會同步抹除。備份與安全日誌依服務供應商的保存週期清除。請勿來信提供密碼或驗證碼。',
};

class PrivacyStart extends StatefulWidget {
  const PrivacyStart({super.key});
  @override
  State<PrivacyStart> createState() => _StartState();
}

class _StartState extends State<PrivacyStart> {
  bool loading = true, ready = false, failed = false;
  @override
  void initState() {
    super.initState();
    start();
  }

  void messageAfterCleanup() {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('帳號及本機相關資料已刪除')));
  }

  Future<void> start({bool accept = false}) async {
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      final pending = prefs.getString(_pending);
      if (pending != null) {
        await _cleanDevice(pending);
        if (mounted) messageAfterCleanup();
      }
      if (accept && !await prefs.setBool(_consent, true)) {
        throw StateError('consent');
      }
      allowLearning.value = prefs.getBool(_learning) ?? false;
      if (prefs.getBool(_consent) == true) {
        if (!FamilyCloud.available) {
          try {
            await FamilyCloud.initialize();
          } catch (_) {
            /* Local mode remains available. */
          }
        }
        ready = true;
      }
    } catch (_) {
      failed = true;
    }
    if (mounted) setState(() => loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (ready) return const StartupPage();
    if (loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (failed) {
      return Scaffold(
        body: Center(
          child: FilledButton(
            onPressed: start,
            child: const Text('本機資料處理未完成，點此重試'),
          ),
        ),
      );
    }
    return PrivacyPage(
      role: PrivacyRole.overview,
      accept: () => start(accept: true),
    );
  }
}

// Never sweep preferences belonging to another Google account on a shared phone.
bool isProfilePreference(String key, String id, String? link) =>
    key.startsWith('elder_draft_${id}_') ||
    key.startsWith('family_demo_') ||
    {
      _learning,
      _consent,
      'solo.home.destination',
      'paired_elder_user',
      'scheduled_family_reminders',
      'standalone_recorder',
      'accessibility.textStep',
      'taigi_voice_enabled',
      FamilyCloud.linkKey(id),
      'family_settings_cleared_$id',
      'learning_enabled.$id',
      if (link != null) 'resolved.$link',
      if (link != null) 'learning_reset.$link',
    }.contains(key);

Future<void> _cleanDevice(String id) async {
  final prefs = await SharedPreferences.getInstance();
  if (FamilyCloud.available) {
    final cloud = FamilyCloud();
    if (cloud.user != null && cloud.user != id) {
      throw StateError('account changed');
    }
    if (cloud.user != null) {
      await cloud.client.auth.signOut(scope: SignOutScope.local);
    }
  }
  await const SecureAuthStorage().removePersistedSession();
  await ReminderNotifications.sync([]);
  await DeviceHomeScreenWidget.setFamilyWidget(null);
  await DeviceEmergencyStore().save(null);
  await RecordingStorage().clear();
  for (final profile in {id, 'local'}) {
    await IntentLearning.device(profile).clear();
    for (final key in [
      'call_aliases_v1.$profile',
      'call_feedback_v1.$profile',
      'alias_queue.$profile',
      'live_location_$profile',
    ]) {
      await SecureAuthStorage.storage.delete(key: key);
    }
  }
  final link = prefs.getString(FamilyCloud.linkKey(id));
  for (final key in prefs.getKeys()) {
    if (!isProfilePreference(key, id, link)) continue;
    if (!await prefs.remove(key)) throw StateError('cleanup');
  }
  allowLearning.value = false;
  AccessibilityControls.textStep.value = 0;
  if (!await prefs.remove(_pending)) throw StateError('cleanup');
}

enum PrivacyRole {
  overview,
  standalone,
  elder,
  family;

  bool get managesLearning => this == standalone || this == elder;

  bool canDelete({required bool anonymous}) => switch (this) {
    standalone => false,
    elder => anonymous,
    family => !anonymous,
    overview => true,
  };
}

class PrivacyButton extends StatelessWidget {
  final PrivacyRole role;
  const PrivacyButton({
    required this.role,
    super.key,
    this.location,
    this.feedback,
    this.intentLearning,
    this.enabled = true,
  });
  final LiveLocation? location;
  final CallFeedback? feedback;
  final IntentLearning? intentLearning;
  final bool enabled;
  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: '隱私權與資料管理',
    icon: const Icon(Icons.privacy_tip_outlined),
    onPressed: enabled
        ? () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => PrivacyPage(
                role: role,
                location: location,
                feedback: feedback,
                intentLearning: intentLearning,
              ),
            ),
          )
        : null,
  );
}

class PrivacyPage extends StatefulWidget {
  final PrivacyRole role;
  const PrivacyPage({
    super.key,
    required this.role,
    this.accept,
    this.location,
    this.feedback,
    this.intentLearning,
  });
  final VoidCallback? accept;
  final LiveLocation? location;
  final CallFeedback? feedback;
  final IntentLearning? intentLearning;
  @override
  State<PrivacyPage> createState() => _PrivacyState();
}

class _PrivacyState extends State<PrivacyPage> {
  bool busy = false;
  final cloud = FamilyCloud();
  String? get id {
    if (!FamilyCloud.available) return null;
    final user = cloud.client.auth.currentUser;
    if (user == null || !widget.role.canDelete(anonymous: user.isAnonymous)) {
      return null;
    }
    return user.id;
  }

  void message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> run(Future<void> Function() task) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await task();
    } catch (_) {
      message('操作尚未確認完成，請檢查連線後重試或聯絡我們。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> remove() async {
    final account = id;
    if (account == null) return;
    final user = cloud.client.auth.currentUser!;
    final name = user.isAnonymous ? '這支手機的匿名長輩帳號' : user.email ?? '目前帳號';
    for (final permanent in [false, true]) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) => AccountDeletionDialog(name: name, permanent: permanent),
      );
      if (!mounted || confirmed != true || id != account) return;
    }
    final location = widget.location;
    if (location?.busy == true) {
      message('請等位置共享操作完成後重試');
      return;
    }
    if (location != null && location.needsStop) {
      await location.stop();
      if (location.needsStop) {
        message('請先連線停止位置共享');
        return;
      }
    }
    if (!mounted || id != account) return;
    try {
      final result = await cloud.client.functions.invoke(
        'delete-account',
        body: {'confirm': 'DELETE', 'expectedUser': account},
      );
      if (result.status != 200 ||
          result.data is! Map ||
          result.data['code'] != 'deleted') {
        throw StateError('not confirmed');
      }
    } on FunctionException catch (e) {
      if (e.status == 403 && !user.isAnonymous) {
        message('請登出後重新以同一 Google 帳號登入，並在 10 分鐘內重試。');
        return;
      }
      rethrow;
    }
    if (id != null && id != account) {
      message('原帳號已刪除，身分已變更，未清除本機資料。');
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setString(_pending, account)) {
        throw StateError('cleanup');
      }
    } catch (_) {
      message('雲端帳號已刪除，請清除本機 App 資料。');
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => const PrivacyStart(),
      ),
      (_) => false,
    );
  }

  Future<void> _toggleLearning(bool value) => run(() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool(_learning, value)) throw StateError('save');
    allowLearning.value = value;
  });

  Future<void> _clearHistory() => run(() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => const ConfirmationDialog(
        icon: Icons.history_rounded,
        title: '清除排序學習紀錄？',
        description: '清除這個帳號在本機的撥號偏好、發音與操作指令學習，保留已記住的稱謂。清除後無法復原。',
      ),
    );
    if (!mounted || confirmed != true) return;
    await (widget.feedback ?? CallFeedback.device(id ?? 'local')).clear();
    await (widget.intentLearning ?? IntentLearning.device(id ?? 'local'))
        .clear();
    message('已清除學習紀錄');
  });

  Future<void> _contact() async {
    final uri = Uri(
      scheme: 'mailto',
      path: privacyEmail,
      query: 'subject=${Uri.encodeComponent("安心 BAN 資料申請")}',
    );
    try {
      if (await launchUrl(uri)) return;
    } catch (_) {
      // The address remains selectable without a mail app.
    }
    message('請複製上方信箱聯絡我們');
  }

  Widget _choices() => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      FilledButton(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 56),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
        onPressed: widget.accept,
        child: const Text(
          '我已閱讀並同意，開始使用',
          textAlign: TextAlign.center,
          style: _label,
        ),
      ),
      if (!FamilyCloud.available) ...[
        const SizedBox(height: 6),
        TextButton(
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 48),
            foregroundColor: AppColors.ocean,
          ),
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const HomePage(useFamilySettings: false),
            ),
          ),
          child: const Text(
            '暫不連接雲端，使用單人模式',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    ],
  );

  Widget _controls() => _Group(
    children: [
      if (widget.location case final loc? when widget.role == PrivacyRole.elder)
        ListenableBuilder(
          listenable: loc,
          builder: (_, _) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    _Badge(
                      loc.active
                          ? Icons.location_on_rounded
                          : Icons.location_off_outlined,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        loc.active
                            ? '正在共享位置'
                            : loc.needsStop
                            ? '等待確認停止共享'
                            : '未共享即時位置',
                        style: _label,
                      ),
                    ),
                  ],
                ),
                if (loc.needsStop) ...[
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: busy || loc.busy ? null : loc.stop,
                    child: const Text('停止共享'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ValueListenableBuilder<bool>(
        valueListenable: allowLearning,
        builder: (_, value, _) => SwitchListTile(
          contentPadding: const EdgeInsets.fromLTRB(18, 8, 12, 8),
          title: const Text('允許本機個人化學習', style: _label),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              widget.role == PrivacyRole.elder
                  ? '改善聯絡人比對與操作指令。家人端也要開啟才會生效。'
                  : '改善聯絡人比對與已確認的操作指令，紀錄只存在這支手機。',
              style: _note,
            ),
          ),
          value: value,
          onChanged: busy ? null : _toggleLearning,
        ),
      ),
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
        leading: const Icon(Icons.history_rounded, color: AppColors.ocean),
        title: const Text(
          '清除本機排序學習紀錄',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: busy ? null : _clearHistory,
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final first = widget.accept != null;
    final pinned =
        first &&
        MediaQuery.sizeOf(context).height >= 540 &&
        MediaQuery.textScalerOf(context).scale(16) <= 24;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        backgroundColor: AppColors.bone,
        appBar: AppBar(
          centerTitle: true,
          scrolledUnderElevation: 0,
          title: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              first ? '安心 BAN 隱私權政策' : '隱私權與資料管理',
              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
            ),
          ),
        ),
        bottomNavigationBar: pinned
            ? DecoratedBox(
                decoration: const BoxDecoration(
                  color: AppColors.card,
                  border: Border(top: BorderSide(color: _line)),
                ),
                child: SafeArea(
                  top: false,
                  child: Align(
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 600),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                        child: _choices(),
                      ),
                    ),
                  ),
                ),
              )
            : null,
        body: SafeArea(
          bottom: !pinned,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 28),
                children: [
                  if (first)
                    const Padding(
                      padding: EdgeInsets.fromLTRB(4, 6, 4, 0),
                      child: Text(
                        '語音在手機上辨識，最近一段錄音會留在手機裡。撥號學習預設關閉，分享位置前會先請你確認。\n\n使用單人模式，不用登入或與家人配對。',
                        style: TextStyle(
                          fontSize: 16,
                          height: 1.65,
                          color: AppColors.ink,
                        ),
                      ),
                    ),
                  if (!first && widget.role.managesLearning) ...[
                    const _Section('這支手機的設定'),
                    _controls(),
                  ],
                  const _Section('資料如何使用'),
                  _Group(
                    children: [
                      for (final entry in policy.entries)
                        ExpansionTile(
                          key: PageStorageKey(entry.key),
                          tilePadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 4,
                          ),
                          childrenPadding: const EdgeInsets.fromLTRB(
                            18,
                            0,
                            18,
                            20,
                          ),
                          shape: const Border(),
                          collapsedShape: const Border(),
                          leading: _Badge(
                            _icons[entry.key] ?? Icons.info_outline,
                          ),
                          title: Text(entry.key, style: _label),
                          children: [
                            Text(
                              entry.value,
                              style: const TextStyle(
                                fontSize: 16,
                                height: 1.75,
                                color: AppColors.ink,
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                  const _Section('需要協助嗎？'),
                  _Group(
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text(
                              '隱私權問題或刪除申請，請聯絡安心 BAN 團隊。',
                              style: _note,
                            ),
                            const SizedBox(height: 6),
                            const SelectableText(
                              privacyEmail,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: AppColors.ocean,
                              ),
                            ),
                            const SizedBox(height: 14),
                            OutlinedButton.icon(
                              onPressed: busy ? null : _contact,
                              icon: const Icon(Icons.mail_outline_rounded),
                              label: const Text('聯絡團隊'),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, 48),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (!first && id != null) ...[
                    const _Section('帳號管理'),
                    _Group(
                      children: [
                        ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          onTap: busy ? null : () => run(remove),
                          leading: const Icon(
                            Icons.delete_outline_rounded,
                            color: Color(0xffa53829),
                          ),
                          title: const Text(
                            '刪除帳號與相關資料',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 17,
                              color: Color(0xffa53829),
                            ),
                          ),
                          subtitle: const Text('確認刪除後無法復原', style: _note),
                          trailing: const Icon(Icons.chevron_right_rounded),
                        ),
                      ],
                    ),
                  ],
                  if (first && !pinned) ...[
                    const SizedBox(height: 24),
                    _choices(),
                  ],
                  if (busy) const LinearProgressIndicator(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const _line = Color(0xFFE1EAE4);
const _label = TextStyle(
  fontSize: 17,
  fontWeight: FontWeight.w700,
  height: 1.4,
);
const _note = TextStyle(fontSize: 15, height: 1.6, color: Color(0xff48615b));
const _icons = {
  '語音與相機': Icons.mic_none_rounded,
  '通訊錄與撥號': Icons.contacts_outlined,
  '帳號與配對': Icons.people_outline_rounded,
  '位置與求助': Icons.place_outlined,
  '其他應用程式': Icons.open_in_new_rounded,
  '保存與刪除': Icons.inventory_2_outlined,
};

class _Section extends StatelessWidget {
  const _Section(this.title);
  final String title;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 24, 4, 12),
    child: Semantics(
      header: true,
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w800,
          color: AppColors.ink,
        ),
      ),
    ),
  );
}

class _Badge extends StatelessWidget {
  const _Badge(this.icon);
  final IconData icon;
  @override
  Widget build(BuildContext context) => Container(
    width: 38,
    height: 38,
    decoration: BoxDecoration(
      color: const Color(0xffeaf5ef),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Icon(icon, color: AppColors.leaf, size: 22),
  );
}

class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.card,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(20),
      side: const BorderSide(color: _line),
    ),
    child: Column(
      children: [
        for (final (i, child) in children.indexed) ...[
          if (i > 0)
            const Divider(height: 1, indent: 18, endIndent: 18, color: _line),
          child,
        ],
      ],
    ),
  );
}

class AccountDeletionDialog extends StatefulWidget {
  const AccountDeletionDialog({
    super.key,
    required this.name,
    required this.permanent,
  });
  final String name;
  final bool permanent;

  @override
  State<AccountDeletionDialog> createState() => _AccountDeletionDialogState();
}

class _AccountDeletionDialogState extends State<AccountDeletionDialog> {
  bool matched = false;
  @override
  Widget build(BuildContext context) => ConfirmationDialog(
    destructive: true,
    icon: widget.permanent
        ? Icons.delete_forever_rounded
        : Icons.person_remove_outlined,
    title: widget.permanent ? '永久刪除帳號？' : '刪除帳號與資料？',
    description: widget.permanent
        ? '將永久刪除${widget.name}及相關資料。刪除後無法復原。'
        : '${widget.name}\n\n將解除所有配對，刪除帳號、設定、位置、通知及稱謂請求，並清除本機錄音、住址、緊急聯絡人、稱謂、草稿和學習紀錄。\n\n其他家人的帳號會保留。若解除最後一位長輩的配對，家庭共用設定也會清除。',
    confirmLabel: widget.permanent ? '永久刪除' : '下一步',
    confirmEnabled: !widget.permanent || matched,
    options: widget.permanent
        ? Padding(
            padding: const EdgeInsets.only(top: 22),
            child: TextField(
              autofocus: true,
              textAlign: TextAlign.center,
              decoration: InputDecoration(
                labelText: '請輸入「刪除」',
                floatingLabelBehavior: FloatingLabelBehavior.always,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: const BorderSide(
                    color: Color(0xffa53829),
                    width: 2,
                  ),
                ),
                floatingLabelStyle: const TextStyle(color: Color(0xffa53829)),
              ),
              onChanged: (value) =>
                  setState(() => matched = value.trim() == '刪除'),
            ),
          )
        : null,
  );
}
