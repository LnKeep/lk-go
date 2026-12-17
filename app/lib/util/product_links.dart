import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

/// Quiet links to the two sister products. Pages open in the external
/// browser; nothing personal is sent — `utm_source=lkgo` only says which app the
/// tap came from.
const String lkOnUrl = 'https://lnkeep.tech/on?utm_source=lkgo';
const String lkUpUrl = 'https://lnkeep.tech/up?utm_source=lkgo';

/// One factual line per product, from what lnkeep.tech says today
/// (site/on and site/up). No prices — the site is the source for those —
/// and no download promise: LK Up is early access only.
const String lkOnName = 'LK On';
const String lkOnLine =
    'Backup touchscreen for the machine. Boots straight into the operator '
    'panel you built here.';

const String lkUpName = 'LK Up';
const String lkUpLine =
    'Free maintenance system (CMMS) that runs on a PC in your plant. '
    'Early access.';

/// The signature of [launchUrl] that matters here.
typedef UrlLauncher = Future<bool> Function(Uri url, {LaunchMode mode});

/// Replaced in tests so no platform channel is needed.
@visibleForTesting
UrlLauncher productLinkLauncher = launchUrl;

/// Opens [url] in the external browser. Returns false when the page could
/// not be opened; a failed tap stays silent (no dialogs, per the roadmap).
Future<bool> openProductPage(String url) async {
  try {
    return await productLinkLauncher(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    );
  } catch (_) {
    return false;
  }
}
