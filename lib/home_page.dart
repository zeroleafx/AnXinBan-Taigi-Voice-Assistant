import 'privacy_page.dart';

import 'package:connectivity_plus/connectivity_plus.dart';

import 'alias_outbox.dart';
import 'app_feedback.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_theme.dart';
import 'assistant_controller.dart';
import 'bge_guide_retrieval.dart';
import 'call_aliases.dart';
import 'call_feedback.dart';
import 'intent_learning.dart';
import 'breeze_channel.dart';
import 'contact_matcher.dart';
import 'emergency_store.dart';
import 'family_demo_store.dart';
import 'family_cloud.dart';
import 'confirmation_dialog.dart';
import 'live_location.dart';
import 'home_screen_widget.dart';
import 'reminder_notifications.dart';
import 'reminder_schedule.dart';
import 'reminder_sound.dart';
import 'welcome_page.dart';
import 'voice_command.dart';
import 'mic_button.dart';
import 'web_transcription.dart';
import 'phone_actions.dart';
import 'phone_knowledge.dart';
import 'guide_network.dart';
import 'guide_practice.dart';
import 'place.dart';
import 'recording_controller.dart';
import 'sound_table.dart';
import 'speech_model.dart';
import 'taigi_phrases.dart';
import 'taigi_tts_stub.dart' if (dart.library.io) 'taigi_tts_native.dart';
import 'taigi_voice.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    this.recording,
    this.assistant,
    this.model,
    this.voice,
    this.homeScreenWidget,
    this.useFamilySettings = true,
  });

  /// Injected by tests and previews; the device versions are used otherwise.
  final RecordingController? recording;
  final AssistantController? assistant;
  final SpeechModelController? model;

  /// The widget on the phone's home screen. Without it, the device one is
  /// used only when [assistant] is not injected.
  final HomeScreenWidget? homeScreenWidget;

  /// Reads cards aloud. Without it, the device voice is used only when
  /// [assistant] is not injected.
  final TaigiVoice? voice;
  final bool useFamilySettings;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  BreezeChannel? _breeze;
  late final RecordingController _recording;
  late final AssistantController _assistant;
  late final SpeechModelController _model;

  /// Reads each card aloud in Taiwanese; null in tests and where unsupported.
  TaigiVoice? _voice;

  bool _preparingVoice = false;
  bool _deferred = false;
  Timer? _familyTimer;
  bool _syncingFamily = false;
  late final String _learningProfile;
  String? _pairedLink;
  String get _enabledKey => 'learning_enabled.$_learningProfile';

  StreamSubscription<List<ConnectivityResult>>? _aliasNetwork;
  StreamSubscription<List<ConnectivityResult>>? _guideNetworkChanges;
  String? _lastSync;
  String get _queueKey => 'alias_queue.$_learningProfile';
  late final _outbox = AliasOutbox(
    () => SecureAuthStorage.storage.read(key: _queueKey),
    (value) => SecureAuthStorage.storage.write(key: _queueKey, value: value),
    (row) async {
      final cloud = FamilyCloud();
      if (!mounted ||
          cloud.user != _learningProfile ||
          _pairedLink != row['p_link']) {
        throw StateError('Pairing not verified');
      }
      await cloud.client.rpc('deliver_call_alias', params: row);
    },
  );

  Future<bool> _requestAlias(String phrase, ContactEntry? contact) async {
    final link =
        _pairedLink ??
        await FamilyDemoStore().preferences.getString(
          FamilyCloud.linkKey(_learningProfile),
        );
    if (!mounted ||
        link == null ||
        link.isEmpty ||
        FamilyCloud().user != _learningProfile) {
      throw StateError('No active pairing');
    }
    return _outbox.submit(link, phrase.trim(), contact?.name, contact?.number);
  }

  Future<void> _syncLearning(String link, FamilyCloud cloud) async {
    final row = await cloud.client
        .from('family_call_preferences')
        .select()
        .eq('link_id', link)
        .maybeSingle()
        .timeout(const Duration(seconds: 6));
    if (!mounted || cloud.user != _learningProfile || _pairedLink != link) {
      return;
    }
    final prefs = FamilyDemoStore().preferences;
    final resolved = row?['resolved_revision'] as int?;
    final seen = 'resolved.$link';
    if (resolved != null &&
        (cloud.activeElderRevision ?? -1) >= resolved &&
        await prefs.getInt(seen) != resolved &&
        mounted) {
      showAppFeedback(context, '家人已設定撥號稱謂');
      await prefs.setInt(seen, resolved);
    }
    final token = row?['reset_id'] as String?;
    final key = 'learning_reset.$link';
    if (token != null && await prefs.getString(key) != token) {
      _assistant.suspendLearning();
      await _assistant.feedback?.clear();
      await _assistant.intentLearning?.clear();
      await prefs.setString(key, token);
    }
    final enabled = row?['enabled'] as bool? ?? true;
    if (await prefs.getInt(_enabledKey) != (enabled ? 1 : 0)) {
      await prefs.setInt(_enabledKey, enabled ? 1 : 0);
    }
    if (enabled) {
      _assistant.learningEnabled = true;
    } else {
      _assistant.suspendLearning();
    }
    try {
      await _syncPhoneticCorrections(link, cloud);
    } catch (_) {
      // Optional learning delivery can retry on the next sync.
    }
  }

  Future<void> _syncPhoneticCorrections(String link, FamilyCloud cloud) async {
    final feedback = _assistant.feedback;
    if (feedback == null ||
        (_assistant.learningEnabled && _assistant.sounds == null)) {
      return;
    }
    bool active() =>
        mounted && cloud.user == _learningProfile && _pairedLink == link;
    final rows = await cloud.client
        .from('family_phonetic_corrections')
        .select('id, heard, corrected, approved_at')
        .eq('link_id', link)
        .order('id')
        .limit(100)
        .timeout(const Duration(seconds: 6));
    if (!active() || rows.isEmpty) return;
    final through = await feedback.importFamilyCorrections(
      rows,
      _assistant.sounds,
      DateTime.now().toUtc(),
      enabled: () => active() && _assistant.learningEnabled,
    );
    if (through > 0 && active()) {
      await cloud.client
          .rpc(
            'ack_phonetic_corrections',
            params: {'p_link': link, 'p_through': through},
          )
          .timeout(const Duration(seconds: 6));
    }
  }

  LiveLocation? _liveLocation;
  bool _confirmingLocation = false;

  Future<void> _shareLocationFromAssistant() async {
    if (_liveLocation == null) {
      showAppFeedback(context, '請先在支援定位共享的手機上與家人配對');
      return;
    }
    if (_liveLocation!.needsStop) {
      showAppFeedback(context, '已開啟位置共享');
      return;
    }
    await _toggleLocation(share: true);
  }

  Future<void> _stopLocationFromAssistant() async {
    final location = _liveLocation;
    if (location == null || !location.needsStop) {
      showAppFeedback(context, '目前沒有共享位置');
      return;
    }
    await location.stop();
    if (mounted && !location.needsStop) {
      showAppFeedback(context, '已停止共享位置');
    }
  }

  Future<bool> _sendSosLocation(Place place) async {
    if (!widget.useFamilySettings || !FamilyCloud.available) return false;
    return FamilyCloud().client.rpc<bool>(
      'send_family_sos',
      params: {'p_latitude': place.latitude, 'p_longitude': place.longitude},
    );
  }

  Future<void> _toggleLocation({bool share = false}) async {
    final location = _liveLocation;
    if (location == null || location.busy || _confirmingLocation) return;
    if (!share && location.needsStop) {
      await location.stop();
      return;
    }
    if (location.needsStop) return;
    _confirmingLocation = true;
    try {
      var untilStopped = false;
      _voice?.say(locationSharingPrompt);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) => StatefulBuilder(
          builder: (context, setDialogState) => ConfirmationDialog(
            title: '共享即時位置？',
            description:
                '安心 BAN 會持續將你的位置傳到 Supabase，供配對家人查看。切到背景或鎖定螢幕時也會更新。點上方定位圖示可停止。',
            icon: Icons.share_location_outlined,
            options: Padding(
              padding: const EdgeInsets.only(top: 16),
              child: SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('一小時')),
                  ButtonSegment(value: true, label: Text('直到我停止')),
                ],
                selected: {untilStopped},
                onSelectionChanged: (selection) =>
                    setDialogState(() => untilStopped = selection.single),
              ),
            ),
          ),
        ),
      );
      _voice?.stop();
      if (confirmed == true && mounted) {
        await location.start(untilStopped: untilStopped);
        if (mounted && location.active) _voice?.say(locationSharingStarted);
      }
    } finally {
      _confirmingLocation = false;
    }
  }

  void _locationChanged() {
    if (!mounted) return;
    setState(() {});
    if (_liveLocation?.error case final message?) {
      showAppFeedback(context, message);
    }
  }

  HomeScreenWidget? _homeWidget;
  StreamSubscription<void>? _widgetTaps;
  WidgetOffer? _widgetOffer;
  bool _checkingWidget = false;

  /// The widget's speak button was tapped; listening starts once it can.
  bool _listenWhenReady = false;

  @override
  void initState() {
    super.initState();
    if (!FamilyCloud.available || !FamilyCloud().hasFamilyAccount) {
      unawaited(DeviceHomeScreenWidget.setFamilyWidget(null));
    }
    final profile =
        (FamilyCloud.available ? FamilyCloud().user : null) ?? 'local';
    _learningProfile = profile;
    _assistant =
        widget.assistant ??
        AssistantController(
          DevicePhoneActions(),
          store: DeviceEmergencyStore(),
          aliases: CallAliases.device(profile),
          editAlias: widget.useFamilySettings ? null : _editAlias,
          requestAlias: widget.useFamilySettings ? _requestAlias : null,
          feedback: CallFeedback.device(profile),
          intentLearning: IntentLearning.device(profile),
          neuralGuides: BgeGuideRetriever(),
          onShareLocation: widget.useFamilySettings
              ? _shareLocationFromAssistant
              : null,
          onStopSharingLocation: _stopLocationFromAssistant,
          onFamilySos: widget.useFamilySettings ? _sendSosLocation : null,
          usesPairedFamily: widget.useFamilySettings,
          enterHomeAddress: widget.useFamilySettings ? null : _enterHomeAddress,
        );
    if (widget.assistant == null) {
      _applyConsent();
      allowLearning.addListener(_applyConsent);
    }
    _voice = widget.voice;
    if (widget.assistant == null) {
      // Until the table is read, names must match as written.
      unawaited(SoundTable.load().then((table) => _assistant.sounds = table));
      if (widget.useFamilySettings) {
        _assistant.suspendLearning();
        unawaited(_initializeFamilySettings(restoreLearning: true));
      }
      final synthesizer = _voice == null ? createTaigiSynthesizer() : null;
      final player = _voice == null ? createVoicePlayer() : null;
      if (synthesizer != null && player != null) {
        _voice = TaigiVoice(_assistant, synthesizer, player);
      }
    }
    _recording = widget.recording ?? _deviceRecording();
    _model = widget.model ?? SpeechModelController(_breeze);
    _recording.onTranscript = _onTranscript;
    _recording.addListener(_refresh);
    _recording.addListener(_recordingChanged);
    _assistant.addListener(_refresh);
    _assistant.addListener(_replyChanged);
    _voice?.addListener(_refresh);
    if (_voice case final voice? when widget.voice == null) {
      unawaited(_restoreVoice(voice));
    }
    _model.addListener(_modelChanged);
    unawaited(_model.refresh());
    _homeWidget =
        widget.homeScreenWidget ??
        (widget.assistant == null ? createHomeScreenWidget() : null);
    if (_homeWidget case final home?) {
      _widgetTaps = home.tapped.listen((_) => unawaited(_takeWidgetTap()));
      unawaited(_takeWidgetTap());
      unawaited(_checkWidgetOffer());
    }
    WidgetsBinding.instance.addObserver(this);
    if (widget.assistant == null && !kIsWeb) {
      _guideNetworkChanges = Connectivity().onConnectivityChanged.listen((_) {
        if (mounted &&
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed &&
            _assistant.outcome?.guideNetworkAware == true) {
          unawaited(_assistant.refreshGuideNetwork(reconsiderManual: true));
        }
      }, onError: (Object _) {});
    }
    if (widget.useFamilySettings &&
        widget.assistant == null &&
        FamilyCloud.available) {
      if (LiveLocation.supported) {
        _liveLocation = LiveLocation(FamilyCloud())
          ..addListener(_locationChanged);
        unawaited(_liveLocation?.restore());
      }
      unawaited(_syncFamily());
      _aliasNetwork = Connectivity().onConnectivityChanged.listen((states) {
        if (states.any((state) => state != ConnectivityResult.none)) {
          unawaited(_syncFamily());
        }
      }, onError: (Object _) {});
      _familyTimer = Timer.periodic(
        const Duration(seconds: 30),
        (_) => unawaited(_syncFamily()),
      );
    }
  }

  Future<void> _syncFamily() async {
    if (_syncingFamily ||
        !mounted ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        _assistant.working) {
      return;
    }
    _syncingFamily = true;
    try {
      final cloud = FamilyCloud();
      final paired = await cloud.pull().timeout(const Duration(seconds: 10));
      if (!mounted || cloud.user != _learningProfile) return;
      if (!paired) {
        _pairedLink = null;
        unawaited(_outbox.prune(null).catchError((Object _) {}));
        unawaited(_liveLocation?.stop());
        unawaited(_recording.cancel());
        _voice?.stop();
        await chooseMode();
      } else {
        await _initializeFamilySettings();
        final link = cloud.activeElderLink;
        if (link != null && mounted && cloud.user == _learningProfile) {
          _pairedLink = link;
          unawaited(
            _outbox
                .prune(link)
                .then((_) => _outbox.flush(link))
                .catchError((Object _) => false),
          );
          await _syncLearning(link, cloud);
          if (mounted) _lastSync = TimeOfDay.now().format(context);
        }
      }
    } catch (_) {
    } finally {
      _syncingFamily = false;
    }
  }

  final _reminders = ValueNotifier<List<Map<String, String>>>([]);

  void _showReminders() {
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        backgroundColor: AppColors.bone,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        child: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '家人提醒',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: AppColors.ink,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '關閉',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              if (_lastSync != null) Text('上次同步設定　$_lastSync'),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: ListenableBuilder(
                    listenable: Listenable.merge([_reminders, _voice]),
                    builder: (_, _) => _reminders.value.isEmpty
                        ? const Text('目前沒有家人發布的提醒事項')
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final entry in orderedReminders(
                                _reminders.value,
                                DateTime.now(),
                              ))
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: Card(
                                    margin: EdgeInsets.zero,
                                    color: AppColors.card,
                                    elevation: 2,
                                    clipBehavior: Clip.antiAlias,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: ListTile(
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 12,
                                          ),
                                      leading: const Icon(
                                        Icons.notifications_outlined,
                                        color: AppColors.leaf,
                                      ),
                                      trailing:
                                          !(_voice?.enabled ?? false) ||
                                              (entry['value'] ?? '')
                                                  .trim()
                                                  .isEmpty
                                          ? null
                                          : const Icon(
                                              Icons.volume_up_outlined,
                                              color: AppColors.leaf,
                                              semanticLabel: '台語朗讀說明',
                                            ),
                                      onTap:
                                          !(_voice?.enabled ?? false) ||
                                              (entry['value'] ?? '')
                                                  .trim()
                                                  .isEmpty
                                          ? null
                                          : () =>
                                                _readReminder(entry['value']!),
                                      title: Text(
                                        entry['label'] ?? '',
                                        style: const TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      subtitle: Text(
                                        [
                                          if ((entry['value'] ?? '').isNotEmpty)
                                            entry['value']!,
                                          ?reminderScheduleLabel(entry),
                                          if ((entry['location'] ?? '')
                                              .isNotEmpty)
                                            entry['location']!,
                                        ].join('\n'),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _initializeFamilySettings({bool restoreLearning = false}) async {
    try {
      if (restoreLearning) {
        final cached = await FamilyDemoStore().preferences.getInt(_enabledKey);
        if (mounted && _pairedLink == null) {
          _assistant.learningEnabled = cached == 1;
        }
      }
      final entries = await FamilyDemoStore().read('applied');
      if (!mounted) return;
      unawaited(ReminderNotifications.sync(entries));
      _reminders.value = entries
          .where((entry) => entry['kind'] == 'reminder')
          .toList();
      _assistant.familyContacts.clear();
      _assistant.familyPlaces.clear();
      _assistant.homeAddresses.clear();
      for (final entry in entries) {
        final aliases = (entry['aliases'] ?? '')
            .split(RegExp('[,，]'))
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();
        if (entry['kind'] == 'contact') {
          _assistant.familyContacts.add(
            ContactEntry(
              name: entry['label']!,
              numbers: [entry['value']!],
              aliases: aliases,
            ),
          );
        } else if (entry['kind'] == 'place') {
          for (final alias in [entry['label']!, ...aliases]) {
            if (homeLabels.contains(normalizeTranscript(alias))) {
              _assistant.homeAddresses.add(entry['value']!.trim());
            }
            _assistant.familyPlaces[normalizeTranscript(alias)] =
                entry['value']!;
          }
        }
      }
    } catch (_) {
      /* Existing local features remain available without demo settings. */
    }
    if (mounted) await _assistant.initialize();
  }

  RecordingController _deviceRecording() {
    final transcribes =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.android);
    final breeze = transcribes ? BreezeChannel() : null;
    breeze?.downloadPercent.addListener(_refresh);
    _breeze = breeze;
    final recording = RecordingController(
      DeviceRecordingBackend(),
      transcribe: kIsWeb && spaceUrl.isNotEmpty ? uploadForTranscription : null,
      autoTranscribe: !kIsWeb,
    );
    unawaited(recording.initialize());
    return recording;
  }

  void _modelChanged() {
    if (_breeze != null) {
      _recording.transcribe = _model.phase == ModelPhase.ready
          ? _breeze!.transcribe
          : null;
    }
    // Right after the speech model is in place, the widget is offered.
    if (_model.phase == ModelPhase.ready) unawaited(_checkWidgetOffer());
    _refresh();
  }

  /// Offers the home-screen widget once speech works: the first time, and
  /// again when it has been taken off the home screen.
  Future<void> _checkWidgetOffer() async {
    final home = _homeWidget;
    if (home == null || _checkingWidget || _model.phase != ModelPhase.ready) {
      return;
    }
    _checkingWidget = true;
    try {
      final offer = await homeScreenWidgetOffer(home);
      if (mounted && (offer != null || _widgetOffer != null)) {
        setState(() => _widgetOffer = offer);
      }
    } catch (_) {
      // Not offered this time; it is checked again when the app comes back.
    } finally {
      _checkingWidget = false;
    }
  }

  Future<void> _answerWidgetOffer({required bool place}) async {
    final home = _homeWidget;
    if (home == null) return;
    setState(() => _widgetOffer = null);
    try {
      final asked = await answerHomeScreenWidgetOffer(home, place: place);
      if (!mounted || !place) return;
      showAppFeedback(
        context,
        asked ? '請在跳出的視窗確認加到桌面' : '請長按桌面空白處，從「小工具」加入安心BAN',
      );
    } catch (_) {
      if (mounted) showAppFeedback(context, '無法記住選擇，請再試一次');
    }
  }

  /// Does what the widget was tapped for: listen, or show the help card.
  Future<void> _takeWidgetTap() async {
    final tap = await _homeWidget?.takeTap();
    if (!mounted || tap == null) return;
    switch (tap) {
      case WidgetTap.help:
        _listenWhenReady = false;
        if (!_deferred && _model.phase != ModelPhase.ready) {
          _askForHelpBeforeModel();
        } else {
          _askForHelp();
        }
      case WidgetTap.listen:
        if (FamilyCloud.available && FamilyCloud().hasFamilyAccount) return;
        _listenWhenReady = true;
        _listenIfAsked();
    }
  }

  /// Starts listening for the widget once the recorder and the model are
  /// ready; gives up when the download screen is showing instead.
  void _listenIfAsked() {
    if (!_listenWhenReady || !mounted) return;
    // From the background, Android hands over the tap before the app is back
    // on screen, and the recorder will not start until then; wait for it.
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) return;
    if (!_deferred && _model.phase != ModelPhase.ready) {
      if (_model.phase != ModelPhase.checking) _listenWhenReady = false;
      return;
    }
    if (_recording.isRecording) {
      _listenWhenReady = false;
      return;
    }
    if (_recording.busy || _busy) return;
    _listenWhenReady = false;
    _tapMic();
  }

  Future<void> _readReminder(String description) async {
    if (!(_voice?.enabled ?? false)) return;
    final words = await reminderPronunciation(description);
    if (!mounted) return;
    if (words == null || _voice == null) {
      showAppFeedback(context, '目前無法用台語朗讀這則提醒的說明');
      return;
    }
    _voice?.say(words);
  }

  static const _voicePreference = 'taigi_voice_enabled';

  Future<void> _restoreVoice(TaigiVoice voice) async {
    _preparingVoice = true;
    try {
      final enabled = await DemoPreferences().getInt(_voicePreference) == 1;
      if (!mounted || !enabled) return;
      final ready = await voice.prepare();
      if (mounted && ready) voice.setEnabled(true);
    } catch (_) {
      // The user can still turn on voice from the home screen.
    } finally {
      if (mounted) setState(() => _preparingVoice = false);
    }
  }

  Future<void> _saveVoicePreference(bool enabled) async {
    if (widget.voice != null) return;
    try {
      await DemoPreferences().setInt(_voicePreference, enabled ? 1 : 0);
    } catch (_) {
      if (mounted) showAppFeedback(context, '無法記住語音模式設定');
    }
  }

  Future<void> _toggleVoice() async {
    _invalidateReply();
    final voice = _voice;
    if (voice == null || _preparingVoice) return;
    if (voice.enabled) {
      voice.setEnabled(false);
      await _saveVoicePreference(false);
      return;
    }

    setState(() => _preparingVoice = true);
    try {
      final ready = await voice.prepare();
      if (!mounted) return;
      if (ready) {
        voice.setEnabled(true);
        await _saveVoicePreference(true);
      } else {
        showAppFeedback(context, '台語朗讀準備失敗，請再試一次。');
      }
    } finally {
      if (mounted) setState(() => _preparingVoice = false);
    }
  }

  Widget? _voiceToggle() {
    final voice = _voice;
    if (voice == null) return null;
    return IconButton.filledTonal(
      tooltip: voice.enabled ? '關閉語音模式' : '開啟語音模式',
      isSelected: voice.enabled,
      icon: const Icon(Icons.volume_off_rounded),
      selectedIcon: const Icon(Icons.volume_up_rounded),
      style: IconButton.styleFrom(
        minimumSize: const Size.square(48),
        backgroundColor: voice.enabled ? AppColors.leaf : AppColors.celadon,
        foregroundColor: voice.enabled ? Colors.white : AppColors.ink,
      ),
      onPressed: _preparingVoice ? null : _toggleVoice,
    );
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {});
    // The recorder or the assistant may have just become free.
    _listenIfAsked();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Permission dialogs cause "inactive"; only stop when actually backgrounded.
    if (state == AppLifecycleState.resumed) {
      unawaited(_liveLocation?.restore());
      unawaited(_recording.setForeground(true));
      // The model may have been installed or Wi-Fi joined in the meantime.
      unawaited(_model.refresh());
      // The flashlight may have been switched from the control centre.
      unawaited(_assistant.syncTorch());
      unawaited(_assistant.refreshGuideNetwork(reconsiderManual: true));
      // The widget may have been tapped, or taken off the home screen.
      if (_homeWidget != null) {
        // A tap taken while the app was still coming back listens now.
        _listenIfAsked();
        unawaited(_takeWidgetTap());
        unawaited(_checkWidgetOffer());
      }
      if (widget.useFamilySettings &&
          widget.assistant == null &&
          FamilyCloud.available) {
        unawaited(_syncFamily());
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _invalidateReply();
      unawaited(_recording.setForeground(false));
    }
  }

  void _applyConsent() {
    _assistant.learningPermitted = allowLearning.value;
  }

  @override
  void dispose() {
    allowLearning.removeListener(_applyConsent);
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_widgetTaps?.cancel());
    _aliasNetwork?.cancel();
    _guideNetworkChanges?.cancel();
    _familyTimer?.cancel();
    _liveLocation?.dispose();
    _reminders.dispose();
    _recording.removeListener(_refresh);
    _recording.removeListener(_recordingChanged);
    _assistant.removeListener(_refresh);
    _assistant.removeListener(_replyChanged);
    _replyTimer?.cancel();
    _model.removeListener(_modelChanged);
    _recording.onTranscript = null;
    _voice?.removeListener(_refresh);
    if (widget.voice == null) _voice?.dispose();
    if (widget.recording == null) _recording.dispose();
    if (widget.assistant == null) _assistant.dispose();
    if (widget.model == null) _model.dispose();
    _breeze?.downloadPercent.removeListener(_refresh);
    _breeze?.dispose();
    super.dispose();
  }

  bool get _busy => _recording.recognizing || _assistant.working;

  /// True from pressing SOS until the person asks for speech again.
  bool _helpAsked = false;

  AssistantOutcome? _replyCard;
  AssistantOutcome? _replyCapture;
  int _replyGeneration = 0;
  int? _captureGeneration;
  Timer? _replyTimer;
  String? _replyHint;

  bool get _canAnswer =>
      _recording.autoTranscribe && _recording.transcribe != null;

  void _invalidateReply() {
    _replyGeneration++;
    _replyTimer?.cancel();
    if (_replyCapture != null && _recording.isRecording) {
      unawaited(_recording.cancel());
    }
  }

  void _replyChanged() {
    final card = _assistant.outcome;
    if (identical(card, _replyCard)) return;
    _invalidateReply();
    _replyCard = card;
    _replyHint = null;
    if (card != null &&
        card.acceptsReply &&
        card.aliasPrompt?.failed != true &&
        _voice?.enabled == true) {
      unawaited(_afterPromptSpeech(card, _replyGeneration));
    }
  }

  Future<void> _afterPromptSpeech(AssistantOutcome card, int generation) async {
    final voice = _voice!;
    if (!await voice.cardRead ||
        !mounted ||
        !voice.enabled ||
        generation != _replyGeneration) {
      return;
    }
    await _listenReply(card);
  }

  Future<void> _listenReply(AssistantOutcome card) async {
    final state = WidgetsBinding.instance.lifecycleState;
    if (!mounted ||
        !card.acceptsReply ||
        !identical(card, _assistant.outcome) ||
        !_canAnswer ||
        _assistant.working ||
        _recording.busy ||
        _recording.isRecording ||
        (state != null && state != AppLifecycleState.resumed) ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _voice?.stop();
    _replyHint = null;
    _replyCapture = card;
    final generation = ++_replyGeneration;
    _captureGeneration = generation;
    await _recording.toggle();
    if (!mounted || !_recording.isRecording) return;
    if (generation != _replyGeneration) {
      await _recording.cancel();
      return;
    }
    _replyTimer = Timer(const Duration(seconds: 12), () {
      if (mounted && generation == _replyGeneration && _replyCapture != null) {
        _replyHint = '時間到了，請再說一次或點選按鈕';
        _invalidateReply();
      }
    });
  }

  Future<void> _onTranscript(String heard) async {
    // Something said before SOS was pressed must not replace the help card.
    if (_helpAsked) return;
    final prompt = _replyCapture;
    if (prompt != null) {
      _replyTimer?.cancel();
      final state = WidgetsBinding.instance.lifecycleState;
      if (!mounted ||
          _captureGeneration != _replyGeneration ||
          (state != null && state != AppLifecycleState.resumed) ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final handled = await _assistant.answerAlias(prompt, heard);
      if (!handled && mounted && identical(prompt, _assistant.outcome)) {
        setState(() => _replyHint = '沒有聽清楚，請再說一次或點選按鈕');
      }
      return;
    }
    await _assistant.handle(heard);
    if (_assistant.awaitingScamAnswer) unawaited(_listenForScamAnswer());
  }

  /// After 對方要求你做什麼？ has been read to the end, listens for the
  /// answer; not when something else came first or the app was left.
  Future<void> _listenForScamAnswer() async {
    final question = _assistant.outcome;
    final voice = _voice;
    if (voice != null && voice.enabled && !await voice.cardRead) return;
    if (!mounted || !identical(_assistant.outcome, question)) return;
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) return;
    if (_helpAsked) return;
    // As for the widget: starts once the recorder has finished with the
    // question's recording.
    _listenWhenReady = true;
    _listenIfAsked();
  }

  /// The SOS button works without speech, so also before the model is there.
  void _askForHelp() {
    unawaited(HapticFeedback.heavyImpact());
    _helpAsked = true;
    _invalidateReply();
    unawaited(_recording.cancel());
    unawaited(_assistant.showEmergency());
  }

  /// From the download screen, SOS opens the home screen with the help card;
  /// the download stays one tap away there.
  void _askForHelpBeforeModel() {
    setState(() => _deferred = true);
    _askForHelp();
  }

  void _tapMic() {
    unawaited(HapticFeedback.mediumImpact());
    if (!_recording.isRecording) {
      _helpAsked = false;
      _assistant.clear();
      // The voice must not end up in the recording.
      _voice?.stop();
    }
    unawaited(_recording.toggle());
  }

  /// What the voice last said for the recording's own cards.
  String? _recordingSaid;

  /// Reads "沒有聽清楚" and the other recording cards aloud, once each.
  void _recordingChanged() {
    final recording = _recording;
    if (_replyCapture != null && !recording.busy && !recording.isRecording) {
      _replyTimer?.cancel();
      _replyCapture = null;
      _replyHint ??= recording.error ?? recording.speechError;
    }
    final words = recording.isRecording || recording.recognizing
        ? null
        : taigiRecordingSpeech(
            micDenied: recording.micDenied,
            error: recording.error,
            speechError: recording.speechError,
          );
    if (words == _recordingSaid) return;
    _recordingSaid = words;
    if (words != null) _voice?.say(words);
  }

  Future<void> chooseMode() async {
    try {
      await FamilyDemoStore().setStandaloneRecorder(false);
    } catch (_) {
      if (mounted) showAppFeedback(context, '無法儲存選擇，請再試一次');
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(
        builder: (_) => FamilyCloud.available || widget.assistant != null
            ? const WelcomePage()
            : const PrivacyStart(),
      ),
      (_) => false,
    );
  }

  (String, String) get _headline {
    if (_recording.isRecording) {
      return ('正在聽…', '${_recording.durationLabel} / 01:00 · 講完再點一下');
    }
    if (_recording.recognizing) {
      final percent = _breeze?.downloadPercent.value;
      return percent == null
          ? ('辨識中…', '請等一下')
          : ('準備中…', '第一次使用，下載語音模型 $percent%');
    }
    if (_assistant.working) return ('處理中…', '請等一下');
    final turn = _assistant.outcome?.callTurn;
    if (turn == CallTurn.confirm) {
      return ('請點確認或取消', '點麥克風可開始新指令');
    }
    if (turn == CallTurn.select) {
      return ('請點選聯絡人', '點麥克風可開始新指令');
    }
    final again = _assistant.outcome != null || _recording.transcript != null;
    return ('有啥物需要幫忙？', again ? '點一下，再講一次' : '點一下，用台語講');
  }

  @override
  Widget build(BuildContext context) {
    if (!_deferred && _model.phase != ModelPhase.ready) {
      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              // SOS needs no speech model, so it is here too.
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: _TopBar(
                  privacy: PrivacyButton(
                    role: widget.useFamilySettings
                        ? PrivacyRole.elder
                        : PrivacyRole.standalone,
                    location: _liveLocation,
                    feedback: _assistant.feedback,
                    intentLearning: _assistant.intentLearning,
                    enabled: !_busy && !_recording.isRecording,
                  ),
                  locationActive: _liveLocation?.needsStop ?? false,
                  transmitting: _liveLocation?.active ?? false,
                  onLocation: _liveLocation == null || _liveLocation!.busy
                      ? null
                      : _toggleLocation,
                  onReminders: widget.useFamilySettings ? _showReminders : null,
                  onChooseMode: widget.useFamilySettings || _busy
                      ? null
                      : chooseMode,
                  onHelp: _askForHelpBeforeModel,
                ),
              ),
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 380),
                      child: _model.phase == ModelPhase.checking
                          ? const Center(child: CircularProgressIndicator())
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _modelPanel(),
                                if (_model.phase != ModelPhase.downloading)
                                  TextButton(
                                    onPressed: () =>
                                        setState(() => _deferred = true),
                                    child: const Text('稍後下載，先使用錄音'),
                                  ),
                              ],
                            ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final (title, subtitle) = _headline;
    final result = _assistant.outcome;
    final micState = _recording.isRecording
        ? MicState.recording
        : _busy
        ? MicState.busy
        : MicState.ready;
    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: ColoredBox(
        color: AppColors.bone,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: LayoutBuilder(
              builder: (context, box) {
                final height = box.maxHeight;
                final micSize = ((height - 52 - height * 0.3 - 120) / 1.22)
                    .clamp(120.0, 196.0);
                return Column(
                  children: [
                    _TopBar(
                      privacy: PrivacyButton(
                        role: widget.useFamilySettings
                            ? PrivacyRole.elder
                            : PrivacyRole.standalone,
                        location: _liveLocation,
                        feedback: _assistant.feedback,
                        intentLearning: _assistant.intentLearning,
                        enabled: !_busy && !_recording.isRecording,
                      ),
                      locationActive: _liveLocation?.needsStop ?? false,
                      transmitting: _liveLocation?.active ?? false,
                      onLocation: _liveLocation == null || _liveLocation!.busy
                          ? null
                          : _toggleLocation,
                      onReminders: widget.useFamilySettings
                          ? _showReminders
                          : null,
                      onManageAliases:
                          !widget.useFamilySettings &&
                              _assistant.aliases != null &&
                              !_recording.isRecording &&
                              !_busy &&
                              result == null
                          ? _manageAliases
                          : null,
                      onChooseMode: widget.useFamilySettings || _busy
                          ? null
                          : chooseMode,
                      onHelp: _assistant.working ? null : _askForHelp,
                    ),
                    if (result != null && result.aliasPrompt != null)
                      Expanded(child: _aliasPanel(result))
                    else if (result != null && result.intentPrompt)
                      Expanded(child: _intentPanel(result))
                    else ...[
                      if (_deferred &&
                          _model.phase != ModelPhase.ready &&
                          !_recording.isRecording)
                        TextButton(
                          onPressed: _recording.busy
                              ? null
                              : () => setState(() => _deferred = false),
                          child: const Text('下載語音模型以啟用辨識'),
                        ),
                      // Everything scales down instead of scrolling on small
                      // screens or with large system text.
                      Expanded(
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: SizedBox(
                              width: box.maxWidth,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _Headline(title: title, subtitle: subtitle),
                                  SizedBox(height: micSize * 0.2 + 16),
                                  MicButton(
                                    levels: _recording.levels,
                                    size: micSize,
                                    state: micState,
                                    onPressed: _recording.busy || _busy
                                        ? null
                                        : _tapMic,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: height * 0.42),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.bottomCenter,
                          child: SizedBox(
                            width: box.maxWidth,
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 250),
                              child: _panel(),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _panel() {
    final recording = _recording;
    if (recording.error case final error?) {
      final denied = recording.micDenied;
      return ResultCard(
        key: const ValueKey('error'),
        tone: OutcomeTone.problem,
        icon: denied ? Icons.mic_off_rounded : Icons.error_outline_rounded,
        title: denied ? '需要麥克風權限' : '錄音出了問題',
        detail: denied ? '請到設定打開麥克風' : error,
        children: [
          if (denied)
            _CardButton(
              icon: Icons.settings_rounded,
              label: '打開設定',
              onPressed: _assistant.actions.openSettings,
            ),
        ],
      );
    }
    if (_assistant.outcome case final outcome?) {
      // When choosing a contact, the choices are all that matter.
      final choosing = outcome.choices.isNotEmpty;
      return ResultCard(
        key: ObjectKey(outcome),
        tone: outcome.tone,
        icon: outcome.icon,
        title: outcome.title,
        detail: outcome.detail,
        heard: choosing ? null : outcome.heard,
        trailing: choosing
            ? null
            : _helpAsked
            ? _closeButton()
            : outcome.heard == null
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [?_voiceToggle(), _closeButton()],
              )
            : _voiceToggle(),
        gap: choosing || outcome.buttons.length > 2 ? 8 : 12,
        children: [
          if (outcome.showExamples) const _Examples(),
          for (final (i, contact) in outcome.choices.indexed)
            _ContactButton(
              ordinal: outcome.callTurn == CallTurn.select ? i + 1 : null,
              contact: contact,
              onPressed: () {
                if (!identical(_assistant.outcome, outcome)) return;
                _invalidateReply();
                unawaited(_assistant.choose(contact));
              },
            ),
          for (final button in outcome.buttons)
            _CardButton(
              icon: button.icon,
              label: button.label,
              kind: button.kind,
              onPressed: () {
                if (!identical(_assistant.outcome, outcome)) return;
                _invalidateReply();
                unawaited(_assistant.press(button));
              },
            ),
        ],
      );
    }
    if (_model.blocksSpeech) return _modelPanel();
    final canRetry =
        recording.speechError != null &&
        recording.lastPath != null &&
        !recording.isRecording &&
        !recording.recognizing;
    if (canRetry) {
      return ResultCard(
        key: const ValueKey('speech-error'),
        tone: OutcomeTone.problem,
        icon: Icons.hearing_disabled_rounded,
        title: '沒有聽清楚',
        detail: recording.speechError,
        trailing: _voiceToggle(),
        children: [
          _CardButton(
            icon: Icons.refresh_rounded,
            label: kIsWeb ? '重新上傳並辨識' : '再試一次',
            onPressed: () {
              _helpAsked = false;
              unawaited(recording.recognizeLatest());
            },
          ),
        ],
      );
    }
    if (recording.lastPath != null &&
        !recording.isRecording &&
        !recording.recognizing &&
        recording.transcript == null) {
      return ResultCard(
        key: const ValueKey('saved'),
        tone: OutcomeTone.done,
        icon: Icons.check_rounded,
        title: '錄好了',
        trailing: _voiceToggle(),
        children: [
          if (recording.transcribe != null)
            _CardButton(
              icon: Icons.hearing_rounded,
              label: kIsWeb ? '上傳至 Hugging Face 並辨識' : '辨識這段錄音',
              onPressed: recording.recognizeLatest,
            ),
        ],
      );
    }
    // The light stays on after its card is gone, so its off button stays too.
    if (_assistant.torchOn) {
      return ResultCard(
        key: const ValueKey('torch'),
        tone: OutcomeTone.done,
        icon: Icons.flashlight_on_rounded,
        title: '手電筒開著',
        children: [
          _CardButton(
            icon: Icons.flashlight_off_rounded,
            label: '關掉手電筒',
            onPressed: _assistant.switchTorchOff,
          ),
        ],
      );
    }
    if (_widgetOffer case final offer?) return _widgetOfferPanel(offer);
    return HintsCard(key: const ValueKey('hints'), trailing: _voiceToggle());
  }

  /// Asks, like the download card, whether to put the widget on the home
  /// screen. Where the app cannot add it (iOS), it says how instead.
  Widget _widgetOfferPanel(WidgetOffer offer) {
    if (!offer.canPin) {
      final howTo = defaultTargetPlatform == TargetPlatform.iOS
          ? '長按桌面空白處，點左上角「編輯」→「加入小工具」，再找「安心BAN」'
          : '長按桌面空白處，點「小工具」，再找「安心BAN」';
      return ResultCard(
        key: const ValueKey('home-widget'),
        tone: OutcomeTone.info,
        icon: Icons.add_to_home_screen_rounded,
        title: offer.again ? '桌面的小工具不見了，可以再放一個' : '可以在桌面放快速小工具',
        detail: '點一下就能說話，也能開啟求助選單。$howTo',
        children: [
          _CardButton(
            icon: Icons.check_rounded,
            label: '知道了',
            onPressed: () => unawaited(_answerWidgetOffer(place: false)),
          ),
        ],
      );
    }
    return ResultCard(
      key: const ValueKey('home-widget'),
      tone: OutcomeTone.info,
      icon: Icons.add_to_home_screen_rounded,
      title: offer.again ? '桌面的小工具不見了，要再放一個嗎？' : '要在桌面放快速小工具嗎？',
      detail: '在桌面點一下就能說話，也能開啟求助選單',
      children: [
        _CardButton(
          icon: Icons.add_to_home_screen_rounded,
          label: '放到桌面',
          onPressed: () => unawaited(_answerWidgetOffer(place: true)),
        ),
        _CardButton(
          icon: Icons.close_rounded,
          label: '不用了',
          kind: ButtonKind.quiet,
          onPressed: () => unawaited(_answerWidgetOffer(place: false)),
        ),
      ],
    );
  }

  /// Asks before the large speech model download, then shows its progress.
  Widget _modelPanel() {
    final model = _model;
    final status = model.status;
    final size = status?.sizeLabel ?? '';
    switch (model.phase) {
      case ModelPhase.downloading:
        return ResultCard(
          key: const ValueKey('model-downloading'),
          tone: OutcomeTone.info,
          icon: Icons.downloading_rounded,
          title: model.verifying ? '檢查檔案中' : '下載中 ${model.percent}%',
          detail: model.verifying ? '快好了' : '$size，只要下載一次',
          children: [
            _DownloadBar(value: model.verifying ? null : model.percent / 100),
          ],
        );
      case ModelPhase.failed:
        return ResultCard(
          key: const ValueKey('model-failed'),
          tone: OutcomeTone.problem,
          icon: Icons.cloud_off_rounded,
          title: '下載沒有成功',
          detail: (model.error ?? '請再試一次').replaceFirst(RegExp(r'。$'), ''),
          children: [
            _CardButton(
              icon: Icons.refresh_rounded,
              label: '再試一次',
              onPressed: model.download,
            ),
          ],
        );
      case ModelPhase.checking || ModelPhase.ready || ModelPhase.missing:
        final continues = (status?.downloadedBytes ?? 0) > 0;
        final network = status?.network ?? ModelNetwork.unmetered;
        return ResultCard(
          key: const ValueKey('model-missing'),
          trailing: _deferred ? _voiceToggle() : null,
          tone: network == ModelNetwork.unmetered
              ? OutcomeTone.info
              : OutcomeTone.problem,
          icon: network == ModelNetwork.none
              ? Icons.wifi_off_rounded
              : Icons.download_rounded,
          title: continues ? '繼續下載語音模型' : '先下載語音模型',
          detail: switch (network) {
            ModelNetwork.none => '現在沒有網路',
            ModelNetwork.metered => '$size，現在不是 Wi-Fi',
            ModelNetwork.unmetered =>
              continues ? '已經下載 ${status?.percent ?? 0}%' : '$size，只要下載一次',
          },
          children: [
            _CardButton(
              icon: Icons.download_rounded,
              label: network == ModelNetwork.metered
                  ? '用行動數據下載'
                  : continues
                  ? '繼續下載'
                  : '開始下載',
              onPressed: model.download,
            ),
          ],
        );
    }
  }

  int _intentPreviewSerial = 0;

  Future<void> _previewIntent(AssistantOutcome result, String words) async {
    final voice = _voice;
    if (voice == null || _assistant.working || _recording.busy) return;
    final serial = ++_intentPreviewSerial;
    final played = await voice.preview(words);
    if (!played &&
        mounted &&
        serial == _intentPreviewSerial &&
        identical(_assistant.outcome, result) &&
        !_assistant.working) {
      showAppFeedback(context, '台語朗讀暫時無法使用，請再試一次。');
    }
  }

  /// Follows the exercise when automatic reading is on. Otherwise it only
  /// ends what the speaker button was still saying about the step before.
  void _speakPractice(String? words) {
    _intentPreviewSerial++;
    final voice = _voice;
    if (voice == null) return;
    if (words != null && voice.enabled) {
      voice.say(words);
    } else {
      voice.stop();
    }
  }

  /// Deliberately outside the home screen's FittedBox: long option lists
  /// scroll instead of making every touch target and character shrink.
  Widget _intentPanel(AssistantOutcome result) {
    final disabled =
        _assistant.working ||
        _recording.busy ||
        (result.diagnosis != null && _assistant.guideNetworkChecking);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                TextButton.icon(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 56),
                    textStyle: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  onPressed: disabled
                      ? null
                      : () {
                          _intentPreviewSerial++;
                          _voice?.stop();
                          _assistant.backIntent(result);
                        },
                  icon: const Icon(Icons.arrow_back_rounded, size: 28),
                  label: const Text('返回'),
                ),
                const Spacer(),
                ?_voiceToggle(),
              ],
            ),
            Expanded(
              child: SingleChildScrollView(
                key: ObjectKey(result),
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      result.title,
                      style: const TextStyle(
                        fontSize: 32,
                        height: 1.2,
                        fontWeight: FontWeight.w800,
                        color: AppColors.ink,
                      ),
                    ),
                    if (result.heard case final heard?) ...[
                      const SizedBox(height: 12),
                      Text(
                        '「$heard」',
                        style: const TextStyle(
                          fontSize: 22,
                          color: AppColors.ink,
                          height: 1.35,
                        ),
                      ),
                    ],
                    if (result.guideProgress case final progress?) ...[
                      const SizedBox(height: 14),
                      Text(
                        progress,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: AppColors.leaf,
                        ),
                      ),
                    ],
                    if (result.guideNetworkAware) ...[
                      const SizedBox(height: 12),
                      _GuideNetworkPanel(
                        snapshot: _assistant.guideNetwork,
                        checking: _assistant.guideNetworkChecking,
                        onCheck: disabled || _assistant.guideNetworkChecking
                            ? null
                            : () => unawaited(
                                _assistant.recheckGuideNetwork(result),
                              ),
                      ),
                    ],
                    if (result.detail case final detail?) ...[
                      const SizedBox(height: 8),
                      Text(
                        detail,
                        style: TextStyle(
                          fontSize: result.guideProgress == null ? 20 : 27,
                          height: 1.4,
                        ),
                      ),
                    ],
                    if (result.guideCues.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      _GuideCuePanel(cues: result.guideCues),
                      if (result.guideProgress != null &&
                          GuidePractice.canPractice(result.guideCues)) ...[
                        const SizedBox(height: 12),
                        GuidePractice(
                          key: ObjectKey(result),
                          cues: result.guideCues,
                          enabled: !disabled,
                          onSpeak: _voice == null ? null : _speakPractice,
                          onListen: _voice == null
                              ? null
                              : (words) => _previewIntent(result, words),
                        ),
                      ],
                    ],
                    if (_voice != null && result.guideSpeech != null) ...[
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(60),
                          textStyle: const TextStyle(
                            fontSize: 23,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        icon: const Icon(Icons.volume_up_rounded, size: 28),
                        label: const Text('再聽一次'),
                        onPressed: disabled
                            ? null
                            : () => _previewIntent(result, result.guideSpeech!),
                      ),
                    ],
                    const SizedBox(height: 24),
                    for (final button in result.buttons) ...[
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, 72),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 14,
                                ),
                                side: const BorderSide(color: AppColors.leaf),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                foregroundColor: button.kind == ButtonKind.quiet
                                    ? AppColors.leaf
                                    : Colors.white,
                                backgroundColor: button.kind == ButtonKind.quiet
                                    ? AppColors.card
                                    : AppColors.leaf,
                              ),
                              onPressed: disabled
                                  ? null
                                  : () {
                                      if (!identical(
                                        _assistant.outcome,
                                        result,
                                      )) {
                                        return;
                                      }
                                      _intentPreviewSerial++;
                                      _invalidateReply();
                                      _voice?.stop();
                                      unawaited(_assistant.press(button));
                                    },
                              child: Row(
                                children: [
                                  Icon(button.icon, size: 26),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      button.label,
                                      style: const TextStyle(
                                        fontSize: 24,
                                        height: 1.2,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (_voice != null &&
                              (button.spokenLabel ??
                                      taigiIntentLabel(button.label)) !=
                                  null) ...[
                            const SizedBox(width: 10),
                            IconButton.filledTonal(
                              tooltip: '朗讀${button.label}',
                              style: IconButton.styleFrom(
                                minimumSize: const Size.square(60),
                                backgroundColor: AppColors.celadon,
                                foregroundColor: AppColors.leaf,
                              ),
                              icon: const Icon(
                                Icons.volume_up_rounded,
                                size: 28,
                              ),
                              onPressed: disabled
                                  ? null
                                  : () => _previewIntent(
                                      result,
                                      (button.spokenLabel ??
                                          taigiIntentLabel(button.label))!,
                                    ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 12),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(60),
                textStyle: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              onPressed: disabled ? null : _tapMic,
              icon: const Icon(Icons.mic_rounded, size: 28),
              label: const Text('重新講一次'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _aliasPanel(AssistantOutcome result) {
    final prompt = result.aliasPrompt!;
    final actions = result.buttons
        .where((b) => b.icon != Icons.edit_outlined)
        .toList();
    final edit = result.buttons
        .where((b) => b.icon == Icons.edit_outlined)
        .firstOrNull;
    VoidCallback? press(OutcomeButton action) => _assistant.working
        ? null
        : () async {
            _invalidateReply();
            _voice?.stop();
            await _assistant.press(action);
          };
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            prompt.identify
                                ? '你說的是這位嗎？'
                                : prompt.family
                                ? '要請家人記住這個稱謂嗎？'
                                : '要記住這個稱謂嗎？',
                            style: const TextStyle(
                              fontSize: 26,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        ?_voiceToggle(),
                      ],
                    ),
                    const SizedBox(height: 24),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppColors.card,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: const Color(0xffdce8de)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const CircleAvatar(
                                  radius: 25,
                                  backgroundColor: AppColors.celadon,
                                  child: Icon(
                                    Icons.person_rounded,
                                    color: AppColors.leaf,
                                    size: 30,
                                  ),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        prompt.contact.name,
                                        style: const TextStyle(
                                          fontSize: 24,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      Text(
                                        prompt.contact.number,
                                        style: const TextStyle(
                                          fontSize: 18,
                                          color: Color(0xff546460),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const Divider(height: 36, color: Color(0xffdce8de)),
                            const Text(
                              '撥號時的稱謂',
                              style: TextStyle(
                                fontSize: 17,
                                color: Color(0xff546460),
                              ),
                            ),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    prompt.name,
                                    style: const TextStyle(
                                      fontSize: 28,
                                      fontWeight: FontWeight.w800,
                                      color: AppColors.leaf,
                                    ),
                                  ),
                                ),
                                if (edit != null)
                                  TextButton.icon(
                                    onPressed: press(edit),
                                    icon: const Icon(Icons.edit_outlined),
                                    label: const Text(
                                      '修改',
                                      style: TextStyle(fontSize: 18),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_canAnswer) ...[
                      if (_recording.isRecording)
                        ReplyWaveform(levels: _recording.levels),
                      const SizedBox(height: 12),
                      TextButton.icon(
                        onPressed: _recording.busy || _assistant.working
                            ? null
                            : _recording.isRecording
                            ? _recording.stop
                            : () => _listenReply(result),
                        icon: Icon(
                          _recording.isRecording
                              ? Icons.stop_circle_outlined
                              : Icons.mic_none,
                        ),
                        label: Text(
                          _recording.isRecording
                              ? '正在聽，點一下結束'
                              : _recording.recognizing
                              ? '辨識中…'
                              : '用說的',
                        ),
                      ),
                      Text(
                        _replyHint ??
                            (prompt.identify
                                ? '說「對」或「取消」'
                                : '說「記起來」、「這擺就好」或「取消」'),
                        textAlign: TextAlign.center,
                      ),
                    ],
                    if (prompt.failed)
                      const Text(
                        '儲存失敗，請重試或只撥這次',
                        style: TextStyle(color: AppColors.coral, fontSize: 18),
                      ),
                    const SizedBox(height: 28),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 56),
                        textStyle: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      onPressed: press(actions[0]),
                      child: Text(actions[0].label),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 56),
                        textStyle: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      onPressed: press(actions[1]),
                      child: Text(actions[1].label),
                    ),
                    const SizedBox(height: 8),
                    for (final action in actions.skip(2))
                      TextButton(
                        onPressed: press(action),
                        child: Text(
                          action.label,
                          style: const TextStyle(fontSize: 18),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<String?> _enterHomeAddress() async {
    if (!mounted) return null;
    var address = '';
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            24,
            24,
            24,
            24 + MediaQuery.viewInsetsOf(sheet).bottom,
          ),
          child: StatefulBuilder(
            builder: (context, refresh) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '輸入住家地址',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 20),
                TextField(
                  autofocus: true,
                  keyboardType: TextInputType.streetAddress,
                  style: const TextStyle(fontSize: 21),
                  maxLines: 2,
                  decoration: const InputDecoration(
                    hintText: '縣市、鄉鎮區、路名和門牌',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (value) => refresh(() => address = value.trim()),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: address.isEmpty
                      ? null
                      : () => Navigator.pop(sheet, address),
                  child: const Text('下一步'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(sheet),
                  child: const Text('取消'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<String?> _editAlias(String original) async {
    try {
      final labels = await _assistant.aliases!.labels();
      if (!mounted) return null;
      final form = GlobalKey<FormState>();
      var value = original;
      return await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: AppColors.card,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        builder: (dialog) {
          void submit() {
            if (form.currentState!.validate()) {
              Navigator.pop(dialog, value.trim());
            }
          }

          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(dialog).bottom,
            ),
            child: SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
                child: Form(
                  key: form,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        '修改稱謂',
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Text('平常怎麼稱呼這個人？', style: TextStyle(fontSize: 18)),
                      const SizedBox(height: 10),
                      TextFormField(
                        initialValue: original,
                        autofocus: true,
                        maxLength: 40,
                        style: const TextStyle(
                          fontSize: 23,
                          fontWeight: FontWeight.w600,
                        ),
                        decoration: InputDecoration(
                          counterText: '',
                          filled: true,
                          fillColor: AppColors.bone,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        onChanged: (text) => value = text,
                        onFieldSubmitted: (_) => submit(),
                        validator: (text) {
                          final key = normalizeTranscript(text ?? '');
                          if (key.isEmpty) return '請輸入稱謂';
                          if (key != normalizeTranscript(original) &&
                              labels.containsKey(key)) {
                            return '這個稱謂已經有人使用';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 22),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, 56),
                                textStyle: const TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              onPressed: () => Navigator.pop(dialog),
                              child: const Text('取消'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: FilledButton(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(0, 56),
                                textStyle: const TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              onPressed: submit,
                              child: const Text('完成'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );
    } catch (_) {
      if (mounted) showAppFeedback(context, '無法讀取稱謂，請再試一次');
      return null;
    }
  }

  Future<void> _manageAliases() async {
    final store = _assistant.aliases!;
    try {
      final labels = await store.labels();
      if (!mounted) return;
      final choice = await showModalBottomSheet<(String, bool)>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: AppColors.card,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        builder: (sheet) => SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheet).height * .8,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '管理撥號稱謂',
                          style: TextStyle(
                            fontSize: 25,
                            fontWeight: FontWeight.w800,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      IconButton.filledTonal(
                        tooltip: '關閉',
                        style: IconButton.styleFrom(
                          backgroundColor: const Color(0xffedf5ef),
                          foregroundColor: AppColors.leaf,
                          minimumSize: const Size.square(48),
                        ),
                        onPressed: () => Navigator.pop(sheet),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  if (labels.isEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 26,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xfff0f7f1),
                        borderRadius: BorderRadius.circular(22),
                      ),
                      child: const Column(
                        children: [
                          CircleAvatar(
                            radius: 29,
                            backgroundColor: AppColors.celadon,
                            child: Icon(
                              Icons.person_add_alt_1_rounded,
                              size: 30,
                              color: AppColors.leaf,
                            ),
                          ),
                          SizedBox(height: 14),
                          Text(
                            '還沒有記住的稱謂',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 21,
                              fontWeight: FontWeight.w700,
                              color: AppColors.ink,
                            ),
                          ),
                          SizedBox(height: 6),
                          Text(
                            '撥號時從通訊錄選人，再點「記住稱謂」，就能在這裡修改。',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 17,
                              height: 1.5,
                              color: Color(0xff506259),
                            ),
                          ),
                        ],
                      ),
                    ),
                  for (final entry in labels.entries)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Material(
                        color: const Color(0xfff0f7f1),
                        borderRadius: BorderRadius.circular(18),
                        clipBehavior: Clip.antiAlias,
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 6,
                          ),
                          leading: const Icon(
                            Icons.edit_outlined,
                            color: AppColors.leaf,
                          ),
                          title: Text(
                            entry.key,
                            style: const TextStyle(
                              fontSize: 21,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          subtitle: Text(
                            entry.value,
                            style: const TextStyle(fontSize: 17),
                          ),
                          onTap: () => Navigator.pop(sheet, (entry.key, false)),
                          trailing: IconButton(
                            tooltip: '刪除稱謂「${entry.key}」',
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              color: Color(0xffa53e30),
                            ),
                            onPressed: () =>
                                Navigator.pop(sheet, (entry.key, true)),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      if (!mounted || choice == null) return;
      final (old, destructive) = choice;
      if (destructive) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialog) => ConfirmationDialog(
            icon: Icons.delete_outline_rounded,
            title: '刪除稱謂「$old」？',
            description: '移除「$old」與「${labels[old]}」的對應。通訊錄和排序紀錄會保留。',
          ),
        );
        if (!mounted || confirmed != true) return;
        await store.remove(old);
        if (mounted) {
          showAppFeedback(context, '已刪除稱謂「$old」');
        }
        return;
      }
      final edited = await _editAlias(old);
      if (!mounted || edited == null) return;
      final next = normalizeTranscript(edited);
      if (old == next) return;
      await store.rename(old, next);
      if (mounted) showAppFeedback(context, '已改為「$edited」');
    } catch (_) {
      if (mounted) showAppFeedback(context, '無法更新撥號偏好，請再試一次');
    }
  }

  Widget _closeButton() => IconButton.filledTonal(
    tooltip: '關閉',
    iconSize: 26,
    style: IconButton.styleFrom(
      backgroundColor: AppColors.celadon,
      foregroundColor: AppColors.ink,
      minimumSize: const Size.square(48),
    ),
    onPressed: _assistant.clear,
    icon: const Icon(Icons.close_rounded),
  );
}

class _TopBar extends StatelessWidget {
  final Widget privacy;
  const _TopBar({
    required this.privacy,
    required this.onHelp,
    this.onReminders,
    this.onChooseMode,
    this.onManageAliases,
    this.onLocation,
    this.locationActive = false,
    this.transmitting = false,
  });
  final VoidCallback? onLocation;
  final bool locationActive;
  final bool transmitting;
  final VoidCallback? onChooseMode;
  final VoidCallback? onManageAliases;
  final VoidCallback? onReminders;

  /// Opens the help card. Always on screen, so help never depends on speech.
  final VoidCallback? onHelp;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 52,
    child: Row(
      children: [
        Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: AppColors.celadon,
            borderRadius: BorderRadius.circular(14),
          ),
          child: privacy,
        ),
        const SizedBox(width: 10),
        // The name gives way on narrow screens; the help button never does.
        Expanded(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              locationActive ? (transmitting ? '位置共享中' : '待確認停止') : '安心BAN',
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: AppColors.ink,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ),
        if (onLocation != null || locationActive)
          IconButton(
            tooltip: locationActive ? '停止共享位置' : '共享即時位置',
            onPressed: onLocation,
            icon: Icon(
              locationActive ? Icons.location_on : Icons.location_off_outlined,
              color: locationActive ? AppColors.leaf : null,
            ),
          ),
        if (onReminders != null)
          IconButton(
            tooltip: '家人提醒',
            onPressed: onReminders,
            icon: const Icon(Icons.notifications_outlined),
          ),
        if (onManageAliases != null)
          IconButton(
            tooltip: '管理撥號稱謂',
            onPressed: onManageAliases,
            icon: const Icon(Icons.contacts_outlined),
          ),
        if (onChooseMode != null)
          IconButton(
            tooltip: '切換模式',
            onPressed: onChooseMode,
            icon: const Icon(Icons.switch_account_outlined),
          ),
        const SizedBox(width: 8),
        FilledButton.icon(
          onPressed: onHelp,
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.coral,
            disabledBackgroundColor: AppColors.coral.withValues(alpha: 0.5),
            foregroundColor: Colors.white,
            disabledForegroundColor: Colors.white,
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 14),
          ),
          icon: const Icon(Icons.phone_in_talk_rounded, size: 24),
          label: const Text(
            '求助',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
          ),
        ),
      ],
    ),
  );
}

class _Headline extends StatelessWidget {
  const _Headline({required this.title, required this.subtitle});
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          child: Text(
            title,
            key: ValueKey(title),
            maxLines: 1,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 33,
              fontWeight: FontWeight.w800,
              color: AppColors.ink,
              height: 1.2,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          subtitle,
          maxLines: 1,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 19,
            fontWeight: FontWeight.w500,
            color: AppColors.ink.withValues(alpha: 0.72),
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    ),
  );
}

class _Card extends StatelessWidget {
  const _Card({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: AppColors.card,
      borderRadius: BorderRadius.circular(28),
      border: Border.all(color: AppColors.mutedTeal.withValues(alpha: 0.35)),
      boxShadow: const [
        BoxShadow(
          color: Color(0x1A263638),
          blurRadius: 24,
          offset: Offset(0, 8),
        ),
      ],
    ),
    child: child,
  );
}

/// What can be said, shown before the first request.
class HintsCard extends StatelessWidget {
  const HintsCard({super.key, this.trailing});

  final Widget? trailing;

  @override
  Widget build(BuildContext context) => _Card(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '可以這樣講',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink.withValues(alpha: 0.6),
                ),
              ),
            ),
            ?trailing,
          ],
        ),
        const SizedBox(height: 12),
        const _Examples(),
      ],
    ),
  );
}

class _Examples extends StatelessWidget {
  const _Examples();

  @override
  Widget build(BuildContext context) => const Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        children: [
          Expanded(child: _Hint(Icons.call_rounded, '打予阿明')),
          SizedBox(width: 10),
          Expanded(child: _Hint(Icons.chat_rounded, '開 LINE')),
        ],
      ),
      SizedBox(height: 12),
      Row(
        children: [
          Expanded(child: _Hint(Icons.location_on_rounded, '我在哪裡')),
          SizedBox(width: 10),
          Expanded(child: _Hint(Icons.flashlight_on_rounded, '開手電筒')),
        ],
      ),
      SizedBox(height: 12),
      _Hint(Icons.shield_outlined, '這是不是詐騙？'),
    ],
  );
}

