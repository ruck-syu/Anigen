import 'dart:io';

import 'package:flutter/material.dart';
import 'package:anigen/services/app_update.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/tv/tv_theme.dart';
import 'package:anigen/tv/widgets/tv_back.dart';
import 'package:anigen/tv/widgets/tv_button.dart';
import 'package:anigen/tv/widgets/tv_catalogue.dart';
import 'package:anigen/tv/widgets/tv_focusable.dart';
import 'package:anigen/tv/widgets/tv_row.dart';
import 'package:anigen/widgets/update_dialog.dart' show openReleasePage;

class TvSettingsScreen extends StatelessWidget {
  const TvSettingsScreen({super.key, this.loadLatest = AppUpdate.latest});
  final Future<AppRelease?> Function() loadLatest;

  static T _next<T>(List<T> choices, T value) =>
      choices[(choices.indexOf(value) + 1) % choices.length];

  @override
  Widget build(BuildContext context) {
    final store = LibraryStore.instance;
    return TvSectionPage(
      title: 'Settings',
      child: ListenableBuilder(
        listenable: whileTvVisible(context, store),
        builder: (context, _) {
          final settings = <(String, Object, VoidCallback)>[
            (
              'Autoplay next episode',
              store.autoplay,
              () => store.setAutoplay(!store.autoplay),
            ),
            (
              'Skip intro',
              store.autoSkipIntro,
              () => store.setAutoSkipIntro(!store.autoSkipIntro),
            ),
            (
              'Skip outro',
              store.autoSkipOutro,
              () => store.setAutoSkipOutro(!store.autoSkipOutro),
            ),
            (
              'Resume where I left off',
              store.resume,
              () => store.setResume(!store.resume),
            ),
            (
              'Seek interval',
              '${store.seekSeconds} seconds',
              () => store.setSeekSeconds(
                _next(LibraryStore.seekChoices, store.seekSeconds),
              ),
            ),
            (
              'Subtitle size',
              store.subtitleSize,
              () => store.setSubtitleSize(
                _next(
                  LibraryStore.subtitleSizes.keys.toList(),
                  store.subtitleSize,
                ),
              ),
            ),
            (
              'Preferred audio',
              store.preferredAudio == 'sub' ? 'Sub' : 'Dub',
              () => store.setPreferredAudio(
                store.preferredAudio == 'sub' ? 'dub' : 'sub',
              ),
            ),
          ];
          return TvRows(
            rows: [
              TvRow(
                id: 'preferences',
                count: settings.length,
                columns: 1,
                itemBuilder: (_, i, node) {
                  final (label, value, change) = settings[i];
                  return TvFocusable(
                    focusNode: node,
                    scale: 1.02,
                    onSelect: change,
                    child: Container(
                      height: 58,
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      decoration: const BoxDecoration(
                        color: panel,
                        borderRadius: TvStyle.radius,
                      ),
                      child: Row(
                        children: [
                          Expanded(child: Text(label, style: TvStyle.label)),
                          if (value is bool) ...[
                            Text(value ? 'On' : 'Off'),
                            const SizedBox(width: 10),
                            Icon(
                              value
                                  ? Icons.toggle_on_rounded
                                  : Icons.toggle_off_rounded,
                              color: value ? accent : muted,
                              size: 38,
                            ),
                          ] else ...[
                            Text('$value'),
                            const SizedBox(width: 10),
                            const Icon(
                              Icons.sync_rounded,
                              size: 22,
                              color: muted,
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
              TvRow(
                id: 'about',
                count: 1,
                title: AppUpdate.currentVersion.isEmpty
                    ? 'About Anigen · Local build'
                    : 'About Anigen · v${AppUpdate.currentVersion}',
                itemBuilder: (_, _, node) => TvButton(
                  label: 'Check for updates',
                  icon: Icons.system_update_alt_rounded,
                  focusNode: node,
                  onSelect: () => showDialog<void>(
                    context: context,
                    barrierDismissible: false,
                    builder: (_) => TvUpdateDialog(loadLatest: loadLatest),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The phone dialog uses touch actions. Keep a stable focus target through
/// every stage while using the same release lookup and verified installer.
class TvUpdateDialog extends StatefulWidget {
  const TvUpdateDialog({
    super.key,
    this.loadLatest = AppUpdate.latest,
    this.canInstall = AppUpdate.canInstall,
    this.download = AppUpdate.download,
    this.install = AppUpdate.install,
  });
  final Future<AppRelease?> Function() loadLatest;
  final Future<bool> Function() canInstall;
  final Future<File> Function(
    AppRelease, {
    ValueChanged<UpdateDownloadProgress>? onStatus,
    UpdateCancelToken? cancelToken,
  })
  download;
  final Future<void> Function(File) install;

  @override
  State<TvUpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<TvUpdateDialog> {
  AppRelease? _release;
  String _message = 'Checking for updates…';
  bool _failed = false;
  bool _busy = false;
  UpdateCancelToken? _cancelToken;

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  void _cancel() {
    _cancelToken?.cancel();
  }

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    setState(() {
      _message = 'Checking for updates…';
      _failed = false;
    });
    try {
      final latest = await widget.loadLatest();
      if (!mounted) return;
      setState(() {
        if (latest == null) {
          _message = 'No release available for this device.';
        } else if (AppUpdate.isNewer(latest)) {
          _release = latest;
          _message = 'Anigen v${latest.version} is available.';
        } else {
          _message = 'Anigen is up to date.';
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _message = 'Couldn’t check for updates.';
        });
      }
    }
  }

  Future<void> _install() async {
    if (_busy) return;
    final release = _release!;
    final token = UpdateCancelToken();
    setState(() {
      _busy = true;
      if (release.canInstall) _cancelToken = token;
      _message = 'Preparing update…';
    });
    try {
      if (!release.canInstall) {
        await openReleasePage(release);
      } else {
        final allowed = await widget.canInstall();
        if (token.isCancelled) throw const UpdateCancelledException();
        if (!mounted) return;
        if (!allowed) {
          _cancelToken = null;
          setState(
            () => _message =
                'Allow Anigen to install apps, then select Update again.',
          );
          await AppUpdate.openInstallSettings();
          return;
        }
        final file = await widget.download(
          release,
          cancelToken: token,
          onStatus: (progress) {
            if (!mounted || token.isCancelled) return;
            final fraction = progress.fraction;
            setState(
              () => _message = switch (progress.stage) {
                UpdateDownloadStage.preparing => 'Preparing update…',
                UpdateDownloadStage.downloading =>
                  fraction == null
                      ? 'Downloading…'
                      : 'Downloading ${(fraction * 100).floor()}%',
                UpdateDownloadStage.verifying => 'Verifying update…',
                UpdateDownloadStage.installing => 'Installing update…',
              },
            );
          },
        );
        if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
        if (token.isCancelled) throw const UpdateCancelledException();
        setState(() {
          _cancelToken = null;
          _message = 'Installing update…';
        });
        await WidgetsBinding.instance.endOfFrame.timeout(
          const Duration(milliseconds: 300),
          onTimeout: () {},
        );
        if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
        await widget.install(file);
      }
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      }
    } on UpdateCancelledException {
      if (mounted) setState(() => _message = 'Download cancelled.');
    } catch (_) {
      if (mounted) {
        setState(() => _message = 'Update failed. Please try again.');
      }
    } finally {
      _cancelToken = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: TvBack(
      enabled: !_busy,
      child: Dialog(
        child: SizedBox(
          width: 520,
          height: 230,
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Updates',
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 12),
                Text(_message, maxLines: 2),
                const Spacer(),
                SizedBox(
                  height: 82,
                  child: TvRows(
                    rows: [
                      TvRow(
                        id: 'update',
                        count: !_busy && (_failed || _release != null) ? 2 : 1,
                        itemKey: (i) => _busy || i == 1 ? 'action' : 'close',
                        itemBuilder: (_, i, node) => _busy
                            ? TvButton(
                                label: _cancelToken == null
                                    ? 'Please wait…'
                                    : 'Cancel',
                                icon: _cancelToken == null
                                    ? Icons.hourglass_top_rounded
                                    : Icons.close_rounded,
                                focusNode: node,
                                onSelect: _cancel,
                              )
                            : i == 0
                            ? TvButton(
                                label: 'Close',
                                focusNode: node,
                                onSelect: () => Navigator.maybePop(context),
                              )
                            : TvButton(
                                label: _failed
                                    ? 'Retry'
                                    : _release!.canInstall
                                    ? 'Update'
                                    : 'View release',
                                primary: true,
                                focusNode: node,
                                onSelect: _failed ? _check : _install,
                              ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
