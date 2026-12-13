import 'dart:io';

import 'package:anigen/services/app_update.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
