import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:anigen/providers/anilist_client.dart';
import 'package:anigen/providers/anime_provider.dart';
import 'package:anigen/providers/scraper_manifest.dart';
import 'package:anigen/providers/scraper_store.dart';
import 'package:anigen/services/app_update.dart';
import 'package:anigen/services/episode_alerts.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/services/persistent_caches.dart';
import 'package:anigen/widgets/title_cards.dart';
import 'package:anigen/widgets/update_dialog.dart';

const _repoUrl = 'https://github.com/ruck-syu/Anigen';

/// Playback, subtitles, notifications, storage and the app itself.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _library = LibraryStore.instance;
  ScraperBundle? _scraper;
  String? _scraperRepoUrl;
  bool _scraperLoaded = false;
  bool _isUpdating = false;
  bool _isCheckingApp = false;
  bool _isTogglingAlerts = false;

  /// Bytes in the temporary directory, null until measured or where it
  /// isn't the app's own.
  int? _cacheBytes;

  @override
  void initState() {
    super.initState();
    _loadScraper();
    _measureCache();
  }

  void _snack(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));

  Future<bool> _confirm(String title, String body, String action) async =>
      await showDialog<bool>(
        context: context,
        useRootNavigator: true,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _checkForAppUpdate() async {
    setState(() => _isCheckingApp = true);
    AppRelease? release;
    String? error;
    try {
      release = await AppUpdate.latest();
    } catch (e) {
      error = e.toString().replaceFirst('Exception: ', '');
    }
    if (!mounted) return;
    setState(() => _isCheckingApp = false);
    if (release == null || !AppUpdate.isNewer(release)) {
      _snack(
        error != null
            ? 'couldn\'t check for updates: $error'
            : release == null
            ? 'no releases yet'
            : 'you\'re on the latest version',
      );
      return;
    }
    await showDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (context) => UpdateDialog(release: release!),
    );
  }

  Future<void> _loadScraper() async {
    var bundle = await ScraperStore.getCached();
    final repoUrl = await ScraperStore.getRepoUrl();
    if (bundle == null) {
      final result = await ScraperStore.refresh();
      bundle = result.bundle ?? await ScraperStore.getCached();
    }
    if (mounted) {
      setState(() {
        _scraper = bundle;
        _scraperRepoUrl = repoUrl;
        _scraperLoaded = true;
      });
    }
  }

  Future<void> _checkForUpdate() async {
    setState(() {
      _isUpdating = true;
    });
    final result = await ScraperStore.refresh(force: true);
    await _loadScraper();
    if (!mounted) return;
    setState(() {
      _isUpdating = false;
    });
    switch (result.status) {
      case ScraperRefreshStatus.updated:
        final v = result.bundle?.entry.version;
        _snack(v != null ? 'scraper updated to v$v' : 'scraper updated');
      case ScraperRefreshStatus.upToDate:
        _snack('scraper is up to date');
      case ScraperRefreshStatus.failed:
        _snack('couldn\'t update scraper: ${result.error ?? 'unknown error'}');
    }
  }

  Future<void> _selectScraper(String scraperId) async {
    setState(() => _isUpdating = true);
    final result = await ScraperStore.selectScraper(scraperId);
    await _loadScraper();
    if (!mounted) return;
    setState(() => _isUpdating = false);
    if (result.status == ScraperRefreshStatus.failed) {
      _snack('couldn\'t switch scraper: ${result.error ?? 'unknown error'}');
    } else {
      _snack(
        'switched to ${result.bundle?.entry.name.toLowerCase() ?? scraperId}',
      );
    }
  }

  Future<void> _editScraperRepo() async {
    final currentUrl = _scraperRepoUrl ?? ScraperStore.defaultManifestUrl;
    final isDefault = currentUrl == ScraperStore.defaultManifestUrl;
    final controller = TextEditingController(
      text: isDefault ? ScraperBundle.displayRepoLabel(currentUrl) : currentUrl,
    );

    final action = await showDialog<({bool reset, String url})>(
      context: context,
      useRootNavigator: true,
      builder: (context) => AlertDialog(
        title: const Text('scraper repository'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'enter a github repo (owner/repo or url) or a direct link to '
                'manifest.json.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                autocorrect: false,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  hintText: 'ruck-syu/anigen-scrapers',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (value) =>
                    Navigator.of(context).pop((reset: false, url: value)),
              ),
            ],
          ),
        ),
        actions: [
          if (!isDefault)
            TextButton(
              onPressed: () =>
                  Navigator.of(context).pop((reset: true, url: '')),
              child: const Text('reset'),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop((reset: false, url: controller.text)),
            child: const Text('save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (action == null || !mounted) return;

    setState(() => _isUpdating = true);
    final result = await ScraperStore.setRepoUrl(
      action.reset ? null : action.url,
    );
    await _loadScraper();
    if (!mounted) return;
    setState(() => _isUpdating = false);

    if (result.status == ScraperRefreshStatus.failed) {
      _snack('couldn\'t load repo: ${result.error ?? 'unknown error'}');
    } else if (action.reset) {
      _snack('reset to default scraper repository');
    } else {
      _snack('scraper repository updated');
    }
  }

  Future<void> _toggleAlerts(bool on) async {
    setState(() => _isTogglingAlerts = true);
    var granted = true;
    try {
      if (on) {
        granted = await EpisodeAlerts.enable();
      } else {
        await EpisodeAlerts.disable();
      }
    } catch (e) {
      granted = false;
    }
    if (!mounted) return;
    setState(() => _isTogglingAlerts = false);
    if (on && !granted) {
      _snack('notifications are blocked, allow them in system settings');
    }
  }

  /// The temporary directory is the app's own on Android. On macOS (unsandboxed)
  /// and Windows it's shared across apps, so it's left alone.
  static bool get _ownsTempDir => Platform.isAndroid;

  /// Artwork and skip times kept across launches, plus the temporary
  /// directory where it's the app's own.
  Future<void> _measureCache() async {
    var bytes = 0;
    try {
      bytes += await PersistentCaches.sizeBytes();
    } catch (_) {}
    if (_ownsTempDir) {
      try {
        final dir = await getTemporaryDirectory();
        await for (final entity in dir.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is File) bytes += await entity.length();
        }
      } catch (_) {
        // Files can vanish mid-walk; whatever was counted will do
      }
    }
    if (mounted) setState(() => _cacheBytes = bytes);
  }

  Future<void> _clearCache() async {
    final ok = await _confirm(
      'clear cache?',
      'artwork, skip times and anilist data load again as you browse. your '
          'list and history stay.',
      'clear',
    );
    if (!ok) return;
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    AniListClient.instance.clearCache();
    AnimeProvider.clearCache();
    // Artwork and skip times on disk; downloads still running don't write
    // back afterwards
    await PersistentCaches.clear();
    if (_ownsTempDir) {
      try {
        final dir = await getTemporaryDirectory();
        await for (final entity in dir.list(followLinks: false)) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {
            // In use; it goes next time
          }
        }
      } catch (_) {}
    }
    await _measureCache();
    if (mounted) _snack('cache cleared');
  }

  Future<void> _clearHistory() async {
    final ok = await _confirm(
      'clear watch history?',
      'continue watching and your progress on every episode are removed '
          'from this device. favourites and anilist stay.',
      'clear',
    );
    if (!ok) return;
    _library.clearHistory();
    if (mounted) _snack('watch history cleared');
  }

  Future<void> _open(String url) async {
    final ok = await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    );
    if (!ok && mounted) _snack('couldn\'t open $url');
  }

  String get _versionLabel => AppUpdate.currentVersion.isNotEmpty
      ? 'v${AppUpdate.currentVersion}'
      : 'local build';

  static String _formatBytes(int bytes) {
    if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final scraper = _scraper;
    final width = MediaQuery.sizeOf(context).width;
    // Centred column on big screens; full-width switches read badly there
    final padding = width >= wideWidth
        ? ((width - 720) / 2).clamp(24.0, double.infinity)
        : 16.0;

    List<Widget> section(String title, List<Widget> tiles) => [
      SectionHeader(title, padding: padding),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: padding),
        child: Card(
          clipBehavior: Clip.antiAlias,
          child: Column(children: tiles),
        ),
      ),
    ];

    Widget toggle({
      required IconData icon,
      required String title,
      String? subtitle,
      required bool value,
      required ValueChanged<bool>? onChanged,
    }) => SwitchListTile(
      tileColor: Colors.transparent,
      secondary: Icon(icon),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle),
      value: value,
      onChanged: onChanged,
    );

    const spinner = SizedBox(
      width: 24,
      height: 24,
      child: CircularProgressIndicator(strokeWidth: 2),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(
          'Settings',
          style: Theme.of(context).textTheme.headlineMedium,
        ),
      ),
      body: ListenableBuilder(
        listenable: _library,
        builder: (context, _) => ListView(
          children: [
            ...section('playback', [
              toggle(
                icon: Icons.playlist_play,
                title: 'autoplay next episode',
                value: _library.autoplay,
                onChanged: _library.setAutoplay,
              ),
              toggle(
                icon: Icons.fast_forward,
                title: 'skip intros automatically',
                value: _library.autoSkipIntro,
                onChanged: _library.setAutoSkipIntro,
              ),
              toggle(
                icon: Icons.skip_next,
                title: 'skip outros automatically',
                value: _library.autoSkipOutro,
                onChanged: _library.setAutoSkipOutro,
              ),
              toggle(
                icon: Icons.history,
                title: 'resume where you left off',
                subtitle: _library.resume
                    ? null
                    : 'episodes start from the beginning',
                value: _library.resume,
                onChanged: _library.setResume,
              ),
              _ChoiceTile<int>(
                icon: Icons.forward_10,
                title: 'double-tap to seek',
                value: _library.seekSeconds,
                choices: {
                  for (final s in LibraryStore.seekChoices) s: '$s seconds',
                },
                onChanged: _library.setSeekSeconds,
              ),
              _ChoiceTile<String>(
                icon: Icons.record_voice_over_outlined,
                title: 'default audio',
                value: _library.preferredAudio,
                choices: const {'sub': 'Sub', 'dub': 'Dub'},
                onChanged: _library.setPreferredAudio,
              ),
            ]),
            ...section('subtitles', [
              _ChoiceTile<String>(
                icon: Icons.format_size,
                title: 'text size',
                value: _library.subtitleSize,
                choices: {
                  for (final s in LibraryStore.subtitleSizes.keys) s: s,
                },
                onChanged: _library.setSubtitleSize,
              ),
              toggle(
                icon: Icons.subtitles_outlined,
                title: 'background box',
                subtitle: _library.subtitleBox ? null : 'outlined text instead',
                value: _library.subtitleBox,
                onChanged: _library.setSubtitleBox,
              ),
            ]),
            ...section('appearance', [
              toggle(
                icon: Icons.animation,
                title: 'opening animation',
                subtitle: 'the logo when anigen starts',
                value: _library.showIntro,
                onChanged: _library.setShowIntro,
              ),
            ]),
            if (EpisodeAlerts.isSupported)
              ...section('notifications', [
                toggle(
                  icon: Icons.notifications_outlined,
                  title: 'new episodes',
                  subtitle: EpisodeAlerts.checksInBackground
                      ? 'for your favourites and what you\'re watching'
                      : 'for your favourites and what you\'re watching, '
                            'while anigen is open',
                  value: _library.episodeAlerts,
                  onChanged: _isTogglingAlerts ? null : _toggleAlerts,
                ),
              ]),
            ...section('source', [
              ListTile(
                leading: const Icon(Icons.system_update_alt),
                title: const Text('scraper'),
                subtitle: Text(
                  !_scraperLoaded
                      ? 'loading...'
                      : scraper == null
                      ? 'not downloaded yet · tap refresh'
                      : '${scraper.entry.name.toLowerCase()} · '
                            '${scraper.entry.host} · v${scraper.entry.version}',
                ),
                trailing: _isUpdating
                    ? spinner
                    : IconButton(
                        icon: const Icon(Icons.refresh),
                        tooltip: 'check for update',
                        onPressed: _checkForUpdate,
                      ),
              ),
              if (scraper != null && scraper.manifest.scrapers.length > 1)
                _ChoiceTile<String>(
                  icon: Icons.swap_horiz,
                  title: 'active scraper',
                  value: scraper.entry.id,
                  choices: {
                    for (final s in scraper.manifest.scrapers)
                      s.id: '${s.name} (${s.host})',
                  },
                  onChanged: _selectScraper,
                ),
              ListTile(
                leading: const Icon(Icons.link),
                title: const Text('scraper repository'),
                subtitle: Text(
                  _scraperRepoUrl == null
                      ? 'loading...'
                      : ScraperBundle.displayRepoLabel(_scraperRepoUrl!),
                ),
                trailing: const Icon(Icons.edit_outlined, size: 18),
                onTap: _isUpdating ? null : _editScraperRepo,
              ),
            ]),
            ...section('storage', [
              ListTile(
                leading: const Icon(Icons.cleaning_services_outlined),
                title: const Text('clear cache'),
                subtitle: Text(
                  _cacheBytes == null
                      ? 'artwork and anilist data'
                      : 'artwork and anilist data · '
                            '${_formatBytes(_cacheBytes!)} on disk',
                ),
                onTap: _clearCache,
              ),
              ListTile(
                leading: const Icon(Icons.history_toggle_off),
                title: const Text('clear watch history'),
                subtitle: const Text('continue watching and episode progress'),
                onTap: _clearHistory,
              ),
            ]),
            ...section('about', [
              ListTile(
                leading: const Icon(Icons.new_releases_outlined),
                title: const Text('version'),
                subtitle: Text(_versionLabel),
                trailing: !AppUpdate.hasReleases
                    ? null
                    : _isCheckingApp
                    ? spinner
                    : TextButton(
                        onPressed: _checkForAppUpdate,
                        child: const Text('check for update'),
                      ),
              ),
              ListTile(
                leading: const Icon(Icons.notes),
                title: const Text('changelog'),
                subtitle: const Text('what\'s new in each release'),
                onTap: () => showDialog<void>(
                  context: context,
                  useRootNavigator: true,
                  builder: (context) => const _ChangelogDialog(),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.gavel_outlined),
                title: const Text('disclaimer'),
                subtitle: const Text('anigen hosts no content'),
                onTap: () => showDialog<void>(
                  context: context,
                  useRootNavigator: true,
                  builder: (context) => const _DisclaimerDialog(),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: const Text('licences'),
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'Anigen',
                  applicationVersion: _versionLabel,
                ),
              ),
              ListTile(
                leading: const Icon(Icons.bug_report_outlined),
                title: const Text('report a problem'),
                subtitle: const Text('open an issue on github'),
                trailing: const Icon(Icons.open_in_new, size: 18),
                onTap: () => _open('$_repoUrl/issues'),
              ),
              ListTile(
                leading: const Icon(Icons.code),
                title: const Text('source code'),
                subtitle: const Text('github.com/ruck-syu/Anigen'),
                trailing: const Icon(Icons.open_in_new, size: 18),
                onTap: () => _open(_repoUrl),
              ),
            ]),
            SizedBox(height: bottomInset(context) + 24),
          ],
        ),
      ),
    );
  }
}

