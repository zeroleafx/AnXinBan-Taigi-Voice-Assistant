import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'phone_knowledge.dart';

IconData guideSymbolIcon(GuideSymbol symbol) => switch (symbol) {
  GuideSymbol.settings => Icons.settings_rounded,
  GuideSymbol.airplane => Icons.flight_rounded,
  GuideSymbol.wifi => Icons.wifi_rounded,
  GuideSymbol.cellular => Icons.signal_cellular_alt_rounded,
  GuideSymbol.bluetooth => Icons.bluetooth_rounded,
  GuideSymbol.volume => Icons.volume_up_rounded,
  GuideSymbol.brightness => Icons.wb_sunny_rounded,
  GuideSymbol.textSize => Icons.text_fields_rounded,
  GuideSymbol.photo => Icons.photo_outlined,
  GuideSymbol.send => Icons.send_rounded,
  GuideSymbol.flashlight => Icons.flashlight_on_rounded,
  GuideSymbol.swipeDown => Icons.arrow_downward_rounded,
  GuideSymbol.swipeUp => Icons.arrow_upward_rounded,
  GuideSymbol.check => Icons.check_circle_outline_rounded,
  GuideSymbol.message => Icons.chat_bubble_outline_rounded,
  GuideSymbol.lock => Icons.lock_outline_rounded,
  GuideSymbol.search => Icons.search_rounded,
  GuideSymbol.people => Icons.people_outline_rounded,
  GuideSymbol.slider => Icons.tune_rounded,
  GuideSymbol.home => Icons.home_rounded,
  GuideSymbol.apps => Icons.apps_rounded,
  GuideSymbol.folder => Icons.folder_rounded,
  GuideSymbol.download => Icons.download_rounded,
  GuideSymbol.qr => Icons.qr_code_rounded,
  GuideSymbol.copy => Icons.copy_rounded,
  GuideSymbol.paste => Icons.content_paste_rounded,
  GuideSymbol.camera => Icons.camera_alt_rounded,
  GuideSymbol.store => Icons.storefront_rounded,
  GuideSymbol.touch => Icons.touch_app_rounded,
  GuideSymbol.screen => Icons.smartphone_rounded,
  GuideSymbol.person => Icons.person_outline_rounded,
  GuideSymbol.call => Icons.call_outlined,
  GuideSymbol.videoCall => Icons.videocam_outlined,
  GuideSymbol.mic => Icons.mic_none_rounded,
  GuideSymbol.bell => Icons.notifications_none_rounded,
  GuideSymbol.doNotDisturb => Icons.nightlight_round,
  GuideSymbol.storage => Icons.storage_rounded,
};

/// What the voice calls each picture, in POJ and as the tutorials say it.
@visibleForTesting
const practiceNames = {
  GuideSymbol.settings: 'siat-tēng',
  GuideSymbol.airplane: 'pue-hâng bô͘-sek',
  GuideSymbol.wifi: 'bô-soàⁿ bāng-lō͘',
  GuideSymbol.cellular: 'hêng-tōng sò͘-kù',
  GuideSymbol.bluetooth: 'nâ-gê',
  GuideSymbol.volume: 'im-liōng',
  GuideSymbol.brightness: 'liāng-tō͘',
  GuideSymbol.textSize: 'jī ê tōa-sè',
  GuideSymbol.photo: 'siòng-phìⁿ',
  GuideSymbol.send: 'thoân-sàng',
  GuideSymbol.flashlight: 'chhiú-tiān-tâng',
  GuideSymbol.message: 'sìn-sit',
  GuideSymbol.search: 'chhiau-chhōe',
  GuideSymbol.home: 'chú ōe-bīn',
  GuideSymbol.apps: 'thêng-sek lia̍t-pió',
  GuideSymbol.folder: 'tóng-àn',
  GuideSymbol.download: 'hā-chài',
  GuideSymbol.qr: 'tiâu-bé',
  GuideSymbol.copy: 'kho͘-pì',
  GuideSymbol.paste: 'tah siōng',
  GuideSymbol.camera: 'siòng-ki',
  GuideSymbol.store: 'thêng-sek tiàm',
  GuideSymbol.person: 'tiùⁿ-hō',
  GuideSymbol.call: 'tiān-ōe',
  GuideSymbol.videoCall: 'sī-sìn',
  GuideSymbol.mic: 'mài-khek-hong',
  GuideSymbol.bell: 'lêng-siaⁿ',
  GuideSymbol.doNotDisturb: 'mài kiáu-jiáu ê bô͘-sek',
  GuideSymbol.storage: 'khong-kan',
};

