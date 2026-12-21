import 'package:flutter/foundation.dart';

/// Where a library scan is (PLAN_SCAN_UI.md S2): each stage has its own
/// words, so a long one never looks stuck.
enum ScanStage {
  starting,
  walking,
  comparing,
  reading,
  saving,
  tidying,
  tags,
  done,
}

/// One moment of a scan, for the Library banner (and the Mac's rescan
/// events). Immutable: the banner listens to a `ValueNotifier` of these,
/// never to the whole Library controller.
@immutable
class ScanReport {
  const ScanReport(
    this.stage, {
    this.done = 0,
    this.total = 0,
    this.detail = '',
    this.label,
    this.eta,
  });

  final ScanStage stage;

  /// Files counted so far and of how many (0 when unknown).
  final int done, total;

  /// The second line: counts, the file being read, the outcome.
  final String detail;

  /// Overrides the stage's own words (the tag passes, the done line).
  final String? label;

  /// Time left, once the reading pace is known.
  final Duration? eta;

  /// 0–1 while the amount is known; null for the stages that can't tell.
  double? get fraction => switch (stage) {
    ScanStage.done => 1,
    ScanStage.reading ||
    ScanStage.saving ||
    ScanStage.tags when total > 0 => (done / total).clamp(0.0, 1.0),
    _ => null,
  };

  String get title =>
      label ??
      switch (stage) {
        ScanStage.starting => 'Getting ready…',
        ScanStage.walking => 'Looking through your music folder…',
        ScanStage.comparing => 'Comparing with your library…',
        ScanStage.reading => 'Reading tags',
        ScanStage.saving => 'Saving to your library…',
        ScanStage.tidying => 'Tidying up…',
        ScanStage.tags => 'Updating tags',
        ScanStage.done => 'Done',
      };

  /// "2 min left", "40 s left"; empty when unknown.
  String get etaText {
    final e = eta;
    if (e == null || stage != ScanStage.reading) return '';
    if (e.inSeconds < 5) return 'Almost done';
    if (e.inSeconds < 60) return '${e.inSeconds} s left';
    return '${(e.inSeconds / 60).ceil()} min left';
  }

  /// One line for logs and the Mac: "Reading tags · 12 of 36 · song.flac".
  String get line => detail.isEmpty ? title : '$title · $detail';

  @override
  String toString() => 'ScanReport($stage, $done/$total, $line)';
}

/// What a finished scan changed, for its done line.
@immutable
class ScanOutcome {
  const ScanOutcome({
    this.added = 0,
    this.updated = 0,
    this.removed = 0,
    this.retagged = 0,
  });

  final int added, updated, removed, retagged;

  bool get changedAnything =>
      added > 0 || updated > 0 || removed > 0 || retagged > 0;

  /// "Added 36 songs · 2 updated · 1 removed", or "Nothing new".
  String get summary {
    final parts = [
      if (added > 0)
        'Added ${countLabel(added)} ${added == 1 ? 'song' : 'songs'}',
      if (updated > 0) '${countLabel(updated)} updated',
      if (removed > 0) '${countLabel(removed)} removed',
    ];
    if (parts.isEmpty) return retagged > 0 ? 'Tags updated' : 'Nothing new';
    return parts.join(' · ');
  }
}

/// 1240 → "1,240".
String countLabel(int n) {
  final s = '$n';
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}
