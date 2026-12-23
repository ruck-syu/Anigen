import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:anigen/tv/tv_theme.dart';

/// Stop listening to frequent progress saves on covered routes and inactive
/// rail sections. The inherited dependencies rebuild with fresh data on return.
Listenable whileTvVisible(BuildContext context, Listenable source) =>
    TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false
    ? source
    : _paused;

final _paused = Listenable.merge(const []);

/// A strip, or a grid when [columns] is set. Give the supplied node to the
/// item's TvFocusable. Keep [id] stable when other rows appear or disappear.
class TvRow {
  const TvRow({
    required this.id,
    required this.count,
    required this.itemBuilder,
    this.title,
    this.itemKey,
    this.itemWidth,
    this.itemHeight,
    this.itemAspectRatio,
    this.columns,
    this.initialIndex = 0,
    this.onFocused,
  }) : assert(
         itemWidth == null || (columns == null && itemAspectRatio != null),
       );

  final String id;
  final String? title;
  final int count;
  final int? columns;
  final int initialIndex;

  /// Stable identity across reorders. If it disappears, keep the nearest slot.
  final Object Function(int)? itemKey;

  /// Fixed-size strips and grids build only the viewport and its neighbours.
  /// Small rows of variable-sized controls can omit these dimensions.
  final double Function(BuildContext)? itemWidth;
  final double? itemHeight;
  final double? itemAspectRatio;
  bool get _lazyGrid =>
      columns != null && (itemHeight != null || itemAspectRatio != null);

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
  final _last = <String, ({int index, Object? key})>{};
  final _strips = <String, ScrollController>{};
  final _slivers = <String, GlobalKey>{};
  final _vertical = ScrollController();
  bool _restore = false;
  String? _active;
  FocusNode? _pending;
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
    if (!_scope!.hasFocus) _pending = null;
    if (_scope!.hasFocus &&
        (_restore || (widget.autofocus && _scope!.hasPrimaryFocus))) {
      enter();
    }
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

