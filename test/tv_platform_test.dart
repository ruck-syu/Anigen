import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:anigen/tv/tv_platform.dart';

void main() {
  const forced = bool.fromEnvironment('ANIGEN_TV');
  const channel = MethodChannel('anigen/update');
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    TvPlatform.isTv = false;
  });

  testWidgets(
    'Android uses native TV detection and falls back on failure',
    (tester) async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'isTv');
        return true;
      });
      await TvPlatform.detect();
      expect(TvPlatform.isTv, isTrue);

      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'unavailable');
      });
      await TvPlatform.detect();
      expect(TvPlatform.isTv, forced);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'desktop uses only the development override',
    (tester) async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (_) async {
        calls++;
        return true;
      });
      await TvPlatform.detect();
      expect(TvPlatform.isTv, forced);
      expect(calls, 0);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
