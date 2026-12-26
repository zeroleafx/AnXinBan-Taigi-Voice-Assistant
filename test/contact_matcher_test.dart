import 'package:flutter_test/flutter_test.dart';
import 'package:an_xin_ban/contact_matcher.dart';

import 'support/sounds.dart';

ContactEntry person(String name, {String? nickname, String number = '0912'}) =>
    ContactEntry(name: name, nickname: nickname, numbers: [number]);

List<String> names(List<ContactEntry> contacts) => [
  for (final contact in contacts) contact.name,
];

void main() {
  final book = [
    person('阿明'),
    person('王小明'),
    person('媽媽'),
    person('陳志明'),
    person('女兒小美'),
    person('李大華', nickname: '華哥'),
    const ContactEntry(name: '沒有電話', numbers: []),
  ];

  test('an exact name wins over partial matches', () {
    expect(names(matchContacts('阿明', book)), ['阿明']);
  });

  test('a shortened name offers every close match to choose from', () {
    final others = book.where((c) => c.name != '阿明');
    expect(names(matchContacts('阿明', others)), ['王小明', '陳志明']);
  });

  test('family words match how the contact was saved', () {
    expect(names(matchContacts('阿母', book)), ['媽媽']);
    expect(names(matchContacts('女兒', book)), ['女兒小美']);
  });

  test('nicknames and titles are understood', () {
    expect(names(matchContacts('華哥', book)), ['李大華']);
    expect(names(matchContacts('王小明先生', book)), ['王小明']);
  });

  test('a number is the same however it is written', () {
    expect(asDialed('0912-345-678'), '0912345678');
    expect(asDialed('+886 912 345 678'), '0912345678');
    expect(asDialed('886-2-8861-2345'), asDialed('(02) 8861-2345'));
    // A number that happens to begin with 886 has no country in front.
    expect(asDialed('8861-2345'), '88612345');
  });

  test('contacts without a phone number are never offered', () {
    expect(matchContacts('沒有電話', book), isEmpty);
    expect(matchContacts('不存在的人', book), isEmpty);
    expect(matchContacts('', book), isEmpty);
  });

  group('by sound', () {
    List<String> heard(String name, [Iterable<ContactEntry>? among]) =>
        names(matchContacts(name, among ?? book, sounds: shippedSounds));

    test('a name written in other characters finds the person', () {
      for (final name in ['阿銘', '小名', '志銘', '大花']) {
        expect(matchContacts(name, book), isEmpty, reason: name);
      }
      expect(heard('阿銘'), ['阿明']);
      expect(heard('小名'), ['王小明']);
      expect(heard('志銘'), ['陳志明']);
      expect(heard('大花'), ['李大華']);
      expect(heard('汪曉名'), ['王小明']);
      expect(heard('女而'), ['女兒小美']);
    });

    test('a title or extra words around the name do not matter', () {
      expect(heard('志銘先生'), ['陳志明']);
      expect(heard('銘哥', [person('阿明'), person('林淑芬')]), ['阿明']);
      expect(heard('小美阿姨', [person('曉梅'), person('阿明')]), ['曉梅']);
    });

    test('a family word heard wrong still finds how it was saved', () {
      expect(heard('阿木'), ['媽媽']);
      // The word itself before another word for the same person.
      expect(heard('阿木', [person('媽媽'), person('阿母')]), ['阿母']);
      expect(heard('女而', [person('查某囝'), person('阿明')]), ['查某囝']);
      // Someone called 阿木 as written is still offered.
      final people = [person('林木森'), person('媽媽')];
      expect(names(matchContacts('阿木', people)), ['林木森']);
      expect(heard('阿木', people), ['媽媽', '林木森']);
      expect(heard('阿木', [person('阿木'), person('媽媽')]), ['阿木']);
    });

    test('names that fit as written are found as before', () {
      for (final name in ['阿明', '阿母', '女兒', '華哥', '王小明先生', '沒有電話', '']) {
        expect(heard(name), names(matchContacts(name, book)), reason: name);
      }
      final others = book.where((c) => c.name != '阿明');
      expect(heard('阿明', others), ['王小明', '陳志明']);
    });

    test('a closer name by sound comes first, the written one stays', () {
      final people = [person('王銘傳'), person('阿明'), person('林淑芬')];
      expect(names(matchContacts('阿銘', people)), ['王銘傳']);
      expect(heard('阿銘', people), ['阿明', '王銘傳']);
      // Said the same way, 阿明 could be either of them.
      final others = [person('王小明'), person('阿銘')];
      expect(heard('阿明', others), ['阿銘', '王小明']);
    });

    test('a name that fits whole as written is the only answer', () {
      expect(heard('阿明', [person('阿銘'), person('阿明')]), ['阿明']);
      // 阿木 sounds like 阿母, but someone is called just that.
      expect(heard('阿木', [person('阿母'), person('阿木')]), ['阿木']);
    });

    test('the name that fits best as written keeps a place', () {
      final people = [person('阿明'), person('阿名'), person('阿鳴'), person('王銘傳')];
      expect(names(matchContacts('阿銘', people)), ['王銘傳']);
      final three = matchContacts(
        '阿銘',
        people,
        limit: 3,
        sounds: shippedSounds,
      );
      expect(names(three), hasLength(3));
      expect(names(three).take(2), everyElement(isIn(['阿明', '阿名', '阿鳴'])));
      expect(names(three).last, '王銘傳');
      // With room for everyone, the three who sound closer and then him.
      expect(heard('阿銘', people), ['阿明', '阿名', '阿鳴', '王銘傳']);
    });

    test('close calls are all offered, the closest first', () {
      final people = [person('黃智明'), person('陳志明'), person('林淑芬')];
      expect(heard('志銘', people), ['陳志明', '黃智明']);
      expect(heard('智銘', people), ['黃智明', '陳志明']);
      // Part of a name as written is hardly surer than a whole name by
      // sound, so both are offered.
      final two = [person('美齡'), person('陳美玲')];
      expect(heard('美玲', two), ['陳美玲', '美齡']);
    });

    test('a name that only shares some sounds is not offered', () {
      expect(heard('阿發'), isEmpty);
      expect(heard('淑芳', [person('林淑芬')]), isEmpty);
      expect(heard('春嬌'), isEmpty);
      expect(heard('不存在的人'), isEmpty);
    });
  });

  test('edit recovery is opt-in and never displaces an ordinary match', () {
    final contacts = [person('王小明'), person('王志銘')];
    expect(matchContacts('王明', contacts, sounds: shippedSounds), isEmpty);
    expect(
      names(
        matchContacts(
          '王明',
          contacts,
          sounds: shippedSounds,
          allowNameEdits: true,
        ),
      ),
      ['王小明', '王志銘'],
    );
    expect(
      names(
        matchContacts(
          '王明',
          [...contacts, person('王明')],
          sounds: shippedSounds,
          allowNameEdits: true,
        ),
      ),
      ['王明'],
    );
  });
}
