import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/share/link_codec.dart';

/// The fixtures are real converter output: tests/fixtures/hmi/ftview of the
/// gateway repo run through `tools/hmi_import.py --format profile`, and the
/// link the site builds from that document (gzip + base64url in the URL
/// fragment). They prove the site → app hand-off end to end.
void main() {
  final fixtures = Directory('test/fixtures');
  final docText = File(
    '${fixtures.path}/hmi_import_ftview.plcdash.json',
  ).readAsStringSync();
  final linkText = File(
    '${fixtures.path}/hmi_import_ftview.link.txt',
  ).readAsStringSync();

  test('converter document parses into an equipment profile', () {
    final profile = profileFromShareJson(docText);
    expect(profile.name, 'MainScreen.xml');
    expect(profile.plcs, hasLength(1));
    expect(
      profile.plcs.single.host,
      isEmpty,
      reason: 'the engineer fills the PLC address in on the phone',
    );
    expect(profile.panel, isNotEmpty);
    expect(
      profile.widgets,
      isEmpty,
      reason: 'an HMI project describes a panel, not a dashboard',
    );
    final kinds = profile.panel.map((w) => w.kind.name).toSet();
    expect(kinds.contains('pulse'), isTrue);
  });

  test('link fixture decodes to the same document', () {
    final json = profileJsonFromLink(linkText.trim());
    expect(json, isNotNull);
    expect(jsonDecode(json!), jsonDecode(docText));
  });

  test('browser-encoded link (CompressionStream) decodes too', () {
    // Fixture produced by the exact gzipBase64Url the site converter runs;
    // browsers emit different gzip bytes than python, the codec must not care.
    final browserLink = File(
      '${fixtures.path}/hmi_import_ftview.link.browser.txt',
    ).readAsStringSync();
    final json = profileJsonFromLink(browserLink.trim());
    expect(json, isNotNull);
    expect(jsonDecode(json!), jsonDecode(docText));
  });

  test('custom-scheme variant decodes too', () {
    final fragment = Uri.parse(linkText.trim()).fragment;
    final json = profileJsonFromLink('linekeeper://i#$fragment');
    expect(json, isNotNull);
    expect(jsonDecode(json!), jsonDecode(docText));
  });

  test('encode/decode round trip', () {
    final fragment = linkFragmentForProfileJson(docText);
    final json = profileJsonFromLink('https://linekeeper.net/i#$fragment');
    expect(json, docText);
  });

  test('links without a payload are ignored, damaged payloads throw', () {
    expect(profileJsonFromLink('https://linekeeper.net/i'), isNull);
    expect(profileJsonFromLink('https://linekeeper.net/i#'), isNull);
    expect(profileJsonFromLink('https://linekeeper.net/other#2.abc'), isNull);
    expect(
      () => profileJsonFromLink('https://linekeeper.net/i#1.%%%'),
      throwsFormatException,
    );
    expect(
      () => profileJsonFromLink('https://linekeeper.net/i#1.aGVsbG8'),
      throwsFormatException,
      reason: 'valid base64 but not gzip',
    );
  });
}
