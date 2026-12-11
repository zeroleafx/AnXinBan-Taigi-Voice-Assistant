import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import 'family_cloud.dart';
import 'app_theme.dart';
import 'app_feedback.dart';
import 'phone_actions.dart';

class LiveLocation extends ChangeNotifier {
  LiveLocation(this.cloud);

  static bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  final FamilyCloud cloud;
  StreamSubscription<Position>? _positions;
  Timer? _expiry;
  Map<String, String>? _session;
  bool busy = false;
  bool _closed = false;
  bool _untilStopped = false;
  bool _stopRequested = false;
  String? _storageKey;
  Future<void> _saveSession() => SecureAuthStorage.storage.write(
    key: _storageKey!,
    value: jsonEncode({'session': _session, 'stop': _stopRequested}),
  );
  bool _sending = false;
  DateTime? _lastSent;
  String? error;

  bool get active => _positions != null;
  bool get needsStop => _session != null;

  Future<void> start({required bool untilStopped}) async {
    if (busy || _closed || needsStop) return;
    busy = true;
    error = null;
    notifyListeners();
    try {
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission != LocationPermission.always &&
          permission != LocationPermission.whileInUse) {
        error = '請先在手機設定允許定位';
        return;
      }
      if (!await Geolocator.isLocationServiceEnabled()) {
        error = '請先開啟手機的定位服務';
        return;
      }
      if (_closed) return;
      final user = cloud.user;
      final links = await cloud.links();
      final mine = links.where((link) => link['elder_id'] == user);
      if (mine.length != 1 || cloud.user != user) {
        error = '請先與家人配對';
        return;
      }
      if (_closed) return;
      final link = mine.single['id'] as String;
      final token = await cloud.client.rpc<String>(
        'start_elder_location',
        params: untilStopped
            ? {'p_link': link, 'p_until_stopped': true}
            : {'p_link': link},
      );
      _session = {'p_link': link, 'p_session': token};
      if (untilStopped) {
        _storageKey = 'live_location_$user';
        await _saveSession();
        _untilStopped = true;
      }
      if (_closed) return;
      _listen();
      if (!untilStopped) {
        _expiry = Timer(const Duration(hours: 1), () => unawaited(stop()));
      }
    } catch (_) {
      error = '無法開始位置共享，請稍後再試';
    } finally {
      busy = false;
      if (_closed) {
        if (!_untilStopped) await stop();
      } else {
        notifyListeners();
      }
    }
  }

  void _listen() {
    final settings = defaultTargetPlatform == TargetPlatform.iOS
        ? AppleSettings(
            distanceFilter: 20,
            showBackgroundLocationIndicator: true,
            pauseLocationUpdatesAutomatically: true,
          )
        : AndroidSettings(
            distanceFilter: 20,
            intervalDuration: const Duration(seconds: 15),
            foregroundNotificationConfig: const ForegroundNotificationConfig(
              notificationTitle: '安心BAN 正在共享位置',
              notificationText: '開啟安心BAN即可停止共享',
              setOngoing: true,
            ),
          );
    _lastSent = null;
    _positions = Geolocator.getPositionStream(locationSettings: settings)
        .listen(
          (position) => unawaited(_upload(position)),
          onError: (Object _) => unawaited(_streamEnded()),
          onDone: () => unawaited(_streamEnded()),
        );
  }

  Future<void> _streamEnded() async {
    if (!_untilStopped) {
      await stop();
      return;
    }
    final positions = _positions;
    _positions = null;
    await positions?.cancel();
    if (!_closed) {
      error = '定位暫停，重新開啟 App 時會嘗試恢復';
      notifyListeners();
    }
  }

  Future<void> restore() async {
    final user = cloud.user;
    if (user == null || busy || active || _closed) return;
    busy = true;
    try {
      final key = 'live_location_$user';
      final data = await SecureAuthStorage.storage.read(key: key);
      if (data == null || _closed || cloud.user != user) return;
      final saved = jsonDecode(data) as Map<String, dynamic>;
      _session = Map<String, String>.from(saved['session'] as Map);
      _storageKey = key;
      _untilStopped = true;
      _stopRequested = saved['stop'] == true;
      if (_stopRequested) return;
      final permission = await Geolocator.checkPermission();
      if (_closed) return;
      if (permission == LocationPermission.always ||
          permission == LocationPermission.whileInUse) {
        error = null;
        _listen();
      } else {
        error = '請允許定位以恢復共享';
      }
    } catch (_) {
      error = '暫時無法恢復位置共享';
    } finally {
      busy = false;
      if (!_closed) {
        if (_stopRequested) await stop();
        notifyListeners();
      }
    }
  }

  Future<void> _upload(Position position) async {
    final session = _session;
    if (!active || session == null || _sending) return;
    final now = DateTime.now();
    if (_lastSent case final last?
        when now.difference(last) < const Duration(seconds: 12)) {
      return;
    }
    if (now.difference(position.timestamp) > const Duration(minutes: 1)) return;
    _sending = true;
    try {
      final accepted = await cloud.client.rpc<bool>(
        'update_elder_location',
        params: {
          ...session,
          'p_latitude': position.latitude,
          'p_longitude': position.longitude,
          'p_recorded_at': position.timestamp.toUtc().toIso8601String(),
        },
      );
      if (!identical(session, _session) || !active) return;
      if (!accepted) {
        await stop();
      } else {
        _lastSent = now;
        if (error != null && !_closed) {
          error = null;
          notifyListeners();
        }
      }
    } catch (_) {
      if (!_closed && active && identical(session, _session)) {
        error = '位置暫時無法更新';
        notifyListeners();
      }
    } finally {
      _sending = false;
    }
  }

  Future<void> stop() async {
    final session = _session;
    if (busy || session == null) return;
    busy = true;
    error = null;
    _expiry?.cancel();
    final positions = _positions;
    _positions = null;
    if (!_closed) notifyListeners();
    try {
      await positions?.cancel();
      if (_untilStopped) {
        _stopRequested = true;
        await _saveSession();
      }
      await cloud.client.rpc<void>('stop_elder_location', params: session);
      if (_storageKey case final key?) {
        await SecureAuthStorage.storage.delete(key: key);
      }
      _session = null;
      _storageKey = null;
      _untilStopped = false;
      _stopRequested = false;
    } catch (_) {
      error = '已停止傳送，尚未確認雲端停止共享。請連線後重試。';
    } finally {
      busy = false;
      if (!_closed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _closed = true;
    if (_untilStopped) {
      unawaited(_positions?.cancel());
      _positions = null;
    } else {
      unawaited(stop());
    }
    super.dispose();
  }
}

class FamilyLocationPage extends StatefulWidget {
  const FamilyLocationPage({
    super.key,
    required this.cloud,
    required this.linkId,
    required this.name,
    this.fullscreen = false,
  });

  final FamilyCloud cloud;
  final String linkId;
  final String name;
  final bool fullscreen;

  @override
  State<FamilyLocationPage> createState() => _FamilyLocationPageState();
}

class _FamilyLocationPageState extends State<FamilyLocationPage> {
  Timer? _timer;
  bool _loading = true;
  bool _refreshing = false;
  bool _failed = false;
  int _mapReset = 0;
  LatLng? _point;
  final _phone = DevicePhoneActions();
  String? _address;
  DateTime? _recordedAt;
  DateTime? _expiresAt;
  bool _untilStopped = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => unawaited(_refresh()),
    );
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final row = await widget.cloud.client
          .from('elder_live_locations')
          .select('latitude, longitude, recorded_at, expires_at')
          .eq('link_id', widget.linkId)
          .maybeSingle()
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      final latitude = row?['latitude'] as num?;
      final longitude = row?['longitude'] as num?;
      final point = latitude == null || longitude == null
          ? null
          : LatLng(latitude.toDouble(), longitude.toDouble());
      final changed = point != _point;
      setState(() {
        _loading = false;
        _failed = false;
        _point = point;
        if (changed) _address = null;
        _recordedAt = DateTime.tryParse(row?['recorded_at'] as String? ?? '');
        _untilStopped = row?['expires_at'] == 'infinity';
        _expiresAt = DateTime.tryParse(row?['expires_at'] as String? ?? '');
      });
      if (changed && point != null) unawaited(_resolveAddress(point));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
        _point = null;
        _address = null;
      });
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _resolveAddress(LatLng point) async {
    final address = await _phone.addressAt(point.latitude, point.longitude);
    if (!mounted || _point != point || address == null || address.isEmpty) {
      return;
    }
    setState(() => _address = address);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final sharing = _untilStopped || (_expiresAt?.isAfter(now) ?? false);
    final point = sharing ? _point : null;
    final coordinates = point == null
        ? ''
        : '${point.latitude.toStringAsFixed(5)}, '
              '${point.longitude.toStringAsFixed(5)}';
    final recordedAt = _recordedAt?.toLocal();
    final stale =
        recordedAt == null ||
        now.difference(recordedAt) > const Duration(minutes: 1);
    final dark = now.hour < 6 || now.hour >= 18;
    final mapBackground = dark ? const Color(0xFF233A42) : AppColors.bone;
    final map = point == null
        ? null
        : FlutterMap(
            key: ValueKey(_mapReset),
            options: MapOptions(
              initialCenter: point,
              initialZoom: 16,
              backgroundColor: mapBackground,
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.anxinban.app',
                // Transform the tiles only, leaving the position marker and labels in the UI untouched.
                tileBuilder: (_, tile, _) => ColorFiltered(
                  colorFilter: dark
                      ? const ColorFilter.matrix([
                          -0.65,
                          -0.04,
                          -0.03,
                          0,
                          220,
                          -0.4,
                          -0.22,
                          -0.07,
                          0,
                          224,
                          -0.29,
                          -0.16,
                          -0.25,
                          0,
                          234,
                          0,
                          0,
                          0,
                          1,
                          0,
                        ])
                      : const ColorFilter.matrix([
                          0.82,
                          0.16,
                          0.02,
                          0,
                          0,
                          0.06,
                          0.9,
                          0.02,
                          0,
                          1,
                          0.06,
                          0.16,
                          0.74,
                          0,
                          2,
                          0,
                          0,
                          0,
                          1,
                          0,
                        ]),
                  child: tile,
                ),
              ),
              MarkerLayer(
                markers: [
                  Marker(
                    point: point,
                    width: 32,
                    height: 32,
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        color: Color(0x332D7EF7),
                        shape: BoxShape.circle,
                      ),
                      child: Center(
                        child: Container(
                          width: 16,
                          height: 16,
                          decoration: BoxDecoration(
                            color: const Color(0xFF2D7EF7),
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              RichAttributionWidget(
                attributions: [
                  const TextSourceAttribution('OpenStreetMap contributors'),
                ],
              ),
            ],
          );
    final card = Builder(
      builder: (cardContext) => Theme(
        data: Theme.of(context),
        child: Material(
          color: AppColors.card,
          elevation: 5,
          borderRadius: BorderRadius.circular(24),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_address case final address?)
                  SelectableText(
                    address,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(color: AppColors.ink),
                  ),
                SelectableText(
                  coordinates,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.ink),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: AppColors.leaf),
                  onPressed: () async {
                    final address = _address;
                    await Clipboard.setData(
                      ClipboardData(
                        text: address == null
                            ? coordinates
                            : '$address\n$coordinates',
                      ),
                    );
                    if (!cardContext.mounted) return;
                    showAppFeedback(cardContext, '已複製位置');
                  },
                  icon: const Icon(Icons.copy_outlined),
                  label: const Text('複製位置'),
                ),
                Text(
                  '${stale ? '最後已知位置' : '位置已更新'}'
                  '${recordedAt == null ? '' : ' · ${TimeOfDay.fromDateTime(recordedAt).format(context)}'}',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.ink),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final empty = Padding(
      padding: const EdgeInsets.all(18),
      child: _loading
          ? const CircularProgressIndicator()
          : Text(
              _failed
                  ? '無法查詢位置，請確認網路'
                  : sharing
                  ? '等待長輩手機回傳位置'
                  : '目前沒有共享位置',
              style: TextStyle(color: AppColors.ink),
              textAlign: TextAlign.center,
            ),
    );
    if (!widget.fullscreen) {
      return map == null
          ? Center(child: empty)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: SizedBox(height: 190, child: map),
                ),
                Padding(padding: const EdgeInsets.only(top: 8), child: card),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => FamilyLocationPage(
                          cloud: widget.cloud,
                          linkId: widget.linkId,
                          name: widget.name,
                          fullscreen: true,
                        ),
                      ),
                    ),
                    icon: const Icon(Icons.fullscreen),
                    label: const Text('展開地圖'),
                  ),
                ),
              ],
            );
    }
    return Scaffold(
      backgroundColor: AppColors.bone,
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: map == null
          ? null
          : Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 540),
                child: card,
              ),
            ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          map ?? Center(child: empty),
          Positioned(
            top: 12,
            left: 68,
            right: 68,
            child: SafeArea(
              child: Center(
                child: Material(
                  color: AppColors.bone.withValues(alpha: 0.93),
                  borderRadius: BorderRadius.circular(24),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Text(
                      '${widget.name}的位置',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall
                          ?.copyWith(color: AppColors.ink),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 8,
            left: 12,
            child: SafeArea(
              child: IconButton.filled(
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.bone,
                  foregroundColor: AppColors.ink,
                ),
                tooltip: '返回',
                onPressed: () => Navigator.of(context).pop(),
                icon: const BackButtonIcon(),
              ),
            ),
          ),
          if (map != null)
            Positioned(
              top: 8,
              right: 12,
              child: SafeArea(
                child: IconButton.filled(
                  style: IconButton.styleFrom(
                    backgroundColor: AppColors.bone,
                    foregroundColor: AppColors.ink,
                  ),
                  tooltip: '回到長輩位置',
                  onPressed: () => setState(() => _mapReset++),
                  icon: const Icon(Icons.my_location_rounded),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
