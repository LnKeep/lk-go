import 'dart:convert';
import 'dart:io';

/// Version prefix of the link payload format.
const String _prefix = '1.';

/// Extracts the profile document JSON from an import link.
///
/// Returns null when the URL carries no recognizable payload; throws
/// [FormatException] when a payload is present but cannot be decoded.
String? profileJsonFromLink(String url) {
  final uri = Uri.tryParse(url);
  final fragment = uri?.fragment ?? '';
  if (!fragment.startsWith(_prefix)) return null;
  final body = fragment.substring(_prefix.length);
  try {
    final bytes = base64Url.decode(base64.normalize(body));
    return utf8.decode(gzip.decode(bytes));
  } catch (_) {
    throw const FormatException(
      'This link does not hold a readable machine profile.',
    );
  }
}

/// Builds the fragment for a profile document — the inverse of
/// [profileJsonFromLink], used by tests to prove the round trip.
String linkFragmentForProfileJson(String json) {
  final packed = base64Url.encode(gzip.encode(utf8.encode(json)));
  return _prefix + packed.replaceAll('=', '');
}
