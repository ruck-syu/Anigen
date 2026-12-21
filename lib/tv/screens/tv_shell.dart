import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:anigen/providers/anilist_provider.dart';
import 'package:anigen/tv/screens/tv_home_screen.dart';
import 'package:anigen/tv/screens/tv_library_screen.dart';
import 'package:anigen/tv/screens/tv_search_screen.dart';
import 'package:anigen/tv/screens/tv_settings_screen.dart';
import 'package:anigen/tv/tv_theme.dart';
import 'package:anigen/tv/widgets/tv_nav_rail.dart';
import 'package:anigen/tv/widgets/tv_back.dart';
import 'package:anigen/tv/widgets/tv_row.dart';

class TvShell extends StatefulWidget {
  const TvShell({super.key, this.provider});
  final AniListProvider? provider;

  @override
  State<TvShell> createState() => _TvShellState();
}

class _TvShellState extends State<TvShell> {
  final _searchRows = GlobalKey<TvRowsState>();
  final _rail = GlobalKey<TvNavRailState>();
  final _scopes = {
    for (final s in TvSection.values) s: FocusScopeNode(debugLabel: s.label),
  };
  final _visited = {TvSection.home};
  // A rail animation must not rebuild every mounted poster.
  final _pages = <TvSection, Widget>{};
  TvSection _section = TvSection.home;
  bool _onRail = false;

  @override
  void dispose() {
    for (final scope in _scopes.values) {
      scope.dispose();
    }
    super.dispose();
  }

  void _enter(TvSection section) {
    final firstVisit = _visited.add(section);
    setState(() => _section = section);
    // New sections pick their own starting item. Returning to a scope
    // restores its last focused child, even after visiting another section.
    if (!firstVisit) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _section != section) return;
        // Restore the search row or result, never the nested text editor.
        if (section == TvSection.search) {
          _searchRows.currentState?.enter();
        } else {
          _scopes[section]!.requestFocus();
        }
      });
    }
  }

  Widget _content(TvSection section) => switch (section) {
    TvSection.home => TvHomeScreen(provider: widget.provider),
    TvSection.search => TvSearchScreen(
      provider: widget.provider,
      rowsKey: _searchRows,
    ),
    TvSection.library => TvLibraryScreen(
      onBrowse: () => _enter(TvSection.home),
    ),
    TvSection.settings => const TvSettingsScreen(),
  };

  @override
  Widget build(BuildContext context) => TvBack(
    child: PopScope(
      canPop: _onRail,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_onRail) _rail.currentState!.enter();
      },
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        body: Stack(
          fit: StackFit.expand,
          children: [
            Padding(
              padding: const EdgeInsets.only(
                left: TvStyle.horizontal + 66,
                bottom: TvStyle.vertical,
              ),
              child: IndexedStack(
                index: _section.index,
                sizing: StackFit.expand,
                children: [
                  for (final section in TvSection.values)
                    if (_visited.contains(section))
                      TickerMode(
                        enabled: section == _section,
                        child: FocusScope(
                          node: _scopes[section],
                          onKeyEvent: (_, event) {
                            if (event is! KeyUpEvent &&
                                event.logicalKey ==
                                    LogicalKeyboardKey.arrowLeft) {
                              _rail.currentState!.enter();
                              return KeyEventResult.handled;
                            }
                            return KeyEventResult.ignored;
                          },
                          child: _pages.putIfAbsent(
                            section,
                            () => _content(section),
                          ),
                        ),
                      )
                    else
                      const SizedBox.shrink(),
                ],
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TvNavRail(
                key: _rail,
                selected: _section,
                onEnter: _enter,
                onFocusChange: (focused) => setState(() => _onRail = focused),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
