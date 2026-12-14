import 'dart:async';
import 'package:anigen/theme.dart';
import 'package:anigen/screens/genre_anime_screen.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anigen/models/anilist_media.dart';
import 'package:anigen/providers/anilist_provider.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/widgets/title_cards.dart';

class SearchScreen extends StatefulWidget {
  final ValueListenable<AniListHomeFeed?> feed;
  const SearchScreen({super.key, required this.feed});

  @override
  State<SearchScreen> createState() => SearchScreenState();
}

/// Searches AniList, so opened titles come with their details. The details
/// page then finds the matching stream, like titles opened from home.
class SearchScreenState extends State<SearchScreen> {
  static const _recentKey = 'recent_titles';
  static const _maxRecent = 10;
  // Hianime-only results from before search used AniList.
  static const _oldRecentKey = 'recent_anime';

  final _provider = AniListProvider();
  final TextEditingController _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();
  List<AniListMedia> _results = [];
  List<LibraryTitle> _recentAnime = [];
  SearchFilter _filter = const SearchFilter();
  final _genres = ValueNotifier(const AsyncSnapshot<List<String>>.nothing());
  bool _isLoading = false;
  bool _hasSearched = false;
  String? _error;
  Timer? _debounce;
  int _searchId = 0;

  @override
  void initState() {
    super.initState();
    _loadRecentAnime();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _genres.dispose();
    super.dispose();
  }

  void setSearchQuery(String query) {
    _searchController.text = query;
    if (query.isEmpty && _filter.isEmpty) {
      _returnToIdle();
    } else {
      _search(query: query);
    }
  }

