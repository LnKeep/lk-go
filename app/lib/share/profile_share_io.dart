import 'dart:io';
import 'dart:ui';

import 'package:file_selector/file_selector.dart';
import 'package:share_plus/share_plus.dart';

/// iOS refuses the share sheet without a non-zero sharePositionOrigin
/// (PlatformException "sharePositionOrigin: argument must be set" —
/// seen in the field on iPhone, and iPad popovers always needed it).
/// Callers pass the tapped button's rect; this is the fallback.
const Rect _fallbackShareOrigin = Rect.fromLTWH(1, 1, 1, 1);

/// Hands the profile file to the system share sheet
/// (AirDrop, Messages, mail, Files, ...).
Future<void> shareProfileFile(
  String fileName,
  String jsonText, {
  Rect? origin,
}) async {
  final dir = await Directory.systemTemp.createTemp('plcdash');
  final file = File('${dir.path}/$fileName');
  await file.writeAsString(jsonText);
  await Share.shareXFiles([
    XFile(file.path, mimeType: 'application/json'),
  ], sharePositionOrigin: origin ?? _fallbackShareOrigin);
}

/// Hands a plain-text diagnostics report to the system share sheet
/// (mail, messengers, Files, ...).
Future<void> shareDiagnosticsFile(
  String fileName,
  String text, {
  Rect? origin,
}) async {
  final dir = await Directory.systemTemp.createTemp('plcdash');
  final file = File('${dir.path}/$fileName');
  await file.writeAsString(text);
  await Share.shareXFiles([
    XFile(file.path, mimeType: 'text/plain'),
  ], sharePositionOrigin: origin ?? _fallbackShareOrigin);
}

/// Opens the system document picker; returns the file text or null
/// when the user cancels.
Future<String?> pickProfileFile() async {
  const group = XTypeGroup(
    label: 'LineKeeper profile',
    extensions: ['json', 'plcdash'],
    // iOS ignores extensions and requires UTIs.
    uniformTypeIdentifiers: ['public.json', 'public.plain-text'],
  );
  final file = await openFile(acceptedTypeGroups: const [group]);
  if (file == null) return null;
  return file.readAsString();
}

const bool supportsProfileFiles = true;
