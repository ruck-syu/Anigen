import 'dart:math' as math;
import 'package:flutter/material.dart';

import 'package:anigen/services/library_store.dart';
import 'package:anigen/widgets/wordmark.dart';

class AppIntro extends StatefulWidget {
  final Widget child;

  const AppIntro({super.key, required this.child});

  @override
  State<AppIntro> createState() => _AppIntroState();
}

class _AppIntroState extends State<AppIntro>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  bool _done = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_done) return;
    // Skipped when turned off in settings or the system asks for less motion
    if (!LibraryStore.instance.showIntro ||
        MediaQuery.disableAnimationsOf(context)) {
      _controller?.stop();
      _done = true;
      return;
    }
    if (_controller != null) return;
    final controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1950),
    );
    _controller = controller;
    controller.forward().whenComplete(() {
      if (mounted) setState(() => _done = true);
    });
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final logoSize = (MediaQuery.sizeOf(context).shortestSide * 0.26).clamp(
      80.0,
      156.0,
    );
    final red = Theme.of(context).colorScheme.primary;
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(excluding: !_done, child: widget.child),
        if (!_done)
          AnimatedBuilder(
            animation: _controller!,
            builder: (context, _) {
              final value = _controller!.value;
              final turn = const Interval(
                0.06,
                0.48,
                curve: Curves.easeInOutBack,
              ).transform(value);
              final shine = const Interval(
                0.38,
                0.75,
                curve: Curves.easeInOut,
              ).transform(value);
              final exit = const Interval(
                0.78,
                1,
                curve: Curves.easeInCubic,
              ).transform(value);
              final glow = 0.12 + 0.23 * math.sin(shine * math.pi);
              return ColoredBox(
                color: Colors.black.withValues(alpha: 1 - exit),
                child: Center(
                  child: Container(
                    width: logoSize * 2.8,
                    height: logoSize * 2.8,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        colors: [
                          red.withValues(alpha: glow * (1 - exit)),
                          red.withValues(alpha: 0),
                        ],
                      ),
                    ),
                    child: Opacity(
                      opacity: 1 - exit,
                      child: Transform.rotate(
                        angle: (turn - 1) * math.pi / 2,
                        child: Transform.scale(
                          scale: 0.8 + 0.2 * turn + 2.4 * exit,
                          child: AnigenLogo(size: logoSize, shine: shine),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}
