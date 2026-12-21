import 'package:flutter/services.dart';

/// iOS may deny a nonmixable session while another app owns audio. Do not
/// retry from the background or mistake a denial for an unreadable track.
class IosAudioActivation {
  int _request = 0;
  bool _resume = false;

  void cancel() {
    _request++;
    _resume = false;
  }

  void interrupted({required bool playing}) {
    cancel();
    _resume = playing;
  }

  bool resumeIfAllowed({required bool allowed}) {
    final resume = allowed && _resume;
    _resume = false;
    return resume;
  }

  Future<void> start({
    required Future<bool> Function() activate,
    required bool Function() local,
    required void Function() play,
    required void Function() denied,
  }) async {
    cancel();
    if (!local()) return;
    final request = _request;
    bool granted;
    try {
      granted = await activate();
    } on PlatformException catch (e) {
      // AVAudioSessionErrorCodeCannotInterruptOthers ('!int').
      if (e.code != '560557684') rethrow;
      granted = false;
    }
    if (request != _request || !local()) return;
    if (granted) {
      play();
    } else {
      denied();
    }
  }
}
