import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:anigen/models/anime.dart';
import 'package:anigen/providers/anime_provider.dart';
import 'package:anigen/services/http_cache.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/services/persistent_caches.dart';

/// An opening or ending, from aniskip.
class SkipInterval {
  final String type; // 'op' or 'ed'
  final Duration start;
  final Duration end;

  const SkipInterval(this.type, this.start, this.end);

  bool contains(Duration position) => position >= start && position < end;
}

/// A soft subtitle file the stream offers.
class SubtitleOption {
  final String url;
  final String label;

  const SubtitleOption(this.url, this.label);
}

typedef StreamFetcher =
    Future<Map<String, String>?> Function(
      String animeId,
      String episodeNumber, {
      String? episodeId,
      String? audio,
    });
typedef _StreamKey = ({String animeId, String episodeId, String audio});
typedef _PrefetchedStream = ({Map<String, String> stream, DateTime fetchedAt});

/// Owns the one player in the app, so playback keeps going while the user
/// browses. The player UI (expanded or mini) just renders this state.
class PlaybackController extends ChangeNotifier {
  PlaybackController._()
    : _fetchStream = AnimeProvider().getStreamLink,
      _fetchSkipTimes = fetchSkipTimes,
      _clock = DateTime.now;
  static final PlaybackController instance = PlaybackController._();
  static final _subtitleClient = http.Client();
  static const _prefetchWindow = Duration(seconds: 75);
  static const _prefetchMaxAge = Duration(minutes: 10);

  @visibleForTesting
  PlaybackController.withPlayer(
    Player player, {
    StreamFetcher? streamFetcher,
    Future<List<SkipInterval>> Function(int malId, int episode)? skipFetcher,
    DateTime Function()? clock,
  }) : _fetchStream = streamFetcher ?? AnimeProvider().getStreamLink,
       _fetchSkipTimes = skipFetcher ?? fetchSkipTimes,
       _clock = clock ?? DateTime.now {
    _player = _bindPlayer(player);
  }

  final StreamFetcher _fetchStream;
  final Future<List<SkipInterval>> Function(int, int) _fetchSkipTimes;
  final DateTime Function() _clock;
  final _prefetchAttempts = <_StreamKey>{};
  ({_StreamKey key, Future<_PrefetchedStream?> result})? _nextStream;

  Player? _player;
  VideoController? _video;
  Timer? _pausedAudioTimer;

  Player get player => _player ??= _bindPlayer(Player());
  VideoController get video => _video ??= VideoController(player);

  LibraryTitle? title;
  List<Episode> episodes = const [];
  Episode? episode;
  bool isLoading = false;
  String? error;
  List<SkipInterval> skips = const [];
  bool isExpanded = false;
  double get rate => LibraryStore.instance.playbackRate;
  String _audio = 'sub';
  String get audio => isActive ? _audio : LibraryStore.instance.preferredAudio;
  List<String> availableAudio = const ['sub'];
  bool _autoSelectAudio = false;

  /// The current episode's subtitle files, and the one showing (null when
  /// subtitles are off).
  List<SubtitleOption> subtitles = const [];
  SubtitleOption? subtitle;

  // What the user last picked, carried to the next episode: a label, or
  // null for off. Unset means the stream's default.
  bool get _pickedSubtitle => LibraryStore.instance.hasPickedSubtitle;
  String? get _subtitleLabel => LibraryStore.instance.preferredSubtitle;
  Map<String, String> _stream = const {};
  ({Duration position, bool playing})? _audioReload;

  // Bumped on every load so late responses for an old episode are dropped
  int _request = 0;
  DateTime _lastSave = DateTime.fromMillisecondsSinceEpoch(0);
  final _autoSkipped = <String>{};

  bool get isActive => title != null;

  int get _index => episodes.indexWhere((e) => e.url == episode?.url);

  Episode? get nextEpisode {
    final i = _index;
    return i != -1 && i + 1 < episodes.length ? episodes[i + 1] : null;
  }

  Episode? get previousEpisode {
    final i = _index;
    return i > 0 ? episodes[i - 1] : null;
  }

  SkipInterval? skipAt(Duration position) =>
      skips.where((s) => s.contains(position)).firstOrNull;

