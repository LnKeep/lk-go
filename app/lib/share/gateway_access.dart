/// The one authorised door to a LineKeeper device ("LK On") for feature
/// code. Platform-neutral on purpose (no dart:io), so app state can hold
/// it on every build target.
///
/// A feature that needs the device's alarms, history or explanations asks
/// the device through [authorizedRequest]; the sign-in token stays inside
/// the driver that implements this and never reaches the feature.
library;

/// A request to the device with the sign-in the driver already holds.
typedef GatewayRequester =
    Future<dynamic> Function(String method, String path, {Object? body});

abstract interface class GatewayAccess {
  /// True while the driver holds an accepted sign-in.
  bool get isConnected;

  /// Connects (health check, then the stored sign-in). Same as
  /// `PlcDriver.connect`.
  Future<void> connect();

  String get host;
  int get port;

  /// The device's id from its health answer; null before the first
  /// connect.
  String? get deviceId;

  /// Session-store key of the device's sign-in (`device:<device_id>`).
  String? get sessionKey;

  /// Role of the signed-in session ("viewer", "operator", "engineer").
  String? get role;

  /// One JSON request to the device, authorised. Returns the decoded body
  /// (null when empty). Failures come in the app's terms: a refused token
  /// raises `GatewayAuthException` (and drops the connection), everything
  /// else `GatewayException`. When the connection was dropped earlier the
  /// driver first connects again, so a sign-in made since is found.
  Future<dynamic> authorizedRequest(String method, String path, {Object? body});
}
