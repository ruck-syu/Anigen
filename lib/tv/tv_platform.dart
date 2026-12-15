import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Whether this app instance should use the TV interface.
class TvPlatform {
  static const _forced = bool.fromEnvironment('ANIGEN_TV');
  static const _channel = MethodChannel('anigen/update');

  static bool isTv = _forced;

  /// Reads Android's TV mode unless the build enables the development override.
  static Future<void> detect() async {
    isTv = _forced;
    if (isTv || kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      isTv = await _channel.invokeMethod<bool>('isTv') ?? false;
    } catch (_) {
      // A missing or unavailable native response leaves the default UI active.
    }
  }
}
