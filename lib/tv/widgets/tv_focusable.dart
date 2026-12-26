import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:anigen/tv/tv_theme.dart';

/// A single stop on the remote. The builder can reveal extra detail on focus.
class TvFocusable extends StatefulWidget {
  const TvFocusable({
    super.key,
    this.focusNode,
    this.autofocus = false,
    required this.onSelect,
    this.onFocusChange,
    this.child,
    this.builder,
    this.radius = TvStyle.radius,
    this.scale = 1,
  }) : assert((child == null) != (builder == null));

  final FocusNode? focusNode;
  final bool autofocus;
  final VoidCallback onSelect;
  final ValueChanged<bool>? onFocusChange;
  final Widget? child;
  final Widget Function(BuildContext, bool)? builder;
  final BorderRadius radius;
  final double scale;

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class _TvFocusableState extends State<TvFocusable> {
  bool _focused = false;

  void _changed(bool focused) {
    if (_focused == focused) return;
    setState(() => _focused = focused);
    // Focus notifications arrive between layouts. Snap before painting the
    // ring so a key repeat cannot leave focus outside the next viewport.
    if (focused) _reveal();
    widget.onFocusChange?.call(focused);
  }

  // Like ensureVisible, but leave room for the ring and a peek at neighbours.
  // Only move a viewport once a card reaches its edge.
  void _reveal() {
    var targetContext = context;
    while (true) {
      final scrollable = Scrollable.maybeOf(targetContext);
      if (scrollable == null) break;
      final nested = targetContext != context;
      final box = targetContext.findRenderObject()!;
      targetContext = scrollable.context;
      final position = scrollable.position;
      final viewport = RenderAbstractViewport.of(box);
      final start = viewport.getOffsetToReveal(box, 0).offset;
      final end = viewport.getOffsetToReveal(box, 1).offset;
      final room = (start - end).clamp(0.0, double.infinity);
      final margin = (position.viewportDimension * .12).clamp(
        0.0,
        (room / 2).clamp(0.0, 80.0),
      );
      // Leave the heading above a horizontal strip when scrolling back up.
      final leading = position.axis == Axis.vertical && nested
          ? (room - margin).clamp(margin, 80.0)
          : margin;
      final offset = position.pixels;
      final target = start < offset + leading
          ? start - leading
          : end > offset - margin
          ? end + margin
          : offset;
      final next = target.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      // A new remote repeat must never chase an in-flight scroll.
      if ((next - offset).abs() > .5) position.jumpTo(next);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep the content mounted. Only the focused item paints the two strokes.
    // No ticker or per-control repaint layer on double-buffered TVs.
    final content = Stack(
      clipBehavior: Clip.none,
      fit: StackFit.passthrough,
      children: [
        widget.child ?? widget.builder!(context, _focused),
        if (_focused)
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: widget.radius,
                  border: Border.all(
                    color: TvStyle.glow,
                    width: 5,
                    strokeAlign: BorderSide.strokeAlignOutside,
                  ),
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: widget.radius,
                    border: Border.all(
                      color: TvStyle.ring,
                      width: 3,
                      strokeAlign: BorderSide.strokeAlignOutside,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    return Actions(
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onSelect();
            return null;
          },
        ),
      },
      child: Focus(
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        onFocusChange: _changed,
        child: Semantics(
          button: true,
          focused: _focused,
          onTap: widget.onSelect,
          child: widget.scale == 1
              ? content
              : Transform.scale(
                  scale: _focused ? widget.scale : 1,
                  child: content,
                ),
        ),
      ),
    );
  }
}
