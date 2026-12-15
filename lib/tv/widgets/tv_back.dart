import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Route keyboard and gamepad Back through the same PopScope as Android Back.
class TvBack extends StatelessWidget {
  const TvBack({super.key, required this.child, this.enabled = true});
  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) => Focus(
    skipTraversal: true,
    onKeyEvent: (_, event) {
      if (event.logicalKey == LogicalKeyboardKey.escape ||
          event.logicalKey == LogicalKeyboardKey.goBack ||
          event.logicalKey == LogicalKeyboardKey.gameButtonB) {
        if (enabled && event is KeyDownEvent) {
          Navigator.maybePop(context).then((handled) {
            if (!handled) SystemNavigator.pop();
          });
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: child,
  );
}
