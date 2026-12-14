import 'package:anigen/models/anilist_media.dart';
import 'package:anigen/providers/anilist_client.dart';
import 'package:anigen/services/anilist_account.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/widgets/title_cards.dart';
import 'package:flutter/material.dart';

class ScheduleScreen extends StatefulWidget {
  const ScheduleScreen({super.key, @visibleForTesting this.client});

  final AniListClient? client;

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleScreenState extends State<ScheduleScreen> {
  static const _dayCount = 7;
  static const _pagesPerBatch = 4;
  static const _maxPages = 8;
  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _followingStatuses = {'CURRENT', 'REPEATING', 'PLANNING'};
  static const _hiddenGenres = {'hentai', 'ecchi'};

  final _library = LibraryStore.instance;
  final _account = AniListAccount.instance;
  late final _followingChanges = Listenable.merge([_library, _account]);
  late DateTime _start;
  List<_AiringEpisode>? _episodes;
  bool? _following;
  bool _loading = false;
  bool _hasError = false;
  bool _truncated = false;

  @override
  void initState() {
    super.initState();
    _loadSchedule();
  }

  ({Set<int> anilistIds, Set<int> malIds}) get _followedTitles {
    final anilistIds = <int>{};
    final malIds = <int>{};
    void add(LibraryTitle title) {
      if (title.anilistId != null) anilistIds.add(title.anilistId!);
      if (title.malId != null) malIds.add(title.malId!);
    }

    for (final title in _library.favourites) {
      add(title);
    }
    for (final entry in _account.entries) {
      if (_followingStatuses.contains(entry.status)) add(entry.title);
    }
    for (final entry in _library.continueWatching.take(30)) {
      add(entry.title);
    }
    return (anilistIds: anilistIds, malIds: malIds);
  }

  Future<void> _loadSchedule({bool refresh = false}) async {
    if (_loading) return;
    final start = DateUtils.dateOnly(DateTime.now());
    final end = DateTime(start.year, start.month, start.day + _dayCount);
    setState(() {
      _start = start;
      _loading = true;
      _hasError = false;
    });
    final client = widget.client ?? AniListClient.instance;
    final episodes = <_AiringEpisode>[];
    var truncated = false;
    try {
      for (
        var startPage = 1;
        startPage <= _maxPages;
        startPage += _pagesPerBatch
      ) {
        final data = await client.request(
          _scheduleQuery,
          variables: {
            'from': start.millisecondsSinceEpoch ~/ 1000 - 1,
            'to': end.millisecondsSinceEpoch ~/ 1000,
            'p1': startPage,
            'p2': startPage + 1,
            'p3': startPage + 2,
            'p4': startPage + 3,
          },
          ttl: const Duration(minutes: 30),
          refresh: refresh,
        );
        if (!mounted) return;
        var hasMore = false;
        for (var offset = 0; offset < _pagesPerBatch; offset++) {
          final pageNumber = startPage + offset;
          final result = data['p${offset + 1}'] as Map<String, dynamic>?;
          if (result == null) {
            hasMore = false;
            break;
          }
          for (final raw in result['airingSchedules'] as List? ?? const []) {
            final item = raw as Map<String, dynamic>;
            final media = item['media'] as Map<String, dynamic>?;
            if (media == null || media['isAdult'] == true) continue;
            final anime = AniListMedia.fromJson(media);
            if (anime.genres.any(
              (genre) => _hiddenGenres.contains(genre.toLowerCase()),
            )) {
              continue;
            }
            episodes.add(
              _AiringEpisode(
                title: titleFromAnilist(anime),
                number: item['episode'] as int,
                time: DateTime.fromMillisecondsSinceEpoch(
                  (item['airingAt'] as int) * 1000,
                ),
              ),
            );
          }
          final hasNext = result['pageInfo']?['hasNextPage'] == true;
          if (!hasNext) {
            hasMore = false;
            break;
          }
          if (pageNumber == _maxPages) {
            truncated = true;
            hasMore = false;
            break;
          }
          hasMore = true;
        }
        if (!hasMore) break;
      }
      setState(() {
        _episodes = episodes;
        _truncated = truncated;
        _loading = false;
      });
    } catch (error) {
      debugPrint('schedule: $error');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _hasError = true;
      });
    }
  }

  Future<void> _refresh() => _loadSchedule(refresh: true);

  @override
  Widget build(BuildContext context) {
    final days = [
      for (var i = 0; i < _dayCount; i++)
        DateTime(_start.year, _start.month, _start.day + i),
    ];
    return DefaultTabController(
      length: _dayCount,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Airing Schedule'),
          bottom: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              const Tab(text: 'Today'),
              const Tab(text: 'Tomorrow'),
              for (final day in days.skip(2))
                Tab(text: _weekdays[day.weekday - 1]),
            ],
          ),
        ),
        body: SafeArea(
          top: false,
          bottom: false,
          child: ListenableBuilder(
            listenable: _followingChanges,
            builder: (context, _) {
              final followed = _followedTitles;
              final hasFollowed =
                  followed.anilistIds.isNotEmpty || followed.malIds.isNotEmpty;
              final following = _following ?? hasFollowed;
              final now = DateTime.now();
              final byDay = <DateTime, List<_AiringEpisode>>{};
              for (final episode in _episodes ?? const <_AiringEpisode>[]) {
                if (following &&
                    !followed.anilistIds.contains(episode.title.anilistId) &&
                    !followed.malIds.contains(episode.title.malId)) {
                  continue;
                }
                final day = DateUtils.dateOnly(episode.time);
                (byDay[day] ??= []).add(episode);
              }
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: true, label: Text('Following')),
                        ButtonSegment(value: false, label: Text('All')),
                      ],
                      selected: {following},
                      onSelectionChanged: (selection) =>
                          setState(() => _following = selection.single),
                    ),
                  ),
                  if (_truncated)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        'Schedule may be incomplete later in the week',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        for (final day in days)
                          _dayView(
                            context,
                            day,
                            byDay[day] ?? const [],
                            now: now,
                            following: following,
                            hasFollowed: hasFollowed,
                          ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _dayView(
    BuildContext context,
    DateTime day,
    List<_AiringEpisode> episodes, {
    required DateTime now,
    required bool following,
    required bool hasFollowed,
  }) {
    final padding = pageGutter(MediaQuery.sizeOf(context).width);
    final message = switch ((_loading, _hasError)) {
      (true, _) when _episodes == null => const CircularProgressIndicator(),
      (_, true) when _episodes == null => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Couldn’t load the airing schedule',
            textAlign: TextAlign.center,
          ),
          TextButton(onPressed: _refresh, child: const Text('Retry')),
        ],
      ),
      _ when episodes.isEmpty => Text(
        following && !hasFollowed
            ? 'Follow shows in Favourites, History, or AniList to see their schedule here'
            : 'No episodes airing this day',
        textAlign: TextAlign.center,
      ),
      _ => null,
    };
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: CustomScrollView(
            key: PageStorageKey(day),
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  padding,
                  4,
                  padding,
                  bottomInset(context) + 16,
                ),
                sliver: message != null
                    ? SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(child: message),
                      )
                    : SliverList.builder(
                        itemCount: episodes.length,
                        itemBuilder: (context, index) {
                          final episode = episodes[index];
                          return _EpisodeTile(
                            episode: episode,
                            aired:
                                DateUtils.isSameDay(day, now) &&
                                !episode.time.isAfter(now),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AiringEpisode {
  const _AiringEpisode({
    required this.title,
    required this.number,
    required this.time,
  });

  final LibraryTitle title;
  final int number;
  final DateTime time;
}

class _EpisodeTile extends StatelessWidget {
  const _EpisodeTile({required this.episode, required this.aired});

  final _AiringEpisode episode;
  final bool aired;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(episode.time),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => openTitle(context, episode.title),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  width: 48,
                  height: 72,
                  child: NetImage(episode.title.image),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      episode.title.title,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text('Episode ${episode.number} · $time'),
                        if (aired)
                          Badge(
                            label: const Text('Aired'),
                            backgroundColor:
                                theme.colorScheme.secondaryContainer,
                            textColor: theme.colorScheme.onSecondaryContainer,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

const _scheduleQuery = r'''
query AiringSchedule($from: Int!, $to: Int!, $p1: Int!, $p2: Int!, $p3: Int!, $p4: Int!) {
  p1: Page(page: $p1, perPage: 50) { ...SchedulePage }
  p2: Page(page: $p2, perPage: 50) { ...SchedulePage }
  p3: Page(page: $p3, perPage: 50) { ...SchedulePage }
  p4: Page(page: $p4, perPage: 50) { ...SchedulePage }
}

fragment SchedulePage on Page {
  pageInfo { hasNextPage }
  airingSchedules(airingAt_greater: $from, airingAt_lesser: $to, sort: [TIME, ID]) {
    airingAt
    episode
    media {
      id
      idMal
      title { english romaji }
      coverImage { extraLarge }
      isAdult
      genres
    }
  }
}
''';
