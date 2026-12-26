import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'taigi_sounds.dart';
import 'taigi_voice.dart';

/// Guā-hâng TTS (Ryanjelly/gua-hang-taigi-tts, CC BY-SA 4.0), made into one
/// file by tool/build_gua_hang.py. The sizes tell an old or broken copy apart.
@visibleForTesting
const voiceFiles = {'gua_hang.onnx': 66445208, 'gua_hang_tokens.txt': 57972};

/// 1.0 is the model's own pace; below 1 is slower (0.85 was tried).
const _speed = 1.0;

bool get _supported => Platform.isAndroid || Platform.isIOS;

TaigiSynthesizer? createTaigiSynthesizer() =>
    _supported ? DeviceTaigiSynthesizer() : null;

VoicePlayer? createVoicePlayer() => _supported ? DeviceVoicePlayer() : null;

/// The voice sits next to the speech model, in a folder that is not backed
/// up: on iOS, Application Support/Breeze is excluded from iCloud backup; on
/// Android, the app's external files folder is outside Auto Backup, whose
/// 25 MB limit the voice would exceed (stopping backup of the whole app).
Future<Directory> _voiceFolder() async {
  if (Platform.isIOS) {
    final model = await const MethodChannel('anxinban/breeze')
        .invokeMethod<String>('modelPath');
    return Directory('${File(model!).parent.path}/taigi_tts');
  }
  final external = await getExternalStorageDirectory();
  return Directory(
    '${(external ?? await getApplicationSupportDirectory()).path}/taigi_tts',
  );
}

/// Removes the voice that earlier versions downloaded (Meta MMS-TTS, 114 MB),
/// also from the first Android build's folder.
Future<void> _removeOldVoice() async {
  try {
    final support = (await getApplicationSupportDirectory()).path;
    for (final path in {(await _voiceFolder()).path, '$support/taigi_tts'}) {
      for (final name in ['model.onnx', 'tokens.txt']) {
        for (final file in [File('$path/$name'), File('$path/$name.part')]) {
          if (await file.exists()) await file.delete();
        }
      }
    }
  } catch (error) {
    debugPrint('TaigiVoice: the old voice was not removed: $error');
  }
}

/// Runs the voice that comes with the app on a background isolate, so the
/// screen does not stall while a sentence is made.
class DeviceTaigiSynthesizer implements TaigiSynthesizer {
  _Worker? _worker;
  Future<bool>? _preparing;
  bool _disposed = false;
  String? _lastLog;

  @override
  Future<bool> prepare() async {
    if (_worker != null) return true;
    return _preparing ??= _prepare().whenComplete(() => _preparing = null);
  }

  Future<bool> _prepare() async {
    if (_disposed) return false;
    try {
      final folder = await _voiceFolder();
      await folder.create(recursive: true);
      // The engine reads files, and an asset is not one on Android.
      for (final MapEntry(key: name, value: bytes) in voiceFiles.entries) {
        final file = File('${folder.path}/$name');
        if (await file.exists() && await file.length() == bytes) continue;
        final data = await rootBundle.load('assets/taigi/$name');
        final copy = File('${file.path}.part');
        await copy.writeAsBytes(Uint8List.sublistView(data), flush: true);
        await copy.rename(file.path);
      }
      _log('loading the voice');
      final [model, tokens] = [
        for (final name in voiceFiles.keys) '${folder.path}/$name',
      ];
      final worker = await _Worker.start(model, tokens);
      if (_disposed) {
        worker.dispose();
        return false;
      }
      _worker = worker;
      _log('ready');
    } catch (error) {
      _log('not ready: $error');
      return false;
    }
    unawaited(_removeOldVoice());
    return true;
  }

  @override
  Future<Uint8List?> synthesize(String words) async {
    final worker = _worker;
    if (worker == null) {
      _log('not ready yet, so this card is not read aloud');
      return null;
    }
    return worker.synthesize(words);
  }

  /// Shown in the Android Studio or Xcode run log; each message once in a row.
  void _log(String message) {
    if (message == _lastLog) return;
    _lastLog = message;
    debugPrint('TaigiVoice: $message');
  }

  @override
  void dispose() {
    _disposed = true;
    _worker?.dispose();
    _worker = null;
  }
}

/// Plays with the same default audio settings as the recording's playback,
/// so it shares the audio session the way that does.
class DeviceVoicePlayer implements VoicePlayer {
  final _player = AudioPlayer();