class _Hint extends StatelessWidget {
  const _Hint(this.icon, this.text);
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Container(
        width: 40,
        height: 40,
        decoration: const BoxDecoration(
          color: AppColors.celadon,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 21, color: AppColors.leaf),
      ),
      const SizedBox(width: 10),
      Flexible(
        child: Text(
          text,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.fade,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: AppColors.ink,
          ),
        ),
      ),
    ],
  );
}

/// The result of a request: what was done, what was heard, and follow-ups.
class ResultCard extends StatelessWidget {
  const ResultCard({
    super.key,
    required this.tone,
    required this.icon,
    required this.title,
    this.detail,
    this.heard,
    this.trailing,
    this.children = const [],
    this.gap = 12,
  });

  final OutcomeTone tone;
  final IconData icon;
  final String title;
  final String? detail;
  final String? heard;
  final Widget? trailing;
  final List<Widget> children;

  /// Space above each of [children].
  final double gap;

  @override
  Widget build(BuildContext context) {
    final color = switch (tone) {
      OutcomeTone.done => AppColors.leaf,
      OutcomeTone.info => AppColors.ocean,
      OutcomeTone.problem => AppColors.coral,
    };
    final detail = this.detail;
    final heard = this.heard;
    final trailing = this.trailing;
    return Semantics(
      liveRegion: true,
      child: _Card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.13),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(icon, color: color, size: 30),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 23,
                          fontWeight: FontWeight.w800,
                          color: AppColors.ink,
                          height: 1.25,
                        ),
                      ),
                      if (detail != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            detail,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 17,
                              color: AppColors.ink.withValues(alpha: 0.72),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (trailing != null) ...[const SizedBox(width: 8), trailing],
              ],
            ),
            if (heard != null && heard.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12, left: 4),
                child: Text(
                  '「$heard」',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    color: AppColors.ink.withValues(alpha: 0.55),
                  ),
                ),
              ),
            for (final child in children)
              Padding(
                padding: EdgeInsets.only(top: gap),
                child: child,
              ),
          ],
        ),
      ),
    );
  }
}

