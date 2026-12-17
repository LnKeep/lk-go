/// Errors of talking to a LineKeeper device. Platform-neutral on purpose
/// (no dart:io), so app state can recognise them on every build target.
library;

/// Raised for auth failures so the UI can drop the stored session.
/// [status] is the HTTP status behind it: 401 (the token is not accepted
/// any more) or 403 (the role is too low for this action).
class GatewayAuthException implements Exception {
  GatewayAuthException(this.message, {this.status, this.detail});
  final String message;
  final int? status;

  /// The device's own `detail` text when it sent one as a plain string
  /// ("Viewer access is turned off on this device"); null otherwise.
  final String? detail;
  @override
  String toString() => message;
}

class GatewayException implements Exception {
  GatewayException(
    this.message, {
    this.status,
    this.code,
    this.retryAfterSeconds,
    this.detailMap,
  });
  final String message;

  /// HTTP status behind the failure; null for transport problems.
  final int? status;

  /// Machine code of a structured `detail` ("plc_offline", "loading").
  final String? code;

  /// Seconds from a `Retry-After` header (a 429 sign-in lock).
  final int? retryAfterSeconds;

  /// The whole structured `detail` object of the answer (`code`,
  /// `message`, and whatever else the device put there: the remote
  /// control `state`, the `min` and `max` of `out_of_range`); null when
  /// the answer had none.
  final Map<String, Object?>? detailMap;
  @override
  String toString() => message;
}

/// One tag a batch read could not answer. [code] is the device's own:
/// `unknown_tag`, `not_polled`, `no_value`, `unsupported_value`.
class GatewayTagError implements Exception {
  GatewayTagError(this.code);
  final String code;

  String get message => switch (code) {
    'unknown_tag' => 'The device does not know this tag.',
    'not_polled' =>
      'The device does not poll this tag. Pick one of its members.',
    'no_value' =>
      'The device has no value for this tag (its last read failed).',
    'unsupported_value' => 'The device cannot report this value type.',
    _ => 'The device could not read this tag ($code).',
  };

  @override
  String toString() => message;
}

/// True when [error] means the stored session is missing or refused and
/// the user has to sign in to the device again.
bool needsGatewaySignIn(Object? error) =>
    error is GatewayAuthException && error.status == 401;
