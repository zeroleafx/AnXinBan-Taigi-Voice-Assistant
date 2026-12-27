import 'dart:convert';
import 'dart:io';

import 'package:an_xin_ban/semantic_guide_index.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final index = SemanticGuideIndex.fromJson(
    jsonDecode(File('assets/phone_knowledge/guides.json').readAsStringSync()),
  );

  test('semantic retrieval paraphrase and rejection smoke cases', () {
    final fixtures = {
      '我欲看彼張囝仔傳來的相片': 'line_received_photo',
      '想欲揣阿孫寄來的圖片': 'line_received_photo',
      '想要找前天的相片': 'find_photos',
      '哪會家裡的網路接不起來': 'wifi_troubleshoot',
      '我袂曉接上家裡的網路': 'wifi_connect',
      '怎麼把門號的網路啟用': 'mobile_data',
      '我想欲揣下載的pdf': 'find_files',
      '我才裝新的軟體要去哪找': 'find_app',
      '我要怎樣換回剛才的軟體': 'switch_apps',
      '怎麼返回手機主螢幕': 'home_screen',
      '請教我對準黑白方塊': 'scan_qr',
      '我不知影怎樣拷貝再貼過去': 'copy_paste',
      '相機問我是否同意怎麼辦': 'app_permissions',
      '螢幕擷取按怎用': 'screenshot',
      '怎麼看登入名稱': 'find_account',
      '我袂曉裝新的軟體': 'install_app',
      '怎麼調亮度跟音量': 'brightness',
      '今天心情不錯': '',
      '怎麼煮飯': '',
      '怎麼去火車站': '',
      '今天的天氣怎樣': '',
    };
    for (final entry in fixtures.entries) {
      final scores = index.rank(entry.key);
      if (entry.value.isEmpty) {
        expect(scores, isEmpty, reason: entry.key);
      } else {
        final ranked = scores.values.toList()..sort((a, b) => b.compareTo(a));
        expect(scores, contains(entry.value), reason: entry.key);
        expect(
          ranked.first - scores[entry.value]!,
          lessThanOrEqualTo(6),
          reason: entry.key,
        );
      }
    }
  });

  test('plain problem reports require a fault profile', () {
    for (final input in [
      '我家裡的網路接不到',
      '家裡網路接不上',
      'Wi-Fi連不到',
      '網路連袂到',
      'wifi斷線',
    ]) {
      expect(
        index.rank(input, requireConcept: 'fault').keys,
        contains('wifi_troubleshoot'),
        reason: input,
      );
      expect(
        index.rank(input, requireConcept: 'fault').keys,
        isNot(contains('wifi_connect')),
        reason: input,
      );
    }
    for (final input in ['我家裡有網路', '家裡的網路連接好了', '我下載了新的App', '今天心情不好']) {
      expect(
        index.rank(input, requireConcept: 'fault'),
        isEmpty,
        reason: input,
      );
    }
  });

  test('overlap distinguishes receiving from sending', () {
    final concepts = index.concepts('傳來的照片');
    expect(concepts, containsAll(['receive', 'photo']));
    expect(concepts, isNot(contains('send')));
    expect(index.concepts('調亮度'), containsAll(['adjust', 'brightness']));
  });

  test('rejects malformed concept profiles', () {
    expect(
      () => SemanticGuideIndex(
        aliases: {
          'photo': ['照片'],
        },
        profiles: {
          'guide': [
            ['photo', 'missing'],
          ],
        },
      ),
      throwsFormatException,
    );
  });
}
