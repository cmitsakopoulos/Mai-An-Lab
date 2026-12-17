import 'package:flutter_test/flutter_test.dart';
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
  });
}
