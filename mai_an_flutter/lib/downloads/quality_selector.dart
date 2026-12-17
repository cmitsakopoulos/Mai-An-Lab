import 'dart:io';

import '../convert/transcoder.dart';
import 'package:mai_an_core/formats.dart';
import 'package:flutter/material.dart';

import '../ui/tokens.dart';
import '../sync/rpc.dart';
import '../search/search_result_adapter.dart';
import 'download_queue.dart';
import '../ui/frost.dart';

/// Port of `StreamripApp/ui/player/quality_selector.py`: single-item and batch
/// download quality picker that honours Settings → Storage → Default Download
/// Quality (`general.default_quality`) and skips the sheet when configured.

class QualityTierOption {
  const QualityTierOption({
    required this.tier,
    required this.title,
    required this.subtitle,
    required this.icon,
  });

  final String tier;
  final String title;
  final String subtitle;
  final IconData icon;
}

const kQualityTiers = <QualityTierOption>[
  QualityTierOption(
    tier: 'mp3',
    title: 'High',
    subtitle: 'MP3 / AAC 320kbps',
    icon: Icons.music_note,
  ),
  QualityTierOption(
    tier: 'cd',
    title: 'CD Quality',
    subtitle: '16-bit FLAC',
    icon: Icons.album,
  ),
  QualityTierOption(
    tier: 'hires',
    title: 'Hi-Res',
    subtitle: '24-bit FLAC',
    icon: Icons.high_quality,
  ),
];

const kQualityTierKeys = {'mp3', 'cd', 'hires'};

/// `quality_selector.hires_subtitle`: Deezer has no 24-bit tier, so its Hi-Res
/// downloads are 16-bit FLAC; the sheet must not promise otherwise.
String hiresSubtitle(List<Map<String, Object?>> records) {
  final sources = {
    for (final r in records)
      ('${r['source'] ?? 'qobuz'}'.isEmpty ? 'qobuz' : '${r['source']}')
          .toLowerCase(),
  };
  if (sources.length == 1 && sources.contains('deezer')) {
    return "16-bit FLAC (Deezer's best)";
  }
  if (sources.contains('deezer')) {
    return '24-bit FLAC (Deezer items: 16-bit)';
  }
  return '24-bit FLAC';
}

/// Normalise `general.default_quality` into a valid tier key or null ("Ask").
String? normalizedDefaultTier(String? raw) {
  final t = (raw ?? '').trim().toLowerCase();
  return kQualityTierKeys.contains(t) ? t : null;
}

/// Present the quality selector for one item (or enqueue immediately when a
/// default tier is configured in Settings).
Future<String?> showQualitySelector(
  BuildContext context, {
  required Map<String, Object?> record,
  required DownloadQueue queue,
  required void Function(String message, {IconData? icon}) onSnack,
  String? defaultQuality,
  VoidCallback? onDone,
}) => showQualitySelectorBatch(
  context,
  records: [record],
  queue: queue,
  onSnack: onSnack,
  defaultQuality: defaultQuality,
  onDone: onDone,
);