  List<AudioTrack> get audioTracks => [
    for (final track in _player?.state.tracks.audio ?? const <AudioTrack>[])
      if (track.id != 'auto' && track.id != 'no') track,
  ];

  List<VideoTrack> get videoTracks {
    final tracks = _player?.state.tracks.video;
    if (tracks == null) return const [];
    final byHeight = <int, VideoTrack>{};
    final ids = <String>{};
    final selected = _player?.state.track.video.id;
    for (final track in tracks) {
      final height = track.h ?? 0;
      if (track.id == 'auto' || track.id == 'no' || height <= 0) continue;
      if (!ids.add(track.id)) continue;
      if (track.id == selected || !byHeight.containsKey(height)) {
        byHeight[height] = track;
      }
    }
    return byHeight.values.toList()..sort((a, b) => b.h!.compareTo(a.h!));
  }

  Player _bindPlayer(Player player) {
    player.stream.position.listen(_onPosition);
    player.stream.tracks.listen((_) {
      if (!isActive) return;
      if (!isLoading && _autoSelectAudio) unawaited(_selectPreferredAudio());
      notifyListeners();
    });
    player.stream.track.listen((_) {
      if (isActive) notifyListeners();
    });
    player.stream.playing.listen((playing) {
      _pausedAudioTimer?.cancel();
      if (playing) return;
      _saveProgress();
      if (!isActive || isLoading || kIsWeb) return;
      if (defaultTargetPlatform != TargetPlatform.macOS &&
          defaultTargetPlatform != TargetPlatform.android) {
        return;
      }
      final native = player.platform;
      if (native is! NativePlayer) return;
      _pausedAudioTimer = Timer(const Duration(seconds: 2), () async {
        if (player.state.playing) return;
        if (defaultTargetPlatform == TargetPlatform.android &&
            !player.state.completed) {
          return;
        }
        try {
          await native.command(['ao-reload']);
        } catch (error) {
          debugPrint('could not release paused audio output: $error');
        }
      });
    });
    player.stream.completed.listen((completed) {
      if (!completed || isLoading) return;
      _saveProgress();
      final next = nextEpisode;
      if (next != null && LibraryStore.instance.autoplay) {
        playEpisode(next);
      }
    });
    player.stream.error.listen((message) {
      // Only surface errors that stop playback from starting at all
      if (!isLoading && player.state.duration == Duration.zero) {
        error = message;
        notifyListeners();
      }
    });
    return player;
  }

  void _onPosition(Duration position) {
    if (isLoading || episode == null) return;

    final now = DateTime.now();
    if (now.difference(_lastSave) > const Duration(seconds: 5)) {
      _lastSave = now;
      _saveProgress();
    }

    final library = LibraryStore.instance;
    final duration = player.state.duration;
    final next = nextEpisode;
    final title = this.title;
    if (title?.animeId != null &&
        next != null &&
        duration > Duration.zero &&
        duration - position <= _prefetchWindow) {
      _prefetchNext(title!, next, library.preferredAudio);
    }

    final skip = skipAt(position);
    if (skip == null) return;
    // Once per opening or ending, so seeking back into one plays it
    final key = '${episode!.url}|${skip.type}';
    final wanted = skip.type == 'op'
        ? library.autoSkipIntro
        : library.autoSkipOutro;
    if (wanted && _autoSkipped.add(key)) {
      player.seek(skip.end);
    }
  }

  void _invalidatePrefetch() {
    _nextStream = null;
    _prefetchAttempts.clear();
  }

  void _prefetchNext(LibraryTitle title, Episode next, String audio) {
    final key = (animeId: title.animeId!, episodeId: next.url, audio: audio);
    if (!_prefetchAttempts.add(key)) return;
    final malId = int.tryParse(_stream['malId'] ?? '') ?? title.malId;
    final number = int.tryParse(next.number);
    if (malId != null && number != null) {
      unawaited(_trySkipTimes(malId, number));
    }
    _nextStream = (key: key, result: _prefetchStream(key, next.number, malId));
  }

