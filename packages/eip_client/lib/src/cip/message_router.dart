import 'dart:typed_data';

import 'cip_status.dart';
import 'cip_types.dart';
import 'epath.dart';

/// CIP service codes used by the package.
class CipService {
  static const int getAttributesAll = 0x01;
  static const int getAttributeSingle = 0x0E;
  static const int readTag = 0x4C;
  static const int writeTag = 0x4D;
  static const int readModifyWrite = 0x4E;
  static const int readTagFragmented = 0x52;
  static const int multipleService = 0x0A;
  static const int getInstanceAttributeList = 0x55;
  static const int unconnectedSend = 0x52; // on the Connection Manager
  static const int executePccc = 0x4B; // on the PCCC object (0x67)
}

/// Builds CIP request payloads (service + EPATH + service data).
class CipRequest {
  static Uint8List build(int service, Uint8List path, [List<int>? data]) {
    if (path.length.isOdd) {
      throw CipError.client('EPATH must be an even number of bytes');
    }
    final out = BytesBuilder();
    out.addByte(service);
    out.addByte(path.length ~/ 2);
    out.add(path);
    if (data != null) out.add(data);
    return out.toBytes();
  }

  /// Get Attributes All of a class instance — identity and name objects.
  static Uint8List getAttributesAll(int classId, int instanceId) => build(
      CipService.getAttributesAll, encodeLogicalPath(classId, instanceId));

  /// Get Attribute Single — one attribute of a class instance (drive
  /// parameter values live here).
  static Uint8List getAttributeSingle(
          int classId, int instanceId, int attributeId) =>
      build(CipService.getAttributeSingle,
          encodeLogicalAttributePath(classId, instanceId, attributeId));

  static Uint8List readTag(String tagPath, {int elements = 1}) {
    final data = ByteData(2)..setUint16(0, elements, Endian.little);
    return build(CipService.readTag, encodeSymbolicPath(tagPath),
        data.buffer.asUint8List());
  }

  /// Read Tag Fragmented: like Read Tag plus a byte offset into the tag
  /// data, for values that do not fit into one reply.
  static Uint8List readTagFragmented(String tagPath,
      {int elements = 1, int offset = 0}) {
    final data = ByteData(6)
      ..setUint16(0, elements, Endian.little)
      ..setUint32(2, offset, Endian.little);
    return build(CipService.readTagFragmented, encodeSymbolicPath(tagPath),
        data.buffer.asUint8List());
  }

  static Uint8List writeTag(String tagPath, int typeCode, Object value,
      {int elements = 1}) {
    final out = BytesBuilder();
    final head = ByteData(4)
      ..setUint16(0, typeCode, Endian.little)
      ..setUint16(2, elements, Endian.little);
    out.add(head.buffer.asUint8List());
    if (value is List) {
      for (final v in value) {
        out.add(CipType.encode(typeCode, v as Object));
      }
    } else {
      out.add(CipType.encode(typeCode, value));
    }
    return build(
        CipService.writeTag, encodeSymbolicPath(tagPath), out.toBytes());
  }

  /// Read Modify Write Tag: atomically ORs and ANDs masks into an
  /// integer tag — how single bits are written without racing the PLC.
  /// [maskBytes] is the byte size of the tag's type (DINT = 4).
  static Uint8List readModifyWrite(
      String tagPath, int maskBytes, int orMask, int andMask) {
    final out = BytesBuilder();
    final head = ByteData(2)..setUint16(0, maskBytes, Endian.little);
    out.add(head.buffer.asUint8List());
    final masks = ByteData(2 * maskBytes);
    for (var i = 0; i < maskBytes; i++) {
      masks.setUint8(i, (orMask >> (8 * i)) & 0xFF);
      masks.setUint8(maskBytes + i, (andMask >> (8 * i)) & 0xFF);
    }
    out.add(masks.buffer.asUint8List());
    return build(
        CipService.readModifyWrite, encodeSymbolicPath(tagPath), out.toBytes());
  }

  /// Wraps [embedded] into an Unconnected Send (0x52) via the Connection
  /// Manager, routed through backplane [port] to CPU [slot].
  static Uint8List unconnectedSend(Uint8List embedded,
      {int port = 1, int slot = 0}) {
    final out = BytesBuilder();
    out.addByte(CipService.unconnectedSend);
    final cmPath = encodeLogicalPath(0x06, 0x01);
    out.addByte(cmPath.length ~/ 2);
    out.add(cmPath);
    out.addByte(0x0A); // priority / tick time
    out.addByte(0x05); // timeout ticks
    final sizeBytes = ByteData(2)..setUint16(0, embedded.length, Endian.little);
    out.add(sizeBytes.buffer.asUint8List());
    out.add(embedded);
    if (embedded.length.isOdd) out.addByte(0x00);
    out.addByte(0x01); // route path size in words
    out.addByte(0x00); // reserved
    out.addByte(port);
    out.addByte(slot);
    return out.toBytes();
  }
}