/// Present the quality selector for a batch of items at one quality tier.
/// Returns the selected tier key, or null if dismissed.
Future<String?> showQualitySelectorBatch(
  BuildContext context, {
  required List<Map<String, Object?>> records,
  required DownloadQueue? queue,
  required void Function(String message, {IconData? icon}) onSnack,
  String? defaultQuality,
  VoidCallback? onDone,
  Future<void> Function(String tier)? submit,
  List<SearchResult>? delegatedFiles,
}) async {
  if (records.isEmpty || (queue == null && submit == null)) return null;
  final source = '${records.first['source'] ?? 'qobuz'}';
  // Private Direct and pinned Companion sessions never hand their account
  // to an addressed household job. Both routes use the selected session.
  final household = Platform.isIOS && source == 'soulseek'
      ? null
      : queue?.household;
  final choices =
      household?.devices.where((d) => d.sources.contains(source)).toList() ??
      [];
  var target = household?.targetFor(source) ?? '';
  final computerOnly = household?.needsComputer(source) == true;
  final chooseComputer = computerOnly && target.isEmpty;
  if (chooseComputer) {
    if (choices.isEmpty) {
      onSnack('Connect a protected computer to download from this source.');
      return null;
    }
    // Present the available computer explicitly, even with a preset tier.
    target = choices.first.uid;
  }
  final preset = normalizedDefaultTier(defaultQuality);
  Future<void> dispatch(String tier) async {
    if (target.isNotEmpty && household != null) {
      try {
        await household.destinations.submit(
          uid: target,
          source: source,
          items: delegatedFiles ?? records.map(readResult).toList(),
          tier: tier,
        );
        onSnack(
          'Queued on ${household.name(target)}.',
          icon: Icons.download_rounded,
        );
        onDone?.call();
        return;
      } on RpcException catch (e) {
        if (!context.mounted) return;
        final local = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Couldn’t start download'),
            content: Text(e.message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              if (!computerOnly)
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Download on this phone instead'),
                ),
            ],
          ),
        );
        if (local != true) return;
      }
    }
    if (Platform.isIOS && (source == 'qobuz' || source == 'deezer')) {
      onSnack(
        'This iPhone cannot verify the provider VPN and DNS. Choose a protected computer instead.',
      );
      return;
    }
    if (submit != null) {
      await submit(tier);
      onDone?.call();
    } else {
      _submitRecords(records, tier, queue!, onSnack, onDone);
    }
  }

  if (preset != null && choices.length <= 1 && !chooseComputer) {
    await dispatch(preset);
    return preset;
  }

  final subheading = records.length > 1
      ? '${records.length} items'
      : '${records.first['ui_title'] ?? records.first['name'] ?? ''}';
  final hiResSub = hiresSubtitle(records);

  final picked = await showFrostedSheet<String>(
    context: context,
    // The filled Get button sits directly behind the first tier's subtitle.
    minOpacity: .90,
    backgroundColor: context.tones.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    isScrollControlled: true,
    builder: (ctx) {
      final accent = Theme.of(ctx).colorScheme.primary;
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Select Quality',
                  style: TextStyle(
                    color: ctx.tones.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (subheading.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subheading,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: ctx.tones.dim, fontSize: 12),
                  ),
                ],
                if (choices.length > 1 || target.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  StatefulBuilder(
                    builder: (ctx, update) {
                      final noMotion = MediaQuery.disableAnimationsOf(ctx);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'DOWNLOAD ON',
                            style: TextStyle(
                              color: ctx.tones.dim,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.5,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final option in choices)
                                Material(
                                  color: Colors.transparent,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(
                                      Tokens.radiusPill,
                                    ),
                                    onTap: () =>
                                        update(() => target = option.uid),
                                    child: AnimatedContainer(
                                      duration: noMotion
                                          ? Duration.zero
                                          : Tokens.motionFast,
                                      curve: Curves.easeOutCubic,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 7,
                                      ),
                                      decoration: BoxDecoration(
                                        color: target == option.uid
                                            ? accent.withValues(alpha: 0.16)
                                            : ctx.tones.surface2,
                                        borderRadius: BorderRadius.circular(
                                          Tokens.radiusPill,
                                        ),
                                        border: Border.all(
                                          color: target == option.uid
                                              ? ctx.tones.tintEdge(accent)
                                              : ctx.tones.edge,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            option.uid.isEmpty
                                                ? Icons.smartphone_rounded
                                                : Icons.computer_rounded,
                                            size: 15,
                                            color: target == option.uid
                                                ? accent
                                                : ctx.tones.dim,
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            '${option.name}${option.reachable ? '' : ' · offline'}',
                                            style: TextStyle(
                                              color: target == option.uid
                                                  ? accent
                                                  : ctx.tones.text,
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ],
                const SizedBox(height: 8),
                Divider(color: ctx.tones.border),
                for (final opt in kQualityTiers)
                  ListTile(
                    selected: preset == opt.tier,
                    leading: Icon(opt.icon, color: accent),
                    title: Text(
                      opt.title,
                      style: TextStyle(color: ctx.tones.text),
                    ),
                    subtitle: Text(
                      records.first['source'] == 'soulseek'
                          ? Platform.isIOS
                                ? TranscodeCapabilities.forPlatform()
                                      .localConversionSubtitle(
                                        FormatProfile.tryParseTier(opt.tier)!,
                                        sources: const ['soulseek'],
                                      )
                                : FormatProfile.tryParseTier(
                                    opt.tier,
                                  )!.subtitleForSources(['soulseek'])
                          : opt.tier == 'hires'
                          ? hiResSub
                          : opt.subtitle,
                      style: TextStyle(color: ctx.tones.dim),
                    ),
                    onTap: () => Navigator.of(ctx).pop(opt.tier),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );

  if (picked == null) return null;
  await dispatch(picked);
  return picked;
}

void _submitRecords(
  List<Map<String, Object?>> records,
  String tier,
  DownloadQueue queue,
  void Function(String message, {IconData? icon}) onSnack,
  VoidCallback? onDone,
) {
  final String message;
  if (records.length == 1) {
    final item = records.first;
    queue.enqueue(item, qualityTier: tier);
    final label = '${item['ui_title'] ?? item['name'] ?? 'item'}';
    message = 'Added “$label” to downloads (${tier.toUpperCase()}).';
  } else {
    queue.enqueueMany(records, qualityTier: tier);
    message =
        'Added ${records.length} items to downloads (${tier.toUpperCase()}).';
  }
  onSnack(message, icon: Icons.download_rounded);
  onDone?.call();
}