/// The instruction for [cue], in POJ.
@visibleForTesting
String practiceSpeech(GuideCue cue) {
  if (cue.symbol == GuideSymbol.slider) {
    return 'Chhì kā kut-kán ǹg chiàⁿ-pêng thoa.';
  }
  final name = practiceNames[cue.symbol]!;
  return switch (cue.state) {
    null => 'Chhiánn tiám $name ê tô͘-sī.',
    GuideSwitchState.on => 'Chhiánn kā $name phah-khui.',
    GuideSwitchState.off => 'Chhiánn kā $name koaiⁿ--tiāu.',
  };
}

const _practiceIntro = 'Che sī liān-si̍p, bē kái-piàn chhiú-ki ê siat-tēng.';
const _practiceDone =
    'Chò tio̍h--ah! Che chí sī liān-si̍p, chhiánn tńg khì chhiú-ki ōe-bīn chò.';

// An opt-in exercise. All interaction is purely local widget state: no
// platform channels, device settings, analytics, or persistence.
class GuidePractice extends StatefulWidget {
  const GuidePractice({
    super.key,
    required this.cues,
    this.enabled = true,
    this.onSpeak,
    this.onListen,
  });
  final List<GuideCue> cues;
  final bool enabled;

  /// Called with what to read aloud (POJ) as the exercise moves on, or null
  /// when it is closed and should be quiet.
  final ValueChanged<String?>? onSpeak;

  /// The speaker button was pressed. Without it there is no button.
  final ValueChanged<String>? onListen;

  static List<GuideCue> _targets(List<GuideCue> cues) {
    final seen = <GuideSymbol>{};
    return cues
        .where(
          (c) =>
              !const {
                GuideSymbol.check,
                GuideSymbol.people,
                GuideSymbol.swipeDown,
                GuideSymbol.swipeUp,
                GuideSymbol.lock,
                GuideSymbol.touch,
                GuideSymbol.screen,
              }.contains(c.symbol) &&
              seen.add(c.symbol),
        )
        .toList();
  }

  static bool canPractice(List<GuideCue> cues) => _targets(cues).isNotEmpty;

  @override
  State<GuidePractice> createState() => _GuidePracticeState();
}

class _GuidePracticeState extends State<GuidePractice> {
  bool _open = false;
  int _index = 0;
  bool _correct = false;

  /// The wrong picture that was tapped last.
  GuideSymbol? _mistake;
  double _slider = .25;

  List<GuideCue> get _targets => GuidePractice._targets(widget.cues);

  void _reset({int index = 0}) {
    setState(() {
      _index = index;
      _correct = false;
      _mistake = null;
      _slider = .25;
    });
    widget.onSpeak?.call(practiceSpeech(_targets[index]));
  }

  void _start() {
    setState(() => _open = true);
    final instruction = _correct
        ? _practiceDone
        : practiceSpeech(_targets[_index]);
    widget.onSpeak?.call('$_practiceIntro $instruction');
  }

  void _close() {
    setState(() => _open = false);
    widget.onSpeak?.call(null);
  }

  void _choose(GuideSymbol option) {
    final cue = _targets[_index];
    setState(() {
      _correct = option == cue.symbol;
      _mistake = _correct ? null : option;
    });
    widget.onSpeak?.call(
      _correct
          ? _practiceDone
          : 'Che sī ${practiceNames[option]}. Koh chhì chi̍t pái. '
                '${practiceSpeech(cue)}',
    );
  }

  void _slide(double value) {
    setState(() {
      _slider = value;
      _correct = value >= .7;
    });
    if (_correct) widget.onSpeak?.call(_practiceDone);
  }

  static const _labels = {
    GuideSymbol.settings: '設定',
    GuideSymbol.airplane: '飛航模式',
    GuideSymbol.wifi: 'Wi-Fi',
    GuideSymbol.cellular: '行動數據',
    GuideSymbol.bluetooth: '藍牙',
    GuideSymbol.volume: '音量',
    GuideSymbol.brightness: '亮度',
    GuideSymbol.textSize: '文字大小',
    GuideSymbol.photo: '照片',
    GuideSymbol.send: '傳送',
    GuideSymbol.flashlight: '手電筒',
    GuideSymbol.message: '訊息',
    GuideSymbol.search: '搜尋',
    GuideSymbol.home: '主畫面',
    GuideSymbol.apps: 'App 列表',
    GuideSymbol.folder: '檔案',
    GuideSymbol.download: '下載',
    GuideSymbol.qr: 'QR Code',
    GuideSymbol.copy: '複製',
    GuideSymbol.paste: '貼上',
    GuideSymbol.camera: '相機',
    GuideSymbol.store: 'App 商店',
    GuideSymbol.person: '帳號',
    GuideSymbol.call: '電話',
    GuideSymbol.videoCall: '視訊',
    GuideSymbol.mic: '麥克風',
    GuideSymbol.bell: '鈴聲',
    GuideSymbol.doNotDisturb: '勿擾',
    GuideSymbol.storage: '儲存空間',
  };

