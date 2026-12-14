import 'package:flutter/material.dart';

import 'frost.dart';
import 'tokens.dart';

/// The selection surface above the app's dock.
class SelectionBar extends StatelessWidget {
  const SelectionBar({
    super.key,
    required this.count,
    required this.onExit,
    required this.actions,
  });

  final int count;
  final VoidCallback onExit;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => GlassSurface(
    radius: Tokens.radiusPill,
    margin: EdgeInsets.symmetric(horizontal: Tokens.dockPad(context)),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    child: Row(
      children: [
        IconButton(
          icon: const Icon(Icons.close_rounded),
          color: Tokens.dim,
          tooltip: 'Cancel Selection',
          onPressed: onExit,
        ),
        Expanded(
          child: Text(
            '$count selected',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Tokens.text,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
        ),
        ...actions,
      ],
    ),
  );
}
