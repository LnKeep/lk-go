/// S7comm framing: TPKT (RFC 1006) + COTP (ISO 8073) + the S7 PDU.
/// Everything S7 is big-endian. Pure functions over bytes — golden-byte
/// testable without a socket.
library;

import 'dart:typed_data';

import 'address.dart';

/// Where a refusal points the user. The S7-1200/1500 out-of-the-box
/// experience is "connects, then refuses" — the error must carry the
/// fix, not a generic "connection failed".
enum S7Hint { none, putGet, optimizedDb }

/// A device-reported or transport failure.
class S7Error implements Exception {
  S7Error(this.message, {this.hint = S7Hint.none, this.code});

  final String message;
  final S7Hint hint;

  /// Header error (class<<8|code) or item return code, when the CPU
  /// itself refused.
  final int? code;

  /// The built-in troubleshooting guide — TIA Portal steps for the two
  /// classic S7-1200/1500 refusals. Question #1 for every S7 tool.
  static String guideFor(S7Hint hint) => switch (hint) {
        S7Hint.putGet =>
          'S7-1200/1500 ship with external access disabled. In TIA Portal: '
              'CPU Properties → Protection & Security → Connection mechanisms '
              '→ enable "Permit access with PUT/GET communication from remote '
              'partner", then download the hardware configuration and restart '
              'the CPU.',
        S7Hint.optimizedDb =>
          'If this data block exists, it is probably optimized — optimized '
              'blocks have no absolute addresses. In TIA Portal: DB Properties '
              '→ Attributes → un-check "Optimized block access", then '
              'recompile and download the block.',
        S7Hint.none => '',
      };

  @override
  String toString() => 'S7Error: $message';
}

/// Item return codes (Read/Write Var responses).
class S7ItemCode {
  static const int success = 0xFF;
  static const int hardwareFault = 0x01;
  static const int accessDenied = 0x03;
  static const int outOfRange = 0x05;
  static const int typeUnsupported = 0x06;
  static const int sizeMismatch = 0x07;
  static const int objectMissing = 0x0A;

  /// Maps a non-success item code to an error with the right hint.
  static S7Error toError(int code, S7Address address) {
    final where = address.canonical;
    return switch (code) {
      accessDenied => S7Error(
          'The CPU denied access to $where.',
          hint: S7Hint.putGet,
          code: code,
        ),
      objectMissing when address.area == S7Area.dataBlock => S7Error(
          'DB${address.dbNumber} was not found in the CPU.',
          hint: S7Hint.optimizedDb,
          code: code,
        ),
      objectMissing => S7Error('$where does not exist.', code: code),
      outOfRange => S7Error(
          '$where is past the end of the ${address.area == S7Area.dataBlock ? 'data block' : 'area'}.',
          code: code,
        ),
      typeUnsupported => S7Error(
          'The CPU cannot read $where with this width.',
          code: code,
        ),
      sizeMismatch => S7Error('Size mismatch reading $where.', code: code),
      _ =>
        S7Error('CPU error 0x${code.toRadixString(16)} at $where.', code: code),
    };
  }
}

// ---- TPKT + COTP ----

/// Wraps a COTP payload into TPKT.
Uint8List tpkt(Uint8List cotp) {
  final frame = Uint8List(4 + cotp.length);
  frame[0] = 0x03;
  ByteData.sublistView(frame).setUint16(2, frame.length);
  frame.setAll(4, cotp);
  return frame;
}

/// Total frame length once the TPKT header is complete; null while more
/// bytes are needed.
int? tpktFrameLength(Uint8List bytes) {
  if (bytes.length < 4) return null;
  if (bytes[0] != 0x03) return -1; // not TPKT — protocol error
  final total = ByteData.sublistView(bytes).getUint16(2);
  return bytes.length >= total ? total : null;
}

/// COTP connection request. TSAPs per the field convention: local
/// 0x0100 (PG), remote 0x01, rack*0x20 + slot.
Uint8List cotpConnectRequest({required int rack, required int slot}) {
  final cotp = Uint8List.fromList([
    17, 0xE0, 0x00, 0x00, 0x00, 0x01, 0x00, // CR, dst ref, src ref, class
    0xC0, 0x01, 0x0A, // TPDU size 1024
    0xC1, 0x02, 0x01, 0x00, // source TSAP
    0xC2, 0x02, 0x01, (rack * 0x20 + slot) & 0xFF, // destination TSAP
  ]);
  return tpkt(cotp);
}