/// A setting with a few fixed values, picked from a menu.
class _ChoiceTile<T> extends StatelessWidget {
  final IconData icon;
  final String title;
  final T value;
  final Map<T, String> choices;
  final ValueChanged<T> onChanged;

  const _ChoiceTile({
    required this.icon,
    required this.title,
    required this.value,
    required this.choices,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => PopupMenuButton<T>(
    initialValue: value,
    onSelected: onChanged,
    tooltip: title,
    position: PopupMenuPosition.under,
    itemBuilder: (context) => [
      for (final MapEntry(key: choice, value: label) in choices.entries)
        CheckedPopupMenuItem(
          value: choice,
          checked: choice == value,
          child: Text(label),
        ),
    ],
    child: ListTile(
      leading: Icon(icon),
      title: Text(title),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            choices[value] ?? '$value',
            style: TextStyle(color: Theme.of(context).colorScheme.primary),
          ),
          const Icon(Icons.arrow_drop_down),
        ],
      ),
    ),
  );
}

/// Release notes from GitHub, newest first.
class _ChangelogDialog extends StatefulWidget {
  const _ChangelogDialog();

  @override
  State<_ChangelogDialog> createState() => _ChangelogDialogState();
}

class _ChangelogDialogState extends State<_ChangelogDialog> {
  late final Future<List<({String name, String date, String notes})>>
  _releases = _load();

