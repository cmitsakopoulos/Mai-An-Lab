import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/together/chat_page.dart';
import 'package:mai_an_lab/together/friend_sheets.dart';

void main() {
  test('match states read card and taste matches alike', () {
    expect(matchState(null).label, 'Not in your library');
    expect(matchState({'song': null, 'where': 'none'}).has, isFalse);
    expect(
      matchState({'song': 'u1', 'confidence': 'exact'}).label,
      'You have this',
    );
    expect(
      matchState({'song': 'u1', 'confidence': 'probable'}).label,
      'Probably yours',
    );
    // Taste rows name the song as song_uid.
    expect(matchState({'where': 'here', 'song_uid': 'u2'}).has, isTrue);
  });

  test('chat times and clocks', () {
    expect(clock(102000), '1:42');
    expect(chatTime(0), '');
    final now = DateTime.now();
    final t = DateTime(now.year, now.month, now.day, 9, 5);
    expect(chatTime(t.millisecondsSinceEpoch), '09:05');
    // Day chips and bubble times (5.3 fixes C6).
    expect(chatDay(t.millisecondsSinceEpoch), 'Today');
    final y = DateTime(now.year, now.month, now.day - 1, 23, 59);
    expect(chatDay(y.millisecondsSinceEpoch), 'Yesterday');
    final old = DateTime(now.year - 1, 12, 15, 8);
    expect(chatDay(old.millisecondsSinceEpoch), '15 Dec ${now.year - 1}');
    expect(hourMinute(t.millisecondsSinceEpoch), '09:05');
    expect(hourMinute(0), '');
  });

  test('friend notices: kinds off and muted friends stay quiet', () {
    final s = <String, Object?>{
      'notify': {
        'off': ['listen'],
        'muted': ['bob'],
      },
    };
    expect(PhoneFriends.wants(s, 'message', 'ana'), isTrue);
    expect(PhoneFriends.wants(s, 'message', 'bob'), isFalse);
    expect(PhoneFriends.wants(s, 'listen', 'ana'), isFalse);
    expect(PhoneFriends.wants(s, 'request'), isTrue);
    expect(PhoneFriends.wants(const {}, 'song', 'bob'), isTrue);
  });
}
