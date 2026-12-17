import 'dart:typed_data';

/// EtherNet/IP encapsulation layer (EIP spec vol. 2, ch. 2).
/// All multi-byte fields are little-endian.
class EncapCommand {
  static const int nop = 0x0000;
  static const int listIdentity = 0x0063;
  static const int registerSession = 0x0065;
  static const int unregisterSession = 0x0066;
  static const int sendRRData = 0x006F;
  static const int sendUnitData = 0x0070;
}

class EipError implements Exception {
  EipError(this.message);
  final String message;
  @override
  String toString() => 'EipError: $message';
}

/// A 24-byte encapsulation header plus payload.
class EncapPacket {
  EncapPacket({
    required this.command,
    this.sessionHandle = 0,
    this.status = 0,
    Uint8List? data,
  }) : data = data ?? Uint8List(0);

  static const int headerLength = 24;

  final int command;
  final int sessionHandle;
  final int status;
  final Uint8List data;

  Uint8List encode() {
    final bytes = Uint8List(headerLength + data.length);
    final bd = ByteData.sublistView(bytes);
    bd.setUint16(0, command, Endian.little);
    bd.setUint16(2, data.length, Endian.little);
    bd.setUint32(4, sessionHandle, Endian.little);
    bd.setUint32(8, status, Endian.little);
    // Sender context (8 bytes) and options (4 bytes) stay zero.
    bytes.setRange(headerLength, bytes.length, data);
    return bytes;
  }

  /// Decodes one packet from [bytes], which must contain the whole packet.
  static EncapPacket decode(Uint8List bytes) {
    if (bytes.length < headerLength) {
      throw EipError('packet shorter than encapsulation header');
    }
    final bd = ByteData.sublistView(bytes);
    final dataLength = bd.getUint16(2, Endian.little);
    if (bytes.length < headerLength + dataLength) {
      throw EipError('packet truncated: header claims $dataLength data bytes');
    }
    return EncapPacket(
      command: bd.getUint16(0, Endian.little),
      sessionHandle: bd.getUint32(4, Endian.little),
      status: bd.getUint32(8, Endian.little),
      data:
          Uint8List.sublistView(bytes, headerLength, headerLength + dataLength),
    );
  }

  /// Total length of the first complete packet in [bytes],
  /// or null if more bytes are needed.
  static int? packetLength(Uint8List bytes) {
    if (bytes.length < headerLength) return null;
    final dataLength = ByteData.sublistView(bytes).getUint16(2, Endian.little);
    final total = headerLength + dataLength;
    return bytes.length >= total ? total : null;
  }

  static EncapPacket registerSession() {
    final data = Uint8List(4);
    ByteData.sublistView(data)
      ..setUint16(0, 1, Endian.little) // protocol version
      ..setUint16(2, 0, Endian.little); // options flags
    return EncapPacket(command: EncapCommand.registerSession, data: data);
  }

  static EncapPacket unregisterSession(int sessionHandle) => EncapPacket(
      command: EncapCommand.unregisterSession, sessionHandle: sessionHandle);

  /// Wraps a CIP request into SendRRData with a Common Packet Format
  /// of [null address item, unconnected data item].
  static EncapPacket sendRRData(int sessionHandle, Uint8List cip,
      {int timeoutSeconds = 10}) {
    final data = Uint8List(16 + cip.length);
    final bd = ByteData.sublistView(data);
    bd.setUint32(0, 0, Endian.little); // interface handle: CIP
    bd.setUint16(4, timeoutSeconds, Endian.little);
    bd.setUint16(6, 2, Endian.little); // item count
    bd.setUint16(8, 0x0000, Endian.little); // null address item
    bd.setUint16(10, 0, Endian.little);
    bd.setUint16(12, 0x00B2, Endian.little); // unconnected data item
    bd.setUint16(14, cip.length, Endian.little);
    data.setRange(16, data.length, cip);
    return EncapPacket(
        command: EncapCommand.sendRRData,
        sessionHandle: sessionHandle,
        data: data);
  }

  /// Extracts the CIP payload from a SendRRData reply.
  Uint8List unpackSendRRData() {
    if (data.length < 16) {
      throw EipError('SendRRData reply too short (${data.length} bytes)');
    }
    final bd = ByteData.sublistView(data);
    final itemCount = bd.getUint16(6, Endian.little);
    var offset = 8;
    Uint8List? cip;
    for (var i = 0; i < itemCount; i++) {
      if (offset + 4 > data.length) {
        throw EipError('SendRRData reply: truncated CPF item $i');
      }
      final type = bd.getUint16(offset, Endian.little);
      final length = bd.getUint16(offset + 2, Endian.little);
      offset += 4;
      if (offset + length > data.length) {
        throw EipError('SendRRData reply: CPF item $i overruns packet');
      }
      if (type == 0x00B2) {
        cip = Uint8List.sublistView(data, offset, offset + length);
      }
      offset += length;
    }
    if (cip == null) {
      throw EipError('SendRRData reply has no unconnected data item');
    }
    return cip;
  }
}
