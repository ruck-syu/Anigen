import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anigen/services/app_update.dart';
import 'package:anigen/widgets/update_dialog.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _release = AppRelease(
  version: '999.0.0',
  name: 'Anigen v999.0.0',
  notes: 'One-click updates everywhere',
  pageUrl: 'https://github.com/ruck-syu/Anigen/releases/tag/v999.0.0',
  downloadUrl: 'https://github.com/ruck-syu/Anigen/releases/download/app.dmg',
);

Future<void> _showUpdateDialog(WidgetTester tester, UpdateDialog dialog) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (context) => dialog,
          ),
          child: const Text('open update dialog'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open update dialog'));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final sampleReleaseJson = <String, dynamic>{
    'tag_name': 'v1.7.0',
    'name': 'Anigen v1.7.0',
    'body': 'One-click updates everywhere',
    'html_url': 'https://github.com/ruck-syu/Anigen/releases/tag/v1.7.0',
    'assets': [
      {
        'name': 'Anigen-v1.7.0-arm64-v8a.apk',
        'browser_download_url':
            'https://github.com/ruck-syu/Anigen/releases/download/v1.7.0/Anigen-v1.7.0-arm64-v8a.apk',
        'size': 25000000,
      },
      {
        'name': 'Anigen-v1.7.0-arm64-v8a.apk.sha256',
        'browser_download_url':
            'https://github.com/ruck-syu/Anigen/releases/download/v1.7.0/Anigen-v1.7.0-arm64-v8a.apk.sha256',
        'size': 96,
      },
      {
        'name': 'Anigen-v1.7.0-armeabi-v7a.apk',
        'browser_download_url':
            'https://github.com/ruck-syu/Anigen/releases/download/v1.7.0/Anigen-v1.7.0-armeabi-v7a.apk',
        'size': 23000000,
      },
      {
        'name': 'Anigen-v1.7.0-armeabi-v7a.apk.sha256',
        'browser_download_url':
            'https://github.com/ruck-syu/Anigen/releases/download/v1.7.0/Anigen-v1.7.0-armeabi-v7a.apk.sha256',
        'size': 98,
      },
      {
        'name': 'Anigen-v1.7.0-windows-x64-setup.exe',
        'browser_download_url':
            'https://github.com/ruck-syu/Anigen/releases/download/v1.7.0/Anigen-v1.7.0-windows-x64-setup.exe',
        'size': 32000000,
      },
      {
        'name': 'Anigen-v1.7.0-windows-x64-setup.exe.sha256',
        'browser_download_url':
            'https://github.com/ruck-syu/Anigen/releases/download/v1.7.0/Anigen-v1.7.0-windows-x64-setup.exe.sha256',
        'size': 102,
      },
      {
        'name': 'Anigen-v1.7.0-macos.dmg',
        'browser_download_url':
            'https://github.com/ruck-syu/Anigen/releases/download/v1.7.0/Anigen-v1.7.0-macos.dmg',
        'size': 45000000,
      },
      {
        'name': 'Anigen-v1.7.0-macos.dmg.sha256',
        'browser_download_url':
            'https://github.com/ruck-syu/Anigen/releases/download/v1.7.0/Anigen-v1.7.0-macos.dmg.sha256',
        'size': 92,
      },
    ],
  };

  group('AppUpdate.parseRelease', () {
    test(
      'selects platform asset and matching sha256 on Android, Windows, macOS',
      () {
        final android = AppUpdate.parseRelease(
          sampleReleaseJson,
          platform: 'android',
          androidAbis: ['arm64-v8a'],
        );
        expect(android, isNotNull);
        expect(android!.version, '1.7.0');
        expect(android.canInstall, isTrue);
        expect(android.fileName, 'Anigen-v1.7.0-arm64-v8a.apk');
        expect(android.downloadSize, 25000000);
        expect(android.sha256Url, endsWith('.apk.sha256'));

        final windows = AppUpdate.parseRelease(
          sampleReleaseJson,
          platform: 'windows',
        );
        expect(windows, isNotNull);
        expect(windows!.canInstall, isTrue);
        expect(windows.fileName, 'Anigen-v1.7.0-windows-x64-setup.exe');
        expect(windows.downloadSize, 32000000);
        expect(windows.sha256Url, endsWith('.exe.sha256'));

        final macos = AppUpdate.parseRelease(
          sampleReleaseJson,
          platform: 'macos',
        );
        expect(macos, isNotNull);
        expect(macos!.canInstall, isTrue);
        expect(macos.fileName, 'Anigen-v1.7.0-macos.dmg');
        expect(macos.downloadSize, 45000000);
        expect(macos.sha256Url, endsWith('.dmg.sha256'));
      },
    );

    test(
      'selects the 32-bit APK and checksum when only armeabi-v7a is supported',
      () {
        final release = AppUpdate.parseRelease(
          sampleReleaseJson,
          platform: 'android',
          androidAbis: ['armeabi-v7a'],
        );
        expect(release?.fileName, 'Anigen-v1.7.0-armeabi-v7a.apk');
        expect(
          release?.sha256Url,
          endsWith('/Anigen-v1.7.0-armeabi-v7a.apk.sha256'),
        );
      },
    );

    test('still works on older releases without desktop sha256 files', () {
      final legacy = {
        ...sampleReleaseJson,
        'assets': [
          {
            'name': 'Anigen-v1.6.0-macos.dmg',
            'browser_download_url':
                'https://github.com/ruck-syu/Anigen/releases/download/v1.6.0/Anigen-v1.6.0-macos.dmg',
            'size': 40000000,
          },
        ],
      };
      final macos = AppUpdate.parseRelease(legacy, platform: 'macos');
      expect(macos, isNotNull);
      expect(macos!.canInstall, isTrue);
      expect(macos.sha256Url, isNull);
    });

    test('rejects untrusted hosts and missing platform assets', () {
      final untrusted = {
        ...sampleReleaseJson,
        'assets': [
          {
            'name': 'Anigen-v1.7.0-macos.dmg',
            'browser_download_url': 'https://evil.example.com/Anigen.dmg',
            'size': 123,
          },
        ],
      };
      expect(AppUpdate.parseRelease(untrusted, platform: 'macos'), isNull);
      expect(
        AppUpdate.parseRelease({
          ...sampleReleaseJson,
          'assets': const [],
        }, platform: 'windows'),
        isNull,
      );
    });
  });

  group('AppUpdate.latest', () {
    const manifestPath =
        '/ruck-syu/Anigen/releases/latest/download/latest.json';
    const apiPath = '/repos/ruck-syu/Anigen/releases/latest';

    test('reads latest.json without calling the GitHub API', () async {
      final requested = <String>[];
      final client = MockClient((request) async {
        requested.add(request.url.toString());
        if (request.url.path == manifestPath) {
          return http.Response(jsonEncode(sampleReleaseJson), 200);
        }
        return http.Response('rate limited', 403);
      });
      final release = await AppUpdate.latest(client: client, platform: 'macos');
      expect(release?.version, '1.7.0');
      expect(requested.where((u) => u.contains('api.github.com')), isEmpty);
    });

    test('falls back to the API when latest.json is missing', () async {
      final client = MockClient((request) async {
        if (request.url.path == apiPath) {
          return http.Response(jsonEncode(sampleReleaseJson), 200);
        }
        return http.Response('Not Found', 404);
      });
      final release = await AppUpdate.latest(client: client, platform: 'macos');
      expect(release?.version, '1.7.0');
    });

    test('explains a rate-limited fallback', () async {
      final client = MockClient(
        (request) async => request.url.path == apiPath
            ? http.Response('rate limited', 403)
            : http.Response('Not Found', 404),
      );
      expect(
        AppUpdate.latest(client: client),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('rate limiting'),
          ),
        ),
      );
    });
  });

  group('changelog', () {
    const notes = '更新 → What’s changed – épisode';
    final bytes = utf8.encode(
      jsonEncode([
        {'body': notes},
      ]),
    );
    test(
      'binary release assets preserve Unicode without calling the API',
      () async {
        final result = await AppUpdate.changelog(
          client: MockClient((request) async {
            expect(request.url.path, endsWith('/changelog.json'));
            return http.Response.bytes(
              bytes,
              200,
              headers: {'content-type': 'application/octet-stream'},
            );
          }),
        );
        expect(result.single['body'], notes);
      },
    );

    test('invalid assets fall back to the releases API', () async {
      final result = await AppUpdate.changelog(
        client: MockClient((request) async {
          if (request.url.host == 'github.com') return http.Response('{}', 200);
          expect(request.url.host, 'api.github.com');
          return http.Response.bytes(bytes, 200);
        }),
      );
      expect(result.single['body'], notes);
    });

    for (final code in [403, 429]) {
      test(
        'reports rate limiting when the asset is missing and API returns $code',
        () async {
          final client = MockClient(
            (request) async => http.Response(
              '',
              request.url.host == 'github.com' ? 404 : code,
            ),
          );
          await expectLater(
            AppUpdate.changelog(client: client),
            throwsA(predicate((e) => e.toString().contains('rate limiting'))),
          );
        },
      );
    }
  });

  test(
    'download reports first and final bytes and verifies the checksum',
    () async {
      final temp = await Directory.systemTemp.createTemp('anigen-update-test-');
      addTearDown(() => temp.delete(recursive: true));
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        pathProvider,
        (call) async => temp.path,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));

      final release = AppRelease(
        version: _release.version,
        name: _release.name,
        notes: _release.notes,
        pageUrl: _release.pageUrl,
        downloadUrl: _release.downloadUrl,
        sha256Url: '${_release.downloadUrl}.sha256',
      );
      const bytes = [1, 2, 3, 4, 5];
      final statuses = <UpdateDownloadProgress>[];
      final fractions = <double>[];
      final file = await http.runWithClient(
        () => AppUpdate.download(
          release,
          onProgress: fractions.add,
          onStatus: statuses.add,
        ),
        () => MockClient.streaming((request, _) async {
          expect(statuses.single.stage, UpdateDownloadStage.preparing);
          if (request.url.toString() == release.sha256Url) {
            final checksum = '${sha256.convert(bytes)}  app.dmg';
            return http.StreamedResponse(Stream.value(checksum.codeUnits), 200);
          }
          expect(request.url.toString(), release.downloadUrl);
          return http.StreamedResponse(
            Stream.fromIterable([
              bytes.take(2).toList(),
              bytes.skip(2).toList(),
            ]),
            200,
            contentLength: bytes.length,
          );
        }),
      );

      expect(await file.readAsBytes(), bytes);
      expect(fractions, [0.4, 1.0]);
      final downloads = statuses.where(
        (s) => s.stage == UpdateDownloadStage.downloading,
      );
      expect(downloads.map((s) => s.receivedBytes), [2, 5]);
      expect(downloads.map((s) => s.totalBytes), [5, 5]);
      expect(statuses.last.stage, UpdateDownloadStage.verifying);
      expect(statuses.last.receivedBytes, bytes.length);
    },
  );

  for (final stage in [
    'checksum request',
    'installer request',
    'verification',
  ]) {
    test(
      'cancelling during $stage releases the download and cleans up',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'anigen-update-test-',
        );
        addTearDown(() => temp.delete(recursive: true));
        const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          pathProvider,
          (call) async => temp.path,
        );
        addTearDown(
          () => messenger.setMockMethodCallHandler(pathProvider, null),
        );

        final release = AppRelease(
          version: _release.version,
          name: _release.name,
          notes: _release.notes,
          pageUrl: _release.pageUrl,
          downloadUrl: _release.downloadUrl,
          sha256Url: '${_release.downloadUrl}.sha256',
        );
        const bytes = [1, 2, 3, 4, 5];
        final token = UpdateCancelToken();
        final pending = Completer<http.StreamedResponse>();
        final requestStarted = Completer<void>();
        final download = http.runWithClient(
          () => AppUpdate.download(
            release,
            cancelToken: token,
            onStatus: (status) {
              if (status.stage == UpdateDownloadStage.verifying) {
                // Cancel after the file reader has registered its listener.
                scheduleMicrotask(token.cancel);
              }
            },
          ),
          () => MockClient.streaming((request, _) async {
            final checksum = request.url.toString() == release.sha256Url;
            if (stage ==
                (checksum ? 'checksum request' : 'installer request')) {
              requestStarted.complete();
              return pending.future;
            }
            return http.StreamedResponse(
              Stream.value(
                checksum ? sha256.convert(bytes).toString().codeUnits : bytes,
              ),
              200,
            );
          }),
        );
        if (stage != 'verification') {
          await requestStarted.future.timeout(const Duration(seconds: 5));
          token.cancel();
        }
        await expectLater(
          download.timeout(const Duration(seconds: 5)),
          throwsA(isA<UpdateCancelledException>()),
        );
        if (requestStarted.isCompleted) {
          pending.complete(http.StreamedResponse(const Stream.empty(), 500));
        }
        expect(Directory('${temp.path}/anigen-update').listSync(), isEmpty);
        final retry = await http.runWithClient(
          () => AppUpdate.download(_release),
          () => MockClient((_) async => http.Response.bytes(bytes, 200)),
        );
        expect(await retry.readAsBytes(), bytes);
      },
    );
  }

  test(
    'download can be cancelled mid-stream, cleans up .part, and allows retry',
    () async {
      final temp = await Directory.systemTemp.createTemp('anigen-cancel-test-');
      addTearDown(() => temp.delete(recursive: true));
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        pathProvider,
        (call) async => temp.path,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));

      final controller = StreamController<List<int>>();
      final token = UpdateCancelToken();
      final downloadFuture = http.runWithClient(
        () => AppUpdate.download(
          _release,
          cancelToken: token,
          onStatus: (status) {
            if (status.stage == UpdateDownloadStage.downloading) {
              token.cancel();
            }
          },
        ),
        () => MockClient.streaming((request, _) async {
          controller.add([1, 2, 3]);
          return http.StreamedResponse(
            controller.stream,
            200,
            contentLength: 100,
          );
        }),
      );

      await expectLater(
        downloadFuture,
        throwsA(isA<UpdateCancelledException>()),
      );
      await controller.close();

      final updateDir = Directory('${temp.path}/anigen-update');
      expect(
        updateDir.listSync().where((e) => e.path.endsWith('.part')),
        isEmpty,
      );

      // A subsequent download runs cleanly after cancellation.
      const retryBytes = [9, 8, 7];
      final retried = await http.runWithClient(
        () => AppUpdate.download(_release),
        () => MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            Stream.value(retryBytes),
            200,
            contentLength: retryBytes.length,
          ),
        ),
      );
      expect(await retried.readAsBytes(), retryBytes);
    },
  );

  test(
    'throwing progress callbacks release the download and allow retry',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'anigen-callback-test-',
      );
      addTearDown(() => temp.delete(recursive: true));
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        pathProvider,
        (call) async => temp.path,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));

      const bytes = [1, 2, 3];
      final failure = StateError('progress failed');
      Future<File> download({bool progress = false, bool status = false}) =>
          http
              .runWithClient(
                () => AppUpdate.download(
                  _release,
                  onProgress: progress ? (_) => throw failure : null,
                  onStatus: (event) {
                    if (status &&
                        event.stage == UpdateDownloadStage.downloading) {
                      throw failure;
                    }
                  },
                ),
                () => MockClient.streaming(
                  (_, _) async => http.StreamedResponse(
                    Stream.value(bytes),
                    200,
                    contentLength: bytes.length,
                  ),
                ),
              )
              .timeout(const Duration(seconds: 5));

      await expectLater(download(progress: true), throwsA(same(failure)));
      await expectLater(download(status: true), throwsA(same(failure)));
      expect(Directory('${temp.path}/anigen-update').listSync(), isEmpty);
      expect(await (await download()).readAsBytes(), bytes);
    },
  );

  group('parseWhatsChanged', () {
    test(
      'extracts only the Whats Changed section and cleans GitHub PR lines',
      () {
        const body = '''
**Android:** the `arm64-v8a` APK, for 64-bit phones and tablets.
**Windows:** run the `setup.exe`. SmartScreen may warn.
**macOS:** open the `.dmg` and drag Anigen to Applications.


## What's Changed
* Performance, update progress/popup, scraper host primitives, and QoL improvements by @ruck-syu in https://github.com/ruck-syu/Anigen/pull/34
* Added **Android TV** support with `armeabi-v7a` builds (#35)


## New Contributors
* @alice made their first contribution in https://github.com/ruck-syu/Anigen/pull/35

**Full Changelog**: https://github.com/ruck-syu/Anigen/compare/v1.6.7...v1.6.8
''';

        final items = parseWhatsChanged(body);
        expect(items, const [
          ReleaseNoteItem(
            kind: ReleaseNoteKind.bullet,
            text:
                'Performance, update progress/popup, scraper host primitives, and QoL improvements',
            tag: '#34',
          ),
          ReleaseNoteItem(
            kind: ReleaseNoteKind.bullet,
            text: 'Added **Android TV** support with `armeabi-v7a` builds',
            tag: '#35',
          ),
        ]);
      },
    );

    test('returns empty when release only has install instructions', () {
      const body = '''
**Android and Android TV:** use the `arm64-v8a` APK.
**Windows:** run the `setup.exe`.
**macOS:** open the `.dmg`.

**Full Changelog**: https://github.com/ruck-syu/Anigen/compare/v1.6.6...v1.6.7
''';
      expect(parseWhatsChanged(body), isEmpty);
    });

    test('preserves subheadings and nested bullets inside Whats Changed', () {
      const body = '''
## What's Changed
### Features
* First feature by @user in https://github.com/ruck-syu/Anigen/pull/10
  - Nested detail
### Fixes
- Fixed a crash
''';
      expect(parseWhatsChanged(body), const [
        ReleaseNoteItem(kind: ReleaseNoteKind.heading, text: 'Features'),
        ReleaseNoteItem(
          kind: ReleaseNoteKind.bullet,
          text: 'First feature',
          tag: '#10',
        ),
        ReleaseNoteItem(
          kind: ReleaseNoteKind.bullet,
          text: 'Nested detail',
          indent: 1,
        ),
        ReleaseNoteItem(kind: ReleaseNoteKind.heading, text: 'Fixes'),
        ReleaseNoteItem(kind: ReleaseNoteKind.bullet, text: 'Fixed a crash'),
      ]);
    });
  });

  group('UpdateNotice', () {
    const skippedKey = 'update_skipped_version';

    setUp(() {
      UpdateNotice.resetForTesting();
      SharedPreferences.setMockInitialValues({});
    });
    tearDown(UpdateNotice.resetForTesting);

    Future<BuildContext> launchContext(WidgetTester tester) async {
      const home = Scaffold(body: Text('home'));
      await tester.pumpWidget(const MaterialApp(home: home));
      return tester.element(find.byWidget(home));
    }

    testWidgets(
      'launch shows one popup and later allows a reminder next launch',
      (tester) async {
        final context = await launchContext(tester);
        final latest = Completer<AppRelease>();
        var requests = 0;
        Future<AppRelease> loadLatest() {
          requests++;
          return latest.future;
        }

        final launch = UpdateNotice.check(context, loadLatest: loadLatest);
        await UpdateNotice.check(context, loadLatest: loadLatest);
        latest.complete(_release);
        await tester.pumpAndSettle();
        await UpdateNotice.check(context, loadLatest: loadLatest);
        expect(requests, 1);
        expect(find.byType(UpdateDialog), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
        expect(find.text('v${_release.version} is out'), findsOneWidget);

        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        expect(find.byType(UpdateDialog), findsOneWidget);
        await tester.tap(find.text('later'));
        await tester.pumpAndSettle();
        await launch;
        expect(find.byType(UpdateDialog), findsNothing);
        expect(
          (await SharedPreferences.getInstance()).getString(skippedKey),
          isNull,
        );

        await UpdateNotice.check(context, loadLatest: loadLatest);
        expect(requests, 1);
        UpdateNotice.resetForTesting();
        final nextLaunch = UpdateNotice.check(context, loadLatest: loadLatest);
        await tester.pumpAndSettle();
        expect(find.byType(UpdateDialog), findsOneWidget);
        await tester.tap(find.text('later'));
        await tester.pumpAndSettle();
        await nextLaunch;
      },
    );

    testWidgets('skip version persists across launches', (tester) async {
      final context = await launchContext(tester);
      final launch = UpdateNotice.check(
        context,
        loadLatest: () async => _release,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('skip version'));
      await tester.pumpAndSettle();
      await launch;
      expect(find.byType(UpdateDialog), findsNothing);
      expect(
        (await SharedPreferences.getInstance()).getString(skippedKey),
        _release.version,
      );
    });

    testWidgets('a previously skipped version does not open a popup', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({skippedKey: _release.version});
      final context = await launchContext(tester);
      await UpdateNotice.check(context, loadLatest: () async => _release);
      await tester.pumpAndSettle();
      expect(find.byType(UpdateDialog), findsNothing);
    });

    testWidgets('a network failure stays quiet and does not re-fetch', (
      tester,
    ) async {
      final context = await launchContext(tester);
      var requests = 0;
      await UpdateNotice.check(
        context,
        loadLatest: () async {
          requests++;
          throw Exception('offline');
        },
      );
      await UpdateNotice.check(
        context,
        loadLatest: () async {
          requests++;
          return _release;
        },
      );
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(find.byType(UpdateDialog), findsNothing);
    });

    testWidgets('does not pop up on top of another root route', (tester) async {
      final context = await launchContext(tester);
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('fullscreen')),
        ),
      );
      await tester.pumpAndSettle();
      await UpdateNotice.check(context, loadLatest: () async => _release);
      await tester.pumpAndSettle();
      expect(find.byType(UpdateDialog), findsNothing);
    });
  });

  group('UpdateDialog', () {
    testWidgets(
      'formats only Whats Changed and keeps action buttons horizontal',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        const githubBody = '''
**Android:** the `arm64-v8a` APK, for 64-bit phones and tablets.
**Windows:** run the `setup.exe`.
**macOS:** open the `.dmg` and drag Anigen to Applications.

## What's Changed
* Faster startup and **cleaner** updater UI by @ruck-syu in https://github.com/ruck-syu/Anigen/pull/34

## New Contributors
* @someone made their first contribution

**Full Changelog**: https://github.com/ruck-syu/Anigen/compare/v1.6.7...v1.6.8
''';
        await _showUpdateDialog(
          tester,
          UpdateDialog(
            release: AppRelease(
              version: _release.version,
              name: _release.name,
              notes: githubBody,
              pageUrl: _release.pageUrl,
              downloadUrl: _release.downloadUrl,
              downloadSize: 45 * 1024 * 1024,
            ),
            onSkip: () {},
          ),
        );

        expect(find.text("WHAT'S CHANGED"), findsOneWidget);
        expect(find.textContaining('Faster startup'), findsOneWidget);
        expect(find.text('#34'), findsOneWidget);
        // Install boilerplate, contributors, and raw GitHub URLs are hidden.
        expect(find.textContaining('SmartScreen'), findsNothing);
        expect(find.textContaining('setup.exe'), findsNothing);
        expect(find.textContaining('New Contributors'), findsNothing);
        expect(find.textContaining('Full Changelog'), findsNothing);
        expect(find.textContaining('https://github.com'), findsNothing);

        // Secondary buttons sit on a single horizontal row, not stacked.
        final laterCenter = tester.getCenter(find.text('later'));
        final skipCenter = tester.getCenter(find.text('skip version'));
        final releaseCenter = tester.getCenter(find.text('release page'));
        expect(skipCenter.dy, closeTo(laterCenter.dy, 2.0));
        expect(releaseCenter.dy, closeTo(laterCenter.dy, 2.0));
        expect(skipCenter.dx, greaterThan(laterCenter.dx));
        expect(releaseCenter.dx, greaterThan(skipCenter.dx));
      },
    );

    testWidgets(
      'turns the update button into a pinned progress bar across every stage',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 440));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        const mb = 1024 * 1024;
        final download = Completer<File>();
        final install = Completer<void>();
        late void Function(UpdateDownloadProgress) report;
        final package = File('app.dmg');
        await _showUpdateDialog(
          tester,
          UpdateDialog(
            release: AppRelease(
              version: _release.version,
              name: _release.name,
              notes: 'Release notes\n' * 100,
              pageUrl: _release.pageUrl,
              downloadUrl: _release.downloadUrl,
              downloadSize: 45 * mb,
            ),
            canInstall: () async => true,
            download: (_, {onStatus, cancelToken}) {
              report = onStatus!;
              return download.future;
            },
            install: (file) {
              expect(file, package);
              return install.future;
            },
          ),
        );

        double? barValue() => tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value;

        expect(find.text('skip version'), findsNothing);
        final updateRect = tester.getRect(find.byType(FilledButton));
        await tester.tap(find.byType(FilledButton));
        await tester.pump();
        expect(find.text('preparing download...'), findsOneWidget);
        expect(barValue(), isNull);
        // The progress bar replaces the update button in-place.
        expect(find.byType(FilledButton), findsNothing);
        final progressRect = tester.getRect(
          find.byType(LinearProgressIndicator),
        );
        expect(progressRect.width, closeTo(updateRect.width, 2.0));
        expect(progressRect.height, greaterThanOrEqualTo(48.0));

        // Cancel button is enabled while downloading/preparing.
        final cancelButton = tester.widget<TextButton>(
          find.widgetWithText(TextButton, 'cancel'),
        );
        expect(cancelButton.enabled, isTrue);

        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(find.byType(UpdateDialog), findsOneWidget);

        report(
          UpdateDownloadProgress(
            stage: UpdateDownloadStage.downloading,
            receivedBytes: (18.9 * mb).round(),
            totalBytes: 45 * mb,
          ),
        );
        await tester.pump();
        final label = find.text('downloading 41% · 18.9 MB / 45.0 MB');
        final notes = find.byType(SingleChildScrollView);
        expect(barValue(), closeTo(0.42, 0.001));
        expect(
          tester.getTopLeft(label).dy,
          greaterThan(tester.getBottomLeft(notes).dy),
        );
        final beforeScroll = tester.getRect(label);
        await tester.drag(notes, const Offset(0, -200));
        await tester.pump();
        expect(
          tester
              .state<ScrollableState>(find.byType(Scrollable))
              .position
              .pixels,
          greaterThan(0),
        );
        expect(tester.getRect(label), beforeScroll);

        report(
          const UpdateDownloadProgress(
            stage: UpdateDownloadStage.verifying,
            receivedBytes: 45 * mb,
            totalBytes: 45 * mb,
          ),
        );
        await tester.pump();
        expect(find.text('verifying checksum...'), findsOneWidget);
        expect(barValue(), isNull);

        download.complete(package);
        await tester.pump();
        expect(
          find.text(
            AppUpdate.restartsOnInstall
                ? 'installing and restarting...'
                : 'installing...',
          ),
          findsOneWidget,
        );
        expect(barValue(), isNull);
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, 'cancel'))
              .enabled,
          isFalse,
        );
        install.complete();
        await tester.pumpAndSettle();
        expect(find.byType(UpdateDialog), findsNothing);
      },
    );

    testWidgets(
      'cancel stops an in-progress download cleanly and lets the user retry',
      (tester) async {
        var installCalled = false;
        var attempts = 0;
        await _showUpdateDialog(
          tester,
          UpdateDialog(
            release: _release,
            canInstall: () async => true,
            download: (_, {onStatus, cancelToken}) {
              attempts++;
              final completer = Completer<File>();
              cancelToken?.addListener(() {
                if (!completer.isCompleted) {
                  completer.completeError(const UpdateCancelledException());
                }
              });
              onStatus!(
                const UpdateDownloadProgress(
                  stage: UpdateDownloadStage.downloading,
                  receivedBytes: 5 * 1024 * 1024,
                  totalBytes: 20 * 1024 * 1024,
                ),
              );
              return completer.future;
            },
            install: (_) async => installCalled = true,
          ),
        );

        await tester.tap(find.byType(FilledButton));
        await tester.pump();
        expect(find.text('downloading 25% · 5.0 MB / 20.0 MB'), findsOneWidget);
        expect(find.text('cancel'), findsOneWidget);

        await tester.tap(find.text('cancel'));
        await tester.pumpAndSettle();

        expect(attempts, 1);
        expect(installCalled, isFalse);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.byType(FilledButton), findsOneWidget);
        expect(find.text('update download cancelled'), findsNothing);
        expect(find.text('later'), findsOneWidget);

        await tester.tap(find.text('later'));
        await tester.pumpAndSettle();
        expect(find.byType(UpdateDialog), findsNothing);
      },
    );

    for (final height in [280.0, 360.0]) {
      testWidgets(
        'long errors leave retry and later reachable at height $height',
        (tester) async {
          await tester.binding.setSurfaceSize(Size(640, height));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          var attempts = 0;
          await _showUpdateDialog(
            tester,
            UpdateDialog(
              release: _release,
              canInstall: () async => true,
              download: (_, {onStatus, cancelToken}) async {
                attempts++;
                throw Exception('network failure ' * 100);
              },
            ),
          );
          for (var attempt = 1; attempt <= 2; attempt++) {
            final update = find.byType(FilledButton);
            await tester.ensureVisible(update);
            await tester.tap(update);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            expect(attempts, attempt);
            expect(find.textContaining('network failure'), findsOneWidget);
          }
          await tester.ensureVisible(find.text('later'));
          await tester.tap(find.text('later'));
          await tester.pumpAndSettle();
          expect(find.byType(UpdateDialog), findsNothing);
        },
      );
    }

    testWidgets(
      'shows bytes without a total and recovers from download errors',
      (tester) async {
        final download = Completer<File>();
        await _showUpdateDialog(
          tester,
          UpdateDialog(
            release: _release,
            canInstall: () async => true,
            download: (_, {onStatus, cancelToken}) {
              onStatus!(
                UpdateDownloadProgress(
                  stage: UpdateDownloadStage.downloading,
                  receivedBytes: (12.4 * 1024 * 1024).round(),
                ),
              );
              return download.future;
            },
            install: (_) async => fail('installation must wait for download'),
          ),
        );
        await tester.tap(find.byType(FilledButton));
        await tester.pump();
        expect(find.text('downloading · 12.4 MB'), findsOneWidget);
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator),
              )
              .value,
          isNull,
        );
        download.completeError(Exception('download interrupted'));
        await tester.pumpAndSettle();
        expect(find.text('download interrupted'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).enabled,
          isTrue,
        );
        await tester.tap(find.text('later'));
        await tester.pumpAndSettle();
        expect(find.byType(UpdateDialog), findsNothing);
      },
    );

    testWidgets(
      'does not overflow on narrow screens at 2x text scale during download',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final download = Completer<File>();
        late void Function(UpdateDownloadProgress) report;
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2.0)),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => UpdateDialog(
                      release: AppRelease(
                        version: _release.version,
                        name: _release.name,
                        notes: 'Long changelog entry\n' * 30,
                        pageUrl: _release.pageUrl,
                        downloadUrl: _release.downloadUrl,
                        downloadSize: 45 * 1024 * 1024,
                      ),
                      onSkip: () {},
                      canInstall: () async => true,
                      download: (_, {onStatus, cancelToken}) {
                        report = onStatus!;
                        return download.future;
                      },
                      install: (_) async {},
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(FilledButton));
        await tester.pump();
        report(
          const UpdateDownloadProgress(
            stage: UpdateDownloadStage.downloading,
            receivedBytes: 40 * 1024,
            totalBytes: 512 * 1024,
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('downloading 7% · 40 KB / 512 KB'), findsOneWidget);
        download.complete(File('app.dmg'));
        await tester.pumpAndSettle();
      },
    );
  });

  group('macOS updater helpers', () {
    test(
      'resolves installed bundle paths and redirects DMG/translocated launches',
      () {
        expect(
          AppUpdate.resolveMacOSAppTarget(
            '/Applications/Anigen.app/Contents/MacOS/anigen',
          ),
          '/Applications/Anigen.app',
        );
        expect(
          AppUpdate.resolveMacOSAppTarget(
            '/Users/alice/Applications/Anigen.app/Contents/MacOS/anigen',
          ),
          '/Users/alice/Applications/Anigen.app',
        );
        expect(
          AppUpdate.resolveMacOSAppTarget(
            '/Volumes/Anigen/Anigen.app/Contents/MacOS/anigen',
          ),
          '/Applications/Anigen.app',
        );
        expect(
          AppUpdate.resolveMacOSAppTarget(
            '/private/var/folders/aa/bb/T/AppTranslocation/123/d/Anigen.app/Contents/MacOS/anigen',
          ),
          '/Applications/Anigen.app',
        );
        expect(
          AppUpdate.resolveMacOSAppTarget('/usr/local/bin/anigen'),
          isNull,
        );
      },
    );

    test('quotes shell and AppleScript strings safely', () {
      expect(
        AppUpdate.posixShellQuote("/Users/o'reilly/My Apps/Anigen.app"),
        "'/Users/o'\\''reilly/My Apps/Anigen.app'",
      );
      expect(
        AppUpdate.appleScriptQuote(r'echo "hi" \ path'),
        r'echo \"hi\" \\ path',
      );
    });

    test(
      'swaps a mock .app bundle atomically and cleans up staging files',
      () async {
        final root = await Directory.systemTemp.createTemp('anigen-upd-test-');
        try {
          final appsDir = Directory('${root.path}/Apps')..createSync();
          final workDir = Directory('${root.path}/work')..createSync();
          final srcApp = Directory('${root.path}/src/Anigen.app')
            ..createSync(recursive: true);
          File('${srcApp.path}/Contents/version.txt')
            ..createSync(recursive: true)
            ..writeAsStringSync('2.0.0');

          final targetApp = Directory('${appsDir.path}/Anigen.app')
            ..createSync(recursive: true);
          File('${targetApp.path}/Contents/version.txt')
            ..createSync(recursive: true)
            ..writeAsStringSync('1.0.0');

          // Replace /usr/bin/open with a marker write so the test doesn't launch a GUI app
          final marker = File('${root.path}/relaunched.txt');
          final testScript = AppUpdate.macOSUpdateScript.replaceAll(
            '/usr/bin/open "\$TARGET_APP"',
            'printf "%s" "\$TARGET_APP" > ${AppUpdate.posixShellQuote(marker.path)}',
          );
          final scriptFile = File('${workDir.path}/apply.sh')
            ..writeAsStringSync(testScript);

          final result = await Process.run('/bin/sh', [
            scriptFile.path,
            '0',
            srcApp.path,
            targetApp.path,
            '',
            workDir.path,
            '',
          ]);
          expect(result.exitCode, 0, reason: result.stderr.toString());

          expect(
            File('${targetApp.path}/Contents/version.txt').readAsStringSync(),
            '2.0.0',
          );
          expect(marker.readAsStringSync(), targetApp.path);
          expect(workDir.existsSync(), isFalse);
          expect(appsDir.listSync().map((e) => e.path).toList(), [
            targetApp.path,
          ]);
        } finally {
          if (root.existsSync()) root.deleteSync(recursive: true);
        }
      },
      skip: !Platform.isMacOS,
    );
  });
}
