import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Route keyboard and gamepad Back through the same PopScope as Android Back.
class TvBack extends StatefulWidget {
  const TvBack({super.key, required this.child, this.enabled = true});
  final bool enabled;
  final Widget child;

  @override
  State<TvBack> createState() => _TvBackState();
}

class _TvBackState extends State<TvBack> {
  final _pressed = <PhysicalKeyboardKey>{};

  @override
  Widget build(BuildContext context) => Focus(
    skipTraversal: true,
    onKeyEvent: (_, event) {
      if (event.logicalKey == LogicalKeyboardKey.escape ||
          event.logicalKey == LogicalKeyboardKey.goBack ||
          event.logicalKey == LogicalKeyboardKey.gameButtonB) {
        // Keep the route alive to consume key-up before Android can redispatch it.
        if (event is KeyDownEvent && !event.synthesized && widget.enabled) {
          _pressed.add(event.physicalKey);
        } else if (event is KeyUpEvent &&
            _pressed.remove(event.physicalKey) &&
            !event.synthesized &&
            widget.enabled) {
          Navigator.maybePop(context).then((handled) {
            if (!handled) SystemNavigator.pop();
          });
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: widget.child,
  );
}
