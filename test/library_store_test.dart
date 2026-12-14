import 'dart:convert';

import 'package:anigen/services/library_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LibraryStore.instance;

  test('continue watching is refreshed on every history mutation', () async {
    addTearDown(store.clearHistory);
    const first = LibraryTitle(title: 'First', animeId: 'first');
    const second = LibraryTitle(title: 'Second', animeId: 'second');
    Map<String, dynamic> historyEntry(LibraryTitle title, int updatedAt) =>
        HistoryEntry(
          title: title,
          lastEpisode: '1',
          updatedAt: updatedAt,
          episodes: const {'1': EpisodeProgress(1000, 180000)},
        ).toJson();
    Iterable<String?> ids() =>
        store.continueWatching.map((entry) => entry.title.animeId);

    SharedPreferences.setMockInitialValues({
      'library_history': jsonEncode({
        'first': historyEntry(first, 1),
        'second': historyEntry(second, 2),
      }),
    });
    expect(store.continueWatching, isEmpty);
    await store.load();
    expect(ids(), ['second', 'first']);
    store.continueWatching.clear();
    expect(ids(), ['second', 'first']);

    store.updateProgress(
      first,
      '2',
      const Duration(seconds: 1),
      const Duration(minutes: 3),
    );
    expect(ids(), ['first', 'second']);
    expect(store.continueWatching.first.lastEpisode, '2');

    store.importData({
      'app': 'anigen',
      'version': 1,
      'history': {
        'second': historyEntry(
          second,
          store.continueWatching.first.updatedAt + 1,
        ),
      },
    });
    expect(ids(), ['second', 'first']);
    store.removeFromHistory('second');
    expect(ids(), ['first']);
    store.clearHistory();
    expect(store.continueWatching, isEmpty);
  });

  test(
    'persists playback rate, subtitle language, and default audio',
    () async {
      SharedPreferences.setMockInitialValues({});
      await store.load();
      expect(store.playbackRate, 1.0);
      expect(store.hasPickedSubtitle, isFalse);
      expect(store.preferredSubtitle, isNull);
      expect(store.preferredAudio, 'sub');

      store.setPlaybackRate(1.25);
      store.setPreferredSubtitle('English');
      store.setPreferredAudio('dub');
      await store.load();
      expect(store.playbackRate, 1.25);
      expect(store.hasPickedSubtitle, isTrue);
      expect(store.preferredSubtitle, 'English');
      expect(store.preferredAudio, 'dub');

      store.setPreferredSubtitle(null);
      store.setPreferredAudio('unknown');
      store.setPlaybackRate(3);
      await store.load();
      expect(store.hasPickedSubtitle, isTrue);
      expect(store.preferredSubtitle, isNull);
      expect(store.preferredAudio, 'dub');
      expect(store.playbackRate, 2.0);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('settings_preferred_subtitle'), isFalse);

      SharedPreferences.setMockInitialValues({'settings_playback_rate': 0.25});
      await store.load();
      expect(store.playbackRate, 0.5);
      expect(store.hasPickedSubtitle, isFalse);
      expect(store.preferredAudio, 'sub');
    },
  );

  test(
    'marks and unmarks episodes while preserving existing progress',
    () async {
      SharedPreferences.setMockInitialValues({});
      await store.load();
      addTearDown(store.clearHistory);
      const title = LibraryTitle(title: 'Test', animeId: 'manual-watch-test');
      final synced = <String>[];
      store.onEpisodeWatched = (_, episode) => synced.add(episode);
      addTearDown(() => store.onEpisodeWatched = null);

      store.updateProgress(
        title,
        '1',
        const Duration(seconds: 30),
        const Duration(minutes: 5),
      );
      store.setEpisodeWatched(title, '1', watched: true);
      store.setEpisodeWatched(title, '1', watched: true);
      store.markEpisodesWatched(title, ['1', '2', '3']);
      store.markEpisodesWatched(title, ['2', '3']);
      expect(synced, ['1', '3']);
      store.setEpisodeWatched(title, '3', watched: false);
      await store.load();
      final history = store.historyFor(title.animeId)!;
      expect(history.lastEpisode, '2');
      expect(history.episodes.keys, ['1', '2']);
      expect(history.episodes['1']!.durationMs, 300000);
      expect(
        history.episodes.values.every((episode) => episode.isWatched),
        isTrue,
      );

      store.setEpisodeWatched(title, '2', watched: false);
      store.setEpisodeWatched(title, '1', watched: false);
      expect(store.historyFor(title.animeId), isNull);
    },
  );
}
