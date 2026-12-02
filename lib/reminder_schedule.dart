/// Orders future timed reminders first, then untimed and elapsed reminders.
List<Map<String, String>> orderedReminders(
  Iterable<Map<String, String>> entries,
  DateTime now, {
  DateTime? Function(Map<String, String>)? scheduledAt,
}) {
  final rows =
      entries.where((entry) => entry['kind'] == 'reminder').indexed.map((row) {
        final due = scheduledAt?.call(row.$2) ?? reminderDue(row.$2, now);
        final group = due == null
            ? 1
            : due.isBefore(now)
            ? 2
            : 0;
        return (row.$1, row.$2, due, group);
      }).toList()..sort((a, b) {
        final group = a.$4.compareTo(b.$4);
        if (group != 0) return group;
        final due = a.$3?.compareTo(b.$3!) ?? 0;
        return due == 0 ? a.$1.compareTo(b.$1) : due;
      });
  return [for (final row in rows) row.$2];
}

DateTime? reminderDue(
  Map<String, String> entry,
  DateTime now, {
  DateTime Function(int year, int month, int day, int hour, int minute) make =
      DateTime.new,
}) {
  final time = entry['time'] ?? '';
  if (!RegExp(r'^(?:[01][0-9]|2[0-3]):[0-5][0-9]$').hasMatch(time)) {
    return null;
  }
  final hour = int.parse(time.substring(0, 2));
  final minute = int.parse(time.substring(3));
  if (entry['repeat'] == 'weekly') {
    final weekdays = reminderWeekdays(entry['weekdays']);
    for (var offset = 0; offset <= 7 && weekdays.isNotEmpty; offset++) {
      final candidate = make(
        now.year,
        now.month,
        now.day + offset,
        hour,
        minute,
      );
      if (weekdays.contains(candidate.weekday) && candidate.isAfter(now)) {
        return candidate;
      }
    }
    return null;
  }
  final date = entry['repeat'] == 'daily'
      ? null
      : DateTime.tryParse(entry['date'] ?? '');
  if (date != null) return make(date.year, date.month, date.day, hour, minute);
  final today = make(now.year, now.month, now.day, hour, minute);
  return today.isAfter(now)
      ? today
      : make(now.year, now.month, now.day + 1, hour, minute);
}

const reminderWeekdayLabels = ['一', '二', '三', '四', '五', '六', '日'];

List<int> reminderWeekdays(String? value) =>
    (value ?? '')
        .split(',')
        .map(int.tryParse)
        .whereType<int>()
        .where((day) => day >= 1 && day <= 7)
        .toSet()
        .toList()
      ..sort();

String? reminderScheduleLabel(Map<String, String> entry) {
  final time = entry['time'];
  if (time == null) return null;
  final repeat = switch (entry['repeat']) {
    'daily' => '每天',
    'weekly' =>
      '每週${reminderWeekdays(entry['weekdays']).map((day) => reminderWeekdayLabels[day - 1]).join('、')}',
    _ => entry['date'] ?? '單次',
  };
  return '$repeat · $time';
}