class _CardButton extends StatelessWidget {
  const _CardButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.kind = ButtonKind.primary,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final ButtonKind kind;

  @override
  Widget build(BuildContext context) {
    final icon = Icon(this.icon, size: 24);
    final label = Text(
      this.label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
    );
    return switch (kind) {
      ButtonKind.quiet => OutlinedButton.icon(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(54),
          shape: const StadiumBorder(),
          side: BorderSide(color: AppColors.leaf.withValues(alpha: 0.6)),
          foregroundColor: AppColors.leaf,
        ),
        icon: icon,
        label: label,
      ),
      ButtonKind.urgent => FilledButton.icon(
        onPressed: onPressed,
        style: FilledButton.styleFrom(backgroundColor: AppColors.coral),
        icon: icon,
        label: label,
      ),
      ButtonKind.primary => FilledButton.icon(
        onPressed: onPressed,
        icon: icon,
        label: label,
      ),
    };
  }
}

class _ContactButton extends StatelessWidget {
  const _ContactButton({
    required this.contact,
    required this.onPressed,
    this.ordinal,
  });
  final int? ordinal;
  final ContactEntry contact;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => OutlinedButton(
    onPressed: onPressed,
    style: OutlinedButton.styleFrom(
      minimumSize: const Size.fromHeight(58),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      side: BorderSide(color: AppColors.mutedTeal.withValues(alpha: 0.8)),
      foregroundColor: AppColors.ink,
    ),
    child: Row(
      children: [
        if (ordinal != null)
          CircleAvatar(
            radius: 16,
            backgroundColor: AppColors.celadon,
            child: Text(
              '$ordinal',
              style: const TextStyle(
                color: AppColors.ink,
                fontWeight: FontWeight.bold,
              ),
            ),
          )
        else
          const Icon(Icons.call_rounded, color: AppColors.leaf),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                contact.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                contact.number,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  color: AppColors.ink.withValues(alpha: 0.6),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _DownloadBar extends StatelessWidget {
  const _DownloadBar({required this.value});

  /// 0..1, or null while the amount of work left is unknown.
  final double? value;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: LinearProgressIndicator(
      value: value,
      minHeight: 14,
      color: AppColors.leaf,
      backgroundColor: AppColors.celadon,
    ),
  );
}

// A reference illustration, not a system control or a screenshot.
// Text and switch position supplement color for users with low vision.
class _GuideCuePanel extends StatelessWidget {
  const _GuideCuePanel({required this.cues});
  final List<GuideCue> cues;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: AppColors.card,
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: AppColors.mutedTeal),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          '圖示參考（請在手機畫面操作）',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
        ),
        for (final cue in cues) ...[
          const SizedBox(height: 16),
          Row(
            children: [
              Container(
                width: 66,
                height: 66,
                decoration: BoxDecoration(
                  color: AppColors.celadon,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Icon(
                  guideSymbolIcon(cue.symbol),
                  size: 40,
                  color: AppColors.leaf,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      cue.label,
                      style: const TextStyle(
                        fontSize: 23,
                        fontWeight: FontWeight.w700,
                        height: 1.3,
                      ),
                    ),
                    if (cue.state case final state?)
                      Row(
                        children: [
                          Icon(
                            state == GuideSwitchState.on
                                ? Icons.toggle_on
                                : Icons.toggle_off,
                            size: 44,
                            color: state == GuideSwitchState.on
                                ? AppColors.leaf
                                : AppColors.ink,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              state == GuideSwitchState.on ? '開啟' : '關閉',
                              style: const TextStyle(
                                fontSize: 21,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        const Text(
          '不同手機的圖示及位置可能稍有不同。',
          style: TextStyle(fontSize: 17, height: 1.35),
        ),
      ],
    ),
  );
}

class _GuideNetworkPanel extends StatelessWidget {
  const _GuideNetworkPanel({
    required this.snapshot,
    required this.checking,
    required this.onCheck,
  });
  final NetworkSnapshot snapshot;
  final bool checking;
  final VoidCallback? onCheck;

  @override
  Widget build(BuildContext context) {
    final (label, icon) = checking
        ? ('正在檢查網路…', Icons.sync_rounded)
        : switch (snapshot.link) {
            NetworkLink.none => ('目前沒有網路連線', Icons.wifi_off_rounded),
            NetworkLink.wifi => ('偵測到 Wi-Fi 連線', Icons.wifi_rounded),
            NetworkLink.cellular => ('偵測到門號網路', Icons.signal_cellular_alt),
            NetworkLink.other => ('偵測到網路連線', Icons.language_rounded),
            NetworkLink.unknown => ('無法確認網路狀態', Icons.help_outline_rounded),
          };
    return Container(
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.mutedTeal),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, color: AppColors.leaf, size: 30),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          if (!checking && snapshot.airplaneMode == true)
            const Text('飛航模式：開啟', style: TextStyle(fontSize: 20)),
          if (!checking &&
              snapshot.link != NetworkLink.none &&
              snapshot.link != NetworkLink.unknown)
            const Text('是否能上網仍需確認。', style: TextStyle(fontSize: 18)),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: onCheck,
            icon: const Icon(Icons.refresh_rounded, size: 25),
            label: const Text('重新檢查網路', style: TextStyle(fontSize: 21)),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(58),
            ),
          ),
        ],
      ),
    );
  }
}