  List<GuideSymbol> _options(GuideSymbol target) {
    final group = _labels.keys.toList(growable: false);
    final start = group.indexOf(target);
    final choices = [
      target,
      for (var i = 1; i <= 3; i++) group[(start + i) % group.length],
    ];
    // Vary target location reproducibly rather than always using the first tile.
    return [...choices.skip(start % 4), ...choices.take(start % 4)];
  }

  @override
  Widget build(BuildContext context) {
    if (_targets.isEmpty) return const SizedBox.shrink();
    if (!_open) {
      return OutlinedButton.icon(
        key: const Key('guide-practice-open'),
        icon: const Icon(Icons.touch_app_rounded, size: 28),
        label: const Text(
          '在這裡練習',
          style: TextStyle(fontSize: 23, fontWeight: FontWeight.w700),
        ),
        onPressed: widget.enabled ? _start : null,
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(64)),
      );
    }
    final cue = _targets[_index];
    final target = cue.symbol;
    final state = cue.state;
    final initialOn = state == GuideSwitchState.off;
    final targetOn = state == GuideSwitchState.on;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.card,
        border: Border.all(color: AppColors.mutedTeal),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '操作練習',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
                ),
              ),
              IconButton(
                tooltip: '收起練習',
                iconSize: 28,
                onPressed: widget.enabled ? _close : null,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          const Text('這是練習畫面，不會更改手機設定。', style: TextStyle(fontSize: 18)),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  target == GuideSymbol.slider
                      ? '試著把滑桿往右拉。'
                      : state == null
                      ? '請點「${cue.label}」的圖案。'
                      : '請把「${cue.label}」${targetOn ? "打開" : "關掉"}。',
                  style: const TextStyle(
                    fontSize: 23,
                    height: 1.35,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (widget.onListen case final listen?)
                IconButton(
                  tooltip: '朗讀練習說明',
                  iconSize: 32,
                  constraints: const BoxConstraints(
                    minWidth: 56,
                    minHeight: 56,
                  ),
                  color: AppColors.leaf,
                  onPressed: widget.enabled
                      ? () => listen(practiceSpeech(cue))
                      : null,
                  icon: const Icon(Icons.volume_up_rounded),
                ),
            ],
          ),
          const SizedBox(height: 14),
          if (target == GuideSymbol.slider)
            Slider(
              key: const Key('guide-practice-slider'),
              value: _slider,
              onChanged: widget.enabled && !_correct ? _slide : null,
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final cols =
                    constraints.maxWidth >= 260 &&
                        MediaQuery.textScalerOf(context).scale(20) <= 30
                    ? 2
                    : 1;
                final width = (constraints.maxWidth - (cols - 1) * 10) / cols;
                return Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final option in _options(target))
                      SizedBox(
                        width: width,
                        child: OutlinedButton(
                          key: ValueKey('guide-practice-${option.name}'),
                          onPressed: widget.enabled && !_correct
                              ? () => _choose(option)
                              : null,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 104),
                            padding: const EdgeInsets.all(10),
                            backgroundColor: option == target && _correct
                                ? AppColors.celadon
                                : AppColors.bone,
                            disabledForegroundColor: AppColors.ink,
                            side: BorderSide(
                              color: option == target && _correct
                                  ? AppColors.leaf
                                  : AppColors.mutedTeal,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                guideSymbolIcon(option),
                                size: 38,
                                color: option == target && _correct
                                    ? AppColors.leaf
                                    : AppColors.ink,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                _labels[option] ?? '',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (option == target && state != null) ...[
                                Icon(
                                  (_correct ? targetOn : initialOn)
                                      ? Icons.toggle_on
                                      : Icons.toggle_off,
                                  size: 40,
                                  color: (_correct ? targetOn : initialOn)
                                      ? AppColors.leaf
                                      : AppColors.ink,
                                ),
                                Text(
                                  (_correct ? targetOn : initialOn)
                                      ? '開啟'
                                      : '關閉',
                                  style: const TextStyle(fontSize: 18),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          if (_correct || _mistake != null) ...[
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: Text(
                _correct
                    ? '做對了！這只是練習，請回到手機畫面操作。'
                    : '這是「${_labels[_mistake]}」。再試一次，找看看上面說的圖案。',
                style: TextStyle(
                  fontSize: 21,
                  height: 1.35,
                  fontWeight: FontWeight.w700,
                  color: _correct ? AppColors.leaf : AppColors.ink,
                ),
              ),
            ),
          ],
          if (_correct) ...[
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: widget.enabled
                  ? () => _reset(
                      index: _index + 1 < _targets.length ? _index + 1 : 0,
                    )
                  : null,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(55),
              ),
              child: Text(
                _index + 1 < _targets.length ? '練下一個圖案' : '再練一次',
                style: const TextStyle(fontSize: 20),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
