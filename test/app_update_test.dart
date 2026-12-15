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
      final release = await AppUpdate.latest(client: client);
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
      final release = await AppUpdate.latest(client: client);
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
    testWidgets('shows every stage and keeps progress below scrollable notes', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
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
          download: (_, {onStatus}) {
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
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value;

      expect(find.text('skip version'), findsNothing);
      await tester.tap(find.byType(FilledButton));
      await tester.pump();
      expect(find.text('preparing download...'), findsOneWidget);
      expect(barValue(), isNull);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).enabled,
        isFalse,
      );
      for (final button in tester.widgetList<TextButton>(
        find.descendant(
          of: find.byType(UpdateDialog),
          matching: find.byType(TextButton),
        ),
      )) {
        expect(button.enabled, isFalse);
      }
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
        tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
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
      install.complete();
      await tester.pumpAndSettle();
      expect(find.byType(UpdateDialog), findsNothing);
    });

    testWidgets(
      'shows bytes without a total and recovers from download errors',
      (tester) async {
        final download = Completer<File>();
        await _showUpdateDialog(
          tester,
          UpdateDialog(
            release: _release,
            canInstall: () async => true,
            download: (_, {onStatus}) {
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
                      download: (_, {onStatus}) {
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
