import 'package:mai_an_core/search_result.dart';

import '../soulseek/soulseek_models.dart';

export 'package:mai_an_core/search_result.dart';

/// Reads a result map from Search (Qobuz, Deezer, Soulseek, the Companion
/// RPC) as a typed [SearchResult] (5.2 R1). A Soulseek file's live
/// [SoulseekFile] under `slsk_file` supplies its bit depth, sample rate and
/// bitrate, which the map's own keys don't carry.
SearchResult readResult(Map<String, Object?> m) =>
    SearchResult.fromMap(m, qualityOf: _soulseekQuality);

AudioQuality? _soulseekQuality(Map<String, Object?> m) {
  if (m['slsk_file'] case final SoulseekFile f) return qualityOfFile(f);
  return null;
}

/// A Soulseek file's quality as the shared type.
AudioQuality qualityOfFile(SoulseekFile f) => AudioQuality.fromExtension(
  f.extension,
  bitDepth: f.bitDepth,
  sampleRate: f.sampleRate,
  bitRate: f.bitRate,
  vbr: f.isVbr,
);

List<PeerFileOffer> otherPeerOffers(
  Iterable<SoulseekPeerFile> files,
  String selected,
) => [
  for (final offer in files)
    if (offer.username != selected && offer.file.size > 0)
      PeerFileOffer(
        offer.username,
        offer.file.filename,
        offer.file.size,
        qualityOfFile(offer.file),
      ),
];
