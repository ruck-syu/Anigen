import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

class PlayerSwipe extends StatefulWidget {
  final Widget child;
  final VoidCallback? onStart;
  final ValueChanged<double>? onUpdate;
  final void Function(bool? expand, double velocity) onSettle;

  const PlayerSwipe({
    super.key,
    required this.child,
    this.onStart,
    this.onUpdate,
    required this.onSettle,
  });

  @override
  State<PlayerSwipe> createState() => _PlayerSwipeState();
}

class _PlayerSwipeState extends State<PlayerSwipe> {
  double? _distance;

  void _cancel() {
    if (_distance == null) return;
    _distance = null;
    widget.onSettle(null, 0);
  }

  void _finish(double velocity) {
    final distance = _distance;
    if (distance == null) return;
    _distance = null;
    final travel = velocity.abs() >= 420
        ? velocity
        : distance.abs() >= 72
        ? distance
        : 0;
    widget.onSettle(travel == 0 ? null : travel < 0, velocity);
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      widget.child,
      Positioned.fill(
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerCancel: (_) => _cancel(),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            excludeFromSemantics: true,
            dragStartBehavior: DragStartBehavior.down,
            onVerticalDragStart: (_) {
              _distance = 0;
              widget.onStart?.call();
            },
            onVerticalDragUpdate: (details) {
              final delta = details.primaryDelta!;
              if (_distance == null) return;
              _distance = _distance! + delta;
              widget.onUpdate?.call(delta);
            },
            onVerticalDragEnd: (details) =>
                _finish(details.primaryVelocity ?? 0),
            onVerticalDragCancel: _cancel,
          ),
        ),
      ),
    ],
  );
}
