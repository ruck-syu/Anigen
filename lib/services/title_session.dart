import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:anigen/models/anilist_media.dart';
import 'package:anigen/models/anime.dart';
import 'package:anigen/providers/anilist_provider.dart';
import 'package:anigen/providers/anime_provider.dart';
import 'package:anigen/providers/source_matcher.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/services/playback_controller.dart';
import 'package:anigen/tv/tv_platform.dart';

/// Resolves a title's metadata and streaming source and tracks its library state.
class TitleSession extends ChangeNotifier {
  /// Providers can be supplied by callers that already own them or by tests.
  TitleSession({
    required LibraryTitle title,
    AniListProvider? anilist,
    AnimeProvider? anime,
  }) : _original = title,
       _anilist = anilist ?? AniListProvider(),
       _anime = anime ?? AnimeProvider() {
    _library.addListener(notifyListeners);
  }

  final LibraryTitle _original;
  final AniListProvider _anilist;
  final AnimeProvider _anime;
  final _library = LibraryStore.instance;
  final _playback = PlaybackController.instance;
  Timer? _airingRefresh;
  Future<void>? _loadFuture;
  bool _disposed = false;
  AniListMedia? _info;
  List<AniListMedia> _seasons = const [];
  List<AniListMedia> _recommendations = const [];
  LibraryTitle? _source;
  LibraryTitle? _manualSource;
  List<Anime> _sources = const [];
  int _sourceRequest = 0;
  int _searchRequest = 0;
  List<Episode>? _episodes;
  String? _sourceError;

  /// The most complete title available, with the selected streaming ID.
  LibraryTitle get title => LibraryTitle(
    title: _info?.title ?? _original.title,
    image: _info?.image ?? _original.image ?? _source?.image,
    animeId: _source?.animeId ?? _original.animeId,
    anilistId: _original.anilistId ?? _info?.id,
    malId: _original.malId ?? _info?.malId,
  );

  /// AniList metadata, including the next airing time when available.
  AniListMedia? get info => _info;

  /// Related seasons supplied by AniList.
  List<AniListMedia> get seasons => _seasons;

  /// Up to 18 AniList recommendations.
  List<AniListMedia> get recommendations => _recommendations;

  /// The currently selected streaming entry, if one has been found or picked.
  LibraryTitle? get currentSource => _source;

  /// The streaming entries returned by the latest successful source search.
  List<Anime> get sources => _sources;

  /// Episodes in numeric order, or null until the current source has loaded.
  List<Episode>? get episodes => _episodes;

  /// Whether the current source is still being resolved.
  bool get isLoading => _episodes == null && _sourceError == null;

  /// A displayable error from resolving the current source.
  String? get sourceError => _sourceError;

  /// Saved history for the selected source.
  HistoryEntry? get history => _library.historyFor(_source?.animeId);

  /// Saved progress for [episode] in the selected source.
  EpisodeProgress? progressFor(Episode episode) =>
      history?.episodes[episode.number];

  /// Whether this title is in My List.
  bool get isFavourite => _library.isFavourite(title);

  /// Starts the independent metadata and episode requests. Set [autoplay] to
  /// play as soon as the initial source has episodes.
  Future<void> load({bool autoplay = false}) =>
      _loadFuture ??= _load(autoplay: autoplay);

  Future<void> _load({required bool autoplay}) async {
    final anilistId = _original.anilistId;
    final malId = _original.malId;
    if (anilistId != null) unawaited(_loadSeasons(anilistId));
    final hasKnownSource =
        _original.animeId != null ||
        (malId != null && _library.sourceFor(malId) != null);
    final knownSourceLoad = hasKnownSource && _sourceRequest == 0
        ? _resolveSource(autoplay: autoplay)
        : null;

    if (anilistId != null || malId != null) {
      try {
        final info = await _anilist.getMedia(id: anilistId, malId: malId);
        if (!_disposed && info != null) {
          _info = info;
          if (info.nextAiringCountdown() != null) {
            _scheduleAiringRefresh(info.nextAiringAt!);
          }
          // A source can be picked before AniList supplies the MAL id.
          if (malId == null && info.malId != null && _manualSource != null) {
            _library.setSource(info.malId!, _manualSource!);
          }
          notifyListeners();
        }
      } catch (_) {
        // The supplied title is still usable.
      }
    }
    if (_disposed) return;
    final resolvedAnilistId = title.anilistId;
    if (anilistId == null && resolvedAnilistId != null) {
      unawaited(_loadSeasons(resolvedAnilistId));
    }
    if (anilistId != null || malId != null) {
      unawaited(_loadRecommendations(anilistId: anilistId, malId: malId));
    }
    if (knownSourceLoad != null) {
      await knownSourceLoad;
    } else if (_sourceRequest == 0) {
      await _resolveSource(autoplay: autoplay);
    }
  }

