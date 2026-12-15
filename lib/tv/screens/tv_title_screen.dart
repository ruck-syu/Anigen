import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:anigen/models/anime.dart';
import 'package:anigen/providers/anime_provider.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/services/title_session.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/tv/player/tv_player_screen.dart';
import 'package:anigen/tv/tv_theme.dart';
import 'package:anigen/tv/widgets/tv_back.dart';
import 'package:anigen/tv/widgets/tv_billboard.dart';
import 'package:anigen/tv/widgets/tv_button.dart';
import 'package:anigen/tv/widgets/tv_focusable.dart';
import 'package:anigen/tv/widgets/tv_row.dart';

class TvTitleScreen extends StatefulWidget {
  const TvTitleScreen({super.key, required this.title, this.anime});
  final AnimeProvider? anime;
  final LibraryTitle title;

  @override
  State<TvTitleScreen> createState() => _TvTitleScreenState();
}

class _TvTitleScreenState extends State<TvTitleScreen> {
  late final _session = TitleSession(title: widget.title, anime: widget.anime)
    ..load();
  int? _range;

  @override
  void dispose() {
    _session.dispose();
    super.dispose();
  }

  void _play(Episode episode) {
    // Playback starts resolving synchronously. Show buffering and errors in
    // the player so Back can cancel even while the stream is being fetched.
    unawaited(_session.play(episode));
    TvPlayerScreen.open(context);
  }

  Future<void> _chooseSource() async {
    final source = await showDialog<Anime>(
      context: context,
      builder: (_) => _SourcePicker(session: _session),
    );
    if (source == null || !mounted) return;
    _range = null;
    await _session.setSource(source);
  }

  Widget _action(BuildContext context, int i, FocusNode node) {
    if (i == 1) {
      return TvButton(
        label: 'My List',
        icon: _session.isFavourite ? Icons.check_rounded : Icons.add_rounded,
        focusNode: node,
        onSelect: _session.toggleFavourite,
      );
    }
    if (i == 2) {
      return TvButton(
        label: 'Source',
        icon: Icons.tune_rounded,
        focusNode: node,
        onSelect: _chooseSource,
      );
    }
    final episode = _session.resumeEpisode;
    if (episode == null) {
      return TvButton(
        label: _session.isLoading ? 'Loading…' : 'Retry',
        icon: _session.isLoading
            ? Icons.hourglass_empty_rounded
            : Icons.refresh_rounded,
        primary: true,
        focusNode: node,
        onSelect: () {
          if (!_session.isLoading) _session.retrySource();
        },
      );
    }
    final progress = _session.progressFor(episode);
    var subtitle = 'Episode ${episode.number}';
    final resume =
        LibraryStore.instance.resume &&
        progress != null &&
        !progress.isWatched &&
        progress.positionMs > 0;
    if (resume && progress.durationMs > progress.positionMs) {
      final left = Duration(
        milliseconds: progress.durationMs - progress.positionMs,
      );
      subtitle +=
          ' · ${left.inMinutes}:${(left.inSeconds % 60).toString().padLeft(2, '0')} left';
    }
    return TvButton(
      label: resume ? 'Resume' : 'Play',
      subtitle: subtitle,
      icon: Icons.play_arrow_rounded,
      primary: true,
      focusNode: node,
      onSelect: () => _play(episode),
    );
  }

