import 'dart:convert';
import 'package:anigen/theme.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:anigen/screens/anilist_list_screen.dart';
import 'package:anigen/screens/settings_screen.dart';
import 'package:anigen/services/anilist_account.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/widgets/title_cards.dart';

/// "My List": AniList stats when signed in, favourites, and the account.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _library = LibraryStore.instance;

  void _snack(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));

  Future<void> _export() async {
    final bytes = utf8.encode(jsonEncode(_library.exportData()));
    final date = DateTime.now().toIso8601String().split('T').first;
    try {
      final saved = await FilePicker.saveFile(
        dialogTitle: 'Export library',
        fileName: 'anigen-backup-$date.json',
        type: FileType.custom,
        allowedExtensions: const ['json'],
        bytes: bytes,
      );
      if (saved != null && mounted) _snack('library exported');
    } catch (e) {
      if (mounted) _snack('couldn\'t export: $e');
    }
  }

  Future<void> _import() async {
    try {
      final picked = await FilePicker.pickFiles(
        dialogTitle: 'Import library',
        type: FileType.custom,
        allowedExtensions: const ['json'],
      );
      final file = picked.firstOrNull;
      if (file == null) return;
      final data = jsonDecode(utf8.decode(await file.xFile.readAsBytes()));
      if (data is! Map<String, dynamic>) {
        throw const FormatException('not an anigen backup');
      }
      final result = _library.importData(data);
      if (mounted) {
        _snack(
          'imported ${result.shows} shows and '
          '${result.favourites} favourites',
        );
      }
    } on FormatException catch (e) {
      if (mounted) _snack('couldn\'t import: ${e.message}');
    } catch (e) {
      if (mounted) _snack('couldn\'t import: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final padding = pageGutter(width);
    final account = AniListAccount.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([_library, account]),
      builder: (context, _) {
        final favourites = _library.favourites;
        final history = _library.continueWatching;
        final signedIn = account.isSignedIn;
        final statuses = signedIn
            ? const {
                'CURRENT': 'Watching',
                'PLANNING': 'Plan to watch',
                'COMPLETED': 'Completed',
              }
            : const <String, String>{};
        final entriesByStatus = <String, List<AniListEntry>>{
          for (final status in statuses.keys) status: [],
        };
        if (signedIn) {
          for (final entry in account.entries) {
            entriesByStatus[entry.status]?.add(entry);
          }
        }
        final tabs = ['Account', 'History', ...statuses.values, 'Favourites'];
        return DefaultTabController(
          key: ValueKey(signedIn),
          length: tabs.length,
          initialIndex: tabs.indexOf('History'),
          child: Scaffold(
            appBar: AppBar(
              titleSpacing: padding,
              actionsPadding: EdgeInsetsDirectional.only(end: padding),
              title: Text(
                'My list',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              actions: [
                IconButton(
                  tooltip: 'Settings',
                  icon: const Icon(Icons.settings_outlined),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const SettingsScreen()),
                  ),
                ),
              ],
              bottom: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelColor: Colors.white,
                unselectedLabelColor: muted,
                labelStyle: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
                indicatorColor: accent,
                indicatorWeight: 3,
                tabs: [for (final label in tabs) Tab(text: label)],
              ),
            ),
            body: TabBarView(
              children: [
                ListView(
                  children: [
                    if (signedIn)
                      ..._stats(context, padding)
                    else
                      ..._localStats(context, padding),
                    SectionHeader('Connect', padding: padding),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: padding),
                      child: const Column(
                        children: [
                          Card(child: _AniListTile()),
                          Card(child: _MalTile()),
                        ],
                      ),
                    ),
                    SectionHeader('Backup', padding: padding),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: padding),
                      child: Card(
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          children: [
                            ListTile(
                              leading: const Icon(Icons.upload_file),
                              title: const Text('Export library'),
                              subtitle: const Text(
                                'favourites and watch progress, as a file',
                              ),
                              onTap: _export,
                            ),
                            ListTile(
                              leading: const Icon(Icons.download_outlined),
                              title: const Text('Import library'),
                              subtitle: const Text(
                                'merge in a backup, keeping the newer progress',
                              ),
                              onTap: _import,
                            ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(height: bottomInset(context) + 24),
                  ],
                ),
                _History(entries: history),
                for (final entries in entriesByStatus.values)
                  AniListEntryGrid(entries: entries),
                if (favourites.isEmpty)
                  const _LibraryEmpty(
                    icon: Icons.favorite_border_rounded,
                    message: 'Tap the heart on a show to save it here.',
                  )
                else
                  GridView.builder(
                    padding: EdgeInsets.fromLTRB(
                      padding,
                      20,
                      padding,
                      bottomInset(context) + 24,
                    ),
                    gridDelegate: posterGrid(context, width, padding),
                    itemCount: favourites.length,
                    itemBuilder: (context, index) {
                      final title = favourites[index];
                      return PosterCard(
                        title: title.title,
                        image: title.image,
                        width: double.infinity,
                        onTap: () => openTitle(context, title),
                        onLongPress: () => _library.toggleFavourite(title),
                      );
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _LibraryEmpty extends StatelessWidget {
  final IconData icon;
  final String message;
  const _LibraryEmpty({required this.icon, required this.message});

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: muted, size: 40),
          const SizedBox(height: 14),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: muted),
          ),
        ],
      ),
    ),
  );
}

class _History extends StatefulWidget {
  final List<HistoryEntry> entries;
  const _History({required this.entries});

  @override
  State<_History> createState() => _HistoryState();
}

class _HistoryState extends State<_History> {
  bool _byName = false;

  @override
  Widget build(BuildContext context) {
    if (widget.entries.isEmpty) {
      return const _LibraryEmpty(
        icon: Icons.history_rounded,
        message: 'Shows you watch will appear here.',
      );
    }
    final entries = widget.entries.toList();
    if (_byName) {
      entries.sort(
        (first, second) => first.title.title.toLowerCase().compareTo(
          second.title.title.toLowerCase(),
        ),
      );
    }
    final width = MediaQuery.sizeOf(context).width;
    final padding = pageGutter(width);
    final columns = width >= wideWidth
        ? 3
        : width >= mediumWidth
        ? 2
        : 1;
    final cardWidth = (width - 2 * padding - (columns - 1) * 18) / columns;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(padding, 8, padding, 8),
          sliver: SliverToBoxAdapter(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '${entries.length} ${entries.length == 1 ? "title" : "titles"}',
                  style: const TextStyle(color: muted),
                ),
                DropdownButtonHideUnderline(
                  child: DropdownButton<bool>(
                    value: _byName,
                    items: const [
                      DropdownMenuItem(
                        value: false,
                        child: Text('Last watched'),
                      ),
                      DropdownMenuItem(value: true, child: Text('Title')),
                    ],
                    onChanged: (value) =>
                        setState(() => _byName = value ?? false),
                  ),
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            padding,
            0,
            padding,
            bottomInset(context) + 24,
          ),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: 18,
              mainAxisSpacing: 12,
              mainAxisExtent: columns == 1
                  ? 118
                  : ContinueCard.heightFor(context, cardWidth),
            ),
            itemCount: entries.length,
            itemBuilder: (context, index) {
              final entry = entries[index];
              void resume() => openTitle(context, entry.title, autoplay: true);
              void info() => openTitle(context, entry.title);
              void remove() {
                final animeId = entry.title.animeId;
                if (animeId != null) {
                  LibraryStore.instance.removeFromHistory(animeId);
                }
              }

              if (columns > 1) {
                return ContinueCard(
                  entry: entry,
                  width: cardWidth,
                  onTap: resume,
                  onInfo: info,
                  onRemove: remove,
                );
              }
              return InkWell(
                onTap: info,
                borderRadius: cardRadius,
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: cardRadius,
                      child: SizedBox(
                        width: 74,
                        height: 103,
                        child: NetImage(entry.title.image),
                      ),
                    ),
                    const SizedBox(width: 15),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Flexible(
                            child: Text(
                              entry.title.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            episodeSummary(entry),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(
                              context,
                            ).textTheme.bodySmall?.copyWith(color: muted),
                          ),
                          const SizedBox(height: 12),
                          WatchProgressBar(entry.lastProgress?.fraction ?? 0),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton.filledTonal(
                          tooltip: 'Resume',
                          onPressed: resume,
                          icon: const Icon(Icons.play_arrow_rounded),
                        ),
                        PopupMenuButton<void>(
                          icon: const Icon(Icons.more_horiz, color: muted),
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              onTap: remove,
                              child: const Text('Remove from history'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Signed in, My List is your AniList list: counts per status here, the
/// titles themselves on [AniListListScreen].
List<Widget> _stats(BuildContext context, double padding) {
  final theme = Theme.of(context);
  final account = AniListAccount.instance;
  final entries = account.entries;
  // Statuses only come with a sync, which runs at startup.
  if (entries.isEmpty && (account.isBusy || account.error != null)) {
    return [
      SectionHeader('Stats', padding: padding),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: padding),
        child: Text(
          account.error ?? 'syncing with anilist...',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    ];
  }
  final counts = {
    for (final status in AniListEntry.statuses)
      status: entries.where((e) => e.status == status).length,
  };
  final episodes = entries.fold(0, (sum, e) => sum + e.progress);
  final scored = entries.where((e) => e.score > 0).toList();
  final meanScore = scored.isEmpty
      ? null
      : scored.fold(0.0, (sum, e) => sum + e.score) / scored.length;

  void open([String? status]) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (context) => AniListListScreen(initialStatus: status),
    ),
  );

  return [
    SectionHeader(
      'Stats',
      padding: padding,
      trailing: TextButton(onPressed: open, child: const Text('View list')),
    ),
    Padding(
      padding: EdgeInsets.symmetric(horizontal: padding),
      child: Text(
        [
          '${entries.length} shows',
          '$episodes episodes',
          if (meanScore != null) 'mean score ${meanScore.toStringAsFixed(1)}',
        ].join(' · '),
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    ),
    const SizedBox(height: 10),
    Padding(
      padding: EdgeInsets.symmetric(horizontal: padding),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columns = constraints.maxWidth >= 600 ? 6 : 3;
          const spacing = 8.0;
          final tileWidth =
              ((constraints.maxWidth - spacing * (columns - 1)) / columns)
                  .floorToDouble();
          return Wrap(
            spacing: spacing,
            runSpacing: spacing,
            children: [
              for (final MapEntry(key: status, value: count) in counts.entries)
                SizedBox(
                  width: tileWidth,
                  child: Card(
                    margin: EdgeInsets.zero,
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => open(status),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '$count',
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: status == 'CURRENT'
                                    ? theme.colorScheme.primary
                                    : null,
                              ),
                            ),
                            Text(
                              AniListEntry.labelFor(status),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    ),
  ];
}

/// Signed out, stats come from what you've watched on this device.
List<Widget> _localStats(BuildContext context, double padding) {
  final theme = Theme.of(context);
  final library = LibraryStore.instance;
  final stats = library.stats;
  if (stats.shows == 0 && library.favourites.isEmpty) return const [];
  final hours = stats.watched.inMinutes / 60;
  final tiles = [
    ('${stats.shows}', 'shows'),
    ('${stats.episodes}', 'episodes'),
    (hours < 10 ? hours.toStringAsFixed(1) : '${hours.round()}', 'hours'),
    ('${library.favourites.length}', 'favourites'),
  ];
  return [
    SectionHeader('Stats', padding: padding),
    Padding(
      padding: EdgeInsets.symmetric(horizontal: padding),
      child: LayoutBuilder(
        builder: (context, constraints) {
          const spacing = 8.0;
          final columns = constraints.maxWidth >= 600 ? 4 : 2;
          final tileWidth =
              ((constraints.maxWidth - spacing * (columns - 1)) / columns)
                  .floorToDouble();
          return Wrap(
            spacing: spacing,
            runSpacing: spacing,
            children: [
              for (final (value, label) in tiles)
                SizedBox(
                  width: tileWidth,
                  child: Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            value,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            label,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    ),
  ];
}

/// Placeholder until MyAnimeList sign-in exists.
class _MalTile extends StatelessWidget {
  const _MalTile();

  @override
  Widget build(BuildContext context) => const ListTile(
    enabled: false,
    leading: Icon(Icons.account_circle_outlined),
    title: Text('myanimelist'),
    subtitle: Text('Coming soon'),
  );
}

/// Sign in / out of AniList and see how sync is doing.
class _AniListTile extends StatelessWidget {
  const _AniListTile();

  @override
  Widget build(BuildContext context) {
    final account = AniListAccount.instance;
    return ListenableBuilder(
      listenable: account,
      builder: (context, _) {
        final theme = Theme.of(context);
        final busy = account.isBusy
            ? const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : null;

        if (account.isSignedIn) {
          final avatar = account.avatar;
          return ListTile(
            leading: CircleAvatar(
              backgroundImage: avatar == null ? null : NetworkImage(avatar),
              child: avatar == null ? const Icon(Icons.person) : null,
            ),
            title: Text(account.userName ?? 'anilist'),
            subtitle: Text(
              account.error ?? 'tracking and stats from your anilist',
              style: account.error == null
                  ? null
                  : TextStyle(color: theme.colorScheme.error),
            ),
            trailing:
                busy ??
                PopupMenuButton<String>(
                  onSelected: (value) =>
                      value == 'sync' ? account.sync() : account.signOut(),
                  itemBuilder: (context) => const [
                    PopupMenuItem(value: 'sync', child: Text('sync now')),
                    PopupMenuItem(value: 'signout', child: Text('sign out')),
                  ],
                ),
          );
        }

        final subtitle = !account.isConfigured
            ? 'this build has no anilist client id '
                  '(build with --dart-define=ANILIST_CLIENT_ID=...)'
            : account.needsReconnect
            ? 'your anilist sign-in expired, connect again'
            : account.error ?? 'track shows and see your stats';
        return ListTile(
          leading: const Icon(Icons.account_circle_outlined),
          title: Text(
            account.needsReconnect ? 'reconnect anilist' : 'connect anilist',
          ),
          subtitle: Text(subtitle),
          trailing:
              busy ??
              FilledButton(
                onPressed: account.isConfigured ? account.signIn : null,
                child: Text(account.needsReconnect ? 'reconnect' : 'sign in'),
              ),
        );
      },
    );
  }
}