  Future<_PrefetchedStream?> _prefetchStream(
    _StreamKey key,
    String episodeNumber,
    int? knownMalId,
  ) async {
    try {
      final stream = await _fetchStream(
        key.animeId,
        episodeNumber,
        episodeId: key.episodeId,
        audio: key.audio,
      );
      if (stream == null || stream['url']?.isNotEmpty != true) return null;
      final malId = int.tryParse(stream['malId'] ?? '');
      final number = int.tryParse(episodeNumber);
      if (malId != null && malId != knownMalId && number != null) {
        unawaited(_trySkipTimes(malId, number));
      }
      return (stream: stream, fetchedAt: _clock());
    } catch (_) {
      return null;
    }
  }

  void _saveProgress() {
    final title = this.title;
    final episode = this.episode;
    final state = _player?.state;
    if (title == null || episode == null || state == null || isLoading) return;
    if (state.duration <= Duration.zero) return;
    LibraryStore.instance.updateProgress(
      title,
      episode.number,
      state.position,
      state.duration,
    );
  }

  /// Starts [episode] of [title]. If it is already playing, just shows it.
  Future<void> play({
    required LibraryTitle title,
    required List<Episode> episodes,
    required Episode episode,
    bool expand = true,
  }) async {
    final sameShow = this.title?.key == title.key;
    if (sameShow && this.episode?.url == episode.url && error == null) {
      this.title = title.mergedWith(this.title!);
      this.episodes = episodes;
      if (expand) this.expand();
      return;
    }

    _saveProgress();
    if (!sameShow) _invalidatePrefetch();
    this.title = sameShow ? title.mergedWith(this.title!) : title;
    this.episodes = episodes;
    if (expand) isExpanded = true;
    await _load(episode);
  }

  Future<void> playEpisode(Episode episode) {
    _saveProgress();
    return _load(episode);
  }

  Future<void> playNext() async {
    final next = nextEpisode;
    if (next != null) await playEpisode(next);
  }

  Future<void> playPrevious() async {
    final previous = previousEpisode;
    if (previous != null) await playEpisode(previous);
  }

  Future<void> retry() async {
    _invalidatePrefetch();
    final episode = this.episode;
    if (episode != null) await _load(episode, audioReload: _audioReload);
  }

  static List<String> _availableAudio(String? value) {
    if (value != null) {
      try {
        final choices = (jsonDecode(value) as List)
            .whereType<String>()
            .where((choice) => choice == 'sub' || choice == 'dub')
            .toSet();
        if (choices.isNotEmpty) return choices.toList();
      } catch (_) {
        // Older scrapers provide no audio choices.
      }
    }
    return const ['sub'];
  }

  Future<void> _applyTrackPreferences(int request) async {
    final subtitlesOff = _pickedSubtitle && _subtitleLabel == null;
    if (!_autoSelectAudio && !subtitlesOff) return;
    await _fileLoaded(const Duration(seconds: 20));
    if (request != _request) return;
    // The tracks listener also checks when variants appear after file load.
    if (_autoSelectAudio) unawaited(_selectPreferredAudio());
    if (subtitlesOff && _pickedSubtitle && _subtitleLabel == null) {
      try {
        await player.setSubtitleTrack(SubtitleTrack.no());
      } catch (e) {
        debugPrint('could not disable subtitles: $e');
      }
    }
  }

  static String? _audioLanguage(String? value) {
    final code = value?.trim().toLowerCase().split(RegExp('[-_]')).first;
    return switch (code) {
      'eng' || 'english' || 'dub' => 'en',
      'jpn' || 'japanese' => 'ja',
      'deu' || 'ger' || 'german' => 'de',
      _ => code,
    };
  }

  Future<void> _selectPreferredAudio() async {
    final tracks = audioTracks;
    if (tracks.length < 2) return;
    AudioTrack? match(String? value) {
      if (value == null || value.trim().isEmpty) return null;
      final language = _audioLanguage(value);
      return tracks.where((track) {
        return track.id == value ||
            _audioLanguage(track.language) == language ||
            _audioLanguage(track.title) == language;
      }).firstOrNull;
    }

    final preferred =
        (audio == 'dub' ? match('en') : null) ??
        match(_stream['defaultAudio']) ??
        (audio == 'sub' ? match('ja') : null);
    if (preferred == null) return;
    _autoSelectAudio = false;
    if (preferred == player.state.track.audio) return;
    try {
      await player.setAudioTrack(preferred);
    } catch (e) {
      debugPrint('could not select preferred audio: $e');
    }
  }

