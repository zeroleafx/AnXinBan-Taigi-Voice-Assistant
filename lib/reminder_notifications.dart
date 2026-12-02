import 'dart:convert';

import 'reminder_schedule.dart';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

class ReminderNotifications {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static Future<void> _queue = Future.value();
  static bool _ready = false;
  static bool _asked = false;

  static Future<void> sync(List<Map<String, String>> entries) {
    if (kIsWeb ||
        ![
          TargetPlatform.iOS,
          TargetPlatform.android,
        ].contains(defaultTargetPlatform)) {
      return Future.value();
    }
    _queue = _queue.then((_) => _sync(entries)).catchError((Object error) {
      debugPrint(
        'Reminder notification scheduling failed: ${error.runtimeType}',
      );
    });
    return _queue;
  }

  static String _signature(Map<String, String> e) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            e['label'],
            e['value'],
            e['location'],
            e['time'],
            e['repeat'],
            if (e['date'] case final date?) date,
            if (e['weekdays'] case final weekdays?) weekdays,
          ]),
        ),
      )
      .toString();

  static Future<void> _sync(List<Map<String, String>> entries) async {
    final prefs = await SharedPreferences.getInstance();
    const key = 'scheduled_family_reminders';
    final saved = Map<String, dynamic>.from(
      jsonDecode(prefs.getString(key) ?? '{}') as Map,
    );
    final localNow = DateTime.now();
    DateTime? dueAt(Map<String, String> entry) {
      final stored = const {'daily', 'weekly'}.contains(entry['repeat'])
          ? null
          : saved[_signature(entry)] as int?;
      return stored == null
          ? reminderDue(entry, localNow)
          : DateTime.fromMillisecondsSinceEpoch(stored);
    }

    final reminder = orderedReminders(entries, localNow, scheduledAt: dueAt)
        .where((entry) {
          final due = dueAt(entry);
          return due == null || due.isAfter(localNow);
        })
        .firstOrNull;
    final summary = [
      if (reminder != null) reminderScheduleLabel(reminder),
      reminder?['label'],
    ].whereType<String>().where((s) => s.isNotEmpty).join('  ');
    try {
      await const MethodChannel('anxinban/home_widget')
          .invokeMethod<void>('setReminder', summary.isEmpty ? null : summary);
    } on MissingPluginException {
      // The widget extension is optional for notification scheduling.
    } on PlatformException catch (error) {
      debugPrint('Widget refresh failed: ${error.code}');
    }
    final timed = entries
        .where(
          (e) =>
              e['kind'] == 'reminder' &&
              RegExp(r'^(?:[01][0-9]|2[0-3]):[0-5][0-9]$')
                  .hasMatch(e['time'] ?? ''),
        )
        .toList();
    if (timed.isEmpty && saved.isEmpty) return;
    if (!_ready) {
      tzdata.initializeTimeZones();
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestSoundPermission: false,
            requestBadgePermission: false,
          ),
        ),
      );
      _ready = true;
    }
    if (timed.isNotEmpty && !_asked) {
      _asked = true;
      await _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
      await _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >()
          ?.requestPermissions(alert: true, sound: true);
    }
    final zone = tz.getLocation(
      (await FlutterTimezone.getLocalTimezone()).identifier,
    );
    final now = tz.TZDateTime.now(zone);
    final pending = (await _plugin.pendingNotificationRequests()).asMap().map(
      (_, n) => MapEntry(n.id, n.payload),
    );
    final desired = <String, dynamic>{};
    final schedules = [
      for (final entry in timed)
        if (entry['repeat'] == 'weekly')
          for (final day in reminderWeekdays(entry['weekdays']))
            {...entry, 'weekdays': '$day'}
        else
          entry,
    ];
    for (final e in schedules) {
      final signature = _signature(e);
      final id = int.parse(signature.substring(0, 7), radix: 16);
      final repeat = switch (e['repeat']) {
        'daily' => DateTimeComponents.time,
        'weekly' => DateTimeComponents.dayOfWeekAndTime,
        _ => null,
      };
      var next =
          reminderDue(
                e,
                now,
                make: (year, month, day, hour, minute) =>
                    tz.TZDateTime(zone, year, month, day, hour, minute),
              )!
              as tz.TZDateTime;
      final previous = saved[signature] as int?;
      if (repeat == null && previous != null) {
        next = tz.TZDateTime.fromMillisecondsSinceEpoch(zone, previous);
      }
      desired[signature] = next.millisecondsSinceEpoch;
      if (repeat == null && !next.isAfter(now)) continue;
      if (pending.containsKey(id) &&
          pending[id] == null &&
          previous == next.millisecondsSinceEpoch) {
        continue;
      }
      await _plugin.zonedSchedule(
        id: id,
        title: e['label'],
        body: [
          e['value'],
          e['location'],
        ].whereType<String>().where((v) => v.isNotEmpty).join(' · '),
        scheduledDate: next,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'family_reminders',
            '家人提醒',
            importance: Importance.high,
            priority: Priority.high,
          ),
          iOS: DarwinNotificationDetails(presentSound: true),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        matchDateTimeComponents: repeat,
      );
      saved[signature] = next.millisecondsSinceEpoch;
      await prefs.setString(key, jsonEncode(saved));
    }
    for (final stale in saved.keys.where((s) => !desired.containsKey(s))) {
      await _plugin.cancel(id: int.parse(stale.substring(0, 7), radix: 16));
    }
    if (!mapEquals(saved, desired)) {
      await prefs.setString(key, jsonEncode(desired));
    }
  }
}
