import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import 'accessibility_controls.dart';
import 'bge_guide_retrieval.dart';
import 'scam_check.dart';
import 'alias_outbox.dart';
import 'call_aliases.dart';
import 'call_feedback.dart';
import 'intent_learning.dart';
import 'phone_knowledge.dart';
import 'guide_network.dart';
import 'guide_scope.dart';

import 'package:flutter/material.dart';

import 'contact_matcher.dart';
import 'contact_confidence.dart';
import 'emergency_store.dart';
import 'lunar_date.dart';
import 'phone_actions.dart';
import 'place.dart';
import 'sound_table.dart';
import 'voice_command.dart';

enum OutcomeTone { done, info, problem }

enum CallTurn { select, confirm }

enum AliasReply { identify, remember, once, cancel }

AliasReply? parseAliasReply(String heard) =>
    switch (normalizeTranscript(heard)) {
      '記住' ||
      '記住稱謂' ||
      '記起來' ||
      '記落來' ||
      '幫我記住' ||
      '好記起來' ||
      '好記住' ||
      '好' ||
      '好啊' ||
      '對' ||
      '著' ||
      '欲' => AliasReply.remember,
      '只撥這次' ||
      '只撥這一次' ||
      '只打這次' ||
      '只打一次' ||
      '只打這一次' ||
      '這次就好' ||
      '這擺就好' ||
      '干焦這擺' ||
      '這擺就好矣' => AliasReply.once,
      '取消' ||
      '不要' ||
      '毋愛' ||
      '毋是' ||
      '毋通' ||
      '毋免' ||
      '不用' ||
      '不要記住' ||
      '不用記住' ||
      '算了' ||
      '停止' => AliasReply.cancel,
      _ => null,
    };

enum ButtonKind { primary, urgent, quiet }

/// A step that may replace the card on screen. Null keeps the current one.
typedef OutcomeStep = Future<AssistantOutcome?> Function();

/// A follow-up button shown under an outcome.
class OutcomeButton {
  const OutcomeButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.kind = ButtonKind.primary,
    this.aliasReply,
    this.spokenLabel,
  });

  final IconData icon;
  final String label;
  final OutcomeStep onPressed;
  final ButtonKind kind;
  final AliasReply? aliasReply;
  final String? spokenLabel;
}

class AssistantOutcome {
  const AssistantOutcome({
    required this.tone,
    required this.icon,
    required this.title,
    this.detail,
    this.heard,
    this.choices = const [],
    this.onChoice,
    this.buttons = const [],
    this.showExamples = false,
    this.aliasPrompt,
    this.callTurn,
    this.intentPrompt = false,
    this.intentBack,
    this.guideSpeech,
    this.guideProgress,
    this.guideCues = const [],
    this.guideNetworkAware = false,
    this.diagnosis,
    this.networkForMessage = false,
    this.reportedAirplane,
  });

  final CallTurn? callTurn;
  final bool intentPrompt;
  final AssistantOutcome? intentBack;
  final String? guideSpeech;
  final String? guideProgress;
  final List<GuideCue> guideCues;
  final bool guideNetworkAware;
  final NetworkSnapshot? diagnosis;
  final bool networkForMessage;
  final bool? reportedAirplane;
  bool get acceptsReply => aliasPrompt != null;
  final OutcomeTone tone;
  final IconData icon;
  final String title;
  final String? detail;

  /// What Breeze heard, shown small under the result. Null when the card
  /// did not come from speech.
  final String? heard;

  /// Contacts to pick from when a name fits more than one.
  final List<ContactEntry> choices;
  final Future<AssistantOutcome?> Function(ContactEntry contact)? onChoice;
  final List<OutcomeButton> buttons;

  /// Show what can be said, after a request that was not understood.
  final bool showExamples;
  final ({
    String name,
    ContactEntry contact,
    bool failed,
    bool identify,
    bool family,
  })?
  aliasPrompt;
}

/// Turns what was heard into a phone action and keeps the result for the UI.
class AssistantController extends ChangeNotifier {
  AssistantController(
    this.actions, {
    EmergencyStore? store,
    this.aliases,
    this.editAlias,
    this.feedback,
    this.intentLearning,
    this.phoneKnowledge,
    this.neuralGuides,
    this.guidePlatform,
    this.onShareLocation,
    this.onStopSharingLocation,
    this.onFamilySos,
    this.requestAlias,
    this.usesPairedFamily = false,
    this.enterHomeAddress,
    DateTime Function()? now,
  }) : store = store ?? MemoryEmergencyStore(),
       _now = now ?? DateTime.now;

  final PhoneActions actions;
  final Future<void> Function()? onShareLocation;
  final Future<void> Function()? onStopSharingLocation;
  final Future<bool> Function(Place)? onFamilySos;
  final bool usesPairedFamily;
  final Future<String?> Function()? enterHomeAddress;
  static const _homeKey = 'solo.home.destination';
  final Future<bool> Function(String, ContactEntry?)? requestAlias;
  bool _learningPermitted = true;
  bool get learningPermitted => _learningPermitted;
  set learningPermitted(bool value) {
    _learningPermitted = value;
    if (!value) _attempt = null;
  }

  bool _learningEnabled = true;
  bool get learningEnabled => learningPermitted && _learningEnabled;
  set learningEnabled(bool value) => _learningEnabled = value;

  void suspendLearning() {
    learningEnabled = false;
    _attempt = null;
  }

  final EmergencyStore store;
  final CallAliases? aliases;
  final Future<String?> Function(String)? editAlias;
  final CallFeedback? feedback;
  final IntentLearning? intentLearning;
  final PhoneKnowledgeBase? phoneKnowledge;
  final NeuralGuideRetriever? neuralGuides;
  final GuidePlatform? guidePlatform;
  CallAttempt? _attempt;
  final DateTime Function() _now;
  AssistantOutcome? outcome;
  NetworkSnapshot _guideNetwork = unknownNetwork;
  NetworkSnapshot get guideNetwork => _guideNetwork;
  bool guideNetworkChecking = false;
  int _networkCheckSerial = 0;

  /// Who is called first in an emergency.
  ContactEntry? emergencyContact;
  List<ContactEntry> familyContacts = [];
  Map<String, String> familyPlaces = {};
  final homeAddresses = <String>{};

  /// How characters sound, to make out a name or a word that Breeze wrote
  /// in other characters ("阿銘" for 阿明). Without it, everything has to
  /// match as written.
  SoundTable? sounds;
  bool working = false;

  /// Whether this app last switched the flashlight on, so it can still be
  /// switched off after its card is gone.
  bool torchOn = false;
  bool _disposed = false;

  /// The words behind the cards being shown, if they came from speech.
  String? _heard;
  DateTime? _scamPromptExpires;

  /// Whether the card asks what the caller wants, and the answer is due.
  bool get awaitingScamAnswer {
    final expires = _scamPromptExpires;
    return expires != null && _now().isBefore(expires);
  }

  /// Loads the saved emergency contact.
  Future<void> initialize() async {
    try {
      emergencyContact = await store.load();
    } catch (_) {
      // Without it the help card offers to choose one.
    }
    _notify();
  }

