import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:anigen/services/app_update.dart';
import 'package:anigen/services/playback_controller.dart';
import 'package:anigen/theme.dart';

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

enum ReleaseNoteKind { heading, bullet, paragraph }

@immutable
class ReleaseNoteItem {
  final ReleaseNoteKind kind;
  final String text;
  final int indent;

  /// Optional compact badge extracted from a GitHub PR reference (e.g. `#34`).
  final String? tag;

  const ReleaseNoteItem({
    required this.kind,
    required this.text,
    this.indent = 0,
    this.tag,
  });

  @override
  bool operator ==(Object other) =>
      other is ReleaseNoteItem &&
      other.kind == kind &&
      other.text == text &&
      other.indent == indent &&
      other.tag == tag;

  @override
  int get hashCode => Object.hash(kind, text, indent, tag);
}

final _htmlCommentPattern = RegExp(r'<!--[\s\S]*?-->');
final _headingPattern = RegExp(r'^(#{1,6})\s+(.+?)\s*#*$');
final _whatsChangedTitle = RegExp(r"^what['’]?s\s+changed$");
final _newContributorsTitle = RegExp(r'^new\s+contributors?$');
final _fullChangelogLine = RegExp(
  r'^(?:\*\*|__)?full\s+changelog(?:\*\*|__)?\s*:',
  caseSensitive: false,
);
final _horizontalRule = RegExp(r'^[-*_]{3,}\s*$');
final _installBoilerplate = RegExp(
  r'^\*\*(?:android(?:\s+and\s+android\s+tv)?|windows|macos|linux)(?::\*\*|\*\*:)',
  caseSensitive: false,
);
final _bulletLine = RegExp(r'^(\s*)(?:[-*+]|\d+[.)])\s+(.+)$');
final _prByUrlSuffix = RegExp(
  r'\s+(?:by\s+@[\w-]+(?:\[bot\])?\s+)?in\s+https?://github\.com/[^\s)]+/(?:pull|issues)/(\d+)\s*$',
  caseSensitive: false,
);
final _prParenSuffix = RegExp(r'\s+\(#(\d+)\)\s*$');
final _byAuthorSuffix = RegExp(r'\s+by\s+@[\w-]+(?:\[bot\])?\s*$');

String _normalizeHeadingTitle(String raw) => raw
    .replaceAll('*', '')
    .replaceAll('_', '')
    .trim()
    .toLowerCase()
    .replaceAll(RegExp(r':+$'), '')
    .replaceAll(RegExp(r'\s+'), ' ');

({String text, String? tag}) _extractPrTag(String raw) {
  final byUrl = _prByUrlSuffix.firstMatch(raw);
  if (byUrl != null) {
    final cleaned = raw.substring(0, byUrl.start).trimRight();
    return (text: cleaned, tag: '#${byUrl.group(1)}');
  }
  final paren = _prParenSuffix.firstMatch(raw);
  if (paren != null) {
    final cleaned = raw.substring(0, paren.start).trimRight();
    return (text: cleaned, tag: '#${paren.group(1)}');
  }
  final byAuthor = _byAuthorSuffix.firstMatch(raw);
  if (byAuthor != null) {
    return (text: raw.substring(0, byAuthor.start).trimRight(), tag: null);
  }
  return (text: raw.trim(), tag: null);
}