/// Multiple Service Packet (0x0A on the Message Router): several embedded
/// requests in one round-trip — the polling batcher.
class MultipleServicePacket {
  static Uint8List build(List<Uint8List> requests) {
    if (requests.isEmpty) {
      throw CipError.client('empty multiple service packet');
    }
    final out = BytesBuilder();
    final countBytes = ByteData(2)
      ..setUint16(0, requests.length, Endian.little);
    out.add(countBytes.buffer.asUint8List());
    var offset = 2 + 2 * requests.length;
    for (final request in requests) {
      final offsetBytes = ByteData(2)..setUint16(0, offset, Endian.little);
      out.add(offsetBytes.buffer.asUint8List());
      offset += request.length;
    }
    for (final request in requests) {
      out.add(request);
    }
    return CipRequest.build(CipService.multipleService,
        encodeLogicalPath(0x02, 0x01), out.toBytes());
  }

  /// Splits the reply of a multiple service packet into the embedded
  /// replies, in request order. [replyData] is [CipResponse.data] of the
  /// outer reply (outer status 0x1E just means "some embedded failed").
  static List<CipResponse> parseReplies(Uint8List replyData) {
    if (replyData.length < 2) {
      throw CipError.client('multiple service reply shorter than a count');
    }
    final bd = ByteData.sublistView(replyData);
    final count = bd.getUint16(0, Endian.little);
    if (replyData.length < 2 + 2 * count) {
      throw CipError.client('multiple service reply truncated in offsets');
    }
    final offsets = List<int>.generate(
        count, (i) => bd.getUint16(2 + 2 * i, Endian.little));
    final replies = <CipResponse>[];
    for (var i = 0; i < count; i++) {
      final start = offsets[i];
      final end = i + 1 < count ? offsets[i + 1] : replyData.length;
      if (start > end || end > replyData.length) {
        throw CipError.client('multiple service reply: bad offset table');
      }
      replies
          .add(CipResponse.parse(Uint8List.sublistView(replyData, start, end)));
    }
    return replies;
  }
}

/// A parsed CIP reply.
class CipResponse {
  CipResponse._(this.service, this.status, this.extendedStatus, this.data);

  final int service;
  final int status;
  final List<int> extendedStatus;
  final Uint8List data;

  bool get isSuccess => status == 0x00;

  /// Partial transfer: valid data, but more remains (fragmented read /
  /// tag list continuation).
  bool get isPartial => status == 0x06;

  static CipResponse parse(Uint8List bytes) {
    if (bytes.length < 4) {
      throw CipError.client('CIP reply shorter than 4 bytes');
    }
    final service = bytes[0];
    final status = bytes[2];
    final extCount = bytes[3];
    if (bytes.length < 4 + extCount * 2) {
      throw CipError.client('CIP reply truncated in extended status');
    }
    final bd = ByteData.sublistView(bytes);
    final ext = List<int>.generate(
        extCount, (i) => bd.getUint16(4 + i * 2, Endian.little));
    return CipResponse._(
        service, status, ext, Uint8List.sublistView(bytes, 4 + extCount * 2));
  }

  /// Embedded service error: at least one request inside a multiple
  /// service packet failed; the per-request statuses tell which.
  bool get isEmbeddedError => status == 0x1E;

  /// Throws unless the reply is a success — or a partial transfer /
  /// embedded service error, when the matching flag allows it.
  CipResponse checked(
      {String? context,
      bool allowPartial = false,
      bool allowEmbeddedError = false}) {
    if (isSuccess ||
        (allowPartial && isPartial) ||
        (allowEmbeddedError && isEmbeddedError)) {
      return this;
    }
    throw CipError(status, extendedStatus, context);
  }
}

/// The decoded payload of a Read Tag reply: type code + value bytes.
class TagReadResult {
  TagReadResult._(this.typeCode, this.structureHandle, this.raw);

  /// Reassembles the result of a fragmented read from accumulated chunks.
  TagReadResult.assembled(int? typeCode, this.structureHandle, this.raw)
      : typeCode = typeCode ??
            (throw CipError.client('fragmented read yielded no type code'));

  final int typeCode;

  /// Non-null when the tag is a structure (UDT, STRING, ...).
  final int? structureHandle;

  final Uint8List raw;

  bool get isStructure => structureHandle != null;

  static TagReadResult parse(Uint8List replyData) {
    if (replyData.length < 2) {
      throw CipError.client('Read Tag reply data shorter than a type code');
    }
    final bd = ByteData.sublistView(replyData);
    final typeCode = bd.getUint16(0, Endian.little);
    if (typeCode == CipType.structMarker) {
      if (replyData.length < 4) {
        throw CipError.client('structure reply missing its handle');
      }
      final handle = bd.getUint16(2, Endian.little);
      return TagReadResult._(
          typeCode, handle, Uint8List.sublistView(replyData, 4));
    }
    return TagReadResult._(typeCode, null, Uint8List.sublistView(replyData, 2));
  }
}