  static Future<List<({String name, String date, String notes})>>
  _load() async {
    // changelog.json ships with each release as a download, which GitHub's
    // 60-an-hour API limit doesn't cover; the API is the fallback.
    http.Response? response;
    try {
      response = await http
          .get(
            Uri.parse(
              'https://github.com/ruck-syu/Anigen/releases/latest/download/changelog.json',
            ),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200 || jsonDecode(response.body) is! List) {
        response = null;
      }
    } catch (_) {
      response = null;
    }
    response ??= await http
        .get(
          Uri.parse(
            'https://api.github.com/repos/ruck-syu/Anigen/releases?per_page=10',
          ),
          headers: {'Accept': 'application/vnd.github+json'},
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 403 || response.statusCode == 429) {
      throw Exception('GitHub is rate limiting this network, try again later');
    }
    if (response.statusCode != 200) {
      throw Exception('github returned ${response.statusCode}');
    }
    return [
      for (final raw in jsonDecode(response.body) as List)
        if (raw is Map<String, dynamic> && raw['draft'] != true)
          (
            name: raw['name'] as String? ?? raw['tag_name'] as String? ?? '',
            date: (raw['published_at'] as String? ?? '').split('T').first,
            notes: (raw['body'] as String? ?? '').trim(),
          ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return AlertDialog(
      title: const Text('changelog'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 420),
        child: FutureBuilder(
          future: _releases,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Text(
                'couldn\'t load the changelog: '
                '${snapshot.error.toString().replaceFirst('Exception: ', '')}',
              );
            }
            final releases = snapshot.data;
            if (releases == null) {
              return const SizedBox(
                height: 80,
                child: Center(child: CircularProgressIndicator()),
              );
            }
            if (releases.isEmpty) return const Text('no releases yet');
            return SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final r in releases) ...[
                    Text(r.name, style: theme.textTheme.titleSmall),
                    if (r.date.isNotEmpty) Text(r.date, style: muted),
                    const SizedBox(height: 6),
                    Text(
                      r.notes.isEmpty ? 'no notes' : r.notes,
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 18),
                  ],
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('close'),
        ),
      ],
    );
  }
}

