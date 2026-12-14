import 'package:flutter/material.dart';
import 'soulseek_session.dart' show SoulseekAccountStore;

class IPhoneSoulseekAccountDialog extends StatefulWidget {
  const IPhoneSoulseekAccountDialog({super.key, required this.store});
  final SoulseekAccountStore store;

  @override
  State<IPhoneSoulseekAccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<IPhoneSoulseekAccountDialog> {
  final user = TextEditingController();
  final password = TextEditingController();
  bool saving = false;
  String? error;

  @override
  void dispose() {
    user.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> save({bool forget = false}) async {
    if (saving) return;
    if (!forget && (user.text.trim().isEmpty || password.text.isEmpty)) {
      setState(() => error = 'Enter both a username and a password.');
      return;
    }
    setState(() => saving = true);
    try {
      if (forget) {
        await widget.store.forget();
      } else {
        await widget.store.save(user.text, password.text);
      }
      if (mounted) {
        Navigator.pop(
          context,
          forget
              ? 'Account removed from this iPhone.'
              : 'Account saved on this iPhone.',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          saving = false;
          error =
              'Could not update the Keychain. Unlock this iPhone and try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Soulseek account'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'Enter your existing account, or choose an unused username to create one when you start the session. Soulseek sends the password unencrypted. Use a unique password.',
        ),
        TextField(
          controller: user,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: 'Soulseek username'),
          textInputAction: TextInputAction.next,
        ),
        TextField(
          controller: password,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: 'Soulseek password'),
          onSubmitted: (_) => save(),
        ),
        if (error != null) Text(error!),
      ],
    ),
    actions: [
      TextButton(
        onPressed: saving ? null : () => save(forget: true),
        child: const Text('Forget account'),
      ),
      TextButton(
        onPressed: saving ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: saving ? null : () => save(),
        child: const Text('Save account'),
      ),
    ],
  );
}
