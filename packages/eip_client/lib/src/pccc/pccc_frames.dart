/// PCCC command framing for Execute PCCC (CIP service 0x4B on class 0x67).
///
/// One frame skeleton serves every legacy Allen-Bradley family (DF1
/// protocol manual 1770-6.5.16):
///
///     request = requestor_id(7) + CMD + STS(0) + TNS(2 LE) + FNC + data
///     reply   = requestor_id(7) + CMD|0x40 + STS + TNS(2 LE) [+EXT_STS] + data
///
/// The requestor id is fixed: length byte (counts itself) + 2-byte vendor
/// 'LK' + 4-byte serial — identical to the LineKeeper gateway, so golden
/// frames match across both codebases.
library;

import 'dart:typed_data';

/// A PCCC-level failure: a bad frame or a non-zero STS from the processor.
class PcccError implements Exception {
  PcccError(this.message);

  final String message;

  @override
  String toString() => 'PcccError: $message';
}

/// Requestor id: 07 'L' 'K' 00 00 00 00 (length byte counts itself).
const List<int> pcccRequestorId = [0x07, 0x4C, 0x4B, 0x00, 0x00, 0x00, 0x00];

/// CMD for the protected-typed and word-range read/write commands.
const int pcccCmdReadWrite = 0x0F;

/// CMD for diagnostic commands (processor status, CMD 0x06).
const int pcccCmdDiagnostic = 0x06;

/// DF1 STS error texts, keyed by the high nibble that matters in practice.
const Map<int, String> pcccStsText = {
  0x10: 'illegal command or format',
  0x20: 'host cannot communicate with the module',
  0x30: 'remote node is missing/down',
  0x40: 'hardware fault',
  0x50: 'addressing problem or memory protect',
  0x60: 'function not allowed in current mode',
  0x70: 'processor is in Program mode',
  0x80: 'compatibility mode file missing',
  0x90: 'remote node cannot buffer command',
  0xB0: 'remote node problem due to download',
  0xC0: 'cannot execute due to active IPBs',
  0xF0: 'error in the extended status byte',
};

/// Rolling transaction number: wraps at 0xFFFF and never returns 0.
class PcccTransactions {
  PcccTransactions([int start = 0x0000]) : _tns = start & 0xFFFF;

  int _tns;

  int next() {
    _tns = (_tns + 1) & 0xFFFF;
    if (_tns == 0) _tns = 1;
    return _tns;
  }
}

/// Builds a full PCCC request frame (requestor id through function data).
Uint8List buildPcccRequest({
  required int cmd,
  required int tns,
  required int fnc,
  List<int> data = const [],
}) {
  final out = BytesBuilder();
  out.add(pcccRequestorId);
  out.addByte(cmd);
  out.addByte(0x00); // STS
  out.addByte(tns & 0xFF);
  out.addByte((tns >> 8) & 0xFF);
  out.addByte(fnc);
  out.add(data);
  return out.toBytes();
}

/// Reply frame -> payload bytes; throws [PcccError] on STS errors.
///
/// Check order is load-bearing and mirrors the gateway: length, requestor-id
/// strip (by its own length byte), TNS match, extended status (0xF0),
/// non-zero STS (text looked up by high nibble), CMD echo bit.
Uint8List parsePcccReply(Uint8List data, {int? expectTns}) {
  if (data.length < 11) {
    throw PcccError('short PCCC reply');
  }
  final ridLength = data[0] == 0 ? 7 : data[0];
  final body = Uint8List.sublistView(data, ridLength);
  if (body.length < 4) {
    throw PcccError('truncated PCCC reply');
  }
  final cmd = body[0];
  final sts = body[1];
  final tns = body[2] | (body[3] << 8);
  final payload = Uint8List.sublistView(body, 4);
  if (expectTns != null && tns != expectTns) {
    throw PcccError('TNS mismatch (sent $expectTns, got $tns)');
  }
  if (sts == 0xF0) {
    final ext = payload.isNotEmpty ? payload[0] : 0;
    throw PcccError('PCCC extended status '
        '0x${ext.toRadixString(16).padLeft(2, '0').toUpperCase()}');
  }
  if (sts != 0) {
    final text = pcccStsText[sts & 0xF0] ?? 'unknown error';
    throw PcccError('PCCC status '
        '0x${sts.toRadixString(16).padLeft(2, '0').toUpperCase()}: $text');
  }
  if (cmd & 0x40 == 0) {
    throw PcccError('unexpected reply command '
        '0x${cmd.toRadixString(16).padLeft(2, '0').toUpperCase()}');
  }
  return payload;
}
