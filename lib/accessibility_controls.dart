import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'voice_command.dart';

class AccessibilityControls {
  static const _channel = MethodChannel('anxinban/controls');
  static const _key = 'accessibility.textStep';
  static final textStep = ValueNotifier<int>(0);

  static Future<void> restore() async {
    try {
      textStep.value =
          ((await SharedPreferences.getInstance()).getInt(_key) ?? 0).clamp(
            -1,
            3,
          );
    } catch (_) {
      // Keep system text sizing if preferences are unavailable.
    }
  }

  static Future<String> run(AccessCommand command) async {
    try {
      if (command == AccessCommand.textUp ||
          command == AccessCommand.textDown ||
          command == AccessCommand.textReset) {
        final step = command == AccessCommand.textReset
            ? 0
            : (textStep.value + (command == AccessCommand.textUp ? 1 : -1))
                  .clamp(-1, 3);
        if (step == textStep.value && step != 0) return 'limit';
        if (!await (await SharedPreferences.getInstance()).setInt(_key, step)) {
          return 'error';
        }
        textStep.value = step;
        return 'ok';
      }
      return await _channel.invokeMethod<String>(command.name) ?? 'error';
    } catch (_) {
      return 'error';
    }
  }
}
