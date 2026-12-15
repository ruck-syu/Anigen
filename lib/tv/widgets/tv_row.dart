import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:anigen/tv/tv_theme.dart';

/// A strip, or a grid when [columns] is set. Give the supplied node to the
/// item's TvFocusable. Keep [id] stable when other rows appear or disappear.
class TvRow {
  const TvRow({
    required this.id,
    required this.count,
    required this.itemBuilder,
    this.title,
    this.columns,
    this.initialIndex = 0,
    this.onFocused,
  });

  final String id;
  final String? title;
  final int count;
  final int? columns;
  final int initialIndex;
  final Widget Function(BuildContext, int, FocusNode) itemBuilder;
  final ValueChanged<int>? onFocused;
}

/// Groups the rows into one vertical path. Each horizontal strip scrolls
/// independently. Grids remember the cell reached from the rows above/below.
class TvRows extends StatefulWidget {
  const TvRows({super.key, required this.rows, this.autofocus = true});

  final List<TvRow> rows;
  final bool autofocus;

  @override
  State<TvRows> createState() => TvRowsState();
}

class TvRowsState extends State<TvRows> {
  final _nodes = <String, List<FocusNode>>{};
  final _last = <String, int>{};
  String? _active;
  FocusScopeNode? _scope;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = FocusScope.of(context, createDependency: false);
    if (_scope == scope) return;
    _scope?.removeListener(_recover);
    _scope = scope..addListener(_recover);
  }

  // When an offstage item disappears (for example after removing the last
  // favourite), Flutter restores the bare scope on return. Never steal focus
  // from a dialog, another route or the rail while waiting for that return.
  void _recover() {
    if (widget.autofocus && _scope!.hasPrimaryFocus) enter();
  }

  List<TvRow> get _rows => widget.rows.where((row) => row.count > 0).toList();

  @override
  void initState() {
    super.initState();
    _sync();
    if (widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) enter();
      });
    }
  }

  @override
  void didUpdateWidget(TvRows oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    final rows = _rows;
    var restore = false;
    for (final id in _nodes.keys.toList()) {
      final count = rows.where((r) => r.id == id).firstOrNull?.count ?? 0;
      final nodes = _nodes[id]!;
      while (nodes.length > count) {
        final node = nodes.removeLast();
        if (node.hasFocus) restore = true;
        node.dispose();
      }
      if (nodes.isEmpty) {
        _nodes.remove(id);
        _last.remove(id);
      }
    }
    for (final row in rows) {
      final nodes = _nodes.putIfAbsent(row.id, () => []);
      while (nodes.length < row.count) {
        final i = nodes.length;
        final id = row.id;
        final node = FocusNode(debugLabel: '$id [$i]');
        node.addListener(() {
          if (!node.hasFocus) return;
          _active = id;
          _last[id] = i;
          _rows.firstWhere((r) => r.id == id).onFocused?.call(i);
        });
        nodes.add(node);
      }
    }
    if (restore) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) enter();
      });
    }
  }

  /// Called by the rail on Right or Select, including after section changes.
  void enter() {
    final rows = _rows;
    if (rows.isEmpty) return;
    final row = rows.firstWhere(
      (r) => r.id == _active,
      orElse: () => rows.first,
    );
    _focus(row);
  }

  void _focus(TvRow row, [int? index]) {
    final i = index ?? _last[row.id] ?? row.initialIndex;
    _nodes[row.id]![i.clamp(0, row.count - 1)].requestFocus();
  }

  @override
  void dispose() {
    _scope?.removeListener(_recover);
    for (final node in _nodes.values.expand((nodes) => nodes)) {
      node.dispose();
    }
    super.dispose();
  }

  KeyEventResult _move(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final rows = _rows;
    final r = rows.indexWhere((row) => row.id == _active);
    if (r < 0) return KeyEventResult.ignored;
    final row = rows[r];
    final i = _last[row.id]!;
    final columns = row.columns ?? row.count;
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (i % columns == 0) return KeyEventResult.ignored;
      _focus(row, i - 1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (i % columns + 1 < columns && i + 1 < row.count) _focus(row, i + 1);
    } else if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      final step = key == LogicalKeyboardKey.arrowUp ? -1 : 1;
      final nextLine = (i ~/ columns + step) * columns;
      if (nextLine >= 0 && nextLine < row.count) {
        _focus(row, nextLine + i % columns);
      } else if (r + step >= 0 && r + step < rows.length) {
        final next = rows[r + step];
        if (_last.containsKey(next.id) ||
            next.initialIndex != 0 ||
            columns == 1) {
          _focus(next);
        } else {
          // Different card widths and scrolled strips make column numbers
          // unreliable. Compare the actual on-screen centres instead.
          final x = _nodes[row.id]![i].rect.center.dx;
          final width = next.columns ?? next.count;
          final start = step > 0 ? 0 : (next.count - 1) ~/ width * width;
          final nodes = _nodes[next.id]!;
          var nearest = start;
          for (
            var j = start + 1;
            j < math.min(start + width, next.count);
            j++
          ) {
            if ((nodes[j].rect.center.dx - x).abs() <
                (nodes[nearest].rect.center.dx - x).abs()) {
              nearest = j;
            }
          }
          _focus(next, nearest);
        }
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    skipTraversal: true,
    onKeyEvent: _move,
    child: SingleChildScrollView(
      primary: false,
      physics: const NeverScrollableScrollPhysics(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final row in _rows)
            FocusTraversalGroup(key: ValueKey(row.id), child: _buildRow(row)),
        ],
      ),
    ),
  );

  Widget _buildRow(TvRow row) {
    final columns = row.columns;
    Widget item(int i) => row.itemBuilder(context, i, _nodes[row.id]![i]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (row.title != null)
          Padding(
            padding: const EdgeInsets.only(left: TvStyle.gutter),
            child: Text(
              row.title!,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
        if (columns == null)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.all(TvStyle.gutter),
            child: Row(
              spacing: TvStyle.gutter,
              children: [for (var i = 0; i < row.count; i++) item(i)],
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.all(TvStyle.gutter),
            child: Column(
              spacing: TvStyle.gutter,
              children: [
                for (var i = 0; i < row.count; i += columns)
                  Row(
                    spacing: TvStyle.gutter,
                    children: [
                      for (var j = 0; j < columns; j++)
                        Expanded(
                          child: i + j < row.count
                              ? item(i + j)
                              : const SizedBox(),
                        ),
                    ],
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
