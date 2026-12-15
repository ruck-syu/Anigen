import 'dart:async';

import 'package:flutter/material.dart';
import 'package:anigen/models/anilist_media.dart';
import 'package:anigen/providers/anilist_provider.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/tv/tv_theme.dart';
import 'package:anigen/tv/widgets/tv_billboard.dart';
import 'package:anigen/tv/widgets/tv_catalogue.dart';
import 'package:anigen/tv/widgets/tv_focusable.dart';
import 'package:anigen/tv/widgets/tv_row.dart';
import 'package:anigen/widgets/title_cards.dart' show titleFromAnilist;

class TvHomeScreen extends StatefulWidget {
  const TvHomeScreen({super.key, this.provider});
  final AniListProvider? provider;

  @override
  State<TvHomeScreen> createState() => _TvHomeScreenState();
}

class _TvHomeScreenState extends State<TvHomeScreen> {
  late final _provider = widget.provider ?? AniListProvider();
  final _library = LibraryStore.instance;
  final _billboard = ValueNotifier<TvBillboard?>(null);
  AniListHomeFeed? _feed;
  bool _failed = false;
  Timer? _debounce;
  int _selection = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _billboard.dispose();
    super.dispose();
  }

  Future<void> _load({bool refresh = false}) async {
    if (refresh) setState(() => _failed = false);
    try {
      _show(await _provider.getHomeFeed(refresh: refresh, onUpdate: _show));
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _show(AniListHomeFeed feed) {
    if (!mounted) return;
    setState(() {
      _failed = feed.isEmpty;
      _feed = feed.isEmpty ? null : feed;
    });
  }

  void _preview(LibraryTitle title, AniListMedia? media, [String? caption]) {
    _debounce?.cancel();
    final selection = ++_selection;
    _debounce = Timer(
      Duration(milliseconds: _billboard.value == null ? 0 : 180),
      () async {
        _billboard.value = TvBillboard(
          title: title,
          info: media,
          caption: caption,
        );
        if (media != null || (title.anilistId == null && title.malId == null)) {
          return;
        }
        try {
          final info = await _provider.getMedia(
            id: title.anilistId,
            malId: title.malId,
          );
          if (mounted && selection == _selection && info != null) {
            _billboard.value = TvBillboard(title: title, info: info);
          }
        } catch (_) {
          // Offline history still has a title, poster and episode number.
        }
      },
    );
  }

  List<TvRow> _rows() {
    final feed = _feed;
    final history = _library.continueWatching;
    final saved = _library.favourites;
    final sections = <String, List<AniListMedia>>{
      if (feed != null) ...{
        'Airing Now': feed.airing,
        'Top Rated': feed.top,
        'New This Season': feed.season,
        'Popular': feed.popular,
        'Top Movies': feed.movies,
        'Coming Soon': feed.upcoming,
      },
    };
    final media = {
      for (final item in sections.values.expand((row) => row)) item.id: item,
    };
    return [
      posterRow(
        id: 'history',
        heading: 'Continue Watching',
        titles: [for (final entry in history) entry.title],
        history: history,
        banner: (title) => media[title.anilistId]?.banner,
        onFocused: (i) {
          final entry = history[i];
          _preview(
            entry.title,
            media[entry.title.anilistId],
            'Episode ${entry.lastEpisode}',
          );
        },
      ),
      posterRow(
        id: 'saved',
        heading: 'My List',
        titles: saved,
        onFocused: (i) =>
            _preview(saved[i], media[saved[i].anilistId], 'My List'),
      ),
      for (final section in sections.entries)
        posterRow(
          id: section.key,
          heading: section.key,
          titles: section.value.map(titleFromAnilist).toList(),
          onFocused: (i) =>
              _preview(titleFromAnilist(section.value[i]), section.value[i]),
        ),
      if (_failed)
        retryRow('Couldn’t load the catalogue', () => _load(refresh: true))
      else if (feed == null)
        TvRow(
          id: 'loading',
          count: 1,
          columns: 1,
          title: 'Loading anime…',
          itemBuilder: (_, _, node) => TvFocusable(
            focusNode: node,
            scale: 1.01,
            onSelect: () {},
            child: const TvSkeleton(),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(
        height: MediaQuery.sizeOf(context).height * .40,
        child: ValueListenableBuilder(
          valueListenable: _billboard,
          builder: (context, billboard, _) =>
              billboard ??
              const Padding(
                padding: EdgeInsets.all(TvStyle.gutter),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'ANIGEN',
                    style: TextStyle(
                      fontFamily: 'BebasNeue',
                      fontSize: 40,
                      letterSpacing: 2,
                    ),
                  ),
                ),
              ),
        ),
      ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(
            right: TvStyle.horizontal - TvStyle.gutter,
          ),
          child: ListenableBuilder(
            listenable: whileTvVisible(context, _library),
            builder: (_, _) => TvRows(rows: _rows()),
          ),
        ),
      ),
    ],
  );
}
