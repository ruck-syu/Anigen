import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// A version published by the release workflow as a GitHub release.
class AppRelease {
  /// Like 1.6.2, from the v1.6.2 tag.
  final String version;
  final String name;
  final String notes;

  /// The release on GitHub, as a fallback or for manual download.
  final String pageUrl;

  /// The platform installer asset (`.apk`, `.exe`, or `.dmg`).
  final String? downloadUrl;
  final int downloadSize;
  final String? fileName;

  /// The `sha256sum` file published next to the installer, if the release has one.
  final String? sha256Url;

  const AppRelease({
    required this.version,
    required this.name,
    required this.notes,
    required this.pageUrl,
    this.downloadUrl,
    this.downloadSize = 0,
    this.fileName,
    this.sha256Url,
  });

  bool get canInstall => downloadUrl != null;
}

enum UpdateDownloadStage { preparing, downloading, verifying, installing }

@immutable
class UpdateDownloadProgress {
  final UpdateDownloadStage stage;
  final int receivedBytes;

  /// Zero when the installer size is unknown.
  final int totalBytes;

  const UpdateDownloadProgress({
    required this.stage,
    this.receivedBytes = 0,
    this.totalBytes = 0,
  });

  double? get fraction =>
      totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : null;
}

/// Thrown when the user cancels an in-progress update download.
class UpdateCancelledException implements Exception {
  const UpdateCancelledException();

  @override
  String toString() => 'update download cancelled';
}

/// Cooperative cancellation handle for [AppUpdate.download].
class UpdateCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final callbacks = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final cb in callbacks) {
      try {
        cb();
      } catch (_) {}
    }
  }

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

typedef _ShellExecuteWNative =
    IntPtr Function(
      IntPtr hwnd,
      Pointer<Utf16> lpOperation,
      Pointer<Utf16> lpFile,
      Pointer<Utf16> lpParameters,
      Pointer<Utf16> lpDirectory,
      Int32 nShowCmd,
    );
typedef _ShellExecuteWDart =
    int Function(
      int hwnd,
      Pointer<Utf16> lpOperation,
      Pointer<Utf16> lpFile,
      Pointer<Utf16> lpParameters,
      Pointer<Utf16> lpDirectory,
      int nShowCmd,
    );

/// Finds the latest release on GitHub, downloads and verifies the platform
/// asset (SHA-256 when published), and installs it in place on Android,
/// Windows, and macOS.
class AppUpdate {
  /// Published by the release workflow on every release. Served from a
  /// release download link, so GitHub's 60-an-hour API limit doesn't apply.
  static const _manifestUrl =
      'https://github.com/ruck-syu/Anigen/releases/latest/download/latest.json';

  /// Fallback for releases made before `latest.json` existed.
  static const _latestUrl =
      'https://api.github.com/repos/ruck-syu/Anigen/releases/latest';
  static const _releasesUrl = 'https://github.com/ruck-syu/Anigen/releases';
  static const _channel = MethodChannel('anigen/update');
  static const _timeout = Duration(seconds: 15);
  static bool _downloading = false;
  static const _releaseHosts = {
    'github.com',
    'api.github.com',
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
  };
  static final _abiSuffix = RegExp(
    r'-(armeabi(?:-v7a)?|arm64-v8a|x86(?:_64)?|mips(?:64)?|riscv64)\.apk$',
    caseSensitive: false,
  );

