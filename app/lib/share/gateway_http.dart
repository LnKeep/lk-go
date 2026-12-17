import 'dart:convert';
import 'dart:io';

import 'gateway_errors.dart';

// The errors live in a platform-neutral file; callers of this helper keep
// importing them from here.
export 'gateway_errors.dart';

/// One JSON request to a LineKeeper gateway. Returns the decoded body
/// (null when it is empty); 401, and a 403 without a `detail.code`, raise
/// [GatewayAuthException]. Any other error status raises
/// [GatewayException] with the gateway's `detail` text — a 4xx that
/// carries a `detail.code` (the device refusing something it understood:
/// `viewer_not_allowed`, `key_local`, `out_of_range`, …) keeps its `code`,
/// message and whole `detail` in the exception and is never an auth
/// failure. An unreachable device raises [GatewayException] too.
/// [answerTimeout] is how long the device may take to answer (a remote
/// pulse that waits out the motion warning needs more than the default).
Future<dynamic> gatewayRequest(
  String method,
  String host,
  int port,
  String path, {
  String? token,
  Object? body,
  Duration answerTimeout = const Duration(seconds: 8),
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  try {
    final req = await client.openUrl(
      method,
      Uri.parse('http://$host:$port$path'),
    );
    if (token != null) req.headers.set('Authorization', 'Bearer $token');
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final res = await req.close().timeout(answerTimeout);
    final text = await res
        .transform(utf8.decoder)
        .join()
        .timeout(answerTimeout);
    if (res.statusCode == 401) {
      throw GatewayAuthException(
        'The device rejected the sign-in.',
        status: 401,
        detail: _errorDetail(text).message,
      );
    }
    final detail = _errorDetail(text);
    // A 403 with a code is a refusal the device explains (release 1:
    // viewer_not_allowed, vpn_read_only; release 2: key_local, …), not a
    // role problem: it goes on as a GatewayException below.
    if (res.statusCode == 403 && detail.code == null) {
      throw GatewayAuthException(
        'This action needs the Administrator role on the device.',
        status: 403,
        detail: detail.message,
      );
    }
    if (res.statusCode >= 400) {
      throw GatewayException(
        detail.message ?? 'HTTP ${res.statusCode}',
        status: res.statusCode,
        code: detail.code,
        retryAfterSeconds: int.tryParse(
          res.headers.value('retry-after')?.trim() ?? '',
        ),
        detailMap: detail.map,
      );
    }
    return text.isEmpty ? null : jsonDecode(text);
  } on SocketException {
    throw GatewayException('Cannot reach the device.');
  } finally {
    client.close(force: true);
  }
}

/// The device's error text: `detail` as a plain string, or the `message`
/// (and `code`) of a structured `detail` object, which is also returned
/// whole as [map]. All null when the body is not JSON or has none.
({String? message, String? code, Map<String, Object?>? map}) _errorDetail(
  String body,
) {
  try {
    final parsed = jsonDecode(body);
    final detail = parsed is Map ? parsed['detail'] : null;
    if (detail is String) return (message: detail, code: null, map: null);
    if (detail is Map) {
      final message = detail['message'];
      final code = detail['code'];
      return (
        message: message is String ? message : null,
        code: code is String ? code : null,
        map: detail.cast<String, Object?>(),
      );
    }
  } catch (_) {}
  return (message: null, code: null, map: null);
}
