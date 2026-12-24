import 'package:flutter/material.dart';

/// A page that is gone back and forth to all the time (Messages, a chat): the
/// app's own page change, back gesture included, in half its time.
class SwiftPageRoute<T> extends MaterialPageRoute<T> {
  SwiftPageRoute({required super.builder, super.settings});

  @override
  Duration get transitionDuration => const Duration(milliseconds: 420);

  @override
  Duration get reverseTransitionDuration => transitionDuration;
}
