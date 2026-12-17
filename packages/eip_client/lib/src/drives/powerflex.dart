import 'dart:typed_data';

import '../cip/cip_status.dart';
import '../cip/message_router.dart';
import '../eip/session.dart';
import 'drive_profile.dart';

/// Polls one drive. Own short-lived session per monitor screen; closed
/// on dispose.
class PowerFlexClient implements DriveMonitor {
  PowerFlexClient(this.host,
      {this.profile = const PowerFlex520Profile(), int tcpPort = 44818})
      : _session = EipSession(host, port: tcpPort);

  final String host;

  @override
  final DriveProfile profile;

  final EipSession _session;

  /// Index of the access strategy that worked last; a fallback costs
  /// exactly one wasted request for the connection lifetime.
  int _accessIndex = 0;

  @override
  bool get isConnected => _session.isConnected;

  @override
  Future<void> connect() => _session.connect();

  @override
  Future<void> close() => _session.close();

  /// One parameter's raw reply bytes, via the profile's access strategies
  /// (Get Attribute Single, instance = parameter number).
  Future<Uint8List> readParameter(int number) async {
    final strategies = profile.access;
    if (strategies.isEmpty) {
      throw CipError.client('${profile.family} has no parameter access path');
    }
    CipError? lastError;
    for (var attempt = 0; attempt < strategies.length; attempt++) {
      final index = (_accessIndex + attempt) % strategies.length;
      final strategy = strategies[index];
      try {
        final reply = await _session.sendRRData(CipRequest.getAttributeSingle(
            strategy.classCode, number, strategy.attribute));
        final response = CipResponse.parse(reply)
            .checked(context: 'drive parameter $number');
        if (response.data.isEmpty) {
          throw CipError.client('drive parameter $number reply is empty');
        }
        _accessIndex = index;
        return response.data;
      } on CipError catch (error) {
        lastError = error;
      }
    }
    throw lastError ??
        CipError.client('no access path served parameter $number');
  }

  /// Reads the profile's display parameters. Parameters go one at a
  /// time — small round-trips keep the drive's tiny CIP server happy.
  @override
  Future<DriveReading> read() async {
    final raw = <int, Uint8List>{};
    for (final number in profile.parameters) {
      raw[number] = await readParameter(number);
    }
    return profile.decode(raw);
  }
}
