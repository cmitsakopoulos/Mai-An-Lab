/// The Hub's tiles in words (PLAN_5.3_HUB_POLISH.md §4): the phone's Hub
/// and the Companion's say the same, from here.
library;

/// Friends: the requests waiting, else how many friends.
String hubFriendsLine({required int friends, required int requests}) =>
    requests > 0
    ? (requests == 1 ? '1 request' : '$requests requests')
    : switch (friends) {
        0 => 'Name your household, invite friends',
        1 => '1 friend · invites and what they see',
        _ => '$friends friends · invites and what they see',
      };

/// Messages: unread first, then the newest line, then what is there.
String hubMessagesLine({
  required int unread,
  String? lastName,
  String? last,
  bool jarvis = false,
}) {
  if (unread > 0) return unread == 1 ? '1 unread' : '$unread unread';
  if (last != null && last.isNotEmpty) {
    return lastName == null || lastName.isEmpty ? last : '$lastName: $last';
  }
  return jarvis ? 'Jarvis and your friends' : 'Chats with your friends';
}

String hubPartyTitle({required bool on}) => on ? 'Party is on' : 'Party';

String hubPartyLine({required bool on, int guests = 0}) => on
    ? (guests > 0
          ? '${guests == 1 ? '1 guest' : '$guests guests'} adding songs'
          : 'Guests add songs from their phones')
    : 'Let guests add songs to what plays here';

/// The three tiles as the Companion's page reads them.
Map<String, Object?> hubTilesJson({
  required int friends,
  required int requests,
  required int unread,
  String? lastName,
  String? last,
  bool jarvis = false,
  bool partyOn = false,
  int guests = 0,
}) => {
  'friends': {
    'title': 'Friends',
    'line': hubFriendsLine(friends: friends, requests: requests),
    'badge': requests,
  },
  'messages': {
    'title': 'Messages',
    'line': hubMessagesLine(
      unread: unread,
      lastName: lastName,
      last: last,
      jarvis: jarvis,
    ),
    'badge': unread,
  },
  'party': {
    'title': hubPartyTitle(on: partyOn),
    'line': hubPartyLine(on: partyOn, guests: guests),
    'live': partyOn,
  },
};