  Future<void> _load(
    Episode episode, {
    ({Duration position, bool playing})? audioReload,
  }) async {
    _pausedAudioTimer?.cancel();
    final title = this.title!;
    final request = ++_request;
    _audio = LibraryStore.instance.preferredAudio;
    _audioReload = audioReload;
    _autoSelectAudio = false;
    if (audioReload == null) availableAudio = const ['sub'];
    this.episode = episode;
    isLoading = true;
    error = null;
    skips = const [];
    _autoSkipped.clear();
    subtitles = const [];
    subtitle = null;
    _stream = const {};
    notifyListeners();

    try {
      await player.stop();
      if (request != _request) return;
      final key = (
        animeId: title.animeId!,
        episodeId: episode.url,
        audio: audio,
      );
      final nextStream = _nextStream;
      Map<String, String>? stream;
      if (nextStream != null && nextStream.key == key) {
        _nextStream = null;
        final prefetched = await nextStream.result;
        if (request != _request) return;
        if (prefetched != null &&
            _clock().difference(prefetched.fetchedAt) < _prefetchMaxAge) {
          stream = prefetched.stream;
        }
      }
      stream ??= await _fetchStream(
        key.animeId,
        episode.number,
        episodeId: key.episodeId,
        audio: key.audio,
      );
      if (request != _request) return;
      if (stream == null || stream['url']?.isNotEmpty != true) {
        throw Exception('no stream found for this episode');
      }

      // Resume where the user left off, unless they finished it or turned
      // resuming off
      final saved = LibraryStore.instance.resume
          ? LibraryStore.instance
                .historyFor(title.animeId)
                ?.episodes[episode.number]
          : null;
      final savedPosition =
          saved != null && !saved.isWatched && saved.positionMs > 10000
          ? Duration(milliseconds: saved.positionMs)
          : null;

      await player.open(
        Media(
          stream['url']!,
          httpHeaders: {
            if (stream['userAgent'] != null) 'User-Agent': stream['userAgent']!,
            if (stream['referer'] != null) 'Referer': stream['referer']!,
            if (stream['origin'] != null) 'Origin': stream['origin']!,
          },
          start: audioReload?.position ?? savedPosition,
        ),
        play: false,
      );
      if (request != _request) return;
      // hianime streams ship soft subs as separate WebVTT files
      _stream = stream;
      if (stream['audio'] case final String resolved
          when resolved == 'sub' || resolved == 'dub') {
        _audio = resolved;
      }
      availableAudio = _availableAudio(stream['availableAudio']);
      subtitles = _subtitleOptions(stream);
      final defaultSubtitle = stream['subtitle'];
      final fallback =
          subtitles.where((s) => s.url == defaultSubtitle).firstOrNull ??
          subtitles.firstOrNull;
      subtitle = !_pickedSubtitle
          ? fallback
          : _subtitleLabel == null
          ? null
          // A picked language this episode lacks falls back to the default
          : subtitles.where((s) => s.label == _subtitleLabel).firstOrNull ??
                fallback;
      if (subtitle != null) _loadSubtitle(subtitle!, stream, request);
      await player.setRate(rate);
      if (request != _request) return;
      if (audioReload?.playing ?? true) await player.play();
      if (request != _request) return;

      _autoSelectAudio = true;
      _audioReload = null;
      isLoading = false;
      unawaited(_applyTrackPreferences(request));
      notifyListeners();
      unawaited(
        _loadSkipTimes(
          int.tryParse(stream['malId'] ?? '') ?? title.malId,
          episode.number,
          stream['skips'],
          request,
        ),
      );
    } catch (e) {
      if (request != _request) return;
      isLoading = false;
      error = e.toString().replaceFirst('Exception: ', '');
      notifyListeners();
    }
  }

