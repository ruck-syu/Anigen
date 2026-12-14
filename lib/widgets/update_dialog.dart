import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:anigen/services/app_update.dart';
import 'package:anigen/services/playback_controller.dart';

/// Tells you, once the app has settled, when a newer release is out.
///
/// Skipping saves the version. Dismissing the dialog allows a reminder on the
/// next launch.
class UpdateNotice {
  UpdateNotice._();

  static const _skippedKey = 'update_skipped_version';
  static bool _checked = false;

  @visibleForTesting
  static void resetForTesting() => _checked = false;

  /// Checks GitHub once per launch and shows a popup for a newer release.
  /// Tests can pass [loadLatest] to check with a simulated release.
  static Future<void> check(
    BuildContext context, {
    Future<AppRelease?> Function()? loadLatest,
  }) async {
    if (_checked || !context.mounted) return;
    if (loadLatest == null && !AppUpdate.canCheck) return;
    final navigator = Navigator.of(context, rootNavigator: true);
    _checked = true;
    final AppRelease? latest;
    try {
      latest = await (loadLatest ?? AppUpdate.latest)();
    } catch (_) {
      // Offline or rate limited; the next launch tries again
      return;
    }
    final release = latest;
    if (release == null || !AppUpdate.isNewer(release)) return;
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
      if (prefs.getString(_skippedKey) == release.version) return;
    } catch (_) {
      // Storage failure shouldn't crash or hide the update check.
    }
    if (!context.mounted || !navigator.mounted) return;
    // Never pop up over active playback (e.g. fullscreen video) or another route.
    if (PlaybackController.instance.isActive ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }

    var skipped = false;
    await showDialog<void>(
      context: navigator.context,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (context) =>
          UpdateDialog(release: release, onSkip: () => skipped = true),
    );
    if (skipped && prefs != null) {
      try {
        await prefs.setString(_skippedKey, release.version);
      } catch (_) {}
    }
  }
}

Future<void> openReleasePage(AppRelease release) =>
    launchUrl(Uri.parse(release.pageUrl), mode: LaunchMode.externalApplication);

/// Shows what's new, then downloads, verifies, and installs the release on
/// Android, Windows, and macOS (with a fallback link to the release page).
class UpdateDialog extends StatefulWidget {
  final AppRelease release;
  final VoidCallback? onSkip;
  final Future<bool> Function() canInstall;
  final Future<File> Function(
    AppRelease release, {
    void Function(UpdateDownloadProgress status)? onStatus,
  })
  download;
  final Future<void> Function(File packageFile) install;

  const UpdateDialog({
    super.key,
    required this.release,
    this.onSkip,
    this.canInstall = AppUpdate.canInstall,
    this.download = AppUpdate.download,
    this.install = AppUpdate.install,
  });

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  UpdateDownloadProgress? _progress;
  String? _error;
  bool _needsPermission = false;
  bool _busy = false;

  bool get _installs => widget.release.canInstall;

  Future<void> _update() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _needsPermission = false;
      _error = null;
      if (_installs) {
        _progress = const UpdateDownloadProgress(
          stage: UpdateDownloadStage.preparing,
        );
      }
    });
    var closed = false;
    try {
      if (!_installs) {
        await openReleasePage(widget.release);
        if (mounted) {
          closed = true;
          Navigator.of(context).pop();
        }
        return;
      }
      final canInstall = await widget.canInstall();
      if (!mounted) return;
      if (!canInstall) {
        // Android wants the "install unknown apps" switch on first
        setState(() {
          _progress = null;
          _needsPermission = true;
        });
        await AppUpdate.openInstallSettings();
        return;
      }
      final packageFile = await widget.download(
        widget.release,
        onStatus: (progress) {
          if (mounted) setState(() => _progress = progress);
        },
      );
      if (!mounted) return;
      setState(() {
        _progress = UpdateDownloadProgress(
          stage: UpdateDownloadStage.installing,
          receivedBytes: _progress?.receivedBytes ?? 0,
          totalBytes: _progress?.totalBytes ?? 0,
        );
      });
      // Paint the installing stage before a desktop installer exits the app,
      // but don't hang if frames are paused (minimized/backgrounded).
      await WidgetsBinding.instance.endOfFrame.timeout(
        const Duration(milliseconds: 300),
        onTimeout: () {},
      );
      if (!mounted) return;
      await widget.install(packageFile);
      if (mounted) {
        closed = true;
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted && !closed) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  static String _formatBytes(int bytes, {bool wholeMb = false}) {
    if (bytes < 1024 * 1024) {
      final kb = (bytes / 1024).round();
      return '${kb < 1 && bytes > 0 ? 1 : kb} KB';
    }
    final mb = bytes / (1024 * 1024);
    return wholeMb
        ? '${mb.toStringAsFixed(0)} MB'
        : '${mb.toStringAsFixed(1)} MB';
  }

  String _progressLabel(UpdateDownloadProgress progress) {
    switch (progress.stage) {
      case UpdateDownloadStage.preparing:
        return 'preparing download...';
      case UpdateDownloadStage.downloading:
        final received = _formatBytes(progress.receivedBytes);
        final fraction = progress.fraction;
        if (fraction == null) return 'downloading · $received';
        final total = _formatBytes(progress.totalBytes);
        final percent = (progress.receivedBytes * 100 ~/ progress.totalBytes)
            .clamp(0, 100);
        return 'downloading $percent% · $received / $total';
      case UpdateDownloadStage.verifying:
        return 'verifying checksum...';
      case UpdateDownloadStage.installing:
        return AppUpdate.restartsOnInstall
            ? 'installing and restarting...'
            : 'installing...';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final release = widget.release;
    final progress = _progress;
    final notesContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          AppUpdate.currentVersion.isNotEmpty
              ? 'you have v${AppUpdate.currentVersion}'
              : 'you have a local build',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (release.notes.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(release.notes, style: theme.textTheme.bodyMedium),
        ],
      ],
    );
    final statusWidgets = <Widget>[
      if (_needsPermission) ...[
        const SizedBox(height: 12),
        const Text(
          'allow anigen to install apps, then come back and tap '
          'update again',
        ),
      ],
      if (progress != null) ...[
        const SizedBox(height: 16),
        LinearProgressIndicator(
          value: progress.stage == UpdateDownloadStage.downloading
              ? progress.fraction
              : null,
        ),
        const SizedBox(height: 6),
        Text(_progressLabel(progress), style: theme.textTheme.bodySmall),
      ],
      if (_error != null) ...[
        const SizedBox(height: 12),
        Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
      ],
    ];
    final compact =
        MediaQuery.sizeOf(context).height < 520 ||
        MediaQuery.textScalerOf(context).scale(14) > 22;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text('v${release.version} is out'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480, maxHeight: 360),
          child: compact
              ? SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [notesContent, ...statusWidgets],
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: SingleChildScrollView(child: notesContent)),
                    ...statusWidgets,
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('later'),
          ),
          if (widget.onSkip != null && !_busy)
            TextButton(
              onPressed: () {
                widget.onSkip!();
                Navigator.of(context).pop();
              },
              child: const Text('skip version'),
            ),
          if (_installs && !_busy)
            TextButton(
              onPressed: () => openReleasePage(release),
              child: const Text('release page'),
            ),
          FilledButton(
            onPressed: _busy ? null : _update,
            child: Text(
              !_installs
                  ? 'view release'
                  : release.downloadSize > 0
                  ? 'update · ${_formatBytes(release.downloadSize, wholeMb: true)}'
                  : 'update',
            ),
          ),
        ],
      ),
    );
  }
}