/// Extracts only the "What's Changed" content from raw GitHub release notes
/// and parses it into structured blocks ready for clean rendering.
List<ReleaseNoteItem> parseWhatsChanged(String rawNotes) {
  final normalized = rawNotes
      .replaceAll(_htmlCommentPattern, '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .trim();
  if (normalized.isEmpty) return const [];

  final allLines = normalized.split('\n');
  int? sectionStart;
  int? sectionLevel;
  for (var i = 0; i < allLines.length; i++) {
    final match = _headingPattern.firstMatch(allLines[i].trim());
    if (match == null) continue;
    if (_whatsChangedTitle.hasMatch(_normalizeHeadingTitle(match.group(2)!))) {
      sectionStart = i + 1;
      sectionLevel = match.group(1)!.length;
      break;
    }
  }

  final selectedLines = <String>[];
  if (sectionStart != null && sectionLevel != null) {
    for (var i = sectionStart; i < allLines.length; i++) {
      final trimmed = allLines[i].trim();
      final heading = _headingPattern.firstMatch(trimmed);
      if (heading != null && heading.group(1)!.length <= sectionLevel) {
        break;
      }
      selectedLines.add(allLines[i]);
    }
  } else {
    var skippingContributors = false;
    var contributorsLevel = 0;
    for (final line in allLines) {
      final trimmed = line.trim();
      final heading = _headingPattern.firstMatch(trimmed);
      if (heading != null) {
        final level = heading.group(1)!.length;
        final title = _normalizeHeadingTitle(heading.group(2)!);
        if (_newContributorsTitle.hasMatch(title)) {
          skippingContributors = true;
          contributorsLevel = level;
          continue;
        }
        if (skippingContributors && level <= contributorsLevel) {
          skippingContributors = false;
        }
      }
      if (skippingContributors) continue;
      if (_installBoilerplate.hasMatch(trimmed)) continue;
      selectedLines.add(line);
    }
  }

  final items = <ReleaseNoteItem>[];
  final paragraphLines = <String>[];

  void flushParagraph() {
    if (paragraphLines.isEmpty) return;
    final joined = paragraphLines.join('\n').trim();
    paragraphLines.clear();
    if (joined.isEmpty) return;
    final extracted = _extractPrTag(joined);
    if (extracted.text.isEmpty) return;
    items.add(
      ReleaseNoteItem(
        kind: ReleaseNoteKind.paragraph,
        text: extracted.text,
        tag: extracted.tag,
      ),
    );
  }

  for (final rawLine in selectedLines) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) {
      flushParagraph();
      continue;
    }
    if (_fullChangelogLine.hasMatch(trimmed) ||
        _horizontalRule.hasMatch(trimmed)) {
      flushParagraph();
      continue;
    }
    final heading = _headingPattern.firstMatch(trimmed);
    if (heading != null) {
      flushParagraph();
      final title = heading.group(2)!.trim();
      if (title.isNotEmpty) {
        items.add(ReleaseNoteItem(kind: ReleaseNoteKind.heading, text: title));
      }
      continue;
    }
    final bullet = _bulletLine.firstMatch(rawLine);
    if (bullet != null) {
      flushParagraph();
      final indent = bullet.group(1)!.length >= 2 ? 1 : 0;
      final extracted = _extractPrTag(bullet.group(2)!.trim());
      if (extracted.text.isNotEmpty) {
        items.add(
          ReleaseNoteItem(
            kind: ReleaseNoteKind.bullet,
            text: extracted.text,
            indent: indent,
            tag: extracted.tag,
          ),
        );
      }
      continue;
    }
    paragraphLines.add(trimmed);
  }
  flushParagraph();
  return items;
}

final _inlineMarkdownPattern = RegExp(
  r'`([^`]+)`'
  r'|\[([^\]]+)\]\((https?://[^)\s]+)\)'
  r'|\*\*([^*]+)\*\*'
  r'|__([^_]+)__'
  r'|~~([^~]+)~~'
  r'|\*([^*]+)\*'
  r'|https?://github\.com/[^\s)]+/(?:pull|issues)/(\d+)',
);