  void focusSearch() {
    _searchFocusNode.requestFocus();
    final length = _searchController.text.length;
    if (length > 0) {
      _searchController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: length,
      );
    }
  }

  void _clearSearch() {
    _searchController.clear();
    _onSearchChanged('');
  }

  void _onSearchChanged(String query) {
    _debounce?.cancel();
    if (query.isEmpty && !_filter.isEmpty) {
      _debounce = Timer(const Duration(milliseconds: 400), _search);
      return;
    }
    if (query.isEmpty) {
      _returnToIdle();
      return;
    }
    if (query.length >= 2) {
      _debounce = Timer(const Duration(milliseconds: 400), () {
        _search(query: query);
      });
    }
  }

  void _returnToIdle() {
    _debounce?.cancel();
    _searchId++;
    setState(() {
      _hasSearched = false;
      _isLoading = false;
      _results = [];
      _error = null;
    });
  }

  Future<void> _loadRecentAnime() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      prefs.remove(_oldRecentKey);
      final recent = [
        for (final item in prefs.getStringList(_recentKey) ?? const <String>[])
          LibraryTitle.fromJson(jsonDecode(item)),
      ].take(_maxRecent).toList();
      if (mounted) setState(() => _recentAnime = recent);
    } catch (e) {
      if (mounted) setState(() => _recentAnime = []);
    }
  }

  void _saveRecentAnime(LibraryTitle title) {
    setState(() {
      _recentAnime.removeWhere((t) => t.anilistId == title.anilistId);
      _recentAnime.insert(0, title);
      if (_recentAnime.length > _maxRecent) _recentAnime.removeLast();
    });
    unawaited(_persistRecentAnime());
  }

  void _removeRecentAnime(LibraryTitle title) {
    setState(() => _recentAnime.remove(title));
    unawaited(_persistRecentAnime());
  }

  void _clearRecentAnime() {
    setState(_recentAnime.clear);
    unawaited(_persistRecentAnime());
  }

  Future<void> _persistRecentAnime() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_recentAnime.isEmpty) {
        await prefs.remove(_recentKey);
      } else {
        await prefs.setStringList(
          _recentKey,
          _recentAnime.map((t) => jsonEncode(t.toJson())).toList(),
        );
      }
    } catch (e) {
      // Silently fail
    }
  }

  Future<void> _search({String? query, bool refresh = false}) async {
    _debounce?.cancel();
    final searchQuery = query ?? _searchController.text;
    if (searchQuery.isEmpty && _filter.isEmpty) return;
    final id = ++_searchId;

    setState(() {
      _isLoading = true;
      _hasSearched = true;
      _error = null;
    });

    try {
      final results = await _provider.search(
        searchQuery,
        filter: _filter,
        refresh: refresh,
      );
      if (!mounted || id != _searchId) return;
      setState(() {
        _results = results;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted || id != _searchId) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _isLoading = false;
      });
    }
  }

  Future<void> _loadGenres() async {
    if (!mounted || _genres.value.connectionState == ConnectionState.waiting) {
      return;
    }
    _genres.value = const AsyncSnapshot.waiting();
    try {
      final genres = await _provider.getGenres();
      if (mounted) {
        _genres.value = AsyncSnapshot.withData(ConnectionState.done, genres);
      }
    } catch (e) {
      if (mounted) {
        _genres.value = AsyncSnapshot.withError(ConnectionState.done, e);
      }
    }
  }

  Future<void> _openFilters() async {
    FocusScope.of(context).unfocus();
    if (!_genres.value.hasData) _loadGenres();
    final filter = await showModalBottomSheet<SearchFilter>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useRootNavigator: true,
      builder: (context) => _FilterSheet(
        initial: _filter,
        genres: _genres,
        onRetryGenres: _loadGenres,
      ),
    );
    if (filter == null || !mounted) return;
    setState(() => _filter = filter);
    if (_searchController.text.isEmpty && filter.isEmpty) {
      _returnToIdle();
    } else {
      _search();
    }
  }

  void _open(LibraryTitle title) {
    FocusScope.of(context).unfocus();
    _saveRecentAnime(title);
    openTitle(context, title);
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final padding = pageGutter(width);

    return GestureDetector(
      onTap: () => FocusScope.of(context).unfocus(),
      child: Scaffold(
        appBar:
            MediaQuery.sizeOf(context).height > 480 &&
                MediaQuery.viewInsetsOf(context).bottom == 0
            ? AppBar(
                titleSpacing: padding,
                title: Text(
                  'Search',
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
              )
            : null,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(padding, 12, padding, 8),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1440),
                    child: Row(
                      children: [
                        Expanded(
                          child: ValueListenableBuilder<TextEditingValue>(
                            valueListenable: _searchController,
                            builder: (context, value, _) => TextField(
                              controller: _searchController,
                              focusNode: _searchFocusNode,
                              textInputAction: TextInputAction.search,
                              onChanged: _onSearchChanged,
                              onSubmitted: (query) => _search(query: query),
                              decoration: InputDecoration(
                                hintText: 'Search anime or movies',
                                prefixIcon: const Icon(Icons.search),
                                suffixIcon: value.text.isNotEmpty
                                    ? IconButton(
                                        icon: const Icon(Icons.close),
                                        onPressed: _clearSearch,
                                      )
                                    : null,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filledTonal(
                          tooltip: 'Filters',
                          style: IconButton.styleFrom(
                            fixedSize: const Size.square(52),
                            shape: const RoundedRectangleBorder(
                              borderRadius: cardRadius,
                            ),
                          ),
                          onPressed: _openFilters,
                          icon: Badge(
                            isLabelVisible: !_filter.isEmpty,
                            label: Text('${_filter.count}'),
                            child: const Icon(Icons.tune),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (_isLoading) const LinearProgressIndicator(minHeight: 2),
              Expanded(
                child: _hasSearched
                    ? _buildResults(padding, width)
                    : _buildIdle(padding, width),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildIdle(double padding, double width) {
    return ValueListenableBuilder<AniListHomeFeed?>(
      valueListenable: widget.feed,
      builder: (context, feed, _) {
        final popular = feed?.popular ?? const <AniListMedia>[];
        final art = <String, String>{};
        if (feed != null) {
          for (final media in [
            ...popular,
            ...feed.season,
            ...feed.movies,
            ...feed.top,
          ]) {
            final image = media.banner ?? media.image;
            if (image == null || art.containsValue(image)) continue;
            final genre = media.genres
                .where(
                  (genre) =>
                      !art.containsKey(genre) && feed.genres.contains(genre),
                )
                .firstOrNull;
            if (genre != null) art[genre] = image;
            if (art.length >= 6) break;
          }
        }
        if (_recentAnime.isEmpty && popular.isEmpty && art.isEmpty) {
          return const _Message(
            icon: Icons.search,
            text: 'Find something to watch',
          );
        }
        final columns = width >= wideWidth ? 5 : 2;
        final genres = art.keys.take(columns == 5 ? 5 : 4).toList();
        return CustomScrollView(
          slivers: [
            if (_recentAnime.isNotEmpty)
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SectionHeader(
                      'Recent searches',
                      padding: padding,
                      trailing: TextButton(
                        onPressed: _clearRecentAnime,
                        child: const Text('Clear all'),
                      ),
                    ),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: EdgeInsets.symmetric(horizontal: padding),
                      child: Row(
                        children: [
                          for (final title in _recentAnime)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: InputChip(
                                avatar: const Icon(
                                  Icons.history_rounded,
                                  size: 18,
                                ),
                                label: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 175,
                                  ),
                                  child: Text(
                                    title.title,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                onPressed: () => _open(title),
                                onDeleted: () => _removeRecentAnime(title),
                                deleteButtonTooltipMessage:
                                    'Remove ${title.title} from recent searches',
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            if (genres.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: SectionHeader(
                  'Browse by genre',
                  padding: padding,
                  trailing: IconButton(
                    tooltip: 'All filters',
                    onPressed: _openFilters,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: padding),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    mainAxisExtent: width >= mediumWidth ? 116 : 86,
                  ),
                  itemCount: genres.length,
                  itemBuilder: (context, index) {
                    final genre = genres[index];
                    return InkWell(
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) =>
                              GenreAnimeScreen(genre: genre, genreName: genre),
                        ),
                      ),
                      child: HoverRing(
                        child: ClipRRect(
                          borderRadius: cardRadius,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              NetImage(art[genre]),
                              const DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topRight,
                                    end: Alignment.bottomLeft,
                                    colors: [Colors.black12, Colors.black87],
                                  ),
                                ),
                              ),
                              Positioned(
                                bottom: 12,
                                left: 14,
                                right: 8,
                                child: Text(
                                  genre,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 16,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
            if (popular.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: SectionHeader('Popular now', padding: padding),
              ),
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: padding),
                sliver: SliverGrid.builder(
                  gridDelegate: posterGrid(context, width, padding),
                  itemCount: popular.length,
                  itemBuilder: (context, index) => _resultCard(popular[index]),
                ),
              ),
            ],
            SliverToBoxAdapter(
              child: SizedBox(height: bottomInset(context) + 24),
            ),
          ],
        );
      },
    );
  }

  Widget _resultCard(AniListMedia media) => PosterCard(
    title: media.title,
    image: media.image,
    score: media.scoreOutOfTen,
    width: double.infinity,
    onTap: () => _open(titleFromAnilist(media)),
  );

  Widget _buildResults(double padding, double width) {
    if (_error != null) {
      return _Message(
        icon: Icons.error_outline,
        text: _error!,
        action: TextButton.icon(
          onPressed: _search,
          icon: const Icon(Icons.refresh),
          label: const Text('retry'),
        ),
      );
    }
    if (_results.isEmpty) {
      return _isLoading
          ? const SizedBox.shrink()
          : const _Message(icon: Icons.search_off, text: 'no results found');
    }

    return RefreshIndicator(
      onRefresh: () => _search(refresh: true),
      child: GridView.builder(
        padding: EdgeInsets.fromLTRB(
          padding,
          8,
          padding,
          bottomInset(context) + 16,
        ),
        gridDelegate: posterGrid(context, width, padding),
        itemCount: _results.length,
        itemBuilder: (context, index) => _resultCard(_results[index]),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  final IconData icon;
  final String text;
  final Widget? action;

  const _Message({required this.icon, required this.text, this.action});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              text,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            ?action,
          ],
        ),
      ),
    );
  }
}

/// Sort, format, status, year and genres for search.
class _FilterSheet extends StatefulWidget {
  final SearchFilter initial;

  /// Genres arrive from AniList while the sheet may already be open.
  final ValueListenable<AsyncSnapshot<List<String>>> genres;
  final VoidCallback onRetryGenres;

  const _FilterSheet({
    required this.initial,
    required this.genres,
    required this.onRetryGenres,
  });

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late String _sort = widget.initial.sort;
  late final Set<String> _formats = {...widget.initial.formats};
  late String? _status = widget.initial.status;
  late final Set<String> _genres = {...widget.initial.genres};
  late int? _year = widget.initial.year;

  void _reset() => setState(() {
    _sort = SearchFilter.defaultSort;
    _formats.clear();
    _status = null;
    _genres.clear();
    _year = null;
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = theme.textTheme.labelLarge?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final thisYear = DateTime.now().year;

    Widget section(String title, List<Widget> chips) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: label),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: chips,
          ),
        ],
      ),
    );

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (context, scroll) => Column(
        children: [
          Expanded(
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              children: [
                section('sort', [
                  for (final MapEntry(key: value, value: name)
                      in SearchFilter.sorts.entries)
                    ChoiceChip(
                      label: Text(name),
                      selected: _sort == value,
                      onSelected: (_) => setState(() => _sort = value),
                    ),
                ]),
                section('format', [
                  for (final MapEntry(key: value, value: name)
                      in SearchFilter.formatLabels.entries)
                    FilterChip(
                      label: Text(name),
                      selected: _formats.contains(value),
                      onSelected: (on) => setState(
                        () => on ? _formats.add(value) : _formats.remove(value),
                      ),
                    ),
                ]),
                section('status', [
                  for (final MapEntry(key: value, value: name)
                      in SearchFilter.statusLabels.entries)
                    ChoiceChip(
                      label: Text(name),
                      selected: _status == value,
                      onSelected: (on) =>
                          setState(() => _status = on ? value : null),
                    ),
                ]),
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Row(
                    children: [
                      Text('year', style: label),
                      const Spacer(),
                      DropdownButton<int?>(
                        value: _year,
                        underline: const SizedBox.shrink(),
                        onChanged: (year) => setState(() => _year = year),
                        items: [
                          const DropdownMenuItem(
                            value: null,
                            child: Text('any'),
                          ),
                          for (var y = thisYear + 1; y >= 1970; y--)
                            DropdownMenuItem(value: y, child: Text('$y')),
                        ],
                      ),
                    ],
                  ),
                ),
                ValueListenableBuilder(
                  valueListenable: widget.genres,
                  builder: (context, snapshot, _) {
                    if (snapshot.hasError) {
                      return section('genres', [
                        Text(
                          'couldn\'t load genres',
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                        TextButton(
                          onPressed: widget.onRetryGenres,
                          child: const Text('retry'),
                        ),
                      ]);
                    }
                    final genres = snapshot.data;
                    if (genres == null) {
                      return const Center(
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      );
                    }
                    return section('genres', [
                      for (final genre in genres)
                        FilterChip(
                          label: Text(genre.toLowerCase()),
                          selected: _genres.contains(genre),
                          onSelected: (on) => setState(
                            () =>
                                on ? _genres.add(genre) : _genres.remove(genre),
                          ),
                        ),
                    ]);
                  },
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: Row(
                children: [
                  TextButton(onPressed: _reset, child: const Text('reset')),
                  const Spacer(),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(
                      SearchFilter(
                        sort: _sort,
                        formats: {..._formats},
                        status: _status,
                        genres: {..._genres},
                        year: _year,
                      ),
                    ),
                    child: const Text('show results'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
