import 'package:flutter/services.dart';

/// Incoming machine-profile links (universal link or the `linekeeper://`
/// scheme), forwarded by the iOS scene delegate over a method channel.
class ImportLinks {
  static const MethodChannel _channel = MethodChannel('linekeeper/import_link');

  /// The link the app was launched with, if any. Asked once at startup;
  /// the native side clears it after answering.
  static Future<String?> initialLink() async {
    try {
      return await _channel.invokeMethod<String>('getInitialLink');
    } on MissingPluginException {
      return null; // tests and platforms without the native side
    } on PlatformException {
      return null;
    }
  }

  /// Links arriving while the app is already running.
  static void listen(void Function(String url) onLink) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'link') {
        final url = call.arguments;
        if (url is String) onLink(url);
      }
    });
  }
}
