import 'package:an_xin_ban/reminder_schedule.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'weekly reminders skip elapsed times and sort by the next chosen day',
    () {
      final now = DateTime(2026, 12, 7, 10);
      const weekly = {
        'kind': 'reminder',
        'repeat': 'weekly',
        'weekdays': '1,3',
        'time': '09:00',
      };
      const once = {
        'kind': 'reminder',
        'repeat': 'once',
        'date': '2026-12-08',
        'time': '12:00',
      };
      expect(reminderDue(weekly, now), DateTime(2026, 12, 9, 9));
      expect(
        reminderDue(weekly, DateTime(2026, 12, 9, 10)),
        DateTime(2026, 12, 14, 9),
      );
      expect(orderedReminders([weekly, once], now), [once, weekly]);
      expect(reminderScheduleLabel(weekly), '每週一、三 · 09:00');
      expect(reminderScheduleLabel(once), '2026-12-08 · 12:00');
    },
  );
}