  /// The subtitle host refuses requests without the embed's Referer, and mpv
  /// only sends the stream's headers once the file is loading, so fetch the
  /// WebVTT ourselves and add it after the video has loaded.
  Future<void> _loadSubtitle(
    SubtitleOption option,
    Map<String, String> stream,
    int request,
  ) async {
    final url = option.url;
    final label = option.label;
    SubtitleTrack track;
    try {
      final headers = {
        if (stream['userAgent'] != null) 'User-Agent': stream['userAgent']!,
        if (stream['referer'] != null) 'Referer': stream['referer']!,
        if (stream['origin'] != null) 'Origin': stream['origin']!,
      };
      final uri = Uri.parse(url);
      http.Response response;
      try {
        response = await _subtitleClient
            .get(uri, headers: headers)
            .timeout(const Duration(seconds: 15));
      } on http.ClientException {
        // Retry once in case a pooled keep-alive connection closed mid-flight.
        response = await _subtitleClient
            .get(uri, headers: headers)
            .timeout(const Duration(seconds: 15));
      }
      if (response.statusCode != 200) {
        throw Exception('subtitles answered ${response.statusCode}');
      }
      track = SubtitleTrack.data(
        utf8.decode(response.bodyBytes, allowMalformed: true),
        title: label,
      );
    } catch (e) {
      debugPrint('subtitle download failed, letting mpv try: $e');
      track = SubtitleTrack.uri(url, title: label);
    }
    if (request != _request || subtitle != option) return;
    // sub-add fails until mpv has the file open. Some streams never report
    // a duration, so take any sign of a loaded file, and try regardless if
    // none comes.
    await _fileLoaded(const Duration(seconds: 20));
    if (request != _request || subtitle != option) return;
    try {
      await player.setSubtitleTrack(track);
    } catch (e) {
      debugPrint('could not add subtitles: $e');
    }
  }

  Future<void> _fileLoaded(Duration timeout) {
    final state = player.state;
    bool loaded(Tracks tracks) =>
        tracks.video.any((t) => t.id != 'auto' && t.id != 'no');
    if (state.duration > Duration.zero ||
        state.width != null ||
        loaded(state.tracks)) {
      return Future.value();
    }
    final done = Completer<void>();
    final subscriptions = <StreamSubscription>[];
    late final Timer timer;
    void finish() {
      if (done.isCompleted) return;
      done.complete();
      timer.cancel();
      for (final subscription in subscriptions) {
        subscription.cancel();
      }
    }

    timer = Timer(timeout, finish);

    subscriptions
      ..add(
        player.stream.duration.listen((d) {
          if (d > Duration.zero) finish();
        }),
      )
      ..add(
        player.stream.width.listen((w) {
          if (w != null) finish();
        }),
      )
      ..add(
        player.stream.tracks.listen((t) {
          if (loaded(t)) finish();
        }),
      );
    return done.future;
  }

  /// Skip times go through the skip-time disk cache: kept for 30 days,
  /// trusted for as long as aniskip's `max-age` says (five minutes), then
  /// revalidated with their ETag, and shown as stored while offline.
  /// Failures and "none known yet" answers are not stored.
  static Future<void> clearSkipTimes() => PersistentCaches.skipTimes.clear();

  Future<List<SkipInterval>> _trySkipTimes(int malId, int number) async {
    try {
      return await _fetchSkipTimes(malId, number);
    } catch (_) {
      return const [];
    }
  }

  Future<void> _loadSkipTimes(
    int? malId,
    String episode,
    String? embedded,
    int request,
  ) async {
    final number = int.tryParse(episode);
    final found = malId != null && number != null
        ? await _trySkipTimes(malId, number)
        : const <SkipInterval>[];
    if (request != _request) return;
    final embeddedSkips = _embeddedSkips(
      embedded,
      maxDuration: player.state.duration,
    );
    if (found.isEmpty) {
      skips = embeddedSkips;
    } else if (embeddedSkips.isEmpty) {
      skips = found;
    } else {
      final seen = {for (final s in found) s.type};
      skips = [
        ...found,
        for (final s in embeddedSkips)
          if (!seen.contains(s.type)) s,
      ];
    }
    notifyListeners();
  }

