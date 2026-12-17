import 'dart:typed_data';

import '../cip/message_router.dart';
import '../eip/session.dart';
import 'device_params.dart';

/// Read-only client for any EtherNet/IP device: identity comes from
/// ListIdentity (the scan already has it); manually mapped parameters
/// read with Get Attribute Single, one per request — the same discipline
/// the drive monitor proved on tiny CIP servers. Never writes.
class CipDeviceClient implements CipDeviceMonitor {
  CipDeviceClient(this.host, {int tcpPort = 44818})
      : _session = EipSession(host, port: tcpPort);

  final String host;
  final EipSession _session;

  @override
  bool get isConnected => _session.isConnected;

  @override
  Future<void> connect() => _session.connect();

  @override
  Future<void> close() => _session.close();

  /// One mapped parameter's decoded value.
  @override
  Future<Object> readParam(CipParamSpec spec) async {
    final reply = await _session.sendRRData(CipRequest.getAttributeSingle(
        spec.classCode, spec.instance, spec.attribute));
    final response =
        CipResponse.parse(reply).checked(context: 'parameter ${spec.name}');
    return decodeCipParam(
        Uint8List.fromList(response.data), spec.type, spec.scale);
  }
}
