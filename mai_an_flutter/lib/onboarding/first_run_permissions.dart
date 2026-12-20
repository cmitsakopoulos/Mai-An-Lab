import 'dart:io';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

/// The permissions Mai-An needs to read and save music on Android
/// (PLAN_ONBOARDING D2): the media and storage prompts, then all-files
/// access, which is a Settings page rather than a dialog.
class MusicAccess {
  const MusicAccess._();

  /// Whether reading and saving music will work. Always true off Android.
  static Future<bool> granted() async {
    if (!Platform.isAndroid) return true;
    try {
      return await Permission.manageExternalStorage.isGranted;
    } catch (e) {
      debugPrint('all-files check failed: $e');
      return true;
    }
  }

  /// The media prompts, then the all-files page while it's missing.
  static Future<void> request() async {
    if (!Platform.isAndroid) return;
    try {
      await [Permission.audio, Permission.storage].request();
      if (!await Permission.manageExternalStorage.isGranted) {
        await Permission.manageExternalStorage.request();
      }
    } catch (e) {
      debugPrint('music access request failed: $e');
    }
  }

  /// The media prompts only: no Settings page.
  static Future<void> requestPrompts() async {
    if (!Platform.isAndroid) return;
    try {
      await [Permission.audio, Permission.storage].request();
    } catch (e) {
      debugPrint('media permission request failed: $e');
    }
  }

  /// Later starts: all-files access was turned off. Says why first, then
  /// opens the setting if the user agrees.
  static Future<void> explainIfMissing(BuildContext context) async {
    if (await granted() || !context.mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Allow access to your music'),
        content: const Text(
          'Mai-An needs access to all files to read your music folder and '
          'save downloads. Android shows this as a setting: turn on '
          '"Allow access to manage all files", then come back.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Open settings'),
          ),
        ],
      ),
    );
    if (go == true) await request();
  }
}