  void _scheduleAiringRefresh(int airingAt) {
    final remaining = DateTime.fromMillisecondsSinceEpoch(
      airingAt * 1000,
    ).difference(DateTime.now());
    if (remaining <= Duration.zero) return;
    const minute = Duration(minutes: 1);
    _airingRefresh = Timer(remaining < minute ? remaining : minute, () {
      _scheduleAiringRefresh(airingAt);
      notifyListeners();
    });
  }

  Future<void> _loadSeasons(int id) async {
    try {
      final seasons = await _anilist.getSeasons(id);
      if (_disposed) return;
      _seasons = List.unmodifiable(seasons);
      notifyListeners();
    } catch (_) {
      // Optional section.
    }
  }

  Future<void> _loadRecommendations({int? anilistId, int? malId}) async {
    try {
      final recommendations = await _anilist.getRecommendations(
        id: anilistId,
        malId: malId,
      );
      if (_disposed) return;
      _recommendations = List.unmodifiable(recommendations.take(18));
      notifyListeners();
    } catch (_) {
      // Optional section.
    }
  }

  Future<void> _resolveSource({bool autoplay = false}) async {
    if (_disposed) return;
    final request = ++_sourceRequest;
    _sourceError = null;
    _episodes = null;
    if (_manualSource != null) _source = _manualSource;
    notifyListeners();
    if (!_isCurrentSourceRequest(request)) return;
    try {
      final malId = title.malId;
      final picked =
          _manualSource ?? (malId == null ? null : _library.sourceFor(malId));
      final remembered = _original.animeId != null ? _original : null;
      var source = picked ?? remembered ?? await _findSource(request);
      if (!_isCurrentSourceRequest(request)) return;
      if (source == null) {
        throw Exception(
          "couldn't find a stream for this show, try changing the source",
        );
      }
      var episodes = await _anime.getEpisodes(
        source.animeId!,
        status: _info?.status,
      );
      if (!_isCurrentSourceRequest(request)) return;

      // Older matches made on title alone may point to another season.
      final expected = _info?.episodes;
      if (picked == null &&
          identical(source, remembered) &&
          expected != null &&
          !(_info?.isAiring ?? false) &&
          (episodes.length - expected).abs() > 1) {
        final found = await _findSource(request);
        if (!_isCurrentSourceRequest(request)) return;
        if (found != null && found.animeId != source.animeId) {
          final foundEpisodes = await _anime.getEpisodes(
            found.animeId!,
            status: _info?.status,
          );
          if (!_isCurrentSourceRequest(request)) return;
          if ((foundEpisodes.length - expected).abs() <
              (episodes.length - expected).abs()) {
            source = found;
            episodes = foundEpisodes;
          }
        }
      }
      final ordered = episodes.indexed.toList()
        ..sort((a, b) {
          final first = num.tryParse(a.$2.number) ?? double.infinity;
          final second = num.tryParse(b.$2.number) ?? double.infinity;
          final order = first.compareTo(second);
          return order == 0 ? a.$1.compareTo(b.$1) : order;
        });
      _source = source;
      _episodes = List.unmodifiable(ordered.map((entry) => entry.$2));
      notifyListeners();
      if (autoplay && _isCurrentSourceRequest(request)) {
        unawaited(play());
      }
    } catch (e) {
      if (!_isCurrentSourceRequest(request)) return;
      _sourceError = e.toString().replaceFirst('Exception: ', '');
      notifyListeners();
    }
  }