  static List<SkipInterval> _embeddedSkips(
    String? value, {
    Duration maxDuration = Duration.zero,
  }) {
    if (value == null) return const [];
    final skips = <SkipInterval>[];
    try {
      for (final entry in jsonDecode(value) as List) {
        if (entry case {
          'type': String type,
          'start': num start,
          'end': num end,
        } when start.isFinite && end.isFinite && start >= 0 && end > start) {
          final kind = switch (type) {
            'intro' => 'op',
            'outro' => 'ed',
            _ => type,
          };
          if (kind != 'op' && kind != 'ed') continue;
          final startDuration = Duration(milliseconds: (start * 1000).round());
          final endDuration = Duration(milliseconds: (end * 1000).round());
          if (maxDuration > Duration.zero && endDuration > maxDuration) {
            continue;
          }
          skips.add(SkipInterval(kind, startDuration, endDuration));
        }
      }
    } catch (_) {}
    return skips;
  }

  @visibleForTesting
  static Future<List<SkipInterval>> fetchSkipTimes(
    int malId,
    int number, {
    HttpCache? cache,
  }) async {
    final Uint8List body;
    try {
      body = await (cache ?? PersistentCaches.skipTimes).get(
        Uri.parse(
          'https://api.aniskip.com/v2/skip-times/$malId/$number'
          '?types=op&types=ed&episodeLength=0',
        ),
      );
    } on HttpStatusException catch (e) {
      // aniskip answers 404 for an episode nobody has timed yet
      if (e.statusCode == 404) return const [];
      rethrow;
    }
    final results = jsonDecode(utf8.decode(body))['results'] as List? ?? [];
    return [
      for (final r in results)
        SkipInterval(
          r['skipType'] as String,
          Duration(
            milliseconds: ((r['interval']['startTime'] as num) * 1000).round(),
          ),
          Duration(
            milliseconds: ((r['interval']['endTime'] as num) * 1000).round(),
          ),
        ),
    ];
  }

  static List<SubtitleOption> _subtitleOptions(Map<String, String> stream) {
    final options = <SubtitleOption>[];
    try {
      for (final t in jsonDecode(stream['subtitles'] ?? '[]') as List) {
        final label = (t['label'] as String?)?.trim() ?? '';
        options.add(
          SubtitleOption(
            t['src'] as String,
            label.isEmpty ? 'track ${options.length + 1}' : label,
          ),
        );
      }
    } catch (_) {}
    final single = stream['subtitle'];
    if (options.isEmpty && single != null) {
      options.add(SubtitleOption(single, 'English'));
    }
    return options;
  }

  /// Shows [option], or turns subtitles off when null. Later episodes keep
  /// the choice.
  Future<void> setSubtitle(SubtitleOption? option) async {
    LibraryStore.instance.setPreferredSubtitle(option?.label);
    if (option != null && option == subtitle) return;
    subtitle = option;
    notifyListeners();
    if (option == null) {
      await player.setSubtitleTrack(SubtitleTrack.no());
    } else {
      await _loadSubtitle(option, _stream, _request);
    }
  }

  Future<void> setRate(double value) async {
    LibraryStore.instance.setPlaybackRate(value);
    await player.setRate(rate);
    notifyListeners();
  }

  Future<void> setAudioPreference(String value) async {
    final library = LibraryStore.instance;
    if (value != 'sub' && value != 'dub') return;
    if (value == audio) {
      library.setPreferredAudio(value);
      return;
    }
    library.setPreferredAudio(value);
    _invalidatePrefetch();
    final episode = this.episode;
    if (episode == null) return;
    final state = player.state;
    await _load(
      episode,
      audioReload:
          _audioReload ?? (position: state.position, playing: state.playing),
    );
  }

  Future<void> setAudioTrack(AudioTrack track) {
    _autoSelectAudio = false;
    return player.setAudioTrack(track);
  }

  Future<void> setVideoTrack(VideoTrack track) => player.setVideoTrack(track);

  void expand() {
    isExpanded = true;
    notifyListeners();
  }

  void minimize() {
    isExpanded = false;
    notifyListeners();
  }

  Future<void> close() async {
    _pausedAudioTimer?.cancel();
    _saveProgress();
    _request++;
    _invalidatePrefetch();
    _autoSelectAudio = false;
    _audioReload = null;
    availableAudio = const ['sub'];
    title = null;
    episodes = const [];
    episode = null;
    isLoading = false;
    error = null;
    skips = const [];
    _autoSkipped.clear();
    subtitles = const [];
    subtitle = null;
    _stream = const {};
    isExpanded = false;
    notifyListeners();
    await _player?.stop();
  }
}
