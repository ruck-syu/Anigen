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
    this.scale = 1.06,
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
    widget.onFocusChange?.call(focused);
    if (focused) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _focused) _reveal();
      });
    }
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
      if (next != offset) {
        position.animateTo(
          next,
          duration: TvStyle.duration,
          curve: TvStyle.curve,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Actions(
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
        child: AnimatedScale(
          scale: _focused ? widget.scale : 1,
          duration: TvStyle.duration,
          curve: TvStyle.curve,
          child: AnimatedContainer(
            duration: TvStyle.duration,
            curve: TvStyle.curve,
            decoration: BoxDecoration(
              borderRadius: widget.radius,
              boxShadow: _focused
                  ? const [
                      BoxShadow(
                        color: TvStyle.glow,
                        blurRadius: 16,
                        spreadRadius: 2,
                      ),
                    ]
                  : null,
            ),
            foregroundDecoration: BoxDecoration(
              borderRadius: widget.radius,
              border: Border.all(
                color: _focused ? TvStyle.ring : Colors.transparent,
                width: 2.5,
                strokeAlign: BorderSide.strokeAlignOutside,
              ),
            ),
            child: widget.child ?? widget.builder!(context, _focused),
          ),
        ),
      ),
    ),
  );
}
