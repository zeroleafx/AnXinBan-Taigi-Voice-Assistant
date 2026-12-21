import 'dart:js_interop';

@JS('URL.revokeObjectURL')
external void _revokeObjectURL(JSString url);

class RecordingStorage {
  static String? _lastPath;

  Future<void> clear() async {
    if (_lastPath case final path?) _revokeObjectURL(path.toJS);
    _lastPath = null;
  }

  Future<String?> retainLatest({String? keepPath}) async {
    if (keepPath != null && _lastPath != keepPath) {
      if (_lastPath != null) _revokeObjectURL(_lastPath!.toJS);
      _lastPath = keepPath;
    }
    return _lastPath;
  }
}
