import 'dart:ui';

/// Web demo: no file exchange; the buttons are hidden.
Future<void> shareProfileFile(
  String fileName,
  String jsonText, {
  Rect? origin,
}) async =>
    throw UnsupportedError('Profile files are not supported on this platform');

Future<String?> pickProfileFile() async =>
    throw UnsupportedError('Profile files are not supported on this platform');

Future<void> shareDiagnosticsFile(
  String fileName,
  String text, {
  Rect? origin,
}) async =>
    throw UnsupportedError('File sharing is not supported on this platform');

const bool supportsProfileFiles = false;