  Future<void> handle(String transcript) {
    final heard = transcript.trim();
    return _work(() async {
      final now = _now();
      final expires = _scamPromptExpires;
      _scamPromptExpires = null;
      final awaitingDescription = expires != null && now.isBefore(expires);
      if (awaitingDescription && cancelsScamCheck(heard)) {
        _heard = null;
        return Future.value(_info(Icons.close_rounded, '已取消'));
      }
      final advice = checkScam(heard, awaitingDescription: awaitingDescription);
      if (advice != null) {
        logGuideRetrieval('route=scam; BGE bypassed');
        _heard = null;
        if (advice == ScamAdvice.ask) {
          _scamPromptExpires = now.add(const Duration(minutes: 2));
        }
        return Future.value(_scamCard(advice));
      }
      _heard = heard;
      final table = sounds;
      final guess = table == null
          ? null
          : guessVoiceCommand(heard, table, torchOn: torchOn);
      final parsed = parseVoiceCommand(heard, torchOn: torchOn);
      // A how-to question must never be mistaken for an imperative command.
      // Actual calls, messages and help/safety routes retain priority.
      bool protected(VoiceCommand? command) =>
          command is EmergencyCommand ||
          command is UnwellCommand ||
          command is LostCommand ||
          command is DialNumberCommand ||
          command is CallContactCommand ||
          command is SendMessageCommand ||
          command is WhereAmICommand ||
          command is ShareLocationCommand ||
          command is StopLocationSharingCommand ||
          command is SetEmergencyContactCommand ||
          command is ClearEmergencyContactCommand;
      final browse = const {
        '手機操作教學',
        '手機教學',
      }.contains(PhoneKnowledgeBase.normalize(heard));
      final explicitQuestion = PhoneKnowledgeBase.isQuestion(heard);
      final protectedAction =
          (protected(parsed) || protected(guess)) &&
          !((parsed is CallContactCommand || guess is CallContactCommand) &&
              PhoneKnowledgeBase.asksHowToCallOnLine(heard));
      final gate = neuralGuideGate(heard);
      final unresolved = parsed is UnknownCommand && guess == null;
      final guessIntent = LearnedIntent.values
          .where((i) => i.command == guess)
          .firstOrNull;
      final adaptiveEligible =
          parsed is UnknownCommand &&
          (guess == null || guessIntent != null) &&
          intentLearning != null &&
          AdaptiveIntentModel.eligible(heard) != null;
      List<IntentCandidate>? adaptiveCandidates;
      Future<List<IntentCandidate>> rankAdaptive() async {
        if (!adaptiveEligible) return [];
        if (adaptiveCandidates != null) {
          return learningEnabled
              ? adaptiveCandidates!
              : AdaptiveIntentModel().rank(heard, table);
        }
        final candidates = learningEnabled
            ? await intentLearning!.rank(heard, table)
            : AdaptiveIntentModel().rank(heard, table);
        return adaptiveCandidates = learningEnabled
            ? candidates
            : AdaptiveIntentModel().rank(heard, table);
      }

      // What the person taught for exactly this sentence comes before a
      // tutorial, so a wrong tutorial does not come back after a correction.
      final taught =
          !browse && ((await rankAdaptive()).firstOrNull?.exact ?? false);
      final guideRoute =
          !protectedAction &&
          !taught &&
          (browse ||
              explicitQuestion ||
              (unresolved && neuralGuides != null && gate == 'eligible') ||
              (parsed is UnknownCommand &&
                  PhoneKnowledgeBase.allowsSemanticFallback(heard)) ||
              (parsed is VideoSearchCommand &&
                  guess == null &&
                  PhoneKnowledgeBase.isImplicitHelp(heard)));
      if (!guideRoute) {
        logGuideRetrieval(
          'route=${protectedAction ? "protected_action" : "ordinary_command"}; '
          'BGE bypassed',
        );
      }
      OutcomeButton? relatedGuides;
      if (guideRoute) {
        final kb = phoneKnowledge ?? await PhoneKnowledgeBase.load();
        final platform = guidePlatform ?? GuidePlatform.current;
        // Before unique local matches can bypass neural retrieval. Safety,
        // explicit commands and exact learned actions retain priority above.
        if (!browse) {
          switch (GuideScope.classify(heard)) {
            case GuideScope.resolved:
              return _info(Icons.check_rounded, '好的');
            case GuideScope.otherDevice:
              return _guideUnavailable(kb, platform);
            case GuideScope.eligible:
              break;
          }
        }
        final guides = browse
            ? kb.guides
                  .where((g) => g.forPlatform(platform).isNotEmpty)
                  .toList()
            : kb.search(heard, platform, sounds: table);
        // A unique local guide stays fast. Unresolved speech can reach BGE
        // without question words or any phone-related keyword. Known/fuzzy
        // direct commands keep priority unless the existing guide route
        // identifies explicit help or multiple tutorial candidates.
        final neuralCandidate =
            !browse &&
            guides.length != 1 &&
            neuralGuides != null &&
            gate == 'eligible' &&
            // "郵局在哪" asks the way there, not how the phone works.
            (parsed is! NavigateCommand || guides.isNotEmpty) &&
            (unresolved || explicitQuestion || guides.length > 1);
        // Do not replace an existing learned/direct intent recommendation
        // with a tutorial just because speech did not match the fixed parser.
        final adaptiveMatch =
            neuralCandidate &&
            unresolved &&
            guides.isEmpty &&
            !explicitQuestion &&
            (await rankAdaptive()).isNotEmpty;
        final useBge = neuralCandidate && !adaptiveMatch;
        logGuideRetrieval(
          'local_candidates=${guides.map((g) => g.id).join(",")} '
          'count=${guides.length} '
          'BGE=${useBge
              ? "start"
              : browse
              ? "browse"
              : guides.length == 1
              ? "unique_local_hit"
              : neuralGuides == null
              ? "not_configured"
              : adaptiveMatch
              ? "adaptive_intent_match"
              : gate != 'eligible'
              ? gate
              : "resolved_command"}',
        );
        if (useBge) {
          final matches = await neuralGuides!.search(
            heard,
            kb.semanticScores(heard),
          );
          if (matches.outOfScope) return _guideUnavailable(kb, platform);
          List<PhoneGuide> usable(List<String> ids) => [
            for (final id in ids.toSet())
              if (id != 'verification_safety')
                ...kb.guides.where(
                  (g) => g.id == id && g.forPlatform(platform).isNotEmpty,
                ),
          ];
          final ranked = usable(matches.shown);
          if (ranked.isNotEmpty) {
            // Always require a tap for neural suggestions, even one result.
            return _guideMenu(
              [
                ...ranked,
                ...guides.where((g) => !ranked.any((r) => r.id == g.id)),
              ].take(3).toList(),
              platform,
              teach: adaptiveEligible ? heard : null,
            );
          }
          // Not sure enough to suggest one, but the right tutorial is often
          // among the closest: let the person ask to see them.
          final related = usable(matches.related).take(3).toList();
          if (related.isNotEmpty && PhoneKnowledgeBase.asksSomething(heard)) {
            relatedGuides = OutcomeButton(
              icon: Icons.menu_book_rounded,
              label: '看看相關教學',
              onPressed: () async => _guideMenu(
                related,
                platform,
                teach: adaptiveEligible ? heard : null,
              ),
            );
          }
        }
        if (guides.isNotEmpty) {
          if (!browse && guides.length == 1) {
            return _selectGuide(guides.single, platform);
          }
          return _guideMenu(
            guides,
            platform,
            teach: !browse && adaptiveEligible ? heard : null,
          );
        }
        // Unrecognized how-to questions with a parsed setting/app action
        // should never silently execute that action.
        if (browse ||
            (explicitQuestion &&
                (parsed is AccessCommand ||
                    parsed is OpenAppCommand ||
                    parsed is OpenNamedAppCommand ||
                    parsed is FlashlightCommand ||
                    guess is AccessCommand ||
                    guess is OpenAppCommand ||
                    guess is OpenNamedAppCommand ||
                    guess is FlashlightCommand))) {
          return _guideUnavailable(kb, platform);
        }
      }
      if (adaptiveEligible) {
        // Manual recovery is available even without learning consent.
        final candidates = await rankAdaptive();
        return _intentChoices(heard, [
          ...candidates,
          if (guessIntent != null &&
              candidates.length < 2 &&
              !candidates.any((c) => c.intent == guessIntent))
            IntentCandidate(guessIntent, 0, false),
        ], relatedGuides);
      }
      if (unresolved && relatedGuides != null) {
        return _intentChoices(heard, const [], relatedGuides, teach: false);
      }
      if (guess != null) {
        // Fuzzy adjustments must not silently change settings.
        if (guess is AccessCommand && guessIntent != null) {
          return _confirm(
            '要${guessIntent.label}嗎？',
            null,
            () => _run(guess, confirmed: true),
          );
        }
        return _run(guess, guessed: true);
      }
      return _run(parsed);
    }, fresh: true);
  }

  /// [teach] is the sentence when none of these may be what was meant, so
  /// the person can pick an operation for it instead.
  AssistantOutcome _guideMenu(
    List<PhoneGuide> guides,
    GuidePlatform platform, {
    String? teach,
  }) => AssistantOutcome(
    tone: OutcomeTone.info,
    intentPrompt: true,
    intentBack: outcome,
    icon: Icons.menu_book_rounded,
    title: '你想學啥物？',
    heard: _heard,
    guideSpeech: 'Lí beh o̍h siáⁿ-mi̍h? Chhiánn tiám chi̍t hāng.',
    buttons: [
      for (final guide in guides)
        OutcomeButton(
          icon: Icons.chevron_right_rounded,
          label: guide.title,
          spokenLabel: guide.speech,
          onPressed: () => _selectGuide(guide, platform),
        ),
      if (teach != null)
        OutcomeButton(
          icon: Icons.list_alt_rounded,
          label: '選擇其他操作',
          kind: ButtonKind.quiet,
          onPressed: () async => _intentMenu(teach, const []),
        ),
      _cancelIntent,
    ],
  );

  AssistantOutcome _guideUnavailable(
    PhoneKnowledgeBase kb,
    GuidePlatform platform,
  ) => AssistantOutcome(
    tone: OutcomeTone.info,
    intentPrompt: true,
    icon: Icons.menu_book_rounded,
    title: '目前沒有這個操作教學',
    heard: _heard,
    guideSpeech: 'Chit ê mn̄g-tê góa iáu-bē hiáu, chhiánn koh kóng chi̍t pái.',
    buttons: [
      if (kb.guides.any((g) => g.forPlatform(platform).isNotEmpty))
        OutcomeButton(
          icon: Icons.menu_book_rounded,
          label: '查看其他教學',
          onPressed: () async => _guideMenu(
            kb.guides.where((g) => g.forPlatform(platform).isNotEmpty).toList(),
            platform,
          ),
        ),
      _cancelIntent,
    ],
  );

  Future<NetworkSnapshot> _readGuideNetwork() async {
    try {
      return await actions.networkSnapshot().timeout(
        const Duration(seconds: 4),
      );
    } catch (_) {
      return unknownNetwork;
    }
  }

  /// A background or delayed result must not replace a newer card or action.
  Future<void> refreshGuideNetwork({bool reconsiderManual = false}) async {
    final shown = outcome;
    if (_disposed || working || shown?.guideNetworkAware != true) return;
    final serial = ++_networkCheckSerial;
    guideNetworkChecking = true;
    _notify();
    final snapshot = await _readGuideNetwork();
    if (_disposed || serial != _networkCheckSerial) return;
    guideNetworkChecking = false;
    if (working || !identical(outcome, shown)) {
      _notify();
      return;
    }
    _guideNetwork = snapshot;
    if (shown!.diagnosis != null &&
        (shown.diagnosis != snapshot ||
            (reconsiderManual &&
                shown.reportedAirplane != null &&
                snapshot.airplaneMode == null))) {
      outcome = _networkDiagnosis(
        snapshot,
        forMessage: shown.networkForMessage,
        back: shown.intentBack,
      );
    }
    _notify();
  }

  Future<void> recheckGuideNetwork(AssistantOutcome shown) async {
    if (_disposed ||
        working ||
        !identical(outcome, shown) ||
        !shown.guideNetworkAware) {
      return;
    }
    if (shown.diagnosis != null) {
      await refreshGuideNetwork(reconsiderManual: true);
    } else {
      await _work(
        () => _startNetworkDiagnosis(forMessage: shown.networkForMessage),
      );
    }
  }

  Future<AssistantOutcome> _selectGuide(
    PhoneGuide guide,
    GuidePlatform platform,
  ) async {
    if (guide.id == 'message_troubleshoot' || guide.id == 'wifi_troubleshoot') {
      return _startNetworkDiagnosis(
        forMessage: guide.id == 'message_troubleshoot',
      );
    }
    return _guideStep(guide, platform, 0);
  }

  Future<AssistantOutcome> _startNetworkDiagnosis({
    required bool forMessage,
  }) async {
    final snapshot = await _readGuideNetwork();
    _guideNetwork = snapshot;
    return _networkDiagnosis(snapshot, forMessage: forMessage, back: outcome);
  }

  Future<AssistantOutcome> _openRecoveryGuide(
    String id, {
    int index = 0,
  }) async {
    final kb = phoneKnowledge ?? await PhoneKnowledgeBase.load();
    final platform = guidePlatform ?? GuidePlatform.current;
    final guide = kb.guides
        .where((g) => g.id == id && g.forPlatform(platform).length > index)
        .firstOrNull;
    return guide == null
        ? _guideUnavailable(kb, platform)
        : _guideStep(guide, platform, index);
  }

  AssistantOutcome _networkDiagnosis(
    NetworkSnapshot snapshot, {
    required bool forMessage,
    required AssistantOutcome? back,
    bool? reportedAirplane,
  }) {
    final advice = networkAdvice(snapshot, reportedAirplane: reportedAirplane);
    OutcomeButton guide(
      String id,
      String label,
      IconData icon,
      String speech, {
      int index = 0,
    }) => OutcomeButton(
      icon: icon,
      label: label,
      spokenLabel: speech,
      onPressed: () => _openRecoveryGuide(id, index: index),
    );
    final wifi = guide(
      'wifi_connect',
      '連家裡的 Wi-Fi',
      Icons.wifi_rounded,
      'Liân-siàⁿ bô-soàⁿ bāng-lō͘',
    );
    final mobile = guide(
      'mobile_data',
      '檢查門號網路',
      Icons.signal_cellular_alt,
      'Khòaⁿ chhiú-ki ê bāng-lō͘',
    );
    final airplane = guide(
      'airplane_mode',
      '檢查飛航模式',
      Icons.flight_rounded,
      'Khòaⁿ pue-hâng bô͘-sek',
    );
    final troubleshoot = guide(
      'wifi_troubleshoot',
      '檢查 Wi-Fi',
      Icons.wifi_find_rounded,
      'Khòaⁿ bô-soàⁿ bāng-lō͘',
    );
    final (detail, speech, buttons) = switch (advice) {
      NetworkAdvice.connected => (
        '手機已偵測到網路連線，但不代表一定能上網。可以先檢查原本的操作。',
        'Chhiú-ki í-keng ū bāng-lō͘, m̄-koh iáu-bē chai kám ē-tàng chiūⁿ-bāng.',
        <OutcomeButton>[
          if (forMessage)
            guide(
              'message_troubleshoot',
              '檢查 LINE 訊息',
              Icons.chat_rounded,
              'Khòaⁿ Lài ê sìn-sit',
              index: 6,
            ),
          OutcomeButton(
            icon: Icons.check_rounded,
            label: '回去再試一次',
            spokenLabel: 'Tńg khì koh chhì chi̍t pái',
            onPressed: () async => AssistantOutcome(
              tone: OutcomeTone.info,
              icon: Icons.wifi_rounded,
              title: '請再試一次原本的操作',
              detail: '尚未確認是否能上網，不會自動傳送訊息。',
              guideSpeech: 'Tńg khì koh chhì chi̍t pái.',
            ),
          ),
          troubleshoot,
        ],
      ),
      NetworkAdvice.airplane => (
        snapshot.airplaneMode == true
            ? '偵測到飛航模式已開啟。如果是不小心打開的，可以學習怎麼關掉。'
            : '你看到小飛機了。如果是不小心打開的，可以學習怎麼關掉。',
        'Nā sī bô sè-jī phah-khui pue-hâng bô͘-sek, góa kā lí kà.',
        <OutcomeButton>[airplane, wifi],
      ),
      NetworkAdvice.askAirplane => (
        '看看手機畫面最上面，有沒有小飛機的圖案？',
        'Khòaⁿ chhiú-ki ōe-bīn siōng téng-bīn, kám ū hoe-ki ê tô͘?',
        <OutcomeButton>[
          OutcomeButton(
            icon: Icons.flight_rounded,
            label: '有小飛機',
            spokenLabel: 'Ū hoe-ki',
            onPressed: () async => _networkDiagnosis(
              snapshot,
              forMessage: forMessage,
              back: outcome,
              reportedAirplane: true,
            ),
          ),
          OutcomeButton(
            icon: Icons.close_rounded,
            label: '沒有小飛機',
            spokenLabel: 'Bô hoe-ki',
            onPressed: () async => _networkDiagnosis(
              snapshot,
              forMessage: forMessage,
              back: outcome,
              reportedAirplane: false,
            ),
          ),
          guide(
            forMessage ? 'message_troubleshoot' : 'wifi_troubleshoot',
            '看不清楚，帶我一步步檢查',
            Icons.help_outline_rounded,
            'Chhiánn kā góa pang-bâng',
          ),
        ],
      ),
      NetworkAdvice.wifiOff => (
        '偵測到 Wi-Fi 沒有開啟。可以連家裡的 Wi-Fi，或檢查門號的上網服務。',
        'Bô-soàⁿ bāng-lō͘ bô khui. Ē-tàng liân-siàⁿ ka-lāi ê bāng-lō͘.',
        <OutcomeButton>[wifi, mobile],
      ),
      NetworkAdvice.noLink => (
        '目前沒有網路連線。你可以先試家裡的 Wi-Fi，或檢查門號網路。',
        'Chit-má bô bāng-lō͘. Chhiánn khòaⁿ ka-lāi ê bāng-lō͘.',
        <OutcomeButton>[
          if (snapshot.wifiEnabled == true) troubleshoot else wifi,
          mobile,
          airplane,
        ],
      ),
      NetworkAdvice.unknown => (
        '現在無法確認網路狀態，可以一步步檢查。',
        'Chit-má bē-tàng khak-jīn bāng-lō͘, chhiánn chi̍t pō͘ chi̍t pō͘ khòaⁿ.',
        <OutcomeButton>[airplane, wifi, mobile],
      ),
    };
    return AssistantOutcome(
      tone: OutcomeTone.info,
      intentPrompt: true,
      intentBack: back,
      icon: Icons.wifi_find_rounded,
      title: forMessage ? '檢查網路與訊息傳送' : '檢查網路',
      detail: detail,
      guideSpeech: speech,
      guideNetworkAware: true,
      diagnosis: snapshot,
      networkForMessage: forMessage,
      reportedAirplane: reportedAirplane,
      guideCues: advice == NetworkAdvice.askAirplane
          ? const [GuideCue(GuideSymbol.airplane, '小飛機（飛航模式）')]
          : const [],
      buttons: [...buttons, _cancelIntent],
    );
  }

  AssistantOutcome _guideStep(
    PhoneGuide guide,
    GuidePlatform platform,
    int index,
  ) {
    final steps = guide.forPlatform(platform);
    final step = steps[index];
    final last = index == steps.length - 1;
    return AssistantOutcome(
      tone: OutcomeTone.info,
      intentPrompt: true,
      intentBack: outcome,
      icon: Icons.menu_book_rounded,
      title: guide.title,
      guideProgress: '第 ${index + 1} / ${steps.length} 步',
      detail: step.text,
      guideSpeech: step.speech,
      guideCues: step.cues,
      networkForMessage: guide.id == 'message_troubleshoot',
      guideNetworkAware: const {
        'wifi_connect',
        'wifi_troubleshoot',
        'airplane_mode',
        'mobile_data',
        'message_troubleshoot',
      }.contains(guide.id),
      buttons: [
        if (!last)
          OutcomeButton(
            icon: Icons.arrow_forward_rounded,
            label: '下一步',
            onPressed: () async => _guideStep(guide, platform, index + 1),
          )
        else
          OutcomeButton(
            icon: Icons.check_rounded,
            label: '完成',
            onPressed: () async => _info(Icons.check_rounded, '教學完成'),
          ),
        _cancelIntent,
      ],
    );
  }

  AssistantOutcome _intentChoices(
    String heard,
    List<IntentCandidate> candidates,
    OutcomeButton? relatedGuides, {
    bool teach = true,
  }) {
    final offered = candidates.map((c) => c.intent).toList();
    if (candidates.isNotEmpty && candidates.first.exact) {
      final intent = candidates.first.intent;
      return AssistantOutcome(
        tone: OutcomeTone.info,
        intentPrompt: true,
        icon: Icons.help_outline_rounded,
        title: '要${intent.label}嗎？',
        heard: heard,
        buttons: [
          OutcomeButton(
            icon: Icons.check_rounded,
            label: '確認',
            onPressed: () => _run(intent.command),
          ),
          OutcomeButton(
            icon: Icons.list_alt_rounded,
            label: '選擇其他操作',
            kind: ButtonKind.quiet,
            onPressed: () async => _intentMenu(heard, offered),
          ),
          _cancelIntent,
        ],
      );
    }
    return AssistantOutcome(
      tone: OutcomeTone.info,
      intentPrompt: true,
      icon: Icons.hearing_rounded,
      title: offered.isEmpty ? '這句我還不會' : '你是想做這个嗎？',
      heard: heard,
      buttons: [
        for (final intent in offered)
          OutcomeButton(
            icon: Icons.check_circle_outline,
            label: intent.label,
            onPressed: () async => _reviewIntent(heard, intent, offered),
          ),
        ?relatedGuides,
        if (teach)
          OutcomeButton(
            icon: Icons.list_alt_rounded,
            label: '選擇其他操作',
            kind: ButtonKind.quiet,
            onPressed: () async => _intentMenu(heard, offered),
          ),
        _cancelIntent,
      ],
    );
  }

  OutcomeButton get _cancelIntent => OutcomeButton(
    icon: Icons.close_rounded,
    label: '取消',
    kind: ButtonKind.quiet,
    onPressed: () async => _info(Icons.close_rounded, '已取消'),
  );

  AssistantOutcome _intentMenu(
    String heard,
    List<LearnedIntent> offered, {
    List<LearnedIntent>? options,
  }) => AssistantOutcome(
    tone: OutcomeTone.info,
    intentPrompt: true,
    intentBack: outcome,
    icon: Icons.list_alt_rounded,
    title: '你想做啥物？',
    heard: heard,
    buttons: [
      if (options == null) ...[
        for (final (label, group) in [
          ('音量', LearnedIntent.values.sublist(0, 2)),
          ('螢幕與文字', LearnedIntent.values.sublist(2, 7)),
          ('時間與天氣', LearnedIntent.values.sublist(7)),
        ])
          OutcomeButton(
            icon: Icons.chevron_right,
            label: label,
            onPressed: () async => _intentMenu(heard, offered, options: group),
          ),
      ] else
        for (final intent in options)
          OutcomeButton(
            icon: Icons.check_circle_outline,
            label: intent.label,
            onPressed: () async => _reviewIntent(heard, intent, offered),
          ),
      _cancelIntent,
    ],
  );

  AssistantOutcome _reviewIntent(
    String heard,
    LearnedIntent intent,
    List<LearnedIntent> offered,
  ) => AssistantOutcome(
    tone: OutcomeTone.info,
    intentPrompt: true,
    intentBack: outcome,
    icon: Icons.help_outline_rounded,
    title: '要${intent.label}嗎？',
    detail: learningEnabled ? '記住後，下次講這句就會推薦這個操作。' : null,
    heard: heard,
    buttons: [
      if (learningEnabled)
        OutcomeButton(
          icon: Icons.bookmark_add_rounded,
          label: '記住並執行',
          onPressed: () async {
            if (!learningEnabled) {
              return _info(Icons.info_outline, '學習已關閉，請重新操作');
            }
            try {
              if (!await intentLearning!.remember(
                heard,
                intent,
                sounds,
                alternatives: offered,
                enabled: () => !_disposed && learningEnabled,
              )) {
                return _info(Icons.info_outline, '未記住這句指令');
              }
            } catch (_) {
              return _problem(Icons.error_outline, '無法記住這句指令', detail: '請再試一次');
            }
            return _run(intent.command);
          },
        ),
      OutcomeButton(
        icon: Icons.check_rounded,
        label: '只執行這次',
        onPressed: () => _run(intent.command),
      ),
      _cancelIntent,
    ],
  );

  /// Return to the actual preceding intent screen, without executing or
  /// learning anything. At the root, return to the microphone.
  void backIntent(AssistantOutcome current) {
    if (_disposed ||
        working ||
        !current.intentPrompt ||
        !identical(outcome, current)) {
      return;
    }
    outcome = current.intentBack;
    _notify();
    unawaited(refreshGuideNetwork());
  }

  /// Catches up with the light after it was switched outside the app, for
  /// example from the control centre, so the screen does not keep saying
  /// "手電筒開了" over a dark light.
  Future<void> syncTorch() async {
    if (working) return;
    final on = await actions.torchIsOn();
    if (_disposed || working || on == null || on == torchOn) return;
    torchOn = on;
    final shown = outcome;
    if (!on && shown != null && shown.icon == Icons.flashlight_on_rounded) {
      outcome = AssistantOutcome(
        tone: OutcomeTone.done,
        icon: Icons.flashlight_off_rounded,
        title: '手電筒關了',
        heard: shown.heard,
      );
    }
    _notify();
  }

  /// The off button that stays on screen while the light is on.
  Future<void> switchTorchOff() => _work(() async {
    _heard = null;
    return _torch(on: false);
  });

  /// The help card behind the SOS button. It calls no one by itself.
  Future<void> showEmergency() => _work(() async {
    _scamPromptExpires = null;
    _heard = null;
    return _help();
  }, fresh: true);

  /// Picks one of the contacts offered by the current card.
  Future<void> choose(ContactEntry contact) async {
    final onChoice = outcome?.onChoice;
    if (onChoice != null) await _work(() => onChoice(contact));
  }

  Future<void> press(OutcomeButton button) async {
    if (!(outcome?.buttons.contains(button) ?? false)) return;
    await _work(button.onPressed);
  }

  /// A delayed transcript must never apply to another contact or command.
  Future<bool> answerAlias(AssistantOutcome prompt, String heard) async {
    if (_disposed ||
        working ||
        prompt.aliasPrompt == null ||
        !identical(prompt, outcome)) {
      return false;
    }
    final reply = prompt.aliasPrompt!.identify
        ? switch (normalizeTranscript(heard)) {
            '對' ||
            '對啊' ||
            '著' ||
            '是' ||
            '是的' ||
            '是伊' ||
            '就是他' ||
            '就是她' ||
            '就是伊' => AliasReply.identify,
            '不是' || '毋是' || '毋愛' || '取消' || '不要' => AliasReply.cancel,
            _ => null,
          }
        : parseAliasReply(heard);
    if (reply == null) return false;
    final button = prompt.buttons.singleWhere((b) => b.aliasReply == reply);
    await press(button);
    return true;
  }

  void clear() {
    if (outcome == null) return;
    outcome = null;
    _notify();
  }

  AssistantOutcome _setupHome({required bool navigate}) {
    if (usesPairedFamily) {
      return _info(Icons.home_outlined, '請家人在常用地址設定住家');
    }
    AssistantOutcome review(String destination, String label) =>
        _confirm('要設為住家嗎？', label, () async {
          final prefs = await SharedPreferences.getInstance();
          if (!await prefs.setStringList(_homeKey, [destination, label])) {
            return _problem(Icons.home_outlined, '住家地址儲存失敗');
          }
          return navigate
              ? _confirmHome(destination, label)
              : _done(Icons.home_outlined, '已儲存住家地址', detail: label);
        });
    return AssistantOutcome(
      tone: OutcomeTone.info,
      icon: Icons.home_outlined,
      title: '設定住家地址',
      detail: '人在家時才選目前位置。住址只存在這支手機。',
      heard: _heard,
      buttons: [
        OutcomeButton(
          icon: Icons.my_location,
          label: '使用目前位置',
          onPressed: () async {
            final result = await actions.locate();
            if (result is! LocationFound) return _locationProblem(result);
            final p = result.place;
            return review('${p.latitude},${p.longitude}', p.label);
          },
        ),
        if (enterHomeAddress case final enter?)
          OutcomeButton(
            icon: Icons.edit_outlined,
            label: '輸入住址',
            onPressed: () async {
              final address = (await enter())?.trim();
              if (address == null || address.isEmpty) return null;
              return review(address, address);
            },
          ),
        OutcomeButton(
          icon: Icons.close,
          label: '取消',
          kind: ButtonKind.quiet,
          onPressed: () async => _info(Icons.close_rounded, '已取消'),
        ),
      ],
    );
  }

  AssistantOutcome _confirmHome(String destination, String label) => _confirm(
    '要開啟導航嗎？',
    label,
    () async => await actions.navigate(destination)
        ? _done(Icons.near_me_rounded, '帶你去$label')
        : _problem(Icons.wrong_location_rounded, '打不開地圖'),
  );

  Future<void> _work(OutcomeStep step, {bool fresh = false}) async {
    if (_disposed || working) return;
    working = true;
    _networkCheckSerial++;
    guideNetworkChecking = false;
    if (fresh) {
      outcome = null;
      _attempt = null;
    }
    _notify();
    try {
      final next = await step();
      if (next != null) outcome = next;
    } catch (_) {
      outcome = _problem(
        Icons.error_outline_rounded,
        '這件事沒有做成',
        detail: '請再試一次',
      );
    } finally {
      working = false;
      _notify();
      if (outcome?.guideNetworkAware == true && outcome?.diagnosis == null) {
        await refreshGuideNetwork();
      }
    }
  }

  AssistantOutcome _confirm(
    String title,
    String? detail,
    OutcomeStep execute, {
    OutcomeButton? correction,
    VoidCallback? onCancel,
    bool dial = false,
  }) {
    final previous = outcome;
    var used = false;
    return AssistantOutcome(
      tone: OutcomeTone.info,
      icon: Icons.help_outline_rounded,
      title: title,
      callTurn: dial ? CallTurn.confirm : null,
      detail: detail,
      heard: _heard,
      buttons: [
        OutcomeButton(
          icon: Icons.check_rounded,
          label: '確認',
          onPressed: () async {
            if (used) return null;
            used = true;
            return await execute() ??
                previous ??
                _done(Icons.check_rounded, '已開啟');
          },
        ),
        OutcomeButton(
          icon: Icons.close_rounded,
          label: '取消',
          kind: ButtonKind.quiet,
          onPressed: () async {
            used = true;
            onCancel?.call();
            return _info(Icons.close_rounded, '已取消');
          },
        ),
        ?correction,
      ],
    );
  }

  /// [guessed] is for a command made out by sound from words that did not
  /// say it as written. Such a command calls no one and changes no setting
  /// before the person has agreed.
  Future<AssistantOutcome?> _run(
    VoiceCommand command, {
    bool confirmed = false,
    bool guessed = false,
  }) async {
    if (command case NavigateCommand(:final place) when !confirmed) {
      final destination = normalizeTranscript(place);
      final home = homeLabels.contains(destination);
      if (home && !usesPairedFamily) {
        final saved = (await SharedPreferences.getInstance()).getStringList(
          _homeKey,
        );
        if (saved == null || saved.length != 2 || saved.first.trim().isEmpty) {
          return _setupHome(navigate: true);
        }
        return _confirmHome(saved.first, saved.last);
      }
      final matches = home
          ? {
              for (final address in {
                ...homeAddresses,
                for (final entry in familyPlaces.entries)
                  if (homeLabels.contains(entry.key)) entry.value.trim(),
              })
                if (address.isNotEmpty) address: address,
            }
          : _familyPlaceMatches(destination);
      if (home && matches.isEmpty) {
        return _problem(
          Icons.home_outlined,
          '還沒設定住家地址',
          detail: '請在家人端的常用地址新增「家」並發布',
        );
      }
      if (matches.length == 1) {
        command = NavigateCommand(matches.values.single);
      } else if (matches.length > 1) {
        return AssistantOutcome(
          tone: OutcomeTone.info,
          icon: Icons.place_outlined,
          title: '要去哪一個地點？',
          heard: _heard,
          buttons: [
            for (final MapEntry(key: name, value: address) in matches.entries)
              OutcomeButton(
                icon: Icons.place_outlined,
                label: name,
                onPressed: () async => _confirm(
                  '要開啟導航嗎？',
                  address,
                  () => _run(NavigateCommand(address), confirmed: true),
                ),
              ),
          ],
        );
      }
    }
    if (!confirmed) {
      final prompt = switch (command) {
        OpenAppCommand(:final app) => ('要開啟 ${app.label} 嗎？', app.label),
        OpenNamedAppCommand(:final name) => ('要開啟 $name 嗎？', name),
        DialNumberCommand(:final number)
            when guessed || !['119', '110', '112'].contains(number) =>
          ('要撥打電話嗎？', number),
        NavigateCommand(:final place) => ('要開啟導航嗎？', place),
        SendMessageCommand(viaLine: true, :final body) => (
          '要開啟 LINE 嗎？',
          '內容：$body\n開啟後選擇收件人並送出',
        ),
        VideoSearchCommand(:final query) => ('要開啟 YouTube 嗎？', query),
        WeatherCommand() => ('要開啟網頁查天氣嗎？', '搜尋：今天天氣'),
        StopLocationSharingCommand()
            when guessed && onStopSharingLocation != null =>
          ('要停止位置共享嗎？', null),
        _ => null,
      };
      if (prompt != null) {
        return _confirm(
          prompt.$1,
          prompt.$2,
          () => _run(command, confirmed: true),
        );
      }
    }

    final needsNetwork =
        command is VideoSearchCommand ||
        command is WeatherCommand ||
        command is OpenAppCommand &&
            const {
              PhoneApp.line,
              PhoneApp.youtube,
              PhoneApp.facebook,
            }.contains(command.app) ||
        command is SendMessageCommand && command.viaLine;
    if (needsNetwork && await actions.isOffline()) {
      return AssistantOutcome(
        tone: OutcomeTone.problem,
        icon: Icons.wifi_off_rounded,
        title: '手機目前沒有網路連線',
        detail: '可能是飛航模式或上網功能關掉了，先檢查看看。',
        heard: _heard,
        buttons: [
          OutcomeButton(
            icon: Icons.wifi_find_rounded,
            label: '檢查網路',
            onPressed: () => _startNetworkDiagnosis(
              forMessage:
                  command is SendMessageCommand && command.viaLine ||
                  command is OpenAppCommand && command.app == PhoneApp.line,
            ),
          ),
        ],
      );
    }
    switch (command) {
      case SetHomeCommand():
        return _setupHome(navigate: false);
      case AccessCommand():
        final (icon, title) = switch (command) {
          AccessCommand.volumeUp => (Icons.volume_up, '已調整媒體音量'),
          AccessCommand.volumeDown => (Icons.volume_down, '已調整媒體音量'),
          AccessCommand.brightnessUp ||
          AccessCommand.brightnessDown => (Icons.brightness_6, '已調整螢幕亮度'),
          AccessCommand.brightnessReset => (Icons.brightness_auto, '已恢復螢幕亮度'),
          AccessCommand.textUp => (Icons.text_increase, '文字已放大'),
          AccessCommand.textDown => (Icons.text_decrease, '文字已縮小'),
          AccessCommand.textReset => (Icons.text_fields, '已恢復文字大小'),
          AccessCommand.magnifier => (Icons.zoom_in, '已開啟放大鏡'),
        };
        return switch (await AccessibilityControls.run(command)) {
          'ok' => _done(icon, title),
          'slider' => _info(icon, '請滑動調整音量'),
          'limit' => _info(icon, '已經調到極限了'),
          'denied' => _problem(icon, '請允許使用相機', detail: '請在手機設定開啟安心 BAN 的相機權限'),
          _ => _problem(icon, '目前無法使用這項功能'),
        };
      case OpenAppCommand(:final app):
        return await actions.openApp(app)
            ? _done(_appIcon(app), _words('已打開', app.label))
            : _problem(Icons.search_off_rounded, _words('手機裡找不到', app.label));
      case OpenNamedAppCommand(:final name, :final certain):
        final label = await actions.openNamedApp(name);
        if (label != null) {
          return _done(Icons.apps_rounded, _words('已打開', label));
        }
        return certain
            ? _problem(
                Icons.search_off_rounded,
                '找不到「$name」',
                detail: '手機裡沒有這個 App',
              )
            : _unknown();
      case CallContactCommand(name: ''):
        return _info(Icons.call_rounded, '要打給誰？', detail: '例如：打予阿明');
      case CallContactCommand(:final name):
        _attempt = learningEnabled ? CallAttempt(name) : null;
        return _withContact(
          name,
          '要打給哪一位？',
          (contact) => _call(
            contact,
            correction: aliases == null ? null : _pickInstead(name),
          ),
          correct: true,
        );
      case DialNumberCommand(:final number):
        return await actions.dial(number)
            ? _done(Icons.call_rounded, '撥打 $number')
            : _cannotDial();
      case FlashlightCommand(:final on):
        // Just "手電筒" switches it over.
        return _torch(on: on ?? !torchOn);
      case NavigateCommand(:final place):
        return await actions.navigate(place)
            ? _done(Icons.near_me_rounded, '帶你去$place')
            : _problem(Icons.wrong_location_rounded, '打不開地圖');
      case WhereAmICommand():
        return _whereAmI();
      case ShareLocationCommand() when onShareLocation != null:
        await onShareLocation!();
        return null;
      case StopLocationSharingCommand():
        if (onStopSharingLocation case final stop?) {
          await stop();
          return null;
        }
        return _info(Icons.location_off_outlined, '目前沒有共享位置');
      case ShareLocationCommand(viaLine: true):
        return _sendLocation(viaLine: true);
      case ShareLocationCommand(name: ''):
        return _sendLocation(to: emergencyContact);
      case ShareLocationCommand(:final name):
        return _withContact(
          name,
          '要傳給哪一位？',
          (contact) => _sendLocation(to: contact),
        );
      case SendMessageCommand(viaLine: true, :final body):
        return await actions.shareOnLine(body)
            ? _done(Icons.chat_rounded, '選一位朋友傳 LINE', detail: '「$body」')
            : _problem(Icons.search_off_rounded, '手機裡找不到 LINE');
      case SendMessageCommand(name: ''):
        return _info(Icons.sms_rounded, '要傳給誰？', detail: '例如：傳簡訊給阿明');
      case SendMessageCommand(:final name, :final body):
        return _withContact(name, '要傳給哪一位？', (contact) => _text(contact, body));
      case EmergencyCommand():
        final contact = usesPairedFamily ? null : emergencyContact;
        final dialed =
            !guessed && contact != null && await actions.dial(contact.number);
        return _help(dialed: dialed);
      case UnwellCommand(:final urgent):
        return _unwell(urgent: urgent);
      case LostCommand():
        return _lost();
      case SetEmergencyContactCommand() || ClearEmergencyContactCommand()
          when usesPairedFamily:
        return _info(Icons.people_alt_outlined, '求助位置會傳給已配對的家人');
      case SetEmergencyContactCommand(name: ''):
        return _contactCard();
      case SetEmergencyContactCommand(:final name):
        return _withContact(
          name,
          '要設定哪一位？',
          guessed ? _askToSave : _saveContact,
          unsure: _askToSave,
        );
      case ClearEmergencyContactCommand():
        // The card shows who it is and has the button to take them off.
        if (guessed) return _contactCard();
        await store.save(null);
        emergencyContact = null;
        return _done(Icons.person_off_rounded, '已取消緊急聯絡人');
      case VideoSearchCommand(:final query):
        return await actions.searchVideo(query)
            ? _done(Icons.smart_display_rounded, '在 YouTube 找「$query」')
            : _problem(Icons.search_off_rounded, '打不開 YouTube');
      case WeatherCommand():
        return await actions.searchWeb('今天天氣')
            ? _done(Icons.wb_sunny_rounded, '幫你查天氣')
            : _problem(Icons.cloud_off_rounded, '現在查不到天氣');
      case TimeCommand():
        return _info(Icons.schedule_rounded, '現在是${_clock(_now())}');
      case DateCommand(:final lunar):
        final today = _now();
        final moon = LunarDate(today);
        final solar = '${today.month} 月 ${today.day} 日';
        final weekday = '星期${_weekdays[today.weekday - 1]}';
        return lunar
            ? _info(
                Icons.calendar_month_rounded,
                '農曆${moon.monthDay}',
                detail: '${moon.year}年 · $weekday',
              )
            : _info(
                Icons.calendar_month_rounded,
                '今天 $solar',
                detail: '$weekday · 農曆${moon.monthDay}',
              );
      case UnknownCommand():
        return _unknown();
    }
  }

  /// Finds [name] in the contacts and continues with that person. Asks which
  /// one when several fit.
  ///
  /// When no one is called [name] as written, it goes by sound ("阿銘" for
  /// 阿明). [then] must ask before it acts on such a guess; if it does not,
  /// pass an [unsure] that does.
  Future<AssistantOutcome?> _withContact(
    String name,
    String question,
    Future<AssistantOutcome?> Function(ContactEntry contact) then, {
    bool correct = false,
    Future<AssistantOutcome?> Function(ContactEntry contact)? unsure,
  }) async {
    final scores = correct ? (_attempt?.scores ?? <ContactEntry, int>{}) : null;
    final learnedSounds = correct && learningEnabled
        ? await feedback?.adaptiveSounds(sounds, _now())
        : null;
    final contactSounds = learningEnabled ? learnedSounds ?? sounds : sounds;
    Future<AssistantOutcome?> offer(
      List<ContactEntry> found, {
      ContactEntry? pinned,
    }) async {
      var checkTitle = false;
      var checkRecovered = false;
      var offerAlias = false;
      if (correct) {
        final key = normalizeTranscript(name);
        final candidates = [?pinned, ...found];
        final assigned = <ContactEntry>{
          ?pinned,
          for (final c in found)
            if (usesPairedFamily &&
                familyContacts.contains(c) &&
                c.aliases.any((a) => normalizeTranscript(a) == key))
              c,
        };
        final history = learningEnabled
            ? await feedback?.evidence(name, candidates, _now())
            : null;
        offerAlias =
            (usesPairedFamily ? requestAlias != null : aliases != null) &&
            assigned.isEmpty &&
            !candidates.any((c) => scores?[c] == 10000);
        checkTitle =
            pinned == null &&
            assigned.isEmpty &&
            needsTitleCheck(key, candidates);
        checkRecovered =
            pinned == null &&
            assigned.isEmpty &&
            candidates.any(
              (c) =>
                  isNameEditScore(scores?[c]) ||
                  (!identical(contactSounds, sounds) &&
                      matchContacts(
                        key,
                        [c],
                        sounds: sounds,
                        checkTitles: true,
                      ).isEmpty),
            );
        found = confidenceChoices(
          key,
          candidates,
          scores!,
          assigned: assigned,
          history: history,
          sounds: contactSounds,
        );
        if (found.isEmpty) {
          return AssistantOutcome(
            tone: OutcomeTone.problem,
            icon: Icons.person_search_rounded,
            title: '請再說一次要打給誰',
            heard: _heard,
            buttons: [
              if (aliases != null) _pickInstead(name, missing: true),
              if (requestAlias != null) _helpWithName(name),
            ],
          );
        }
        _attempt?.shown = List.of(found);
      }
      if (found.length == 1) {
        if (checkTitle ||
            checkRecovered ||
            (offerAlias && scores?[found.single] == 6000)) {
          return _identifyTitle(name, found.single);
        }
        final asWritten = matchContacts(name, found).isNotEmpty;
        return (asWritten ? then : unsure ?? then)(found.single);
      }
      // Picking one from the list is agreeing to it.
      return AssistantOutcome(
        tone: OutcomeTone.info,
        icon: Icons.people_alt_rounded,
        title: question,
        heard: _heard,
        buttons: [
          if (correct && aliases != null) _pickInstead(name),
          if (correct && requestAlias != null) _helpWithName(name),
        ],
        choices: found,
        callTurn: correct ? CallTurn.select : null,
        onChoice: checkRecovered
            ? (contact) => _afterIdentification(name, contact)
            : offerAlias
            ? (contact) async => _askAlias(name, contact)
            : checkTitle
            ? (contact) => _afterIdentification(name, contact)
            : correct && requestAlias != null
            ? (contact) =>
                  _call(contact, suggestion: _suggestContact(name, contact))
            : then,
      );
    }

    final saved = matchContacts(
      name,
      familyContacts,
      limit: 3,
      scores: scores,
      checkTitles: correct,
    );
    ContactsAccess access;
    try {
      access = await actions.loadContacts(requestPermission: saved.isEmpty);
    } on Exception {
      if (saved.isNotEmpty) return offer(saved);
      rethrow;
    }
    final listed = _listed();
    final matches = matchContacts(
      name,
      [
        ...familyContacts,
        // Someone the family listed is not offered again from the phone book.
        ...access.contacts.where((contact) => !listed(contact)),
      ],
      limit: 3,
      sounds: contactSounds,
      includePhoneticAlternatives: true,
      checkTitles: correct,
      allowNameEdits: correct,
      scores: scores,
    );
    if (correct && access.granted && !usesPairedFamily) {
      final learned = await aliases?.find(
        normalizeTranscript(name),
        access.contacts,
      );
      if (learned != null) {
        final others = matches.where(
          (c) => asDialed(c.number) != asDialed(learned.number),
        );
        final alternatives = others.take(2).toList();
        return offer(
          needsTitleCheck(normalizeTranscript(name), alternatives)
              ? []
              : alternatives,
          pinned: learned,
        );
      }
    }
    if (matches.isNotEmpty) return offer(matches);
    if (!access.granted) {
      return AssistantOutcome(
        tone: OutcomeTone.problem,
        icon: Icons.contacts_rounded,
        title: '需要通訊錄權限',
        detail: '才能照名字找到人',
        heard: _heard,
        buttons: [_settingsButton],
      );
    }
    if (correct && aliases != null) {
      return AssistantOutcome(
        tone: OutcomeTone.problem,
        icon: Icons.person_search_rounded,
        title: '找不到「$name」',
        heard: _heard,
        buttons: [
          _pickInstead(name, missing: true),
          if (requestAlias != null) _helpWithName(name),
          OutcomeButton(
            icon: Icons.close_rounded,
            label: '取消',
            kind: ButtonKind.quiet,
            onPressed: () async => _info(Icons.close_rounded, '已取消'),
          ),
        ],
      );
    }
    return _problem(
      Icons.person_search_rounded,
      '找不到「$name」',
      detail: '通訊錄裡沒有這個名字',
    );
  }

  OutcomeButton _helpWithName(String name) => OutcomeButton(
    label: '請家人協助',
    icon: Icons.people_outline,
    kind: ButtonKind.quiet,
    onPressed: () async => _confirm('把「$name」傳給家人嗎？', '請家人設定這個稱謂', () async {
      try {
        if (!await requestAlias!(name, null)) {
          return _done(Icons.schedule, '已暫存，連線後會自動重送');
        }
        return _done(Icons.check_rounded, '已請家人協助');
      } on AliasQueueFull {
        return _problem(
          Icons.storage_rounded,
          '暫存已滿，這次沒有送出',
          detail: '請等先前的請求送出後，再試一次',
        );
      } catch (_) {
        return _problem(
          Icons.cloud_off_outlined,
          '未能確認送出',
          detail: '請確認網路及家人配對後再試',
        );
      }
    }),
  );

  OutcomeButton _suggestContact(String name, ContactEntry contact) =>
      OutcomeButton(
        icon: Icons.people_outline,
        label: '請家人記住',
        kind: ButtonKind.quiet,
        onPressed: () async => AssistantOutcome(
          tone: OutcomeTone.info,
          icon: Icons.people_outline,
          title: '把「$name」和聯絡人傳給家人嗎？',
          detail: '${contact.name}　${contact.number}',
          buttons: [
            OutcomeButton(
              icon: Icons.send_outlined,
              label: '送給家人',
              onPressed: () async {
                try {
                  final sent = await requestAlias!(name, contact);
                  return await _call(
                    contact,
                    status: sent ? '已送給家人確認' : '已暫存，連線後會自動重送',
                  );
                } on AliasQueueFull {
                  return _call(
                    contact,
                    status: '暫存已滿，這次沒有送出。請稍後再試',
                    suggestion: _suggestContact(name, contact),
                  );
                } catch (_) {
                  return _call(
                    contact,
                    status: '未能確認送出',
                    suggestion: _suggestContact(name, contact),
                  );
                }
              },
            ),
            OutcomeButton(
              icon: Icons.close_rounded,
              label: '取消',
              kind: ButtonKind.quiet,
              onPressed: () =>
                  _call(contact, suggestion: _suggestContact(name, contact)),
            ),
          ],
        ),
      );

  AssistantOutcome _identifyTitle(String name, ContactEntry contact) =>
      AssistantOutcome(
        tone: OutcomeTone.info,
        icon: Icons.person_search_rounded,
        heard: _heard,
        title: '你說的「$name」是 ${contact.name} 嗎？',
        detail: contact.number,
        aliasPrompt: (
          name: name,
          contact: contact,
          failed: false,
          identify: true,
          family: false,
        ),
        buttons: [
          OutcomeButton(
            icon: Icons.check_rounded,
            label: '對，是這位',
            aliasReply: AliasReply.identify,
            onPressed: () => _afterIdentification(name, contact),
          ),
          _pickInstead(name),
          if (requestAlias != null) _helpWithName(name),
          OutcomeButton(
            icon: Icons.close_rounded,
            label: '取消',
            aliasReply: AliasReply.cancel,
            onPressed: () async => _info(Icons.close_rounded, '已取消'),
          ),
        ],
      );

  Future<AssistantOutcome?> _afterIdentification(
    String name,
    ContactEntry picked,
  ) async {
    _attempt?.manual = true;
    if (usesPairedFamily ? requestAlias == null : aliases == null) {
      return _call(picked);
    }
    return _askAlias(name, picked);
  }

  OutcomeButton _pickInstead(String name, {bool missing = false}) =>
      OutcomeButton(
        icon: Icons.contacts_rounded,
        label: missing ? '從通訊錄選擇' : '改選其他人',
        kind: missing ? ButtonKind.primary : ButtonKind.quiet,
        onPressed: () async {
          final picked = await actions.pickContact();
          if (picked == null || picked.numbers.isEmpty) return null;
          return _afterIdentification(name, picked);
        },
      );

  AssistantOutcome _askAlias(
    String name,
    ContactEntry picked, {
    bool failed = false,
  }) {
    return AssistantOutcome(
      tone: OutcomeTone.info,
      icon: Icons.person_add_rounded,
      aliasPrompt: (
        name: name,
        contact: picked,
        failed: failed,
        identify: false,
        family: usesPairedFamily,
      ),
      title: failed ? '儲存失敗，請重試或只撥這次' : '以後說「$name」就找 ${picked.name} 嗎？',
      detail: picked.number,
      heard: _heard,
      buttons: [
        if (editAlias != null)
          OutcomeButton(
            icon: Icons.edit_outlined,
            label: '修改稱謂',
            onPressed: () async {
              final edited = await editAlias!(name);
              if (edited == null || normalizeTranscript(edited).isEmpty) {
                return null;
              }
              return _askAlias(edited, picked);
            },
          ),
        OutcomeButton(
          icon: Icons.bookmark_add_rounded,
          label: usesPairedFamily ? '請家人記住' : '記住稱謂',
          aliasReply: AliasReply.remember,
          onPressed: () async {
            if (usesPairedFamily) {
              return _suggestContact(name, picked).onPressed();
            }
            try {
              await aliases!.save(normalizeTranscript(name), picked);
            } catch (_) {
              return _askAlias(name, picked, failed: true);
            }
            if (_attempt?.name != name) {
              final original = _attempt?.name;
              _attempt = CallAttempt(name)
                ..manual = true
                ..phoneticCorrection = original != null && learningEnabled
                    ? sounds?.correctionKey(
                        normalizeTranscript(original),
                        normalizeTranscript(name),
                      )
                    : null;
            }
            _attempt?.remembered = true;
            return _call(picked);
          },
        ),
        OutcomeButton(
          icon: Icons.call_rounded,
          label: '只撥這次',
          aliasReply: AliasReply.once,
          onPressed: () => _call(picked),
        ),
        OutcomeButton(
          icon: Icons.close_rounded,
          label: '取消',
          aliasReply: AliasReply.cancel,
          kind: ButtonKind.quiet,
          onPressed: () async => _info(Icons.close_rounded, '已取消'),
        ),
      ],
    );
  }

  /// Tells whether the family listed a phone book entry themselves: the same
  /// number, under every name the entry goes by.
  bool Function(ContactEntry contact) _listed() {
    Set<String> names(ContactEntry entry) => {
      for (final label in [entry.name, ?entry.nickname, ...entry.aliases])
        if (normalizeTranscript(label).isNotEmpty) normalizeTranscript(label),
    };
    // Each number the family gave, with the names they gave it.
    final saved = <String, Set<String>>{};
    for (final contact in familyContacts) {
      for (final number in contact.numbers.map(asDialed)) {
        if (number.isNotEmpty) (saved[number] ??= {}).addAll(names(contact));
      }
    }
    return (contact) => contact.numbers.any(
      (number) => saved[asDialed(number)]?.containsAll(names(contact)) ?? false,
    );
  }

  /// The closest saved names, with one choice per distinct address.
  Map<String, String> _familyPlaceMatches(String place) {
    final address = familyPlaces[place];
    if (address != null) return {place: address};
    final table = sounds;
    if (table == null) return {};
    final closest = <String, String>{};
    int? least;
    for (final MapEntry(key: name, value: saved) in familyPlaces.entries) {
      final cost = table.alike(place, name);
      if (cost == null || (least != null && cost > least)) continue;
      if (least == null || cost < least) {
        closest.clear();
        least = cost;
      }
      closest.putIfAbsent(saved, () => name);
    }
    return {for (final entry in closest.entries) entry.value: entry.key};
  }

  Future<AssistantOutcome?> _call(
    ContactEntry contact, {
    OutcomeButton? correction,
    OutcomeButton? suggestion,
    String? status,
  }) async {
    final attempt = _attempt;
    void finish(bool confirmed) {
      if (attempt != null && identical(attempt, _attempt) && learningEnabled) {
        feedback?.record(attempt, contact, confirmed, _now());
      }
      _attempt = null;
    }

    return _confirm(
      '要打給 ${contact.name} 嗎？',
      status == null ? contact.number : '${contact.number}\n$status',
      () async {
        finish(true);
        return await actions.dial(contact.number)
            ? _done(
                Icons.call_rounded,
                '打給 ${contact.name}',
                detail: contact.number,
              )
            : _cannotDial();
      },
      dial: true,
      onCancel: () => finish(false),
      correction: suggestion ?? correction,
    );
  }

  Future<AssistantOutcome?> _text(ContactEntry contact, String body) async =>
      _confirm(
        '要傳簡訊給 ${contact.name} 嗎？',
        '${contact.number}\n$body\n開啟後仍需按送出',
        () async => await actions.composeSms(number: contact.number, body: body)
            ? _done(
                Icons.sms_rounded,
                '傳簡訊給 ${contact.name}',
                detail: body.isEmpty ? contact.number : '「$body」',
              )
            : _cannotText(),
      );

  /// The help card: call the emergency contact or 119, or send the location.
  AssistantOutcome _help({bool dialed = false}) {
    final contact = usesPairedFamily ? null : emergencyContact;
    return AssistantOutcome(
      tone: OutcomeTone.problem,
      icon: Icons.phone_in_talk_rounded,
      title: dialed && contact != null ? '正在打給 ${contact.name}' : '需要幫忙嗎？',
      detail: '家人可能無法即時看到。緊急時請直接撥 119。',
      heard: _heard,
      buttons: [
        if (contact != null) _callFamilyButton(ButtonKind.urgent),
        _call119Button,
        _sendMyLocationButton(ButtonKind.quiet),
        if (!usesPairedFamily)
          OutcomeButton(
            icon: Icons.contact_emergency_rounded,
            label: contact == null ? '設定緊急聯絡人' : '管理緊急聯絡人',
            kind: ButtonKind.quiet,
            onPressed: () async => _contactCard(),
          ),
      ],
    );
  }

  OutcomeButton get _call119Button => OutcomeButton(
    icon: Icons.local_hospital_rounded,
    label: '打 119',
    kind: ButtonKind.urgent,
    onPressed: () => _dial('119'),
  );

  OutcomeButton _sendMyLocationButton(ButtonKind kind) {
    final contact = usesPairedFamily ? null : emergencyContact;
    return OutcomeButton(
      icon: Icons.share_location_rounded,
      label: onFamilySos != null
          ? '通知家人我的位置'
          : contact == null
          ? '用 LINE 傳我的位置'
          : '把位置傳給 ${contact.name}',
      kind: kind,
      onPressed: onFamilySos == null
          ? () => _sendLocation(to: contact, urgent: true)
          : () async => _confirm(
              '要通知家人嗎？',
              '只傳送一次目前位置給配對家人，不會啟動持續定位或派遣救援。',
              _sendFamilySos,
            ),
    );
  }

  /// Calls the emergency contact. Without one, asks who to call: from the
  /// family's list when paired, or else from the phone book.
  OutcomeButton _callFamilyButton(ButtonKind kind) {
    final contact = usesPairedFamily ? null : emergencyContact;
    return OutcomeButton(
      icon: Icons.call_rounded,
      label: contact == null ? '打給家人' : '打給 ${contact.name}',
      kind: kind,
      onPressed: () async {
        if (contact != null) return _dial(contact.number);
        if (familyContacts.isNotEmpty) {
          return AssistantOutcome(
            tone: OutcomeTone.info,
            icon: Icons.people_alt_rounded,
            title: '要打給誰？',
            heard: _heard,
            choices: List.of(familyContacts),
            onChoice: _call,
          );
        }
        final picked = await actions.pickContact();
        return picked == null ? null : _call(picked);
      },
    );
  }

  /// For "我頭暈": who to call. It says nothing about what is wrong.
  AssistantOutcome _unwell({required bool urgent}) => AssistantOutcome(
    tone: OutcomeTone.problem,
    icon: Icons.local_hospital_rounded,
    title: urgent ? '要打 119 嗎？' : '要找人幫忙嗎？',
    detail: urgent ? '這種情況不要等，請先打 119。' : '很不舒服，或是突然發生，請直接打 119。',
    heard: _heard,
    buttons: [
      if (urgent) _call119Button,
      _callFamilyButton(urgent ? ButtonKind.primary : ButtonKind.urgent),
      if (!urgent) _call119Button,
      _sendMyLocationButton(ButtonKind.quiet),
    ],
  );

  Future<AssistantOutcome> _lost() async => AssistantOutcome(
    tone: OutcomeTone.problem,
    icon: Icons.wrong_location_rounded,
    title: '要讓家人知道你在哪裡嗎？',
    detail: '先待在安全的地方，不要急著走。',
    heard: _heard,
    buttons: [
      _sendMyLocationButton(ButtonKind.primary),
      _callFamilyButton(ButtonKind.primary),
      // Without a saved home this would offer to save the place someone is
      // lost at as their home.
      if (await _knowsHome())
        OutcomeButton(
          icon: Icons.home_outlined,
          label: '帶我回家',
          kind: ButtonKind.quiet,
          onPressed: () => _run(const NavigateCommand('家')),
        ),
    ],
  );

  Future<bool> _knowsHome() async {
    if (usesPairedFamily) {
      return homeAddresses.any((address) => address.isNotEmpty) ||
          familyPlaces.entries.any(
            (place) =>
                homeLabels.contains(place.key) && place.value.trim().isNotEmpty,
          );
    }
    try {
      final saved = (await SharedPreferences.getInstance()).getStringList(
        _homeKey,
      );
      return saved != null &&
          saved.length == 2 &&
          saved.first.trim().isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  AssistantOutcome _scamCard(ScamAdvice advice) => AssistantOutcome(
    tone: OutcomeTone.info,
    icon: Icons.shield_outlined,
    title: advice.title,
    detail: advice.detail,
    buttons: [
      if (advice != ScamAdvice.ask) ...[
        _callFamilyButton(ButtonKind.primary),
        OutcomeButton(
          icon: Icons.support_agent_rounded,
          label: '打 165 反詐騙專線',
          kind: ButtonKind.quiet,
          onPressed: () => _dial('165'),
        ),
      ],
    ],
  );

  /// Keeps the card when the call starts, so its other buttons stay at hand.
  Future<AssistantOutcome?> _dial(String number) async =>
      await actions.dial(number) ? null : _cannotDial();

  Future<AssistantOutcome?> _whereAmI() async {
    final result = await actions.locate();
    if (result is! LocationFound) return _locationProblem(result);
    final place = result.place;
    final contact = emergencyContact;
    return AssistantOutcome(
      tone: OutcomeTone.info,
      icon: Icons.location_on_rounded,
      title: '你在這裡',
      detail: place.label,
      heard: _heard,
      buttons: [
        OutcomeButton(
          icon: Icons.map_rounded,
          label: '打開地圖',
          onPressed: () async => _confirm(
            '要開啟地圖嗎？',
            place.label,
            () async => await actions.openMap(place)
                ? null
                : _problem(Icons.wrong_location_rounded, '打不開地圖'),
          ),
        ),
        if (onShareLocation case final share?)
          OutcomeButton(
            icon: Icons.share_location_rounded,
            label: '共享即時位置',
            kind: ButtonKind.quiet,
            onPressed: () async {
              await share();
              return null;
            },
          )
        else if (contact != null)
          OutcomeButton(
            icon: Icons.share_location_rounded,
            label: '傳給 ${contact.name}',
            kind: ButtonKind.quiet,
            onPressed: () => _sendPlace(place, to: contact),
          ),
      ],
    );
  }

  Future<AssistantOutcome?> _sendFamilySos() async {
    final result = await actions.locate();
    if (result is! LocationFound) return _locationProblem(result);
    if (!await onFamilySos!(result.place)) {
      return _problem(Icons.link_off_rounded, '請先與家人配對');
    }
    return _done(
      Icons.notifications_active_outlined,
      '已送出位置通知',
      detail: '家人開啟安心 BAN 後才能查看，尚未確認已讀。',
    );
  }

  Future<AssistantOutcome?> _sendLocation({
    ContactEntry? to,
    bool viaLine = false,
    bool urgent = false,
  }) async {
    final result = await actions.locate();
    if (result is! LocationFound) return _locationProblem(result);
    return _sendPlace(result.place, to: viaLine ? null : to, urgent: urgent);
  }

  /// Writes the message; the person presses send. Without a contact, LINE's
  /// own screen asks who gets it.
  Future<AssistantOutcome?> _sendPlace(
    Place place, {
    ContactEntry? to,
    bool urgent = false,
    bool confirmed = false,
  }) async {
    if (!confirmed) {
      return _confirm(
        to == null ? '要分享目前位置嗎？' : '要把位置傳給 ${to.name} 嗎？',
        '${to == null ? "LINE（無法開啟時改用簡訊）" : to.number}\n${place.message(urgent: urgent)}\n開啟後仍需按送出',
        () => _sendPlace(place, to: to, urgent: urgent, confirmed: true),
      );
    }
    final text = place.message(urgent: urgent);
    if (to != null) {
      return await actions.composeSms(number: to.number, body: text)
          ? _done(Icons.sms_rounded, '把位置傳給 ${to.name}', detail: place.label)
          : _cannotText();
    }
    final offline = await actions.isOffline();
    if (!offline && await actions.shareOnLine(text)) {
      return _done(Icons.send_rounded, '選一位朋友傳位置', detail: place.label);
    }
    // No LINE on this phone: a text message with no one filled in.
    return await actions.composeSms(body: text)
        ? _done(
            Icons.sms_rounded,
            '選一位聯絡人傳位置',
            detail: offline ? '目前沒有網路，已改用簡訊' : place.label,
          )
        : _cannotText();
  }

  AssistantOutcome _locationProblem(LocationResult result) => switch (result) {
    LocationDenied() => AssistantOutcome(
      tone: OutcomeTone.problem,
      icon: Icons.location_disabled_rounded,
      title: '需要定位權限',
      detail: '才能知道你在哪裡',
      heard: _heard,
      buttons: [_settingsButton],
    ),
    LocationOff() => AssistantOutcome(
      tone: OutcomeTone.problem,
      icon: Icons.location_off_rounded,
      title: '定位沒有打開',
      heard: _heard,
      buttons: [
        OutcomeButton(
          icon: Icons.settings_rounded,
          label: '打開定位',
          onPressed: () async {
            await actions.openLocationSettings();
            return null;
          },
        ),
      ],
    ),
    LocationUnavailable() || LocationFound() => _problem(
      Icons.location_searching_rounded,
      '現在找不到位置',
      detail: '到窗邊或戶外再試一次',
    ),
  };

  /// Shows who the emergency contact is and offers the contact list.
  AssistantOutcome _contactCard() {
    final contact = emergencyContact;
    return AssistantOutcome(
      tone: OutcomeTone.info,
      icon: Icons.contact_emergency_rounded,
      title: '緊急聯絡人',
      detail: contact == null ? '還沒設定' : '${contact.name} ${contact.number}',
      heard: _heard,
      buttons: [
        OutcomeButton(
          icon: Icons.contacts_rounded,
          label: contact == null ? '從通訊錄選' : '換一位',
          onPressed: () async {
            final picked = await actions.pickContact();
            return picked == null ? null : _saveContact(picked);
          },
        ),
        if (contact != null)
          OutcomeButton(
            icon: Icons.person_remove_rounded,
            label: '取消緊急聯絡人',
            kind: ButtonKind.quiet,
            onPressed: () async => AssistantOutcome(
              tone: OutcomeTone.info,
              icon: Icons.person_remove_rounded,
              title: '要取消緊急聯絡人嗎？',
              detail: '取消後，求助時不會自動撥打給 ${contact.name}',
              buttons: [
                OutcomeButton(
                  icon: Icons.check_rounded,
                  label: '確認取消',
                  onPressed: () async {
                    await store.save(null);
                    emergencyContact = null;
                    return _contactCard();
                  },
                ),
                OutcomeButton(
                  icon: Icons.arrow_back_rounded,
                  label: '保留聯絡人',
                  kind: ButtonKind.quiet,
                  onPressed: () async => _contactCard(),
                ),
              ],
            ),
          ),
      ],
    );
  }

  /// Asks before saving someone the assistant only guessed.
  Future<AssistantOutcome?> _askToSave(ContactEntry contact) async => _confirm(
    '要把 ${contact.name} 設成緊急聯絡人嗎？',
    contact.number,
    () => _saveContact(contact),
  );

  Future<AssistantOutcome?> _saveContact(ContactEntry contact) async {
    await store.save(contact);
    emergencyContact = contact;
    return _done(
      Icons.verified_user_rounded,
      '緊急聯絡人',
      detail: '${contact.name} ${contact.number}',
    );
  }

  Future<AssistantOutcome?> _torch({required bool on}) async {
    if (!await actions.setTorch(on: on)) {
      return on
          ? _problem(Icons.flashlight_off_rounded, '這支手機開不了手電筒')
          : _problem(
              Icons.flashlight_off_rounded,
              '手電筒關不掉',
              detail: '從螢幕上方往下滑，按手電筒關掉',
            );
    }
    torchOn = on;
    return AssistantOutcome(
      tone: OutcomeTone.done,
      icon: on ? Icons.flashlight_on_rounded : Icons.flashlight_off_rounded,
      title: on ? '手電筒開了' : '手電筒關了',
      heard: _heard,
      buttons: [
        if (on)
          OutcomeButton(
            icon: Icons.flashlight_off_rounded,
            label: '關掉手電筒',
            onPressed: () => _torch(on: false),
          ),
      ],
    );
  }

  OutcomeButton get _settingsButton => OutcomeButton(
    icon: Icons.settings_rounded,
    label: '打開設定',
    onPressed: () async {
      await actions.openSettings();
      return null;
    },
  );

  AssistantOutcome _unknown() => AssistantOutcome(
    tone: OutcomeTone.info,
    icon: Icons.hearing_rounded,
    title: '這句我還不會',
    heard: _heard,
    showExamples: true,
  );

  AssistantOutcome _cannotDial() =>
      _problem(Icons.phone_disabled_rounded, '這支手機沒辦法撥號');

  AssistantOutcome _cannotText() =>
      _problem(Icons.sms_failed_rounded, '這支手機沒辦法傳訊息');

  AssistantOutcome _done(IconData icon, String title, {String? detail}) =>
      _card(OutcomeTone.done, icon, title, detail);

  AssistantOutcome _info(IconData icon, String title, {String? detail}) =>
      _card(OutcomeTone.info, icon, title, detail);

  AssistantOutcome _problem(IconData icon, String title, {String? detail}) =>
      _card(OutcomeTone.problem, icon, title, detail);

  AssistantOutcome _card(
    OutcomeTone tone,
    IconData icon,
    String title,
    String? detail,
  ) => AssistantOutcome(
    tone: tone,
    icon: icon,
    title: title,
    detail: detail,
    heard: _heard,
  );

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

IconData _appIcon(PhoneApp app) => switch (app) {
  PhoneApp.line => Icons.chat_rounded,
  PhoneApp.youtube => Icons.smart_display_rounded,
  PhoneApp.facebook => Icons.facebook_rounded,
  PhoneApp.maps => Icons.map_rounded,
  PhoneApp.messages => Icons.sms_rounded,
};

/// Puts a space before Latin names only: "已打開 LINE", "已打開地圖".
String _words(String verb, String name) =>
    RegExp(r'^[A-Za-z]').hasMatch(name) ? '$verb $name' : '$verb$name';

String _clock(DateTime time) {
  final hour = time.hour;
  final period = hour < 5
      ? '凌晨'
      : hour < 11
      ? '早上'
      : hour < 13
      ? '中午'
      : hour < 18
      ? '下午'
      : '晚上';
  final shown = hour % 12 == 0 ? 12 : hour % 12;
  return '$period $shown:${time.minute.toString().padLeft(2, '0')}';
}

const _weekdays = ['一', '二', '三', '四', '五', '六', '日'];
