import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ui/tokens.dart';
import 'sync_manager.dart';

/// manager.py's dialog width: `min(380, max(280, page_w - 48))`.
double _dialogWidth(BuildContext context) =>
    math.min(380, math.max(280, MediaQuery.sizeOf(context).width - 48));

Widget _title(IconData icon, Color color, String text) => Row(
  children: [
    Icon(icon, color: color, size: 24),
    const SizedBox(width: 8),
    Expanded(
      child: Text(
        text,
        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
      ),
    ),
  ],
);

/// An iPhone's text goes past 3x: with its keyboard up (or on its side) the
/// dialogs scroll, and their buttons stay in reach. So they do anywhere with
/// large text.
bool _scrolls(BuildContext context) =>
    Theme.of(context).platform == TargetPlatform.iOS ||
    MediaQuery.textScalerOf(context).scale(10) > 13;

/// manager.py `prompt_pin_dialog`: the Mac's 4-digit PIN. Connect pairs
/// (the manager closes the dialog on success); Not now, back or a tap
/// outside mean no: it is not asked for again until the user looks.
class PinDialog extends StatefulWidget {
  const PinDialog({super.key, required this.prompt});
  final PinPrompt prompt;

  @override
  State<PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<PinDialog> {
  final _pin = TextEditingController();
  final _digits = FocusNode();
  final _said = GlobalKey();

  /// What [_reveal] shows: the error just said, else the digits.
  bool _onError = false;
  double? _room;
  bool _hidden = true;
  bool _pairing = false;
  String? _error;

  @override
  void dispose() {
    _digits.dispose();
    _pin.dispose();
    super.dispose();
  }

  Future<void> _pair() async {
    if (_pairing) return;
    final pin = _pin.text.trim();
    if (pin.length != 4 || !RegExp(r'^[0-9]{4}$').hasMatch(pin)) {
      setState(() => _error = 'Please enter the 4-digit PIN.');
      _showError();
      return;
    }
    setState(() {
      _error = null;
      _pairing = true;
    });
    final err = await widget.prompt.submit(pin);
    if (!mounted) return;
    setState(() {
      _error = err;
      _pairing = false;
    });
    _showError();
  }

  /// What went wrong is below the PIN, out of sight over an iPhone's
  /// keyboard. Typing again brings the PIN back.
  void _showError() {
    _onError = true;
    _reveal();
  }

  /// Where the dialog scrolls: brings the digits, or the error from its
  /// beginning, into view. A finger scrolls the rest.
  void _reveal() {
    if (!_scrolls(context)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final at = _onError ? _said.currentContext : _digits.context;
      if (at == null || !at.mounted) return;
      if (!_onError) {
        Scrollable.ensureVisible(at, alignment: 0.5);
        return;
      }
      final room = Scrollable.maybeOf(at)?.position.viewportDimension ?? 0;
      Scrollable.ensureVisible(
        at,
        alignmentPolicy: at.size!.height > room
            ? ScrollPositionAlignmentPolicy.explicit
            : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    });
  }

  /// The dialog follows the keyboard late, after the field has looked for
  /// its place: looks again whenever the room for it changes.
  bool _onRoom(ScrollMetricsNotification n) {
    if (n.depth == 0 && n.metrics.viewportDimension != _room) {
      _room = n.metrics.viewportDimension;
      _reveal();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final p = widget.prompt;
    // On its side an iPhone's keyboard leaves 160 to 200 pt: less room around
    // the buttons and the field, so that the digits show whole at the largest
    // text too.
    final low =
        _scrolls(context) &&
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final dialog = AlertDialog(
      scrollable: _scrolls(context),
      insetPadding: low
          ? const EdgeInsets.symmetric(horizontal: 40, vertical: 4)
          : null,
      actionsPadding: low ? const EdgeInsets.fromLTRB(24, 0, 24, 8) : null,
      title: _title(
        Icons.phonelink_setup_rounded,
        accent,
        'Pair with ${p.name}',
      ),
      content: SizedBox(
        width: _dialogWidth(context),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              p.server
                  ? 'Found ${p.name} (${p.via}). Enter its 4-digit PIN; '
                        '“maian pin” on the server shows it.'
                  : 'Found ${p.name} (${p.via}). Enter the 4-digit PIN shown '
                        'in Settings on your computer (Phone connection).',
              style: TextStyle(color: context.tones.dim, fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _pin,
              focusNode: _digits,
              autofocus: true,
              scrollPadding: low ? EdgeInsets.zero : const EdgeInsets.all(20),
              onChanged: (_) {
                if (!_onError) return;
                _onError = false;
                _reveal();
              },
              obscureText: _hidden,
              keyboardType: TextInputType.number,
              textAlign: TextAlign.center,
              maxLength: 4,
              style: const TextStyle(fontSize: 20),
              onSubmitted: (_) => _pair(),
              decoration: InputDecoration(
                labelText: '4-Digit PIN',
                hintText: '0000',
                filled: false,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: context.tones.border),
                ),
                suffixIcon: IconButton(
                  icon: Icon(
                    _hidden
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () => setState(() => _hidden = !_hidden),
                ),
              ),
            ),
            if (_error case final e?) ...[
              const SizedBox(height: 12),
              Text(
                e,
                key: _said,
                style: TextStyle(color: context.danger, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Not now'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: accent,
            foregroundColor: context.tones.bg,
          ),
          onPressed: _pairing ? null : _pair,
          child: Text(_pairing ? 'Pairing…' : 'Connect'),
        ),
      ],
    );
    return NotificationListener(onNotification: _onRoom, child: dialog);
  }
}

/// manager.py `prompt_transfer_dialog`: what the Mac sent, and Download
/// (to the dock) or Later.
class TransferDialog extends StatelessWidget {
  const TransferDialog({super.key, required this.prompt});
  final TransferPrompt prompt;

  @override
  Widget build(BuildContext context) {
    final p = prompt;
    final count = p.transfers.length;
    String text(Object? v, String fallback) =>
        (v == null || v == '') ? fallback : '$v';
    final iphone = _scrolls(context);
    final title = _title(
      Icons.phonelink_ring_rounded,
      context.success,
      'Transfers from ${p.macName}',
    );
    // A computer on the phone's hotspot is as free as home. A cable alone
    // carries nothing on an iPhone.
    final own = iphone ? 'the computer on your Personal Hotspot' : 'the cable';
    final words = [
      Text(p.summary, style: TextStyle(color: context.tones.dim, fontSize: 13)),
      if (p.cost case final cost?) ...[
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.network_check_rounded, size: 16, color: context.warning),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '$cost Left alone they wait for a free connection '
                '(home, $own, or a direct path on Wi-Fi); '
                'Download fetches them now.',
                style: TextStyle(color: context.warning, fontSize: 13),
              ),
            ),
          ],
        ),
      ],
      const SizedBox(height: 10),
    ];
    const inset = EdgeInsets.symmetric(horizontal: 12, vertical: 8);
    final frame = BoxDecoration(
      border: Border.all(color: context.tones.border),
      borderRadius: BorderRadius.circular(10),
    );
    Widget gap(BuildContext _, int _) => const SizedBox(height: 8);
    Widget song(BuildContext context, int i) {
      final t = p.transfers[i];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text(t['title'], 'Unknown'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13),
          ),
          Text(
            text(t['artist'], ''),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: context.tones.dim),
          ),
        ],
      );
    }

    return AlertDialog(
      title: iphone ? null : title,
      contentPadding: iphone ? EdgeInsets.zero : null,
      content: iphone
          // One scroll for all of it, under the finger wherever it is: songs
          // scrolling by themselves in here would keep the finger, and the
          // cost and the last songs out of reach. Only the songs near the
          // screen are built: a whole library may be waiting.
          ? Container(
              width: _dialogWidth(context) + 48,
              // About as high as with the songs in a box of their own.
              constraints: BoxConstraints(
                maxHeight: 260 + MediaQuery.textScalerOf(context).scale(230),
              ),
              child: CustomScrollView(
                shrinkWrap: true,
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DefaultTextStyle(
                            style:
                                DialogTheme.of(context).titleTextStyle ??
                                Theme.of(context).textTheme.headlineSmall!,
                            child: title,
                          ),
                          const SizedBox(height: 16),
                          ...words,
                        ],
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                    sliver: DecoratedSliver(
                      decoration: frame,
                      sliver: SliverPadding(
                        padding: frame.padding.add(inset),
                        sliver: SliverList.separated(
                          itemCount: count,
                          separatorBuilder: gap,
                          itemBuilder: song,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            )
          : SizedBox(
              width: _dialogWidth(context),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ...words,
                  Container(
                    height: math.min(260, 44.0 * count + 16),
                    padding: inset,
                    decoration: frame,
                    child: ListView.separated(
                      itemCount: count,
                      separatorBuilder: gap,
                      itemBuilder: song,
                    ),
                  ),
                ],
              ),
            ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Later'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: context.success,
            foregroundColor: context.tones.bg,
          ),
          onPressed: p.download,
          child: Text('Download ($count)'),
        ),
      ],
    );
  }
}