/// True when [frame] (a whole TPKT frame) is a COTP connection confirm.
bool isCotpConnectConfirm(Uint8List frame) =>
    frame.length >= 6 && frame[5] == 0xD0;

/// The 3-byte COTP data header in front of every S7 PDU.
const List<int> cotpData = [0x02, 0xF0, 0x80];

/// Wraps an S7 PDU into TPKT + COTP DT.
Uint8List s7Frame(Uint8List pdu) {
  final cotp = Uint8List(3 + pdu.length);
  cotp.setAll(0, cotpData);
  cotp.setAll(3, pdu);
  return tpkt(cotp);
}

/// Extracts the S7 PDU from a whole TPKT frame; null for frames without
/// a COTP data header (e.g. the connection confirm).
Uint8List? s7Payload(Uint8List frame) {
  if (frame.length < 7 || frame[5] != 0xF0) return null;
  return Uint8List.sublistView(frame, 7);
}

// ---- S7 PDU ----

class S7Rosctr {
  static const int job = 0x01;
  static const int ack = 0x02;
  static const int ackData = 0x03;
  static const int userData = 0x07;
}

Uint8List _s7Header({
  required int rosctr,
  required int reference,
  required int paramLength,
  required int dataLength,
}) {
  final header = Uint8List(10);
  final view = ByteData.sublistView(header);
  header[0] = 0x32;
  header[1] = rosctr;
  view.setUint16(4, reference);
  view.setUint16(6, paramLength);
  view.setUint16(8, dataLength);
  return header;
}

/// One decoded S7 PDU.
class S7Pdu {
  const S7Pdu({
    required this.rosctr,
    required this.reference,
    required this.errorClass,
    required this.errorCode,
    required this.param,
    required this.data,
  });

  final int rosctr;
  final int reference;
  final int errorClass;
  final int errorCode;
  final Uint8List param;
  final Uint8List data;

  int get headerError => (errorClass << 8) | errorCode;

  static S7Pdu decode(Uint8List pdu) {
    if (pdu.length < 10 || pdu[0] != 0x32) {
      throw S7Error('not an S7 PDU');
    }
    final view = ByteData.sublistView(pdu);
    final rosctr = pdu[1];
    final headerLength = rosctr == S7Rosctr.ackData ? 12 : 10;
    if (pdu.length < headerLength) throw S7Error('S7 PDU truncated');
    final paramLength = view.getUint16(6);
    final dataLength = view.getUint16(8);
    final paramStart = headerLength;
    final dataStart = paramStart + paramLength;
    if (pdu.length < dataStart + dataLength) {
      throw S7Error('S7 PDU shorter than its header claims');
    }
    return S7Pdu(
      rosctr: rosctr,
      reference: view.getUint16(4),
      errorClass: rosctr == S7Rosctr.ackData ? pdu[10] : 0,
      errorCode: rosctr == S7Rosctr.ackData ? pdu[11] : 0,
      param: Uint8List.sublistView(pdu, paramStart, dataStart),
      data: Uint8List.sublistView(pdu, dataStart, dataStart + dataLength),
    );
  }

  /// Throws when the CPU refused the whole request. 0x8104 ("function
  /// not allowed") is the PUT/GET-disabled signature on S7-1200/1500.
  void checkHeaderError() {
    if (errorClass == 0 && errorCode == 0) return;
    if (headerError == 0x8104) {
      throw S7Error(
        'The CPU refused data access (function not allowed).',
        hint: S7Hint.putGet,
        code: headerError,
      );
    }
    throw S7Error(
      'CPU refused the request '
      '(error 0x${headerError.toRadixString(16).padLeft(4, '0')}).',
      code: headerError,
    );
  }
}

