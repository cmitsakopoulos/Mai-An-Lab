import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:mai_an_core/shared_settings.dart' show DeviceChoices;

import '../convert/transcoder.dart';
import '../sync/drive_here.dart';
import 'drive_card.dart';
import 'keep_sections.dart' show diskLabel;

/// This phone as a drive (5.3).
class PhoneDrive extends StatefulWidget {
  const PhoneDrive({super.key, required this.drive});
  final DriveHere drive;

  @override
  State<PhoneDrive> createState() => _PhoneDriveState();
}

class _PhoneDriveState extends State<PhoneDrive> {
  DriveHere get d => widget.drive;

  @override
  void initState() {
    super.initState();
    unawaited(d.look());
  }

  /// What the songs take in [f], or how this iPhone comes by it.
  String? _says(FormatProfile f) {
    final line = [
      if (Platform.isIOS)
        TranscodeCapabilities.forPlatform().deviceOptionSubtitle(f),
      if (d.sync.keepLook?.sizes[f.wire] case final b? when b > 0)
        '~${diskLabel(b)}',
    ].join(' · ');
    return line.isEmpty ? null : line;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([d, d.sync]),
    builder: (context, _) => DriveCard(
      icon: Theme.of(context).platform == TargetPlatform.iOS
          ? Icons.phone_iphone_rounded
          : Icons.phone_android_rounded,
      title: 'This phone',
      open: true,
      facts: d.facts(),
      ask: d.ask,
      usual: d.sync.keepHere.automaticFormat,
      across: (key: DeviceChoices.keep, value: d.sync.keepHere.format.wire),
      says: _says,
    ),
  );
}
