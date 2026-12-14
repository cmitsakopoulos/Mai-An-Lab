import 'package:mai_an_core/formats.dart';
import 'package:mai_an_core/search_result.dart';
import 'package:path/path.dart' as p;

import 'ffmpeg.dart';

typedef PreparedCopy = ({String path, FormatProfile applied, String? note});

/// Selects the bytes to send or publish. A conversion always writes a new
/// file. Transcoding errors leave the input untouched and are reported with
/// the actual format that can be delivered.
Future<PreparedCopy> prepareCopy({
  required String source,
  required FormatProfile target,
  required Ffmpeg? ffmpeg,
  required Future<String> Function(FormatProfile) encode,
  bool receiverIsPhone = false,
  bool sending = true,
  String? sourceName,
}) async {
  String? note;
  if (target.transcodes) {
    final probe = await ffmpeg?.probeAudio(source);
    final name = sourceName ?? source;
    final quality =
        probe?.toAudioQuality(name) ??
        AudioQuality.fromExtension(p.extension(name).replaceFirst('.', ''));
    final available = probe != null;
    final plan = planTransferConversion(
      source: quality,
      targetFormat: target,
      senderHasFfmpeg: sending && available,
      receiverHasFfmpeg: !sending && available,
      receiverIsPhone: receiverIsPhone,
    );
    if (plan.site ==
        (sending ? ConversionSite.sender : ConversionSite.receiver)) {
      try {
        final output = await encode(plan.target);
        return (path: output, applied: plan.target, note: null);
      } catch (_) {
        note =
            'Could not convert to ${target.shortLabel}. ${sending ? 'Sending' : 'Keeping'} the original.';
      }
    } else if (plan.site == ConversionSite.receiver && sending) {
      note = 'Sending the original for conversion on the receiving device.';
    } else if (plan.reason != null) {
      note = plan.reason;
    }
  }
  return (path: source, applied: FormatProfile.original, note: note);
}