/// Setup-communication job: negotiates the PDU size.
Uint8List setupRequest({required int reference, int pduSize = 960}) {
  final param = Uint8List(8);
  param[0] = 0xF0;
  final view = ByteData.sublistView(param);
  view.setUint16(2, 1); // max AMQ calling
  view.setUint16(4, 1); // max AMQ called
  view.setUint16(6, pduSize);
  final header = _s7Header(
    rosctr: S7Rosctr.job,
    reference: reference,
    paramLength: 8,
    dataLength: 0,
  );
  return s7Frame(Uint8List.fromList([...header, ...param]));
}

/// The PDU size the CPU granted in a setup response.
int negotiatedPduSize(S7Pdu pdu) {
  if (pdu.param.length < 8 || pdu.param[0] != 0xF0) {
    throw S7Error('unexpected setup-communication reply');
  }
  return ByteData.sublistView(pdu.param).getUint16(6);
}

/// One Read/Write Var item spec: [address] as (area, db, start, length).
Uint8List itemSpec(S7Address address, {required int byteCount}) {
  final spec = Uint8List(12);
  final view = ByteData.sublistView(spec);
  spec[0] = 0x12;
  spec[1] = 0x0A;
  spec[2] = 0x10;
  spec[3] = address.isBit ? 0x01 : 0x02; // transport: BIT / BYTE
  view.setUint16(4, address.isBit ? 1 : byteCount);
  view.setUint16(6, address.dbNumber);
  spec[8] = address.area.code;
  final bitAddress = address.byteOffset * 8 + (address.bit ?? 0);
  spec[9] = (bitAddress >> 16) & 0xFF;
  view.setUint16(10, bitAddress & 0xFFFF);
  return spec;
}

/// Read Var job over [items] of (address, byteCount).
Uint8List readRequest({
  required int reference,
  required List<(S7Address, int)> items,
}) {
  final param = BytesBuilder()..add([0x04, items.length]);
  for (final (address, count) in items) {
    param.add(itemSpec(address, byteCount: count));
  }
  final paramBytes = param.toBytes();
  final header = _s7Header(
    rosctr: S7Rosctr.job,
    reference: reference,
    paramLength: paramBytes.length,
    dataLength: 0,
  );
  return s7Frame(Uint8List.fromList([...header, ...paramBytes]));
}

/// One item of a Read Var response: the return code and its bytes.
class S7ReadItem {
  const S7ReadItem({required this.code, required this.bytes});
  final int code;
  final Uint8List bytes;
  bool get ok => code == S7ItemCode.success;
}

/// Splits a Read Var ack_data into items ([expected] = item count).
List<S7ReadItem> parseReadItems(S7Pdu pdu, int expected) {
  pdu.checkHeaderError();
  if (pdu.param.length < 2 || pdu.param[0] != 0x04) {
    throw S7Error('unexpected Read Var reply');
  }
  final items = <S7ReadItem>[];
  final data = pdu.data;
  var offset = 0;
  for (var i = 0; i < expected; i++) {
    if (offset + 4 > data.length) {
      // A refused item may be the bare return code at the tail.
      if (offset < data.length) {
        items.add(S7ReadItem(code: data[offset], bytes: Uint8List(0)));
        offset = data.length;
        continue;
      }
      throw S7Error('Read Var reply truncated');
    }
    final code = data[offset];
    final transport = data[offset + 1];
    final rawLength = ByteData.sublistView(data).getUint16(offset + 2);
    // Transport 0x03/0x04/0x05 report the length in BITS, 0x09 in bytes.
    final byteLength = switch (transport) {
      0x03 => (rawLength + 7) ~/ 8,
      0x04 || 0x05 => rawLength ~/ 8,
      _ => rawLength,
    };
    offset += 4;
    if (code != S7ItemCode.success) {
      items.add(S7ReadItem(code: code, bytes: Uint8List(0)));
      continue;
    }
    if (offset + byteLength > data.length) {
      throw S7Error('Read Var item data truncated');
    }
    items.add(
      S7ReadItem(
        code: code,
        bytes: Uint8List.sublistView(data, offset, offset + byteLength),
      ),
    );
    offset += byteLength;
    // Items are padded to even offsets between each other.
    if (byteLength.isOdd && i < expected - 1) offset++;
  }
  return items;
}