  /// iOS plays files only; two names take turns, so the file being stopped
  /// is not the one being written.
  int _file = 0;
  int _playback = 0;

  /// Completes when what is playing ends or is stopped.
  Completer<void>? _playing;

  void _ended() {
    final playing = _playing;
    _playing = null;
    if (playing != null && !playing.isCompleted) playing.complete();
  }

  /// Plays [source] and waits until it has played to the end or is stopped.
  Future<void> _playToEnd(Source source) async {
    _ended();
    final done = Completer<void>();
    _playing = done;
    unawaited(
      _player.onPlayerComplete.first.then(
        (_) {
          if (identical(_playing, done)) _ended();
        },
        onError: (Object _) {
          if (identical(_playing, done)) _ended();
        },
      ),
    );
    try {
      await _player.play(source);
    } catch (_) {
      if (identical(_playing, done)) _ended();
      rethrow;
    }
    // A sentence is a few seconds; never wait for ever.
    await done.future.timeout(const Duration(seconds: 30), onTimeout: () {});
  }

  @override
  Future<void> play(Uint8List wav) async {
    if (!Platform.isIOS) {
      return _playToEnd(BytesSource(wav, mimeType: 'audio/wav'));
    }
    // audioplayers would write the bytes to a file without an extension;
    // AVPlayer recognises the format by ".wav".
    final playback = ++_playback;
    final folder = await getTemporaryDirectory();
    if (playback != _playback) return;
    _file = 1 - _file;
    final file = File('${folder.path}/taigi_voice_$_file.wav');
    await file.writeAsBytes(wav, flush: true);
    if (playback != _playback) return;
    await _playToEnd(DeviceFileSource(file.path, mimeType: 'audio/wav'));
  }

  @override
  Future<void> stop() {
    _playback++;
    _ended();
    return _player.stop();
  }

  @override
  void dispose() {
    _ended();
    unawaited(_player.dispose());
  }
}

/// The voice on its own isolate. One sentence at a time.
class _Worker {
  _Worker(this._isolate, this._requests);

  final Isolate _isolate;
  final SendPort _requests;

  static Future<_Worker> start(String model, String tokens) async {
    final ready = ReceivePort();
    final isolate = await Isolate.spawn(_serve, (
      ready.sendPort,
      model,
      tokens,
    ), errorsAreFatal: false);
    final reply = await ready.first.timeout(const Duration(seconds: 30));
    if (reply is! SendPort) {
      isolate.kill(priority: Isolate.immediate);
      throw StateError('Taiwanese voice did not start: $reply');
    }
    return _Worker(isolate, reply);
  }

  Future<Uint8List?> synthesize(String words) async {
    final reply = ReceivePort();
    _requests.send((words, reply.sendPort));
    try {
      final result = await reply.first.timeout(const Duration(seconds: 30));
      if (result is TransferableTypedData) {
        return result.materialize().asUint8List();
      }
      debugPrint('TaigiVoice: could not make "$words": $result');
      return null;
    } finally {
      reply.close();
    }
  }

  void dispose() => _isolate.kill(priority: Isolate.immediate);
}

void _serve((SendPort, String, String) setup) {
  final (ready, model, tokens) = setup;
  final sherpa.OfflineTts tts;
  try {
    sherpa.initBindings();
    tts = sherpa.OfflineTts(
      sherpa.OfflineTtsConfig(
        model: sherpa.OfflineTtsModelConfig(
          vits: sherpa.OfflineTtsVitsModelConfig(model: model, tokens: tokens),
          numThreads: 2,
        ),
        // Pauses stay as the voice makes them; the default shortens them.
        silenceScale: 1,
      ),
    );
  } catch (error) {
    ready.send('$error');
    return;
  }
  final requests = ReceivePort();
  ready.send(requests.sendPort);
  requests.listen((message) {
    final (words, reply) = message as (String, SendPort);
    try {
      final samples = <double>[];
      var rate = 0;
      for (final sentence in taigiSounds(words)) {
        final audio = tts.generate(text: sentence, speed: _speed);
        rate = audio.sampleRate;
        // 0.3 s between sentences.
        if (samples.isNotEmpty) {
          samples.addAll(Iterable.generate(rate * 3 ~/ 10, (_) => 0));
        }
        samples.addAll(audio.samples);
      }
      reply.send(
        samples.isEmpty
            ? 'no audio came out'
            : TransferableTypedData.fromList([
                encodeWav(Float32List.fromList(samples), rate),
              ]),
      );
    } catch (error) {
      reply.send('$error');
    }
  });
}
