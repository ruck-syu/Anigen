import 'dart:convert';
import 'dart:io';

import 'package:anigen/providers/anilist_client.dart';
import 'package:anigen/services/anilist_account.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/services/macos_anilist_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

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

  test('entries reflect sync, save, delete, sign-out and expiry', () async {
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Map<String, Object> entry(int id, int updatedAt) => {
      'id': id + 100,
      'media': {'id': id},
      'status': 'CURRENT',
      'updatedAt': updatedAt,
    };

    var unauthorized = false;
    final httpClient = MockClient((request) async {
      if (unauthorized) return http.Response('', 401);
      final query = (jsonDecode(request.body) as Map)['query'] as String;
      final data = switch (query) {
        final query when query.contains('Viewer') => {
          'Viewer': {'id': 1},
        },
        final query when query.contains('MediaListCollection') => {
          'MediaListCollection': {
            'lists': [
              {
                'entries': [entry(1, 4), entry(2, 5)],
              },
            ],
          },
        },
        final query when query.contains('SaveMediaListEntry') => {
          'SaveMediaListEntry': entry(1, 6),
        },
        final query when query.contains('DeleteMediaListEntry') => {
          'DeleteMediaListEntry': {'deleted': true},
        },
        _ => throw StateError('Unexpected query: $query'),
      };
      return http.Response(jsonEncode({'data': data}), 200);
    });
    addTearDown(httpClient.close);
    final client = AniListClient.forTesting(httpClient)..accessToken = 'token';
    final account = AniListAccount.forMacTest(session(), client: client);
    addTearDown(account.dispose);
    Iterable<int?> ids() =>
        account.entries.map((entry) => entry.title.anilistId);

    expect(account.entries, isEmpty);
    await account.sync();
    expect(ids(), [2, 1]);
    account.entries.clear();
    expect(ids(), [2, 1]);

    const title = LibraryTitle(title: 'First', anilistId: 1);
    expect(
      await account.saveEntry(title, status: 'CURRENT', progress: 0, score: 0),
      isTrue,
    );
    expect(ids(), [1, 2]);
    expect(await account.deleteEntry(title), isTrue);
    expect(ids(), [2]);

    await account.signOut();
    expect(account.entries, isEmpty);
    client.accessToken = 'new token';
    await account.sync();
    expect(ids(), [2, 1]);
    unauthorized = true;
    await account.sync();
    expect(account.needsReconnect, isTrue);
    expect(account.entries, isEmpty);
  });
}