  static Uri? _releaseUri(Object? value) {
    final uri = value is String ? Uri.tryParse(value) : null;
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443 ||
        !_releaseHosts.contains(uri.host)) {
      return null;
    }
    return uri;
  }

  static Future<http.StreamedResponse> _get(
    http.Client client,
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    for (var redirects = 0; redirects <= 5; redirects++) {
      final response = await client
          .send(
            http.Request('GET', uri)
              ..followRedirects = false
              ..headers.addAll(headers),
          )
          .timeout(_timeout);
      if (!response.isRedirect) return response;
      final location = response.headers['location'];
      final target = location == null
          ? null
          : _releaseUri(uri.resolve(location).toString());
      if (target == null) throw Exception('invalid release redirect');
      await response.stream.drain<void>().timeout(_timeout);
      uri = target;
    }
    throw Exception('too many release redirects');
  }

  /// This app's version, from `--dart-define=APP_VERSION`. Empty for local
  /// builds.
  static const currentVersion = String.fromEnvironment('APP_VERSION');

  /// Whether [release] is newer than this app. Local builds take any release.
  static bool isNewer(AppRelease release) {
    final current = _parse(currentVersion);
    if (current == null) return true;
    final latest = _parse(release.version)!;
    for (var i = 0; i < 3; i++) {
      if (latest[i] != current[i]) return latest[i] > current[i];
    }
    return false;
  }

  static final _versionPattern = RegExp(r'^v?(\d+)\.(\d+)(?:\.(\d+))?$');

  /// [major, minor, patch], or null if [version] isn't one.
  static List<int>? _parse(String version) {
    final match = _versionPattern.firstMatch(version);
    if (match == null) return null;
    return [for (var i = 1; i <= 3; i++) int.parse(match.group(i) ?? '0')];
  }

  /// Whether updates install from inside the app.
  static bool get isSupported =>
      Platform.isAndroid || Platform.isMacOS || Platform.isWindows;

  /// Whether installing an update restarts the app automatically.
  static bool get restartsOnInstall => Platform.isMacOS || Platform.isWindows;

  /// Whether this build can tell if it's out of date: a release build, on a
  /// platform the workflow publishes.
  static bool get canCheck => currentVersion.isNotEmpty && hasReleases;

  /// Whether the release workflow builds for this platform.
  static bool get hasReleases =>
      Platform.isAndroid || Platform.isMacOS || Platform.isWindows;

  /// Called when the Android system installer gives up, with its reason.
  static void Function(String message)? onInstallFailed;

  static bool _listening = false;

  static void listenForInstallStatus() {
    if (!Platform.isAndroid || _listening || onInstallFailed == null) return;
    _listening = true;

    _channel.setMethodCallHandler((call) async {
      if (call.method != 'installFailed') {
        throw MissingPluginException(call.method);
      }
      try {
        final report = onInstallFailed;
        if (report == null) throw MissingPluginException(call.method);
        final args = Map<String, dynamic>.from(call.arguments as Map);
        report(args['message'] as String? ?? 'the update wasn\'t installed');
      } catch (_) {
        _listening = false;
        rethrow;
      }
    });
    // Native delivers queued failures through the same handler as live ones.
    _channel.invokeMethod<void>('takePendingInstallFailure').catchError((
      Object _,
    ) {
      _listening = false;
    });
  }

  /// The latest release, or null if there isn't one for this platform.
  /// Reads `latest.json` from the latest release and only asks the GitHub API
  /// when that file is missing.
  static Future<AppRelease?> latest({
    @visibleForTesting http.Client? client,
    @visibleForTesting String? platform,
  }) async {
    final httpClient = client ?? http.Client();
    final Map<String, dynamic>? json;
    try {
      json = await _manifest(httpClient) ?? await _apiRelease(httpClient);
    } finally {
      if (client == null) httpClient.close();
    }
    if (json == null) return null;

    final resolvedPlatform =
        platform ??
        (Platform.isAndroid
            ? 'android'
            : Platform.isWindows
            ? 'windows'
            : Platform.isMacOS
            ? 'macos'
            : 'other');
    final abis = resolvedPlatform == 'android'
        ? (await _channel.invokeListMethod<String>('abis') ?? const <String>[])
        : const <String>[];

    return parseRelease(json, platform: resolvedPlatform, androidAbis: abis);
  }

  /// Release assets may be served as binary data. Decode the JSON stream
  /// as UTF-8 regardless of the response Content-Type.
  static Future<List<dynamic>> changelog({http.Client? client}) async {
    final httpClient = client ?? http.Client();
    try {
      try {
        final response = await _get(
          httpClient,
          Uri.parse('$_releasesUrl/latest/download/changelog.json'),
        );
        if (response.statusCode == 200) {
          final data = jsonDecode(
            await response.stream.bytesToString().timeout(_timeout),
          );
          if (data is List) return data;
        } else {
          await response.stream.drain<void>().timeout(_timeout);
        }
      } on Exception {
        // Older releases may lack an asset or contain an invalid manifest.
      }
      final response = await _get(
        httpClient,
        Uri.parse(
          'https://api.github.com/repos/ruck-syu/Anigen/releases?per_page=10',
        ),
        headers: const {'Accept': 'application/vnd.github+json'},
      );
      if (response.statusCode == 403 || response.statusCode == 429) {
        throw Exception(
          'GitHub is rate limiting this network, try again later',
        );
      }
      if (response.statusCode != 200) {
        throw Exception('github returned ${response.statusCode}');
      }
      return jsonDecode(await response.stream.bytesToString().timeout(_timeout))
          as List;
    } finally {
      if (client == null) httpClient.close();
    }
  }

  /// The `latest.json` release manifest, or null if it can't be read.
  static Future<Map<String, dynamic>?> _manifest(http.Client client) async {
    try {
      final response = await _get(client, Uri.parse(_manifestUrl));
      if (response.statusCode != 200) {
        await response.stream.drain<void>().timeout(_timeout);
        return null;
      }
      final body = await response.stream.bytesToString().timeout(_timeout);
      final json = jsonDecode(body);
      return json is Map<String, dynamic> && json['tag_name'] is String
          ? json
          : null;
    } catch (_) {
      return null;
    }
  }

  /// The latest release from the GitHub API, or null if there isn't one.
  static Future<Map<String, dynamic>?> _apiRelease(http.Client client) async {
    final response = await _get(
      client,
      Uri.parse(_latestUrl),
      headers: const {'Accept': 'application/vnd.github+json'},
    );
    if (response.statusCode == 404) return null;
    if (response.statusCode == 403 || response.statusCode == 429) {
      throw Exception('GitHub is rate limiting this network, try again later');
    }
    if (response.statusCode != 200) {
      throw Exception('github answered ${response.statusCode}');
    }
    final body = await response.stream.bytesToString().timeout(_timeout);
    return jsonDecode(body) as Map<String, dynamic>;
  }

  /// Parses a GitHub release JSON payload for [platform] (`android`, `windows`,
  /// or `macos`). Returns null if the release has no compatible installer.
  @visibleForTesting
  static AppRelease? parseRelease(
    Map<String, dynamic> json, {
    required String platform,
    List<String> androidAbis = const [],
  }) {
    // Tags look like v1.6.2; anything else isn't a release we can compare
    final tag = json['tag_name'] as String? ?? '';
    final version = _parse(tag);
    if (version == null) return null;

    final page =
        _releaseUri(json['html_url'])?.toString() ?? '$_releasesUrl/tag/$tag';
    final releaseAssets = [
      for (final asset
          in (json['assets'] as List? ?? const [])
              .whereType<Map<String, dynamic>>())
        if (asset['name'] case final String name)
          (
            rawName: name,
            name: name.toLowerCase(),
            url: _releaseUri(asset['browser_download_url']),
            size: asset['size'] as int? ?? 0,
          ),
    ];
    final assets = [
      for (final asset in releaseAssets)
        if (asset.url case final url?)
          (
            rawName: asset.rawName,
            name: asset.name,
            url: url,
            size: asset.size,
          ),
    ];

    ({String rawName, String name, Uri url, int size})? chosen;
    if (platform == 'android') {
      for (final abi in androidAbis) {
        chosen = assets.where((a) => a.name.endsWith('-$abi.apk')).firstOrNull;
        if (chosen != null) break;
      }
      chosen ??= assets
          .where((a) => a.name.endsWith('.apk') && !_abiSuffix.hasMatch(a.name))
          .firstOrNull;
    } else if (platform == 'windows') {
      chosen =
          assets.where((a) => a.name.endsWith('-setup.exe')).firstOrNull ??
          assets.where((a) => a.name.endsWith('.exe')).firstOrNull;
    } else if (platform == 'macos') {
      chosen = assets.where((a) => a.name.endsWith('.dmg')).firstOrNull;
    } else {
      return null;
    }

    if (chosen == null) return null;

    Uri? checksumUrl;
    final checksumName = '${chosen.name}.sha256';
    final checksum = releaseAssets
        .where((a) => a.name == checksumName)
        .firstOrNull;
    if (checksum != null) {
      checksumUrl = checksum.url;
      if (checksumUrl == null) throw Exception('invalid checksum URL');
    }

    return AppRelease(
      version: version.join('.'),
      name: json['name'] as String? ?? tag,
      notes: (json['body'] as String? ?? '').trim(),
      pageUrl: page,
      downloadUrl: chosen.url.toString(),
      downloadSize: chosen.size,
      fileName: chosen.rawName,
      sha256Url: checksumUrl?.toString(),
    );
  }

  static String _localFileName(AppRelease release) {
    final name = release.fileName?.toLowerCase() ?? '';
    if (name.endsWith('.exe')) return 'anigen-update-setup.exe';
    if (name.endsWith('.dmg')) return 'anigen-update.dmg';
    return 'anigen-update.apk';
  }

  static Future<T> _withCancel<T>(
    Future<T> future,
    UpdateCancelToken? cancelToken,
  ) {
    if (cancelToken == null) return future;
    if (cancelToken.isCancelled) {
      future.ignore();
      return Future<T>.error(const UpdateCancelledException());
    }
    final completer = Completer<T>();
    void onCancel() {
      if (!completer.isCompleted) {
        completer.completeError(const UpdateCancelledException());
      }
    }

    cancelToken.addListener(onCancel);
    future.then(
      (value) {
        cancelToken.removeListener(onCancel);
        if (!completer.isCompleted) completer.complete(value);
      },
      onError: (Object error, StackTrace stackTrace) {
        cancelToken.removeListener(onCancel);
        if (!completer.isCompleted) {
          if (cancelToken.isCancelled) {
            completer.completeError(const UpdateCancelledException());
          } else {
            completer.completeError(error, stackTrace);
          }
        }
      },
    );
    return completer.future;
  }

  static Future<String> _sha256File(
    File file,
    UpdateCancelToken? cancelToken,
  ) async {
    if (cancelToken?.isCancelled == true) {
      throw const UpdateCancelledException();
    }
    final digestSink = _DigestSink();
    final input = sha256.startChunkedConversion(digestSink);
    StreamSubscription<List<int>>? subscription;
    final done = Completer<void>();
    void abort() {
      subscription?.cancel();
      if (!done.isCompleted) {
        done.completeError(const UpdateCancelledException());
      }
    }

    cancelToken?.addListener(abort);
    try {
      subscription = file.openRead().listen(
        (chunk) {
          if (cancelToken?.isCancelled == true) {
            abort();
            return;
          }
          input.add(chunk);
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!done.isCompleted) done.completeError(error, stackTrace);
        },
        onDone: () {
          input.close();
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      await done.future;
      return digestSink.value!.toString();
    } finally {
      cancelToken?.removeListener(abort);
      await subscription?.cancel();
    }
  }

  /// Downloads [release]'s installer, verifies its size and optional SHA-256
  /// checksum, and returns the local file. [onProgress] reports the download
  /// fraction when the size is known. [onStatus] also reports stages and bytes
  /// received when the size is unknown. Pass [cancelToken] to abort an
  /// in-progress download cleanly.
  static Future<File> download(
    AppRelease release, {
    void Function(double progress)? onProgress,
    void Function(UpdateDownloadProgress status)? onStatus,
    UpdateCancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw const UpdateCancelledException();
    }
    final url = _releaseUri(release.downloadUrl);
    if (url == null) throw Exception('invalid update download URL');
    final tempRoot = await getTemporaryDirectory();
    final updateDir = Directory(
      '${tempRoot.path}${Platform.pathSeparator}anigen-update',
    );
    await updateDir.create(recursive: true);
    final file = File(
      '${updateDir.path}${Platform.pathSeparator}${_localFileName(release)}',
    );
    final part = File('${file.path}.part');
    if (_downloading) throw Exception('an update download is already running');
    if (cancelToken?.isCancelled == true) {
      throw const UpdateCancelledException();
    }
    final client = http.Client();
    void closeClient() => client.close();
    cancelToken?.addListener(closeClient);
    _downloading = true;
    try {
      onStatus?.call(
        UpdateDownloadProgress(
          stage: UpdateDownloadStage.preparing,
          totalBytes: release.downloadSize > 0 ? release.downloadSize : 0,
        ),
      );
      final expectedSha256 = await _withCancel(
        _expectedSha256(client, release),
        cancelToken,
      );
      final response = await _withCancel(
        _get(client, url, headers: const {'Accept-Encoding': 'identity'}),
        cancelToken,
      );
      if (response.statusCode != 200) {
        throw Exception('download failed (${response.statusCode})');
      }
      final total = release.downloadSize > 0
          ? release.downloadSize
          : response.contentLength ?? 0;
      final raf = await part.open(mode: FileMode.write);
      var received = 0;
      int? lastReportedBytes;
      final statusInterval = Stopwatch()..start();

      void reportDownload() {
        if (cancelToken?.isCancelled == true) return;
        onStatus?.call(
          UpdateDownloadProgress(
            stage: UpdateDownloadStage.downloading,
            receivedBytes: received,
            totalBytes: total,
          ),
        );
        lastReportedBytes = received;
        statusInterval.reset();
      }

      try {
        StreamSubscription<List<int>>? subscription;
        var pendingWrite = Future<void>.value();
        final done = Completer<void>();
        void abort() {
          subscription?.cancel();
          if (!done.isCompleted) {
            done.completeError(const UpdateCancelledException());
          }
        }

        cancelToken?.addListener(abort);
        try {
          subscription = response.stream
              .timeout(_timeout)
              .listen(
                (chunk) {
                  if (cancelToken?.isCancelled == true) {
                    abort();
                    return;
                  }
                  subscription?.pause();
                  pendingWrite = raf
                      .writeFrom(chunk)
                      .then<void>((_) {
                        if (cancelToken?.isCancelled == true) {
                          abort();
                          return;
                        }
                        received += chunk.length;
                        if (total > 0) {
                          onProgress?.call((received / total).clamp(0.0, 1.0));
                        }
                        if (onStatus != null &&
                            (lastReportedBytes == null ||
                                statusInterval.elapsedMilliseconds >= 50)) {
                          reportDownload();
                        }
                        subscription?.resume();
                      })
                      .catchError((Object error, StackTrace stackTrace) {
                        // A progress callback can also fail while the stream is paused.
                        if (!done.isCompleted) {
                          done.completeError(error, stackTrace);
                        }
                      });
                },
                onError: (Object error, StackTrace stackTrace) {
                  if (!done.isCompleted) {
                    if (cancelToken?.isCancelled == true) {
                      done.completeError(const UpdateCancelledException());
                    } else {
                      done.completeError(error, stackTrace);
                    }
                  }
                },
                onDone: () {
                  pendingWrite.then(
                    (_) {
                      if (!done.isCompleted) done.complete();
                    },
                    onError: (Object error, StackTrace stackTrace) {
                      if (!done.isCompleted) {
                        done.completeError(error, stackTrace);
                      }
                    },
                  );
                },
                cancelOnError: true,
              );
          await done.future;
        } finally {
          cancelToken?.removeListener(abort);
          await subscription?.cancel();
          try {
            await pendingWrite;
          } catch (_) {}
        }
      } finally {
        await raf.close();
      }
      if (cancelToken?.isCancelled == true) {
        throw const UpdateCancelledException();
      }
      if (onStatus != null && lastReportedBytes != received) reportDownload();
      if (total > 0 && received != total) {
        throw Exception('download size did not match the expected size');
      }
      if (expectedSha256 != null) {
        onStatus?.call(
          UpdateDownloadProgress(
            stage: UpdateDownloadStage.verifying,
            receivedBytes: received,
            totalBytes: total,
          ),
        );
        final digest = await _sha256File(part, cancelToken);
        if (digest != expectedSha256) {
          throw Exception('checksum did not match the release');
        }
      }
      if (cancelToken?.isCancelled == true) {
        throw const UpdateCancelledException();
      }
      if (await file.exists()) await file.delete();
      return await part.rename(file.path);
    } catch (_) {
      if (await part.exists()) {
        try {
          await part.delete();
        } catch (_) {}
      }
      if (cancelToken?.isCancelled == true) {
        throw const UpdateCancelledException();
      }
      rethrow;
    } finally {
      cancelToken?.removeListener(closeClient);
      client.close();
      _downloading = false;
    }
  }

  /// The installer's SHA-256 from the release's `.sha256` file, or null for
  /// older releases published without one.
  static Future<String?> _expectedSha256(
    http.Client client,
    AppRelease release,
  ) async {
    if (release.sha256Url == null) return null;
    final url = _releaseUri(release.sha256Url);
    if (url == null) throw Exception('invalid checksum URL');
    final response = await _get(client, url);
    if (response.statusCode != 200) {
      throw Exception('checksum download failed (${response.statusCode})');
    }
    final body = await response.stream.bytesToString().timeout(_timeout);
    // sha256sum writes "<hex>  <file name>"
    final hash = body.trim().split(RegExp(r'\s+')).first.toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
      throw Exception('invalid checksum file');
    }
    return hash;
  }

  /// Whether this platform lets the app start an install without opening
  /// system settings first.
  static Future<bool> canInstall() async {
    if (Platform.isAndroid) {
      return await _channel.invokeMethod<bool>('canInstall') ?? false;
    }
    return Platform.isMacOS || Platform.isWindows;
  }

  static Future<void> openInstallSettings() async {
    if (Platform.isAndroid) {
      await _channel.invokeMethod('openInstallSettings');
    }
  }

  /// Installs a downloaded update package.
  /// - Android: hands the APK to the system installer.
  /// - Windows: launches the Inno Setup installer silently via `ShellExecuteW`
  ///   (handling UAC automatically) and exits so it can replace and relaunch.
  /// - macOS: mounts the DMG, spawns a detached atomic updater script using
  ///   `ditto`, and exits so it replaces the `.app` bundle and relaunches.
  static Future<void> install(File packageFile) async {
    if (Platform.isAndroid) {
      listenForInstallStatus();
      await _channel.invokeMethod('install', {'path': packageFile.path});
      return;
    }
    if (Platform.isWindows) {
      await _installWindows(packageFile);
      return;
    }
    if (Platform.isMacOS) {
      await _installMacOS(packageFile);
      return;
    }
    throw Exception('in-app updates are not supported on this platform');
  }

  static Future<void> _installWindows(File installer) async {
    if (!await installer.exists()) {
      throw Exception('downloaded installer is missing');
    }
    final shell32 = DynamicLibrary.open('shell32.dll');
    final shellExecuteW = shell32
        .lookupFunction<_ShellExecuteWNative, _ShellExecuteWDart>(
          'ShellExecuteW',
        );

    final op = 'open'.toNativeUtf16();
    final file = installer.path.toNativeUtf16();
    final params = '/SILENT /CLOSEAPPLICATIONS /NORESTART /relaunch=1'
        .toNativeUtf16();
    final dir = installer.parent.path.toNativeUtf16();
    try {
      // SW_SHOWNORMAL = 1; return value > 32 indicates success.
      final result = shellExecuteW(0, op, file, params, dir, 1);
      if (result <= 32) {
        if (result == 5) {
          throw Exception('update cancelled or blocked by permissions');
        }
        throw Exception('couldn\'t launch installer (code $result)');
      }
    } finally {
      calloc.free(op);
      calloc.free(file);
      calloc.free(params);
      calloc.free(dir);
    }

    // Release locks on anigen.exe and DLLs so Inno Setup upgrades in place.
    exit(0);
  }

  /// Finds the `.app` bundle to replace on macOS from [resolvedExecutable].
  /// Redirects `/Volumes/...` (running straight from a DMG) and
  /// `/private/var/folders/...` (App Translocation) to `/Applications/Anigen.app`.
  @visibleForTesting
  static String? resolveMacOSAppTarget(String resolvedExecutable) {
    var current = Directory(resolvedExecutable).parent;
    String? appPath;
    while (true) {
      if (current.path.endsWith('.app')) {
        appPath = current.path;
        break;
      }
      final parent = current.parent;
      if (parent.path == current.path) break;
      current = parent;
    }
    if (appPath == null) return null;
    if (appPath.startsWith('/Volumes/') ||
        appPath.startsWith('/private/var/folders/') ||
        appPath.startsWith('/var/folders/')) {
      return '/Applications/Anigen.app';
    }
    return appPath;
  }

  @visibleForTesting
  static String posixShellQuote(String value) =>
      "'${value.replaceAll("'", "'\\''")}'";

  @visibleForTesting
  static String appleScriptQuote(String value) =>
      value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');

  /// Detached POSIX shell script that waits for the running PID to exit,
  /// copies the new `.app` with `ditto`, atomically swaps it with rollback,
  /// detaches the mounted DMG, cleans temp files, and relaunches the app.
  @visibleForTesting
  static const String macOSUpdateScript = r'''#!/bin/sh
set -eu

PID="$1"
SRC_APP="$2"
TARGET_APP="$3"
MOUNT_DIR="$4"
WORK_DIR="$5"
LAUNCH_UID="${6:-}"

TARGET_DIR="$(dirname "$TARGET_APP")"
APP_NAME="$(basename "$TARGET_APP")"
STAGE_APP="$TARGET_DIR/.${APP_NAME}.new.$$"
BACKUP_APP="$TARGET_DIR/.${APP_NAME}.old.$$"

cleanup() {
  rm -rf "$STAGE_APP" 2>/dev/null || true
  if [ -n "$MOUNT_DIR" ] && [ -d "$MOUNT_DIR" ]; then
    /usr/bin/hdiutil detach "$MOUNT_DIR" -force -quiet 2>/dev/null || true
  fi
  if [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ]; then
    rm -rf "$WORK_DIR" 2>/dev/null || true
  fi
}
trap cleanup EXIT

# Wait up to 30 seconds for the current Anigen process to exit.
if [ "$PID" -gt 0 ] 2>/dev/null; then
  i=0
  while kill -0 "$PID" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -ge 150 ]; then
      exit 1
    fi
    sleep 0.2
  done
fi

mkdir -p "$TARGET_DIR"
/usr/bin/ditto "$SRC_APP" "$STAGE_APP"
/usr/bin/xattr -dr com.apple.quarantine "$STAGE_APP" 2>/dev/null || true

if [ -e "$TARGET_APP" ]; then
  mv "$TARGET_APP" "$BACKUP_APP"
fi

if ! mv "$STAGE_APP" "$TARGET_APP"; then
  if [ -e "$BACKUP_APP" ]; then
    mv "$BACKUP_APP" "$TARGET_APP" || true
  fi
  exit 1
fi

rm -rf "$BACKUP_APP" 2>/dev/null || true

if [ -n "$MOUNT_DIR" ] && [ -d "$MOUNT_DIR" ]; then
  /usr/bin/hdiutil detach "$MOUNT_DIR" -force -quiet 2>/dev/null || true
fi

if [ "$(id -u)" -eq 0 ] && [ -n "$LAUNCH_UID" ]; then
  /bin/launchctl asuser "$LAUNCH_UID" /usr/bin/open "$TARGET_APP"
else
  /usr/bin/open "$TARGET_APP"
fi
''';

  static Future<bool> _isDirectoryWritable(Directory dir) async {
    try {
      if (!await dir.exists()) return false;
      final probe = File(
        '${dir.path}/.anigen-write-probe-$pid-${DateTime.now().microsecondsSinceEpoch}',
      );
      await probe.writeAsBytes(const [], flush: true);
      await probe.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _installMacOS(File dmg) async {
    final targetApp = resolveMacOSAppTarget(Platform.resolvedExecutable);
    if (targetApp == null) {
      throw Exception('in-app updates only work from an installed app bundle');
    }

    final workDir = Directory(
      '${dmg.parent.path}/apply-$pid-${DateTime.now().millisecondsSinceEpoch}',
    );
    final mountDir = Directory('${workDir.path}/mnt');
    await mountDir.create(recursive: true);

    var mounted = false;
    Future<void> cleanUpOnError() async {
      if (mounted) {
        try {
          await Process.run('/usr/bin/hdiutil', [
            'detach',
            mountDir.path,
            '-force',
            '-quiet',
          ]);
        } catch (_) {}
      }
      try {
        if (await workDir.exists()) await workDir.delete(recursive: true);
      } catch (_) {}
    }

    try {
      final attach = await Process.run('/usr/bin/hdiutil', [
        'attach',
        '-nobrowse',
        '-readonly',
        '-mountpoint',
        mountDir.path,
        dmg.path,
      ]);
      if (attach.exitCode != 0) {
        final detail = attach.stderr.toString().trim();
        throw Exception(detail.isEmpty ? 'couldn\'t mount disk image' : detail);
      }
      mounted = true;

      Directory? sourceApp;
      await for (final entity in mountDir.list(followLinks: false)) {
        if (entity is Directory && entity.path.endsWith('.app')) {
          final plist = File('${entity.path}/Contents/Info.plist');
          if (await plist.exists()) {
            sourceApp = entity;
            if (entity.path.endsWith('/Anigen.app')) break;
          }
        }
      }
      if (sourceApp == null) {
        throw Exception('disk image did not contain Anigen.app');
      }

      final scriptFile = File('${workDir.path}/apply-update.sh');
      await scriptFile.writeAsString(macOSUpdateScript, flush: true);

      final uidResult = await Process.run('/usr/bin/id', ['-u']);
      final currentUid = uidResult.exitCode == 0
          ? uidResult.stdout.toString().trim()
          : '';

      final targetDir = Directory(targetApp).parent;
      final writable = await _isDirectoryWritable(targetDir);

      if (writable) {
        await Process.start('/bin/sh', [
          scriptFile.path,
          '$pid',
          sourceApp.path,
          targetApp,
          mountDir.path,
          workDir.path,
          currentUid,
        ], mode: ProcessStartMode.detached);
      } else {
        // Non-writable destination (e.g. root-owned /Applications): request
        // elevation via macOS's native Touch ID / password dialog and spawn
        // the updater detached so osascript returns before we exit.
        final shellCmd = [
          '/usr/bin/nohup',
          '/bin/sh',
          posixShellQuote(scriptFile.path),
          '$pid',
          posixShellQuote(sourceApp.path),
          posixShellQuote(targetApp),
          posixShellQuote(mountDir.path),
          posixShellQuote(workDir.path),
          posixShellQuote(currentUid),
          '>/dev/null 2>&1 &',
        ].join(' ');
        final auth = await Process.run('/usr/bin/osascript', [
          '-e',
          'do shell script "${appleScriptQuote(shellCmd)}" '
              'with prompt "Anigen needs administrator permission to update." '
              'with administrator privileges',
        ]);
        if (auth.exitCode != 0) {
          throw Exception('administrator permission is required to update');
        }
      }

      // Let the detached script replace the app bundle and relaunch Anigen.
      exit(0);
    } catch (_) {
      await cleanUpOnError();
      rethrow;
    }
  }
}
