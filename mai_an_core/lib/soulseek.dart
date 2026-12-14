/// Soulseek for both apps (5.2 D25): the engine interface and its JSON,
/// the session's policy (gates, kill switches, no linger), results, the
/// one vocabulary of messages, chat and the store. The transports stay
/// with each app: a binder on Android, a socket in the Companion.
library;

export 'soulseek/chat.dart';
export 'soulseek/engine.dart';
export 'soulseek/messages.dart';
export 'soulseek/models.dart';
export 'soulseek/notifier.dart';
export 'soulseek/ranked.dart';
export 'soulseek/platform.dart';
export 'soulseek/result_adapter.dart';
export 'soulseek/results.dart';
export 'soulseek/session.dart';
export 'soulseek/store.dart';
