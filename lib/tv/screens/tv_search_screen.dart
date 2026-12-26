import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anigen/providers/anilist_provider.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/tv/tv_theme.dart';
import 'package:anigen/tv/widgets/tv_button.dart';
import 'package:anigen/tv/widgets/tv_catalogue.dart';
import 'package:anigen/tv/widgets/tv_focusable.dart';
import 'package:anigen/tv/widgets/tv_row.dart';
import 'package:anigen/widgets/title_cards.dart' show titleFromAnilist;

class TvSearchScreen extends StatefulWidget {
  const TvSearchScreen({super.key, this.provider, this.rowsKey});
  final GlobalKey<TvRowsState>? rowsKey;
  final AniListProvider? provider;

  @override
  State<TvSearchScreen> createState() => _TvSearchScreenState();
}

class _TvSearchScreenState extends State<TvSearchScreen> {
  static const _recentKey = 'recent_titles';
  late final _provider = widget.provider ?? AniListProvider();
  final _controller = TextEditingController();
  final _editor = FocusNode(skipTraversal: true);
  final _recent = <LibraryTitle>[];
  List<LibraryTitle> _results = [];
  int _request = 0;
  Timer? _debounce;
  bool _failed = false;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _loadRecent();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _editor.dispose();
    super.dispose();
  }

  Future<void> _loadRecent() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final recent = (prefs.getStringList(_recentKey) ?? const <String>[])
          .take(10)
          .map((item) => LibraryTitle.fromJson(jsonDecode(item)))
          .toList();
      if (mounted && _recent.isEmpty) setState(() => _recent.addAll(recent));
    } catch (_) {
      // Search is still available without preferences.
    }
  }

  Future<void> _remember(LibraryTitle title) async {
    setState(() {
      _recent.removeWhere((item) => item.anilistId == title.anilistId);
      _recent.insert(0, title);
      if (_recent.length > 10) _recent.removeLast();
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_recentKey, [
        for (final t in _recent) jsonEncode(t.toJson()),
      ]);
    } catch (_) {
      // The in-memory list still works.
    }
  }

  void _changed(String value, {bool submit = false, bool refresh = false}) {
    _debounce?.cancel();
    final id = ++_request;
    final query = value.trim();
    setState(() {
      _failed = false;
      _results = [];
      _loading = query.isNotEmpty && (submit || query.length >= 2);
    });
    if (!_loading) return;
    _debounce = Timer(Duration(milliseconds: submit ? 0 : 400), () async {
      try {
        final items = await _provider.search(query, refresh: refresh);
        if (!mounted || id != _request) return;
        setState(() {
          _results = items.map(titleFromAnilist).toList();
          _loading = false;
        });
      } catch (_) {
        if (mounted && id == _request) {
          setState(() {
            _loading = false;
            _failed = true;
          });
        }
      }
    });
  }

  Widget _field(BuildContext context, int _, FocusNode node) => TvFocusable(
    focusNode: node,
    onSelect: () {
      if (_editor.hasFocus) {
        SystemChannels.textInput.invokeMethod<void>('TextInput.show');
      } else {
        _editor.requestFocus();
      }
    },
    child: Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        final key = event.logicalKey;
        final right = key == LogicalKeyboardKey.arrowRight;
        if (event is KeyUpEvent ||
            (!right && key != LogicalKeyboardKey.arrowLeft)) {
          return KeyEventResult.ignored;
        }
        final selection = _controller.selection;
        if (selection.isCollapsed &&
            selection.extentOffset == (right ? _controller.text.length : 0)) {
          if (!right) return KeyEventResult.ignored; // Let the rail take focus.
          node.requestFocus();
        } else {
          // Use Flutter's character boundaries, including multi-code-unit emoji.
          Actions.invoke(
            _editor.context!,
            ExtendSelectionByCharacterIntent(
              forward: right,
              collapseSelection: !HardwareKeyboard.instance.isShiftPressed,
            ),
          );
        }
        return KeyEventResult.handled;
      },
      child: TextField(
        controller: _controller,
        focusNode: _editor,
        textInputAction: TextInputAction.search,
        style: TvStyle.label,
        maxLines: 1,
        decoration: const InputDecoration(
          hintText: 'Search anime',
          prefixIcon: Icon(Icons.search_rounded, size: 26),
          contentPadding: EdgeInsets.symmetric(vertical: 18),
        ),
        onChanged: _changed,
        onEditingComplete: node.requestFocus,
        onSubmitted: (value) => _changed(value, submit: true),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final query = _controller.text.trim();
    final message = query.isEmpty
        ? 'Press Select to open the keyboard'
        : query.length == 1
        ? 'Press Search to submit'
        : 'No matches. Try a different title.';
    return TvSectionPage(
      title: 'Search',
      child: Stack(
        children: [
          TvRows(
            key: widget.rowsKey,
            rows: [
              TvRow(id: 'search', count: 1, columns: 1, itemBuilder: _field),
              if (query.isEmpty && _recent.isNotEmpty)
                TvRow(
                  id: 'recent',
                  title: 'Recent searches',
                  count: _recent.length,
                  itemKey: (i) => _recent[i].anilistId ?? _recent[i].key,
                  itemBuilder: (context, i, node) => TvChip(
                    label: _recent[i].title,
                    focusNode: node,
                    onSelect: () => openTvTitle(context, _recent[i]),
                  ),
                )
              else if (_failed)
                retryRow(
                  'Couldn’t search AniList',
                  () => _changed(query, submit: true, refresh: true),
                )
              else if (_results.isNotEmpty)
                posterRow(
                  id: 'results',
                  titles: _results,
                  columns: posterColumns(context),
                  onSelect: _remember,
                ),
            ],
          ),
          if (_loading ||
              (!_failed &&
                  _results.isEmpty &&
                  (query.isNotEmpty || _recent.isEmpty)))
            Positioned(
              top: 112,
              left: TvStyle.gutter,
              right: TvStyle.gutter,
              child: _loading
                  ? const TvSkeleton()
                  : Text(message, style: TvStyle.detail),
            ),
        ],
      ),
    );
  }
}
