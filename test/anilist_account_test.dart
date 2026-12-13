import 'dart:io';

import 'package:anigen/services/anilist_account.dart';
import 'package:anigen/services/macos_anilist_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;
  MacOSAniListSession session() =>
      MacOSAniListSession(supportDirectory: () async => support);

  setUp(() async {
    support = await Directory.systemTemp.createTemp('anigen-account-');
    addTearDown(() => support.delete(recursive: true));
  });

  test(
    'macOS sign-in survives reopening with owner-only permissions',
    () async {
      final expiry = DateTime.now().add(const Duration(days: 1));
      await session().save('test-token', expiry);
      final file =
          (await support
                  .list(recursive: true)
                  .where((item) => item is File)
                  .single)
              as File;
      expect((await file.stat()).modeString(), 'rw-------');
      expect((await file.parent.stat()).modeString(), 'rwx------');
      expect(await session().read(), (
        token: 'test-token',
        expires: expiry.millisecondsSinceEpoch,
      ));
      await session().save('replacement', null);
      expect(await session().read(), (token: 'replacement', expires: null));
      await file.writeAsString('{');
      expect(await session().read(), isNull);
    },
    skip: !Platform.isMacOS,
  );

  test(
    'macOS rejects expired credentials and signs out without Keychain',
    () async {
      const channel = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await session().save('expired-token', DateTime(2000));
      final account = AniListAccount.forMacTest(session());
      await account.load();
      expect(account.hasLoaded, isTrue);
      expect(account.needsReconnect, isTrue);
      expect(account.isSignedIn, isFalse);
      await account.signOut();
      expect(await session().read(), isNull);
      expect(calls, isEmpty);
    },
    skip: !Platform.isMacOS,
  );
}