/// Write Var job for one item.
Uint8List writeRequest({
  required int reference,
  required S7Address address,
  required Uint8List bytes,
  required bool asBit,
}) {
  final param = Uint8List.fromList([
    0x05,
    1,
    ...itemSpec(address, byteCount: bytes.length),
  ]);
  final data = BytesBuilder()
    ..add([
      0x00,
      asBit ? 0x03 : 0x04, // transport: BIT / BYTE-WORD (length in bits)
    ]);
  final lengthBits = asBit ? 1 : bytes.length * 8;
  data.add([(lengthBits >> 8) & 0xFF, lengthBits & 0xFF]);
  data.add(bytes);
  final dataBytes = data.toBytes();
  final header = _s7Header(
    rosctr: S7Rosctr.job,
    reference: reference,
    paramLength: param.length,
    dataLength: dataBytes.length,
  );
  return s7Frame(Uint8List.fromList([...header, ...param, ...dataBytes]));
}

/// Checks a single-item Write Var reply.
void checkWriteReply(S7Pdu pdu, S7Address address) {
  pdu.checkHeaderError();
  if (pdu.param.isEmpty || pdu.param[0] != 0x05) {
    throw S7Error('unexpected Write Var reply');
  }
  final code = pdu.data.isEmpty ? 0 : pdu.data[0];
  if (code != S7ItemCode.success) {
    throw S7ItemCode.toError(code, address);
  }
}

// ---- SZL (identification) ----

/// UserData job reading one SZL list.
Uint8List szlReadRequest({
  required int reference,
  required int szlId,
  int index = 0,
}) {
  final param = Uint8List.fromList([
    0x00, 0x01, 0x12, // parameter head
    0x04, // length
    0x11, // method: request
    0x44, // request (0x4) | CPU functions (0x4)
    0x01, // subfunction: read SZL
    0x00, // sequence
  ]);
  final data = Uint8List(8);
  final view = ByteData.sublistView(data);
  data[0] = 0xFF;
  data[1] = 0x09;
  view.setUint16(2, 4);
  view.setUint16(4, szlId);
  view.setUint16(6, index);
  final header = _s7Header(
    rosctr: S7Rosctr.userData,
    reference: reference,
    paramLength: param.length,
    dataLength: data.length,
  );
  return s7Frame(Uint8List.fromList([...header, ...param, ...data]));
}

/// One record of SZL 0x0011 (module identification).
class S7ModuleRecord {
  const S7ModuleRecord({
    required this.index,
    required this.orderNumber,
    required this.version,
  });

  final int index;

  /// The MLFB order number, e.g. "6ES7 515-2AM01-0AB0".
  final String orderNumber;

  /// "V2.9"-style version from the record.
  final String version;
}

/// Parses an SZL 0x0011 response into its records.
List<S7ModuleRecord> parseSzlModuleRecords(S7Pdu pdu) {
  final data = pdu.data;
  if (data.length < 12 || data[0] != S7ItemCode.success) {
    throw S7Error('the CPU returned no identification data');
  }
  final view = ByteData.sublistView(data);
  final recordLength = view.getUint16(8);
  final recordCount = view.getUint16(10);
  final records = <S7ModuleRecord>[];
  var offset = 12;
  for (var i = 0; i < recordCount; i++) {
    if (offset + recordLength > data.length || recordLength < 26) break;
    final index = view.getUint16(offset);
    final orderNumber = String.fromCharCodes(
      data.sublist(offset + 2, offset + 22),
    ).trim();
    // The record ends with the Ausbg1/Ausbg2 word pair. Real CPUs
    // carry the firmware version in Ausbg2 (Ausbg1 is typically the
    // hardware issue); some older modules zero Ausbg2 and report the
    // version in Ausbg1 instead — prefer Ausbg2 when it is set.
    final ausbg1 = view.getUint16(offset + recordLength - 4);
    final ausbg2 = view.getUint16(offset + recordLength - 2);
    final version = ausbg2 != 0 ? ausbg2 : ausbg1;
    records.add(
      S7ModuleRecord(
        index: index,
        orderNumber: orderNumber,
        version: 'V${version >> 8}.${version & 0xFF}',
      ),
    );
    offset += recordLength;
  }
  return records;
}