  Widget _episode(Episode episode, FocusNode node) {
    final progress = _session.progressFor(episode);
    final watched = progress?.isWatched ?? false;
    return TvFocusable(
      focusNode: node,
      onSelect: () => _play(episode),
      child: Container(
        height: 56,
        clipBehavior: Clip.antiAlias,
        decoration: const BoxDecoration(
          color: panel,
          borderRadius: TvStyle.radius,
        ),
        child: Stack(
          children: [
            Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  if (watched)
                    const Icon(
                      Icons.check_circle_rounded,
                      size: 20,
                      color: muted,
                      semanticLabel: 'Watched',
                    ),
                  Flexible(
                    child: Text(
                      'Episode ${episode.number}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TvStyle.label.copyWith(
                        color: watched ? muted : Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (progress != null && !watched)
              Align(
                alignment: Alignment.bottomCenter,
                child: LinearProgressIndicator(
                  value: progress.fraction,
                  backgroundColor: Colors.white12,
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => TvBack(
    child: Scaffold(
      body: ListenableBuilder(
        listenable: whileTvVisible(context, _session),
        builder: (context, _) {
          final episodes = _session.episodes ?? const <Episode>[];
          final size = _session.episodeRangeSize;
          // Playback may advance the resume episode into the next range.
          // Keep the picker on the tile the viewer left until they change it.
          if (episodes.isNotEmpty) _range ??= _session.resumeRangeIndex;
          final range = _range ?? 0;
          final start = range * size;
          final current = episodes.skip(start).take(size).toList();
          final resume = _session.resumeEpisode;
          final initial = resume == null
              ? 0
              : math.max(current.indexOf(resume), 0);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: MediaQuery.sizeOf(context).height * .42,
                child: Padding(
                  padding: const EdgeInsets.only(
                    left: TvStyle.horizontal - TvStyle.gutter,
                  ),
                  child: TvBillboard(
                    title: _session.title,
                    info: _session.info,
                    caption:
                        _session.currentSource?.title == _session.title.title
                        ? null
                        : _session.currentSource?.title,
                  ),
                ),
              ),
              if (!_session.isLoading && episodes.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: TvStyle.horizontal,
                  ),
                  child: Text(
                    _session.sourceError ??
                        'No episodes available. Try another source.',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    32,
                    0,
                    32,
                    TvStyle.vertical,
                  ),
                  child: TvRows(
                    rows: [
                      TvRow(id: 'actions', count: 3, itemBuilder: _action),
                      if (episodes.length > size)
                        TvRow(
                          id: 'ranges',
                          count: (episodes.length / size).ceil(),
                          initialIndex: range,
                          itemBuilder: (_, i, node) {
                            final end = math.min(
                              (i + 1) * size,
                              episodes.length,
                            );
                            return TvChip(
                              label:
                                  '${episodes[i * size].number}–${episodes[end - 1].number}',
                              selected: range == i,
                              focusNode: node,
                              onSelect: () => setState(() => _range = i),
                            );
                          },
                        ),
                      TvRow(
                        id: 'episodes-$range',
                        title: 'Episodes',
                        count: current.length,
                        itemHeight: 56,
                        columns: MediaQuery.sizeOf(context).width >= 1200
                            ? 6
                            : 4,
                        initialIndex: initial,
                        itemBuilder: (_, i, node) => _episode(current[i], node),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

class _SourcePicker extends StatefulWidget {
  const _SourcePicker({required this.session});
  final TitleSession session;

  @override
  State<_SourcePicker> createState() => _SourcePickerState();
}

class _SourcePickerState extends State<_SourcePicker> {
  List<Anime>? _items;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _items = null;
      _failed = false;
    });
    try {
      final items = await widget.session.searchSources();
      if (mounted) setState(() => _items = items);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final selected = widget.session.currentSource?.animeId;
    return TvBack(
      child: Dialog(
        backgroundColor: mantle,
        child: SizedBox(
          width: 620,
          height: 390,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 16, bottom: 10),
                  child: Text(
                    'Choose source',
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                ),
                Expanded(
                  child: TvRows(
                    rows: [
                      if (items == null || items.isEmpty)
                        TvRow(
                          id: 'status',
                          count: 1,
                          title: _failed
                              ? 'Couldn’t load sources'
                              : items == null
                              ? 'Looking for sources…'
                              : 'No matches found',
                          itemBuilder: (_, _, node) => _failed || items != null
                              ? TvButton(
                                  label: 'Retry',
                                  focusNode: node,
                                  onSelect: _load,
                                )
                              : TvButton(
                                  label: 'Cancel',
                                  focusNode: node,
                                  onSelect: () => Navigator.pop(context),
                                ),
                        )
                      else
                        TvRow(
                          id: 'sources',
                          columns: 1,
                          count: items.length,
                          initialIndex: items.indexWhere(
                            (s) => s.url == selected,
                          ),
                          itemBuilder: (_, i, node) {
                            final source = items[i];
                            final detail = [
                              if (source.type != null) source.type,
                              if (source.episodes != null)
                                '${source.episodes} episodes',
                            ].join(' · ');
                            return TvFocusable(
                              focusNode: node,
                              scale: 1.025,
                              onSelect: () => Navigator.pop(context, source),
                              child: Container(
                                decoration: const BoxDecoration(
                                  color: panel,
                                  borderRadius: TvStyle.radius,
                                ),
                                padding: const EdgeInsets.all(16),
                                child: Row(
                                  spacing: 12,
                                  children: [
                                    if (source.url == selected)
                                      const Icon(
                                        Icons.check_circle_rounded,
                                        color: accent,
                                      ),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            source.title,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TvStyle.label,
                                          ),
                                          if (detail.isNotEmpty)
                                            Text(detail, style: TvStyle.detail),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
