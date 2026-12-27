import 'privacy_page.dart';
import 'home_screen_widget.dart';
import 'reminder_schedule.dart';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'welcome_page.dart';

import 'app_feedback.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'confirmation_dialog.dart';
import 'family_cloud.dart';
import 'contact_matcher.dart';
import 'live_location.dart';
import 'phone_actions.dart';
import 'place.dart';
import 'family_demo.dart';
import 'family_demo_store.dart';
import 'elder_draft_store.dart';
import 'pairing_confirmation.dart';
import 'voice_command.dart';

class FamilyDashboard extends StatefulWidget {
  const FamilyDashboard({super.key, this.cloud});
  final FamilyCloud? cloud;
  @override
  State<FamilyDashboard> createState() => _FamilyDashboardState();
}

class _FamilyDashboardState extends State<FamilyDashboard>
    with WidgetsBindingObserver {
  late final cloud = widget.cloud ?? FamilyCloud();
  final drafts = ElderDraftStore();
  List<Map<String, dynamic>> links = [];
  Map<String, int> versions = {};
  Map<String, Map<String, dynamic>> sosAlerts = {};
  final resolvingAlerts = <String>{};
  bool loading = true;
  bool busy = false;
  String? error;
  Timer? timer;
  StreamSubscription<void>? widgetTaps;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widgetTaps = createHomeScreenWidget()?.tapped.listen(
      (_) => unawaited(refresh()),
    );
    unawaited(refresh());
    timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(refresh());
      }
    });
  }

  @override
  void dispose() {
    unawaited(widgetTaps?.cancel());
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  Future<void>? activeRefresh;
  Future<void> refresh() => activeRefresh ??= loadLinks()
      .then((_) => loadSosAlerts())
      .then((_) => openWidgetTarget())
      .then((_) => checkPairingRequests())
      .whenComplete(() => activeRefresh = null);

  Future<void> loadSosAlerts() async {
    if (!mounted || !cloud.hasFamilyAccount) return;
    final owner = cloud.user;
    try {
      final alerts = await cloud.client
          .from('family_sos_alerts')
          .select()
          .timeout(const Duration(seconds: 8));
      if (!mounted || cloud.user != owner) return;
      setState(() {
        sosAlerts = {
          for (final alert in alerts) alert['link_id'] as String: alert,
        };
      });
    } catch (_) {
      if (mounted && sosAlerts.isNotEmpty) setState(() => sosAlerts = {});
    }
  }

  Future<void> _resolveSos(String link, String sentAt) async {
    if (resolvingAlerts.contains(link)) return;
    setState(() => resolvingAlerts.add(link));
    try {
      final resolved = await cloud.client.rpc<bool>(
        'resolve_family_sos',
        params: {'p_link': link, 'p_sent_at': sentAt},
      );
      await activeRefresh;
      if (!mounted) return;
      if (resolved && sosAlerts[link]?['sent_at'] == sentAt) {
        setState(() => sosAlerts.remove(link));
      }
      if (resolved) showAppFeedback(context, '已標為已解決');
      await refresh();
    } catch (_) {
      if (mounted) showAppFeedback(context, '無法標為已解決，請稍後再試');
    } finally {
      if (mounted) setState(() => resolvingAlerts.remove(link));
    }
  }

  Widget _sosAlert(String name, Map<String, dynamic> alert) {
    final link = alert['link_id'] as String;
    final timestamp = alert['sent_at'] as String;
    final sentAt = DateTime.parse(timestamp).toLocal();
    return Card(
      child: ListTile(
        leading: const Icon(
          Icons.share_location_outlined,
          color: AppColors.coral,
        ),
        title: Text('$name請你聯絡，已分享位置'),
        subtitle: Text(
          '${MaterialLocalizations.of(context).formatShortDate(sentAt)} '
          '${TimeOfDay.fromDateTime(sentAt).format(context)}',
        ),
        trailing: IconButton(
          tooltip: '標為已解決',
          onPressed: resolvingAlerts.contains(link)
              ? null
              : () => _resolveSos(link, timestamp),
          icon: const Icon(Icons.check_circle_outline, color: AppColors.leaf),
        ),
        onTap: () async {
          final opened = await DevicePhoneActions().openMap(
            Place(
              latitude: (alert['latitude'] as num).toDouble(),
              longitude: (alert['longitude'] as num).toDouble(),
            ),
          );
          if (!opened && mounted) showAppFeedback(context, '無法開啟地圖');
        },
      ),
    );
  }

  Future<void> openWidgetTarget() async {
    if (!mounted ||
        !cloud.hasFamilyAccount ||
        busy ||
        !(ModalRoute.of(context)?.isCurrent ?? false)) {
      return;
    }
    final owner = cloud.user;
    final target = await DeviceHomeScreenWidget.takeFamilyTap();
    if (!mounted || cloud.user != owner || target == null) return;
    if (target == 'pair' && error == null && links.isEmpty) {
      unawaited(invite());
      return;
    }
    final index = links.indexWhere(
      (link) => link['id'] == target && link['owner_id'] == owner,
    );
    if (index < 0) return;
    final link = links[index];
    unawaited(
      Navigator.of(context)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => ElderSettingsPage(
                cloud: cloud,
                link: link,
                name: elderName(link, index),
              ),
            ),
          )
          .then((_) {
            if (mounted) unawaited(refresh());
          }),
    );
  }

  /// True while a pairing request is on screen, so it is not shown twice.
  bool reviewing = false;

  /// An elder may enter the code after the family closed it; ask then.
  Future<void> checkPairingRequests() async {
    if (reviewing || busy || !mounted || !cloud.hasFamilyAccount) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
    final List<PairingRequest> pending;
    try {
      pending = await cloud.pendingPairings().timeout(
        const Duration(seconds: 10),
      );
    } catch (_) {
      return;
    }
    if (pending.isEmpty || reviewing || busy || !mounted) return;
    reviewing = true;
    try {
      await reviewPairingRequest(context, cloud, pending.first);
    } finally {
      reviewing = false;
    }
    if (mounted) await loadLinks();
  }

  Future<void> manualRefresh() async {
    await refresh();
    if (mounted && cloud.hasFamilyAccount) {
      showAppFeedback(context, error ?? '長輩清單已更新');
    }
  }

  Future<void> loadLinks() async {
    if (!cloud.hasFamilyAccount) return;
    final owner = cloud.user!;
    try {
      final result = await cloud.links().timeout(const Duration(seconds: 10));
      final owned = result.where((e) => e['owner_id'] == owner).toList();
      final snapshots = await cloud.elderSnapshots().timeout(
        const Duration(seconds: 10),
      );
      if (!mounted || cloud.user != owner) return;
      await drafts.prune(owner, owned.map((e) => e['id'] as String).toSet());
      if (!mounted || cloud.user != owner) return;
      await DeviceHomeScreenWidget.setFamilyWidget([
        for (final (index, link) in owned.take(2).indexed)
          {'id': link['id'] as String, 'name': elderName(link, index)},
      ]);
      if (!mounted || cloud.user != owner) return;
      setState(() {
        links = owned;
        versions = {
          for (final s in snapshots)
            s['link_id'] as String: (s['revision'] as num).toInt(),
        };
        error = null;
      });
    } catch (_) {
      if (mounted) setState(() => error = '暫時無法讀取長輩清單，請稍後重試');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> invite() async {
    setState(() => busy = true);
    try {
      final code = await cloud.invite();
      if (!mounted) return;
      final request = await showDialog<PairingRequest>(
        context: context,
        builder: (_) => InvitationCodeDialog(code: code, cloud: cloud),
      );
      if (request != null && mounted) {
        reviewing = true;
        try {
          await reviewPairingRequest(context, cloud, request);
        } finally {
          reviewing = false;
        }
      }
      await refresh();
    } catch (_) {
      if (mounted) {
        showAppFeedback(context, '無法產生配對碼，請稍後重試');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget addButton() => IconButton.filled(
    tooltip: '新增長輩，產生配對碼',
    style: IconButton.styleFrom(
      shape: const CircleBorder(),
      minimumSize: const Size.square(68),
    ),
    icon: const Icon(Icons.add_rounded, size: 38),
    onPressed: busy ? null : invite,
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('安心BAN'),
      actions: [
        PrivacyButton(role: PrivacyRole.family, enabled: !busy),
        IconButton(
          tooltip: '重新整理',
          onPressed: manualRefresh,
          icon: const Icon(Icons.refresh),
        ),
        PopupMenuButton<bool>(
          tooltip: '更多操作',
          enabled: !busy,
          icon: const Icon(Icons.more_horiz_rounded),
          position: PopupMenuPosition.under,
          offset: const Offset(-8, 4),
          color: AppColors.card,
          surfaceTintColor: Colors.transparent,
          elevation: 4,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),

          itemBuilder: (_) => const [
            PopupMenuItem(
              value: false,
              child: Row(
                children: [
                  Icon(Icons.switch_account_outlined, color: AppColors.ocean),
                  SizedBox(width: 12),
                  Text('返回身分選擇'),
                ],
              ),
            ),
            PopupMenuDivider(height: 1),
            PopupMenuItem(
              value: true,
              child: Row(
                children: [
                  Icon(Icons.logout_rounded, color: AppColors.ink),
                  SizedBox(width: 12),
                  Text('登出家人帳號'),
                ],
              ),
            ),
          ],
          onSelected: (logout) async {
            if (!logout) {
              final navigator = Navigator.of(context);
              if (navigator.canPop()) {
                await navigator.maybePop();
              } else {
                await navigator.pushReplacement(
                  MaterialPageRoute<void>(builder: (_) => const WelcomePage()),
                );
              }
              return;
            }
            final confirmed = await showDialog<bool>(
              context: context,
              builder: (_) => const ConfirmationDialog(
                title: '登出家人帳號？',
                description: '下次管理長輩設定時需要重新登入。',
                icon: Icons.logout,
              ),
            );
            if (confirmed != true || !mounted) return;
            final navigator = Navigator.of(this.context);
            setState(() => busy = true);
            try {
              await drafts.prune(cloud.user!, {});
              await FamilyDemoStore().write('pending', []);
              await FamilyDemoStore().write('applied', []);
              await cloud.client.auth.signOut(scope: SignOutScope.local);
              await DeviceHomeScreenWidget.setFamilyWidget(null);
              if (navigator.mounted) {
                navigator.pushAndRemoveUntil(
                  MaterialPageRoute<void>(builder: (_) => const WelcomePage()),
                  (_) => false,
                );
              }
            } catch (_) {
              if (mounted) {
                showAppFeedback(this.context, '登出未完成，請再試一次');
              }
            } finally {
              if (mounted) setState(() => busy = false);
            }
          },
        ),
      ],
    ),
    floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
    floatingActionButton: loading ? null : addButton(),
    body: loading
        ? const Center(child: CircularProgressIndicator())
        : RefreshIndicator(
            onRefresh: manualRefresh,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 20, 12, 110),
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                const Text(
                  '我的長輩',
                  style: TextStyle(fontSize: 30, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 20),
                for (final (index, link) in links.indexed)
                  if (sosAlerts[link['id']] case final alert?)
                    _sosAlert(elderName(link, index), alert),
                if (error != null) Text(error!),
                if (links.isEmpty && error == null)
                  Card(
                    color: AppColors.celadon,
                    elevation: 0,
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        children: [
                          const Icon(
                            Icons.diversity_1_outlined,
                            size: 64,
                            color: AppColors.leaf,
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            '新增第一位長輩',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                for (final (index, link) in links.indexed)
                  Card(
                    color: AppColors.card,
                    margin: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                    elevation: 3,
                    shadowColor: AppColors.ink.withValues(alpha: 0.22),
                    surfaceTintColor: Colors.transparent,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 136),
                      child: ListTile(
                        minTileHeight: 136,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 24,
                        ),
                        leading: const CircleAvatar(
                          backgroundColor: AppColors.celadon,
                          child: Icon(Icons.person, color: AppColors.leaf),
                        ),
                        title: Text(
                          elderName(link, index),
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 22,
                          ),
                        ),
                        subtitle: Text(
                          (versions[link['id']] ?? 0) == 0
                              ? '尚未設定'
                              : link['applied_revision'] == versions[link['id']]
                              ? '設定已同步'
                              : '等待同步',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () async {
                          await Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => ElderSettingsPage(
                                cloud: cloud,
                                link: link,
                                name: elderName(link, index),
                              ),
                            ),
                          );
                          await refresh();
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),
  );
}

String elderName(Map<String, dynamic> link, int index) {
  final name = (link['display_name'] as String? ?? '').trim();
  return name.isEmpty ? '長輩 ${index + 1}' : name;
}

class ElderSettingsPage extends StatefulWidget {
  const ElderSettingsPage({
    super.key,
    required this.link,
    required this.name,
    this.cloud,
  });
  final FamilyCloud? cloud;
  final Map<String, dynamic> link;
  final String name;
  @override
  State<ElderSettingsPage> createState() => _ElderSettingsPageState();
}

class _ElderSettingsPageState extends State<ElderSettingsPage>
    with WidgetsBindingObserver {
  late final cloud = widget.cloud ?? FamilyCloud();
  final drafts = ElderDraftStore();
  final pins = FamilyDemoStore();
  late final String owner = widget.link['owner_id'] as String;
  late final String linkId = widget.link['id'] as String;
  late String name = widget.name;
  List<Map<String, String>> entries = [];
  List<Map<String, String>> published = [];
  int revision = 0;
  bool loading = true, busy = false, unlocked = false;
  String? error;
  String? feedback;
  Timer? feedbackTimer;

  void showFeedback(String message) {
    feedbackTimer?.cancel();
    if (category == 'personal') {
      if (feedback != null) setState(() => feedback = null);
      showAppFeedback(context, message);
      return;
    }
    setState(() => feedback = message);
    feedbackTimer = Timer(Duration(seconds: message.length > 30 ? 6 : 3), () {
      if (mounted) setState(() => feedback = null);
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(load());
  }

  @override
  void dispose() {
    feedbackTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      setState(() => unlocked = false);
    }
  }

  Future<void> load({bool discardDraft = false}) async {
    try {
      final remote = await cloud
          .elderSnapshot(linkId)
          .timeout(const Duration(seconds: 10));
      if (remote == null) throw StateError('Unlinked');
      final draft = discardDraft ? null : await drafts.read(owner, linkId);
      if (!mounted) return;
      setState(() {
        published = (remote['entries'] as List)
            .map((e) => Map<String, String>.from(e as Map))
            .toList();
        entries = draft == null
            ? [...published]
            : (draft['entries'] as List)
                  .map((e) => Map<String, String>.from(e as Map))
                  .toList();
        revision = ((draft ?? remote)['revision'] as num).toInt();
        error = null;
      });
      if (discardDraft) await drafts.save(owner, linkId, entries, revision);
    } catch (_) {
      if (mounted) setState(() => error = '無法讀取設定，請確認網路及配對狀態');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<bool> unlock() async {
    if (unlocked) return true;
    final exists = await pins.hasPin();
    if (!mounted) return false;
    final pin = await showDialog<String>(
      context: context,
      builder: (_) => FamilyPinDialog(create: !exists),
    );
    if (pin == null) return false;
    if (!exists) await pins.setPin(pin);
    final ok = await pins.unlock(pin);
    if (mounted) {
      setState(() => unlocked = ok);
      if (!ok) showFeedback('PIN 不正確或已暫時鎖定');
    }
    return ok && mounted;
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) showFeedback('操作未完成，請重試；若雲端已更新，請先重新載入');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save(List<Map<String, String>> next) async {
    await drafts.save(owner, linkId, next, revision);
    if (mounted) setState(() => entries = next);
  }

  bool? learning;
  List<Map<String, dynamic>> requests = [];

  Future<void> refreshLearning() async {
    if (!await unlock() || !mounted) return;
    final settings = await cloud.client
        .from('family_call_preferences')
        .select('enabled')
        .eq('link_id', linkId)
        .maybeSingle();
    final pending = await cloud.client
        .from('family_alias_requests')
        .select()
        .eq('link_id', linkId)
        .order('created_at');
    if (!mounted || !unlocked) return;
    setState(() {
      learning = settings?['enabled'] as bool? ?? true;
      requests = pending;
    });
  }

  Future<void> changeLearning(bool? enabled) async {
    if (enabled == null &&
        !await confirm(
          '清除$name的排序紀錄？',
          '長輩下次同步時會清除本機撥號偏好、發音與操作指令學習。已發布的聯絡人與綽號會保留。',
        )) {
      return;
    }
    if (!mounted || !await unlock()) return;
    await cloud.client.rpc(
      'set_call_learning',
      params: {'p_link': linkId, 'p_enabled': enabled},
    );
    if (!mounted) return;
    if (enabled != null) setState(() => learning = enabled);
    showFeedback('已送出，等待$name同步');
  }

  Future<void> closeRequest(Map<String, dynamic> request) async {
    if (!await confirm(
      '結束「${request['phrase']}」的請求？',
      '這只會移除請求。修改聯絡人後，請記得發布草稿。',
    )) {
      return;
    }
    if (!mounted || !await unlock()) return;
    await cloud.client
        .from('family_alias_requests')
        .delete()
        .eq('link_id', linkId)
        .eq('id', request['id']);
    if (mounted) setState(() => requests.remove(request));
  }

  Widget personalization() {
    final ready = unlocked && learning != null;
    const heading = TextStyle(
      fontSize: 19,
      fontWeight: FontWeight.w700,
      color: AppColors.ink,
    );
    const note = TextStyle(
      fontSize: 16,
      height: 1.45,
      color: Color(0xff536561),
    );
    Widget group(List<Widget> children) => Material(
      color: AppColors.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: Color(0xffdce7e0)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
    if (!ready) {
      return group([
        ListTile(
          contentPadding: const EdgeInsets.all(18),
          leading: const Icon(Icons.lock_outline, color: AppColors.leaf),
          title: const Text('解鎖個人化管理', style: heading),
          subtitle: const Text('使用家人 PIN 查看設定與請求', style: note),
          trailing: const Icon(Icons.chevron_right),
          onTap: busy ? null : () => run(refreshLearning),
        ),
      ]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        group([
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 18,
              vertical: 10,
            ),
            title: const Text('個人化學習', style: heading),
            subtitle: Text(
              learning! ? '改善聯絡人排序、發音比對與操作指令' : '已暫停記錄與個人化比對',
              style: note,
            ),
            value: learning!,
            onChanged: busy
                ? null
                : (value) => run(() => changeLearning(value)),
          ),
          const Divider(height: 1, indent: 18, endIndent: 18),
          ListTile(
            leading: const Icon(Icons.contacts_outlined, color: AppColors.leaf),
            title: const Text(
              '聯絡人與綽號',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 17),
            ),
            subtitle: const Text('修改後請發布草稿', style: note),
            trailing: const Icon(Icons.chevron_right),
            onTap: busy ? null : () => setState(() => category = 'contact'),
          ),
        ]),
        const SizedBox(height: 20),
        Row(
          children: [
            const Expanded(child: Text('待協助的稱謂', style: heading)),
            IconButton(
              tooltip: '重新整理',
              icon: const Icon(Icons.refresh_rounded, color: AppColors.leaf),
              onPressed: busy ? null : () => run(refreshLearning),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (requests.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: const Color(0xffe7f3eb),
              borderRadius: BorderRadius.circular(18),
            ),
            child: const Row(
              children: [
                Icon(Icons.check_circle_outline, color: AppColors.leaf),
                SizedBox(width: 12),
                Expanded(child: Text('目前沒有待處理的請求', style: note)),
              ],
            ),
          ),
        for (final request in requests)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: group([
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 6),
                child: Text('「${request['phrase']}」', style: heading),
              ),
              if (request['contact_name'] != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Text(
                    "長輩選擇：${request['contact_name']}\n${request['contact_number']}",
                    style: note,
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    TextButton.icon(
                      icon: const Icon(Icons.person_add_alt_1_outlined),
                      label: const Text('設定聯絡人'),
                      onPressed: busy
                          ? null
                          : () => run(() => assignRequest(request)),
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => run(() => closeRequest(request)),
                      child: const Text('結束請求'),
                    ),
                  ],
                ),
              ),
            ]),
          ),
        const SizedBox(height: 28),
        const Divider(height: 1),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text(
            '清除排序學習紀錄',
            style: TextStyle(
              color: Color(0xffa43c31),
              fontWeight: FontWeight.w600,
              fontSize: 17,
            ),
          ),
          subtitle: const Text('保留已發布的聯絡人與綽號', style: note),
          trailing: const Icon(Icons.history_rounded, color: Color(0xffa43c31)),
          onTap: busy ? null : () => run(() => changeLearning(null)),
        ),
      ],
    );
  }

  Future<void> assignRequest(Map<String, dynamic> request) async {
    final phrase = request['phrase'] as String;
    final number = request['contact_number'] as String?;
    if (number != null) {
      final match = entries.indexWhere(
        (e) =>
            e['kind'] == 'contact' && asDialed(e['value']!) == asDialed(number),
      );
      await edit('contact', match < 0 ? null : match, phrase, request);
      return;
    }
    final index = await showDialog<int>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text('「$phrase」是誰？'),
        children: [
          ListTile(
            title: const Text('新增聯絡人'),
            leading: const Icon(Icons.add),
            onTap: () => Navigator.pop(dialog, -1),
          ),
          for (final (i, entry) in entries.indexed)
            if (entry['kind'] == 'contact')
              ListTile(
                title: Text(entry['label']!),
                subtitle: Text(entry['value']!),
                onTap: () => Navigator.pop(dialog, i),
              ),
        ],
      ),
    );
    if (index == null || !mounted) return;
    await edit('contact', index < 0 ? null : index, phrase, request);
  }

  Future<void> edit(
    String kind, [
    int? index,
    String? phrase,
    Map<String, dynamic>? suggestion,
  ]) async {
    if (!await unlock() || !mounted) return;
    final value = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => FamilyEntryDialog(
        kind: kind,
        heardPhrase: phrase,
        original: phrase == null
            ? (index == null ? null : entries[index])
            : {
                if (index != null)
                  ...entries[index]
                else if (suggestion != null &&
                    suggestion['contact_number'] != null) ...{
                  'label': suggestion['contact_name'] as String,
                  'value': suggestion['contact_number'] as String,
                },
                'aliases': {
                  if (index != null)
                    ...entries[index]['aliases']!.split(RegExp('[,，]')),
                  phrase,
                }.where((a) => a.trim().isNotEmpty).join('，'),
              },
      ),
    );
    if (value == null || !await unlock()) return;
    if (kind == 'place') {
      Set<String> keys(Map<String, String> e) => {
        normalizeTranscript(e['label']!),
        ...e['aliases']!.split(RegExp('[,，]')).map(normalizeTranscript),
      }..remove('');
      for (final (i, existing) in entries.indexed) {
        if (i != index &&
            existing['kind'] == 'place' &&
            keys(existing).intersection(keys(value)).isNotEmpty) {
          if (mounted) showFeedback('此長輩已有相同地點名稱或別名');
          return;
        }
      }
    }
    // Keep the request IDs in the local draft only. Removing a contact,
    // changing its number or dropping its aliases cancels pending closure.
    if (kind == 'contact') {
      final previous = index == null ? null : entries[index];
      Set<String> names(Map<String, String> row) => {
        row['label']!,
        ...row['aliases']!.split(RegExp('[,，]')).map((a) => a.trim()),
      }..remove('');
      final keepPrevious =
          previous != null &&
          previous['value'] == value['value'] &&
          names(value).containsAll(names(previous));
      final ids = <String>{
        if (keepPrevious) ...?previous['_requests']?.split(','),
        if (suggestion != null) suggestion['id'] as String,
      };
      final corrected = value.remove('_correction');
      final corrections = <String, dynamic>{
        if (keepPrevious && previous['_phonetics'] != null)
          ...jsonDecode(previous['_phonetics']!) as Map<String, dynamic>,
        if (suggestion != null && corrected != null)
          suggestion['id'] as String: corrected,
      };
      corrections.removeWhere(
        (id, word) => !ids.contains(id) || !names(value).contains(word),
      );
      value.remove('_requests');
      value.remove('_phonetics');
      if (ids.isNotEmpty) value['_requests'] = ids.join(',');
      if (corrections.isNotEmpty) value['_phonetics'] = jsonEncode(corrections);
    }
    final next = [...entries];
    if (index == null) {
      next.add(value);
    } else {
      next[index] = value;
    }
    await save(next);
    if (!mounted) return;
    if (suggestion != null) {
      setState(() => category = null);
      showFeedback('已儲存草稿，發布後會自動結案');
    } else {
      showFeedback('已儲存草稿，發佈後會同步給$name');
    }
  }

  Future<bool> confirm(String title, String text) async =>
      await showDialog<bool>(
        context: context,
        builder: (_) => ConfirmationDialog(title: title, description: text),
      ) ??
      false;
  String? category;

  Future<void> publish() async {
    if (!await unlock()) return;
    final ids = <String>{};
    final corrections = <String, dynamic>{};
    final clean = entries.map((row) {
      final copy = Map<String, String>.of(row);
      final phonetics = copy.remove('_phonetics');
      if (phonetics != null) {
        corrections.addAll(jsonDecode(phonetics) as Map<String, dynamic>);
      }
      final pending = copy.remove('_requests');
      if (pending != null) ids.addAll(pending.split(','));
      return copy;
    }).toList();
    revision = ids.isEmpty
        ? await cloud.publishElder(linkId, clean, revision)
        : await cloud.publishAndResolve(
            linkId,
            clean,
            revision,
            ids.toList(),
            corrections: corrections,
          );
    await drafts.save(owner, linkId, clean, revision);
    if (mounted) {
      setState(() {
        entries = clean;
        published = [...clean];
        requests = requests.where((r) => !ids.contains(r['id'])).toList();
      });
      showFeedback('設定已發佈，等待$name同步');
    }
  }

  Future<void> rename() async {
    if (!await unlock() || !mounted) return;
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _NameDialog(name: name),
    );
    if (result == null || !await unlock()) return;
    await cloud.renameElder(linkId, result);
    if (mounted) setState(() => name = result);
  }

  Future<void> unlink() async {
    if (!await unlock() || !mounted) return;
    if (!await confirm(
      '解除與$name的配對？',
      '此長輩的雲端設定及本機草稿會刪除，其他長輩不受影響。長輩手機下次連線會清除同步副本。',
    )) {
      return;
    }
    if (!await unlock()) return;
    await cloud.client.from('family_device_links').delete().eq('id', linkId);
    final active = (await cloud.links())
        .where((e) => e['owner_id'] == owner)
        .map((e) => e['id'] as String)
        .toSet();
    await drafts.prune(owner, active);
    if (mounted && category != null) {
      setState(() => category = null);
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!mounted) return;
    if (active.isEmpty) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => const WelcomePage()),
        (_) => false,
      );
    } else {
      Navigator.pop(context);
    }
  }

  Widget action(
    String label,
    IconData icon,
    Future<void> Function() callback, {
    bool enabled = true,
  }) => Expanded(
    child: TextButton(
      style: TextButton.styleFrom(
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white60,
        padding: const EdgeInsets.symmetric(vertical: 12),
        minimumSize: const Size(48, 64),
      ),
      onPressed: busy || loading || error != null || !enabled
          ? null
          : () => run(callback),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 25),
          const SizedBox(height: 6),
          Text(label),
        ],
      ),
    ),
  );

  Widget section(String kind, String title, IconData icon, Color color) {
    final items = entries.where((e) => e['kind'] == kind);
    final preview = items.take(2).map((e) => e['label']).join('、');
    final count = items.length;
    final personal = kind == 'personal';
    return Card(
      margin: EdgeInsets.zero,
      color: Color.alphaBlend(color.withValues(alpha: .6), Colors.white),
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: busy
            ? null
            : () {
                setState(() => category = kind);
                if (personal) run(refreshLearning);
              },
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon),
                  const Spacer(),
                  if (personal)
                    const Icon(Icons.chevron_right)
                  else
                    Text('$count 筆'),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                ),
              ),
              if (items.isNotEmpty)
                Text(preview, maxLines: 2, overflow: TextOverflow.ellipsis),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: category == null,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && category != null) setState(() => category = null);
    },
    child: Scaffold(
      backgroundColor: AppColors.bone,
      appBar: AppBar(
        backgroundColor: AppColors.bone,
        title: Text(
          category == null
              ? '安心BAN'
              : category == 'personal'
              ? '個人化管理'
              : category == 'contact'
              ? '聯絡人與綽號'
              : category == 'place'
              ? '常用地址'
              : '提醒事項',
        ),
        leading: category == null
            ? null
            : IconButton(
                tooltip: '返回分類',
                icon: const Icon(Icons.arrow_back),
                onPressed: () => setState(() => category = null),
              ),
        actions: [
          if (unlocked)
            IconButton(
              tooltip: '鎖定設定',
              onPressed: () => setState(() => unlocked = false),
              icon: const Icon(Icons.lock),
            ),
        ],
      ),
      bottomNavigationBar: category == 'personal'
          ? null
          : SafeArea(
              top: false,
              minimum: const EdgeInsets.fromLTRB(20, 6, 20, 10),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: category != null
                    ? SizedBox(
                        width: double.infinity,
                        height: 80,
                        child: Stack(
                          alignment: Alignment.topCenter,
                          children: [
                            Positioned.fill(
                              top: 30,
                              child: ClipPath(
                                clipper: const _AddBarClipper(),
                                child: const ColoredBox(color: AppColors.ocean),
                              ),
                            ),
                            Material(
                              type: MaterialType.transparency,
                              child: IconButton.filled(
                                tooltip: switch (category) {
                                  'contact' => '新增聯絡人與綽號',
                                  'place' => '新增常用地址',
                                  _ => '新增提醒事項',
                                },
                                style: IconButton.styleFrom(
                                  minimumSize: const Size.square(60),
                                  backgroundColor: AppColors.ocean,
                                  foregroundColor: Colors.white,
                                  elevation: 3,
                                  shadowColor: AppColors.ink.withValues(
                                    alpha: 0.28,
                                  ),
                                  shape: const CircleBorder(),
                                ),
                                onPressed: busy || loading || error != null
                                    ? null
                                    : () => run(() => edit(category!)),
                                icon: const Icon(Icons.add_rounded, size: 38),
                              ),
                            ),
                          ],
                        ),
                      )
                    : Material(
                        color: AppColors.ocean,
                        shape: const StadiumBorder(),
                        clipBehavior: Clip.antiAlias,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 4,
                          ),
                          child: Row(
                            children: [
                              action('重載', Icons.refresh_rounded, () async {
                                if (await confirm(
                                  '重新載入設定？',
                                  '未發佈的草稿將被雲端設定取代。',
                                )) {
                                  await load(discardDraft: true);
                                }
                              }),
                              action('改名', Icons.edit_outlined, rename),
                              action(
                                '發布',
                                Icons.cloud_upload_outlined,
                                publish,
                                enabled: !sameFamilySettings(
                                  published,
                                  entries,
                                ),
                              ),
                              action('解除', Icons.link_off_rounded, unlink),
                            ],
                          ),
                        ),
                      ),
              ),
            ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: EdgeInsets.fromLTRB(
                    24,
                    24,
                    24,
                    24 + MediaQuery.paddingOf(context).bottom,
                  ),
                  children: [
                    if (error != null) ...[
                      Text(error!),
                      TextButton(
                        onPressed: () => load(),
                        child: const Text('重試'),
                      ),
                    ] else ...[
                      Row(
                        children: [
                          if (category == null) ...[
                            const CircleAvatar(
                              backgroundColor: AppColors.celadon,
                              child: Icon(
                                Icons.person_outline,
                                color: AppColors.ink,
                              ),
                            ),
                            const SizedBox(width: 12),
                          ],
                          Expanded(
                            child: Text(
                              category == null ? '$name的設定' : '正在設定：$name',
                              style: TextStyle(
                                fontSize: category == null ? 32 : 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        category == 'personal'
                            ? '學習設定會在長輩下次同步時生效'
                            : sameFamilySettings(published, entries)
                            ? '目前沒有未發布的修改'
                            : '有修改尚未發布',
                        style: const TextStyle(color: AppColors.leaf),
                      ),
                      const SizedBox(height: 24),
                      if (category == null) ...[
                        ExpansionTile(
                          leading: const Icon(Icons.location_on_outlined),
                          title: const Text('查看即時位置'),
                          shape: const Border(),
                          collapsedShape: const Border(),
                          children: [
                            FamilyLocationPage(
                              cloud: cloud,
                              linkId: linkId,
                              name: name,
                            ),
                          ],
                        ),
                        LayoutBuilder(
                          builder: (context, constraints) {
                            final width = constraints.maxWidth;
                            final half =
                                width >= 300 &&
                                    MediaQuery.textScalerOf(context)
                                            .scale(19) <=
                                        26
                                ? (width - 12) / 2
                                : width;
                            return Wrap(
                              spacing: 12,
                              runSpacing: 12,
                              children: [
                                SizedBox(
                                  width: half,
                                  child: section(
                                    'contact',
                                    '聯絡人與綽號',
                                    Icons.people_alt_outlined,
                                    AppColors.celadon,
                                  ),
                                ),
                                SizedBox(
                                  width: half,
                                  child: section(
                                    'place',
                                    '常用地址',
                                    Icons.location_on_outlined,
                                    AppColors.mutedTeal,
                                  ),
                                ),
                                SizedBox(
                                  width: width,
                                  child: section(
                                    'reminder',
                                    '提醒事項',
                                    Icons.notifications_none_rounded,
                                    AppColors.teal,
                                  ),
                                ),
                                SizedBox(
                                  width: width,
                                  child: section(
                                    'personal',
                                    '個人化管理',
                                    Icons.tune_rounded,
                                    const Color(0xffb6dbe6),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ] else if (category == 'personal') ...[
                        personalization(),
                      ] else ...[
                        if (!entries.any((e) => e['kind'] == category))
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 32),
                            child: Text('尚未新增設定', textAlign: TextAlign.center),
                          ),
                        for (final (index, entry)
                            in category == 'reminder'
                                ? orderedReminders(entries, DateTime.now()).map(
                                    (entry) => (entries.indexOf(entry), entry),
                                  )
                                : entries.indexed)
                          if (entry['kind'] == category)
                            Card(
                              color: AppColors.card,
                              margin: const EdgeInsets.only(bottom: 10),
                              elevation: 3,
                              shadowColor: AppColors.ink.withValues(
                                alpha: 0.22,
                              ),
                              surfaceTintColor: Colors.transparent,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: ListTile(
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 6,
                                ),
                                leading: CircleAvatar(
                                  backgroundColor: AppColors.celadon,
                                  child: Icon(switch (entry['kind']) {
                                    'contact' => Icons.contact_phone_outlined,
                                    'place' => Icons.location_on_outlined,
                                    _ => Icons.notifications_outlined,
                                  }, color: AppColors.leaf),
                                ),
                                title: Text(
                                  entry['label']!,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 18,
                                  ),
                                ),
                                subtitle: Text(
                                  entry['kind'] == 'reminder'
                                      ? [
                                          ?reminderScheduleLabel(entry),
                                          if (entry['location'] != null)
                                            entry['location']!,
                                          entry['value']!,
                                        ].join('\n')
                                      : entry['kind'] == 'place'
                                      ? entry['value']!
                                      : '${entry['aliases']}\n${entry['value']}',
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onTap: busy
                                    ? null
                                    : () => run(
                                        () => edit(entry['kind']!, index),
                                      ),
                                trailing: IconButton(
                                  tooltip: '移除設定',
                                  icon: const Icon(Icons.delete_outline),
                                  onPressed: busy
                                      ? null
                                      : () => run(() async {
                                          if (await unlock() &&
                                              await confirm(
                                                '刪除「${entry['label']}」？',
                                                '發布後，這項設定也會從長輩端移除。',
                                              ) &&
                                              await unlock()) {
                                            await save(
                                              [...entries]..removeAt(index),
                                            );
                                            if (mounted) {
                                              showFeedback(
                                                '已從草稿刪除「${entry['label']}」',
                                              );
                                            }
                                          }
                                        }),
                                ),
                              ),
                            ),
                      ],
                    ],
                    if (busy) const Center(child: Text('處理中…')),
                  ],
                ),
          TopFeedback(
            message: feedback,
            onClose: () {
              feedbackTimer?.cancel();
              setState(() => feedback = null);
            },
          ),
        ],
      ),
    ),
  );
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.name});
  final String name;
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final input = TextEditingController(text: widget.name);
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  String? error;

  void confirm() {
    final name = input.text.trim();
    if (name.isEmpty) {
      setState(() => error = '請輸入長輩名稱');
      return;
    }
    Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    backgroundColor: AppColors.bone,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
    icon: const CircleAvatar(
      backgroundColor: AppColors.celadon,
      child: Icon(Icons.edit_outlined, color: AppColors.ink),
    ),
    title: const Text('更改長輩名稱'),
    content: TextField(
      autofocus: true,
      controller: input,
      maxLength: 40,
      textInputAction: TextInputAction.done,
      onSubmitted: (_) => confirm(),
      onChanged: (_) {
        if (error != null) setState(() => error = null);
      },
      decoration: InputDecoration(
        labelText: '長輩名稱',
        hintText: '例如：阿公、阿嬤',
        errorText: error,
        filled: true,
        fillColor: AppColors.card,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    actions: [
      Row(
        children: [
          Expanded(
            child: TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FilledButton(onPressed: confirm, child: const Text('確認')),
          ),
        ],
      ),
    ],
  );
}

class _AddBarClipper extends CustomClipper<Path> {
  const _AddBarClipper();

  @override
  Path getClip(Size size) {
    final bar = Offset.zero & size;
    // The 60-pixel button docks on the top edge with a 6-pixel clearance.
    final cutout = Rect.fromCircle(
      center: Offset(size.width / 2, 0),
      radius: 36,
    );
    return Path.combine(
      PathOperation.intersect,
      const StadiumBorder().getOuterPath(bar),
      const CircularNotchedRectangle().getOuterPath(bar, cutout),
    );
  }

  @override
  bool shouldReclip(_AddBarClipper oldClipper) => false;
}