  bool _isCurrentSourceRequest(int request) =>
      !_disposed && request == _sourceRequest;

  Future<LibraryTitle?> _findSource(int request) async {
    final info = _info;
    final names = {
      if (info != null) info.title,
      if (info?.titleRomaji != null) info!.titleRomaji!,
      _original.title,
    };
    final matcher = SourceMatcher(
      names: names,
      episodes: info?.episodes,
      format: info?.format,
      airing: info?.isAiring ?? false,
    );
    ({Anime anime, double score})? best;
    for (final name in names) {
      final results = await _anime.search(name);
      if (!_isCurrentSourceRequest(request)) return null;
      final match = matcher.best(results);
      if (match != null && (best == null || match.score > best.score)) {
        best = match;
      }
      if (best != null && best.score >= SourceMatcher.confident) break;
    }
    return best == null ? null : _streamingTitle(best.anime);
  }

  static LibraryTitle _streamingTitle(Anime source) => LibraryTitle(
    title: source.title,
    image: source.thumbnail,
    animeId: source.url,
  );

  /// Searches for alternatives using [query], or the current title by default.
  Future<List<Anime>> searchSources([String? query]) async {
    final request = ++_searchRequest;
    final sources = List<Anime>.unmodifiable(
      await _anime.search(query ?? title.title),
    );
    if (!_disposed && request == _searchRequest) {
      _sources = sources;
    }
    return sources;
  }

  /// Remembers a manually selected source and reloads its episode list.
  Future<void> setSource(Anime source) async {
    if (_disposed) return;
    final picked = _streamingTitle(source);
    _manualSource = picked;
    final malId = title.malId;
    if (malId != null) _library.setSource(malId, picked);
    await _resolveSource();
  }

  /// Retries loading episodes for the current source.
  Future<void> retrySource({bool autoplay = false}) =>
      _resolveSource(autoplay: autoplay);

  /// The unfinished episode, the one after the last watched, or the first.
  Episode? get resumeEpisode {
    final episodes = _episodes;
    if (episodes == null || episodes.isEmpty) return null;
    final history = this.history;
    if (history == null) return episodes.first;
    final last = episodes.indexWhere((e) => e.number == history.lastEpisode);
    if (last == -1) return episodes.first;
    if ((history.lastProgress?.isWatched ?? false) &&
        last + 1 < episodes.length) {
      return episodes[last + 1];
    }
    return episodes[last];
  }

  /// Number of episodes per range in an episode picker.
  int get episodeRangeSize => (_episodes?.length ?? 0) > 200 ? 100 : 50;

  /// Zero-based range containing [resumeEpisode].
  int get resumeRangeIndex {
    final resume = resumeEpisode;
    return resume == null ? 0 : _episodes!.indexOf(resume) ~/ episodeRangeSize;
  }

  /// All loaded episodes through [episode], inclusive.
  Iterable<Episode> episodesThrough(Episode episode) {
    final episodes = _episodes;
    if (episodes == null) return const [];
    return episodes.take(episodes.indexOf(episode) + 1);
  }

  /// Marks one episode as watched or unwatched.
  void setWatched(Episode episode, {required bool watched}) =>
      _library.setEpisodeWatched(title, episode.number, watched: watched);

  /// Marks every episode through [episode] as watched.
  void markWatchedThrough(Episode episode) => _library.markEpisodesWatched(
    title,
    episodesThrough(episode).map((item) => item.number).toList(),
  );

  /// Adds or removes the title from My List and returns whether it was added.
  bool toggleFavourite() => _library.toggleFavourite(title);

  /// Starts the requested episode, or [resumeEpisode] by default.
  Future<void> play([Episode? episode]) async {
    final target = episode ?? resumeEpisode;
    final episodes = _episodes;
    if (target == null || episodes == null) return;
    await _playback.play(
      title: title,
      episodes: episodes,
      episode: target,
      expand: !TvPlatform.isTv,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _airingRefresh?.cancel();
    _library.removeListener(notifyListeners);
    super.dispose();
  }
}
