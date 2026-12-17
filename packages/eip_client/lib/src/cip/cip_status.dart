/// CIP general status codes and the error type used across the package.
class CipError implements Exception {
  CipError(this.status, this.extendedStatus, [String? context])
      : message = '${describe(status)}${context == null ? '' : ' ($context)'}';

  /// An error raised locally (bad arguments, unsupported type), not by the PLC.
  CipError.client(this.message)
      : status = -1,
        extendedStatus = const [];

  final int status;
  final List<int> extendedStatus;
  final String message;

  static String describe(int status) =>
      _general[status] ??
      'CIP general status 0x${status.toRadixString(16).padLeft(2, '0')}';

  static const Map<int, String> _general = {
    0x00: 'success',
    0x01: 'connection failure',
    0x02: 'resource unavailable',
    0x03: 'invalid parameter value',
    0x04: 'path segment error (tag not found?)',
    0x05: 'path destination unknown (tag not found)',
    0x06: 'partial transfer (reply too large — use fragmented read)',
    0x07: 'connection lost',
    0x08: 'service not supported',
    0x09: 'invalid attribute value',
    0x0A: 'attribute list error',
    0x0B: 'already in requested mode/state',
    0x0C: 'object state conflict',
    0x0D: 'object already exists',
    0x0E: 'attribute not settable',
    0x0F: 'privilege violation',
    0x10: 'device state conflict (controller mode forbids this)',
    0x11: 'reply data too large',
    0x13: 'not enough data',
    0x14: 'attribute not supported',
    0x15: 'too much data',
    0x1A: 'bridge request too large',
    0x1B: 'bridge response too large',
    0x1C: 'attribute list shortage',
    0x1E: 'embedded service error',
    0x20: 'invalid parameter',
    0x26: 'invalid path size',
  };

  @override
  String toString() => 'CipError: $message';
}