List<InlineSpan> _buildInlineMarkdownSpans(
  String text,
  ThemeData theme,
  TextStyle baseStyle,
) {
  final spans = <InlineSpan>[];
  var cursor = 0;

  for (final match in _inlineMarkdownPattern.allMatches(text)) {
    if (match.start > cursor) {
      spans.add(TextSpan(text: text.substring(cursor, match.start)));
    }
    if (match.group(1) case final code?) {
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainer,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Text(
              code,
              style: baseStyle.copyWith(
                fontFamily: mono,
                fontSize: (baseStyle.fontSize ?? 14) - 1.5,
                height: 1.25,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
        ),
      );
    } else if (match.group(2) case final linkLabel?) {
      spans.add(
        TextSpan(
          text: linkLabel,
          style: baseStyle.copyWith(
            color: theme.colorScheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    } else if (match.group(4) ?? match.group(5) case final bold?) {
      spans.add(
        TextSpan(
          text: bold,
          style: baseStyle.copyWith(fontWeight: FontWeight.w700),
        ),
      );
    } else if (match.group(6) case final strike?) {
      spans.add(
        TextSpan(
          text: strike,
          style: baseStyle.copyWith(decoration: TextDecoration.lineThrough),
        ),
      );
    } else if (match.group(7) case final italic?) {
      spans.add(
        TextSpan(
          text: italic,
          style: baseStyle.copyWith(fontStyle: FontStyle.italic),
        ),
      );
    } else if (match.group(8) case final issueNumber?) {
      spans.add(
        TextSpan(
          text: '#$issueNumber',
          style: baseStyle.copyWith(
            fontFamily: mono,
            fontSize: (baseStyle.fontSize ?? 14) - 1.5,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    cursor = match.end;
  }

  if (cursor < text.length) {
    spans.add(TextSpan(text: text.substring(cursor)));
  }
  return spans;
}

/// Shows what's new, then downloads, verifies, and installs the release on
/// Android, Windows, and macOS (with a fallback link to the release page).
class UpdateDialog extends StatefulWidget {
  final AppRelease release;
  final VoidCallback? onSkip;
  final Future<bool> Function() canInstall;
  final Future<File> Function(
    AppRelease release, {
    void Function(UpdateDownloadProgress status)? onStatus,
    UpdateCancelToken? cancelToken,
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
  UpdateCancelToken? _cancelToken;
  String? _error;
  bool _needsPermission = false;
  bool _busy = false;
  late List<ReleaseNoteItem> _noteItems;

  bool get _installs => widget.release.canInstall;

  @override
  void initState() {
    super.initState();
    _noteItems = parseWhatsChanged(widget.release.notes);
  }

  @override
  void didUpdateWidget(covariant UpdateDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.release.notes != widget.release.notes) {
      _noteItems = parseWhatsChanged(widget.release.notes);
    }
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  void _cancelDownload() {
    final token = _cancelToken;
    if (token == null || token.isCancelled) return;
    if (_progress?.stage == UpdateDownloadStage.installing) return;
    token.cancel();
  }

  Future<void> _update() async {
    if (_busy) return;
    final cancelToken = UpdateCancelToken();
    setState(() {
      _busy = true;
      _cancelToken = cancelToken;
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
      if (!mounted || cancelToken.isCancelled) return;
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
        cancelToken: cancelToken,
        onStatus: (progress) {
          if (mounted && !cancelToken.isCancelled) {
            setState(() => _progress = progress);
          }
        },
      );
      if (!mounted || cancelToken.isCancelled) return;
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
      if (!mounted || cancelToken.isCancelled) return;
      await widget.install(packageFile);
      if (mounted) {
        closed = true;
        Navigator.of(context).pop();
      }
    } on UpdateCancelledException {
      // User cancelled the download; return cleanly to the idle state.
    } catch (e) {
      if (mounted && !cancelToken.isCancelled) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (_cancelToken == cancelToken) _cancelToken = null;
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

  Widget _buildNoteRichText(
    ThemeData theme,
    TextStyle baseStyle,
    ReleaseNoteItem item,
  ) => Text.rich(
    TextSpan(
      style: baseStyle,
      children: [
        ..._buildInlineMarkdownSpans(item.text, theme, baseStyle),
        if (item.tag != null) ...[
          const TextSpan(text: '  '),
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainer,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: theme.colorScheme.outlineVariant),
              ),
              child: Text(
                item.tag!,
                style: TextStyle(
                  fontFamily: mono,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.onSurfaceVariant,
                  height: 1.2,
                ),
              ),
            ),
          ),
        ],
      ],
    ),
  );

  Widget _buildNoteItem(ThemeData theme, ReleaseNoteItem item, bool isFirst) {
    final baseStyle =
        theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurface,
          height: 1.45,
        ) ??
        TextStyle(color: theme.colorScheme.onSurface, height: 1.45);

    switch (item.kind) {
      case ReleaseNoteKind.heading:
        return Padding(
          padding: EdgeInsets.only(top: isFirst ? 0 : 12, bottom: 6),
          child: Text(
            item.text,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurface,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.1,
            ),
          ),
        );
      case ReleaseNoteKind.bullet:
        return Padding(
          padding: EdgeInsets.only(
            left: item.indent * 16.0,
            top: isFirst ? 0 : 8,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 8, right: 10),
                child: Container(
                  width: item.indent == 0 ? 5 : 4,
                  height: item.indent == 0 ? 5 : 4,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: item.indent == 0
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              Expanded(child: _buildNoteRichText(theme, baseStyle, item)),
            ],
          ),
        );
      case ReleaseNoteKind.paragraph:
        return Padding(
          padding: EdgeInsets.only(top: isFirst ? 0 : 8),
          child: _buildNoteRichText(theme, baseStyle, item),
        );
    }
  }

  Widget _buildPrimaryAction(ThemeData theme) {
    final release = widget.release;
    final progress = _progress;
    final primary = theme.colorScheme.primary;
    final onPrimary = theme.colorScheme.onPrimary;

    if (!_busy || progress == null) {
      return SizedBox(
        width: double.infinity,
        child: FilledButton(
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(48),
            shape: const RoundedRectangleBorder(borderRadius: cardRadius),
          ),
          onPressed: _busy ? null : _update,
          child: Text(
            !_installs
                ? 'view release'
                : release.downloadSize > 0
                ? 'update · ${_formatBytes(release.downloadSize, wholeMb: true)}'
                : 'update',
          ),
        ),
      );
    }

    final isDeterminate =
        progress.stage == UpdateDownloadStage.downloading &&
        progress.fraction != null;
    final trackColor = Color.lerp(
      primary,
      theme.brightness == Brightness.dark ? mantle : Colors.black,
      0.72,
    )!;
    final fillColor = isDeterminate ? primary : primary.withValues(alpha: 0.65);

    return ClipRRect(
      borderRadius: cardRadius,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: ColoredBox(
              color: trackColor,
              child: LinearProgressIndicator(
                value: isDeterminate ? progress.fraction : null,
                backgroundColor: Colors.transparent,
                valueColor: AlwaysStoppedAnimation<Color>(fillColor),
                borderRadius: BorderRadius.zero,
                stopIndicatorColor: Colors.transparent,
                trackGap: 0,
              ),
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: 48,
              minWidth: double.infinity,
            ),
            child: Center(
              heightFactor: 1,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                child: Text(
                  _progressLabel(progress),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: onPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: cardRadius,
                  border: Border.all(color: primary.withValues(alpha: 0.45)),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSecondaryActions(
    BuildContext context,
    ThemeData theme, {
    required bool largeText,
  }) {
    final compactStyle = TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      minimumSize: const Size(0, 36),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      foregroundColor: theme.colorScheme.onSurfaceVariant,
      textStyle: theme.textTheme.labelMedium?.copyWith(
        fontWeight: FontWeight.w600,
      ),
    );

    if (_busy) {
      final canCancel = _progress?.stage != UpdateDownloadStage.installing;
      return Center(
        child: TextButton(
          style: compactStyle.copyWith(
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            ),
          ),
          onPressed: canCancel ? _cancelDownload : null,
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.close_rounded, size: 15),
              SizedBox(width: 4),
              Flexible(child: Text('cancel')),
            ],
          ),
        ),
      );
    }

    final actions = <Widget>[
      TextButton(
        style: compactStyle,
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('later'),
      ),
      if (widget.onSkip != null)
        TextButton(
          style: compactStyle,
          onPressed: () {
            widget.onSkip!();
            Navigator.of(context).pop();
          },
          child: const Text('skip version'),
        ),
      if (_installs)
        TextButton(
          style: compactStyle,
          onPressed: () => openReleasePage(widget.release),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: Text('release page')),
              SizedBox(width: 4),
              Icon(Icons.open_in_new_rounded, size: 13),
            ],
          ),
        ),
    ];

    if (largeText) {
      return SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceEvenly,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          runSpacing: 4,
          children: actions,
        ),
      );
    }

    return Row(
      mainAxisAlignment: actions.length == 1
          ? MainAxisAlignment.center
          : MainAxisAlignment.spaceBetween,
      children: [
        for (final action in actions)
          Flexible(
            child: FittedBox(fit: BoxFit.scaleDown, child: action),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final release = widget.release;
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 20;
    final headerWidgets = <Widget>[
      Text(
        'v${release.version} is out',
        style: theme.textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.w800,
          letterSpacing: -0.4,
        ),
      ),
      const SizedBox(height: 4),
      Text(
        AppUpdate.currentVersion.isNotEmpty
            ? 'you have v${AppUpdate.currentVersion}'
            : 'you have a local build',
        style: theme.textTheme.bodySmall?.copyWith(
          fontFamily: mono,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    ];

    final notesList = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < _noteItems.length; i++)
          _buildNoteItem(theme, _noteItems[i], i == 0),
      ],
    );

    final notesBoxDecoration = BoxDecoration(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: cardRadius,
      border: Border.all(color: theme.colorScheme.outlineVariant),
    );

    final content = <Widget>[
      ...headerWidgets,
      if (_needsPermission) ...[
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHigh,
            borderRadius: cardRadius,
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          child: Text(
            'allow anigen to install apps, then come back and tap '
            'update again',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface,
            ),
          ),
        ),
      ],
      if (_error != null) ...[
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: theme.colorScheme.error.withValues(alpha: 0.12),
            borderRadius: cardRadius,
            border: Border.all(
              color: theme.colorScheme.error.withValues(alpha: 0.35),
            ),
          ),
          child: Text(
            _error!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ),
      ],
    ];
    final notes = <Widget>[
      if (_noteItems.isNotEmpty) ...[
        const SizedBox(height: 14),
        Text(
          "WHAT'S CHANGED",
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: notesBoxDecoration,
          child: notesList,
        ),
      ],
    ];
    final actions = <Widget>[
      const SizedBox(height: 16),
      _buildPrimaryAction(theme),
      const SizedBox(height: 8),
      _buildSecondaryActions(context, theme, largeText: largeText),
    ];

    return PopScope(
      canPop: !_busy,
      child: Dialog(
        backgroundColor: theme.colorScheme.surfaceContainer,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 20, 18, 12),
            child: LayoutBuilder(
              builder: (context, bounds) {
                // Keep actions pinned when there is room. On short screens
                // allow the buttons themselves to scroll into view.
                final scrollActions =
                    bounds.maxHeight < (largeText ? 400 : 240);
                final body = SingleChildScrollView(
                  key: ValueKey((_error, _needsPermission)),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ...content,
                      if (scrollActions) ...actions,
                      ...notes,
                    ],
                  ),
                );
                if (scrollActions) return body;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Flexible(child: body),
                    ...actions,
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