    for (final id in _nodes.keys.toList()) {
      final count = rows.where((r) => r.id == id).firstOrNull?.count ?? 0;
      final nodes = _nodes[id]!;
      while (nodes.length > count) {
        if (_pending == nodes.last) _pending = null;
        nodes.removeLast().dispose();
      }
      if (nodes.isEmpty) {
        _nodes.remove(id);
        _last.remove(id);
        _strips.remove(id)?.dispose();
        _slivers.remove(id);
        if (_active == id) _restore = true;
      }
    }
    for (final row in rows) {
      final id = row.id;
      if (row.itemWidth != null) _strips.putIfAbsent(id, ScrollController.new);
      if (row._lazyGrid || row.itemWidth != null) {
        _slivers.putIfAbsent(id, GlobalKey.new);
      }
      final nodes = _nodes.putIfAbsent(id, () => []);
      final last = _last[id];
      if (last != null) {
        var i = last.index.clamp(0, row.count - 1);
        final itemKey = row.itemKey;
        if (last.key != null && itemKey != null && itemKey(i) != last.key) {
          for (var j = 0; j < row.count; j++) {
            if (itemKey(j) == last.key) {
              i = j;
              break;
            }
          }
        }
        _last[id] = (index: i, key: itemKey?.call(i));
        if (_active == id && last != _last[id]) _restore = true;
      }
      while (nodes.length < row.count) {
        final i = nodes.length;
        final node = FocusNode(debugLabel: '$id [$i]');
        node.addListener(() {
          if (!node.hasFocus || _restore) return;
          if (_pending != null && _pending != node) return;
          _pending = null;
          _remember(_rows.firstWhere((r) => r.id == id), i);
        });
        nodes.add(node);
      }
    }
    if (_restore) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _restore && _scope!.hasFocus) enter();
      });
    }
  }

  void _remember(TvRow row, int i) {
    _active = row.id;
    _last[row.id] = (index: i, key: row.itemKey?.call(i));
    row.onFocused?.call(i);
  }

  /// Called by the rail on Right or Select, including after section changes.
  void enter() {
    final rows = _rows;
    if (rows.isEmpty) return;
    final row = rows.firstWhere(
      (r) => r.id == _active,
      orElse: () => rows.first,
    );
    _restore = false;
    _focus(row);
  }

  void _focus(TvRow row, [int? index]) {
    final i = (index ?? _last[row.id]?.index ?? row.initialIndex).clamp(
      0,
      row.count - 1,
    );
    final node = _nodes[row.id]![i];
    _pending = null;
    if (node.hasFocus) {
      _remember(row, i);
      return;
    }
    // Key repeats can arrive before layout. Navigate from the intended
    // slot immediately, but only notify onFocused after focus actually moves.
    _active = row.id;
    _last[row.id] = (index: i, key: row.itemKey?.call(i));
    if (node.parent == null) {
      final strip = _strips[row.id];
      final detachedStrip = strip != null && !strip.hasClients;
      if (detachedStrip) {
        // Reattach a distant shelf before resolving its horizontal slot.
        final sliver =
            _slivers[row.id]!.currentContext!.findRenderObject()!
                as RenderSliver;
        _jump(_vertical, sliver.constraints.precedingScrollExtent);
      } else if (strip != null) {
        final extent = row.itemWidth!(context) + TvStyle.gutter;
        _jump(strip, i * extent);
      } else if (row._lazyGrid) {
        final grid =
            _slivers[row.id]!.currentContext!.findRenderObject()!
                as RenderSliverGrid;
        final layout = grid.gridDelegate.getLayout(grid.constraints);
        _jump(
          _vertical,
          grid.constraints.precedingScrollExtent +
              layout.getGeometryForChildIndex(i).scrollOffset,
        );
      }
      // Never queue requestFocus on a detached node: Flutter would replay
      // it even if a newer key has already selected a different slot.
      _pending = node;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _pending != node) return;
        _pending = null;
        if (_restore || !_scope!.hasFocus) return;
        if (node.parent != null) {
          node.requestFocus();
        } else if (detachedStrip && strip.hasClients) {
          _focus(_rows.firstWhere((r) => r.id == row.id), i);
        }
      });
      return;
    }
    node.requestFocus();
  }

  void _jump(ScrollController controller, double offset) {
    final position = controller.position;
    controller.jumpTo(
      (offset - position.viewportDimension * .15).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  @override
  void dispose() {
    _scope?.removeListener(_recover);
    _vertical.dispose();
    for (final strip in _strips.values) {
      strip.dispose();
    }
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
    final i = (_last[row.id]?.index ?? row.initialIndex).clamp(
      0,
      row.count - 1,
    );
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
          final source = _nodes[row.id]![i];
          final width = next.columns ?? next.count;
          final start = step > 0 ? 0 : (next.count - 1) ~/ width * width;
          final nodes = _nodes[next.id]!;
          var nearest = start + (i % columns).clamp(0, width - 1);
          var distance = double.infinity;
          if (source.parent != null) {
            final x = source.rect.center.dx;
            for (var j = start; j < math.min(start + width, next.count); j++) {
              if (nodes[j].parent == null) continue;
              final delta = (nodes[j].rect.center.dx - x).abs();
              if (delta < distance) {
                distance = delta;
                nearest = j;
              }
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
    child: CustomScrollView(
      controller: _vertical,
      scrollCacheExtent: const ScrollCacheExtent.pixels(120),
      physics: const NeverScrollableScrollPhysics(),
      slivers: [
        for (final row in _rows) ...[
          if (row.title != null)
            SliverToBoxAdapter(
              key: ValueKey(('heading', row.id)),
              child: Padding(
                padding: const EdgeInsets.only(left: TvStyle.gutter),
                child: Text(
                  row.title!,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ),
          FocusTraversalGroup(key: ValueKey(row.id), child: _buildRow(row)),
        ],
      ],
    ),
  );

  Widget _buildRow(TvRow row) {
    final columns = row.columns;
    const gap = TvStyle.gutter;
    Widget item(BuildContext context, int i) =>
        row.itemBuilder(context, i, _nodes[row.id]![i]);
    if (row._lazyGrid) {
      return SliverPadding(
        padding: const EdgeInsets.all(gap),
        sliver: SliverGrid.builder(
          key: _slivers[row.id],
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns!,
            crossAxisSpacing: gap,
            mainAxisSpacing: gap,
            mainAxisExtent: row.itemHeight,
            childAspectRatio: row.itemAspectRatio ?? 1,
          ),
          itemCount: row.count,
          itemBuilder: item,
        ),
      );
    }
    final width = row.itemWidth?.call(context);
    if (width != null) {
      final height = width / row.itemAspectRatio! + gap * 2;
      final strip = ListView.builder(
        key: PageStorageKey(row.id),
        controller: _strips[row.id],
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.only(left: gap, top: gap, bottom: gap),
        scrollCacheExtent: ScrollCacheExtent.pixels(width * .5),
        itemExtent: width + gap,
        itemCount: row.count,
        itemBuilder: (context, i) => Padding(
          padding: const EdgeInsets.only(right: gap),
          child: item(context, i),
        ),
      );
      // SliverToBoxAdapter lays out even distant rows. Keep their extent but
      // release the horizontal viewport and its live ImageStream listeners.
      return SliverLayoutBuilder(
        key: _slivers[row.id],
        builder: (context, constraints) {
          final cached =
              constraints.remainingCacheExtent > 0 &&
              constraints.scrollOffset + constraints.cacheOrigin < height;
          return SliverToBoxAdapter(
            child: SizedBox(height: height, child: cached ? strip : null),
          );
        },
      );
    }
    return SliverToBoxAdapter(
      child: columns == null
          ? SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              padding: const EdgeInsets.all(gap),
              child: Row(
                spacing: gap,
                children: [
                  for (var i = 0; i < row.count; i++) item(context, i),
                ],
              ),
            )
          : Padding(
              padding: const EdgeInsets.all(gap),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: gap,
                children: [
                  for (var i = 0; i < row.count; i += columns)
                    Row(
                      spacing: gap,
                      children: [
                        for (var j = 0; j < columns; j++)
                          Expanded(
                            child: i + j < row.count
                                ? item(context, i + j)
                                : const SizedBox(),
                          ),
                      ],
                    ),
                ],
              ),
            ),
    );
  }
}
