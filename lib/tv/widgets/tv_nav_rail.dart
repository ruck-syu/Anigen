import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/tv/tv_theme.dart';
import 'package:anigen/tv/widgets/tv_focusable.dart';
import 'package:anigen/widgets/wordmark.dart';

enum TvSection {
  home('Home', Icons.home_rounded),
  search('Search', Icons.search_rounded),
  library('My List', Icons.bookmark_rounded),
  settings('Settings', Icons.settings_rounded);

  const TvSection(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// Expands over the content, keeping shelves still as focus changes sides.
class TvNavRail extends StatefulWidget {
  const TvNavRail({
    super.key,
    required this.selected,
    required this.onEnter,
    required this.onFocusChange,
  });

  final TvSection selected;
  final ValueChanged<TvSection> onEnter;
  final ValueChanged<bool> onFocusChange;

  @override
  State<TvNavRail> createState() => TvNavRailState();
}

class TvNavRailState extends State<TvNavRail> {
  final _nodes = [
    for (final section in TvSection.values)
      FocusNode(debugLabel: section.label),
  ];
  bool _expanded = false;

  void enter() => _nodes[widget.selected.index].requestFocus();

  @override
  void dispose() {
    for (final node in _nodes) {
      node.dispose();
    }
    super.dispose();
  }

  KeyEventResult _move(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final i = _nodes.indexWhere((n) => n.hasFocus);
    if (i < 0) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight) {
      widget.onEnter(TvSection.values[i]);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      if (i > 0) _nodes[i - 1].requestFocus();
    } else if (key == LogicalKeyboardKey.arrowDown) {
      if (i + 1 < _nodes.length) _nodes[i + 1].requestFocus();
    } else if (key != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => FocusTraversalGroup(
    child: Focus(
      skipTraversal: true,
      onKeyEvent: _move,
      onFocusChange: (value) {
        setState(() => _expanded = value);
        widget.onFocusChange(value);
      },
      child: SizedBox(
        width: _expanded ? TvStyle.railExpandedWidth : TvStyle.railWidth,
        child: ColoredBox(
          color: _expanded ? mantle : crust,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              TvStyle.railInset,
              TvStyle.vertical,
              TvStyle.railEnd,
              TvStyle.vertical,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(
                  width: TvStyle.railTile,
                  child: Center(child: AnigenLogo(size: 26)),
                ),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    spacing: TvStyle.gap,
                    children: [
                      for (final section in TvSection.values)
                        TvFocusable(
                          focusNode: _nodes[section.index],
                          onSelect: () => widget.onEnter(section),
                          builder: (context, focused) => Container(
                            height: TvStyle.railTile,
                            decoration: BoxDecoration(
                              color: focused
                                  ? panel
                                  : widget.selected == section
                                  ? const Color(0xff41141d)
                                  : Colors.transparent,
                              borderRadius: TvStyle.radius,
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: TvStyle.railTile,
                                  child: Center(
                                    child: Icon(
                                      section.icon,
                                      semanticLabel: _expanded
                                          ? null
                                          : section.label,
                                      size: 24,
                                      color: focused
                                          ? Colors.white
                                          : widget.selected == section
                                          ? accent
                                          : muted,
                                    ),
                                  ),
                                ),
                                if (_expanded)
                                  Expanded(
                                    child: Text(
                                      section.label,
                                      maxLines: 1,
                                      softWrap: false,
                                      overflow: TextOverflow.clip,
                                      style: TvStyle.label,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 26),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