/// The README's disclaimer.
class _DisclaimerDialog extends StatelessWidget {
  const _DisclaimerDialog();

  static const _points = [
    'anigen does not host any content. no video files, subtitles or other '
        'media are hosted, stored, uploaded, cached or distributed by anigen '
        'or its developers.',
    'like a web browser or a search engine, anigen only finds and plays '
        'links that third-party websites already make publicly available. '
        'streams load directly from those sites to your device, and anigen '
        'can\'t verify whether they are licensed.',
    'all anime, artwork, titles, logos and trademarks belong to their '
        'respective copyright owners. metadata and artwork come from anilist.',
    'anigen is an independent, non-commercial, open-source project, not '
        'affiliated with any studio, publisher, streaming service, anilist '
        'or the sites it links to.',
    'you are responsible for how you use anigen and for following the '
        'copyright laws where you live. if accessing such content isn\'t '
        'legal in your country, don\'t use this app.',
    'anigen hosts no files, so takedown notices belong with the websites '
        'and hosts that hold the content.',
    'if you enjoy a show, please support the creators: watch it on an '
        'official, licensed service.',
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('disclaimer'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 420),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final point in _points) ...[
                Text(point, style: theme.textTheme.bodyMedium),
                const SizedBox(height: 10),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('close'),
        ),
      ],
    );
  }
}
