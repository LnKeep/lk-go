import 'dart:io';
import 'dart:typed_data';

import 'frame.dart';

/// An in-process S7 CPU: real TPKT/COTP framing over a real socket,
/// byte-array memory areas. Missing DBs answer "object does not exist",
/// reads past an area's end answer "address out of range" — exactly how
/// real CPUs reject them. [putGetEnabled] false simulates the factory
/// default of S7-1200/1500: the connection succeeds, every data request
/// is refused with 0x8104.
class FakeS7Server {
  FakeS7Server({
    Map<int, Uint8List>? dataBlocks,
    int merkerBytes = 2048,
    this.pduSize = 960,
    this.putGetEnabled = true,
    this.orderNumber = '6ES7 515-2AM01-0AB0',
    this.versionMajor = 2,
    this.versionMinor = 9,
  })  : dataBlocks = dataBlocks ?? {},
        merker = Uint8List(merkerBytes),
        inputs = Uint8List(256),
        outputs = Uint8List(256);

  final Map<int, Uint8List> dataBlocks;
  final Uint8List merker;
  final Uint8List inputs;
  final Uint8List outputs;

  /// PDU size granted in setup — lower it to exercise request packing.
  final int pduSize;

  final bool putGetEnabled;
  final String orderNumber;
  final int versionMajor;
  final int versionMinor;

  /// Every Read Var item seen, in request order — lets tests assert
  /// block coalescing. `requestCount` counts whole requests.
  final List<({int area, int db, int start, int count})> readItems = [];
  int requestCount = 0;

  late ServerSocket _server;
  int get port => _server.port;

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((socket) {
      final buffer = BytesBuilder();
      socket.listen((chunk) {
        buffer.add(chunk);
        var bytes = buffer.toBytes();
        while (true) {
          final length = tpktFrameLength(bytes);
          if (length == null || length < 0) break;
          _handle(socket, Uint8List.sublistView(bytes, 0, length));
          bytes = Uint8List.sublistView(bytes, length);
        }
        buffer.clear();
        buffer.add(bytes);
      });
    });
  }

  Future<void> stop() => _server.close();

  Uint8List? _area(int code, int db) => switch (code) {
        0x84 => dataBlocks[db],
        0x83 => merker,
        0x81 => inputs,
        0x82 => outputs,
        _ => null,
      };

  void _handle(Socket socket, Uint8List frame) {
    // COTP connection request → confirm.
    if (frame.length >= 6 && frame[5] == 0xE0) {
      socket.add(
        tpkt(
          Uint8List.fromList([
            17, 0xD0, 0x00, 0x01, 0x00, 0x01, 0x00, //
            0xC0, 0x01, 0x0A,
            0xC1, 0x02, 0x01, 0x00,
            0xC2, 0x02, 0x01, 0x01,
          ]),
        ),
      );
      return;
    }
    final pduBytes = s7Payload(frame);
    if (pduBytes == null) return;
    final pdu = S7Pdu.decode(pduBytes);

    if (pdu.rosctr == S7Rosctr.job && pdu.param.isNotEmpty) {
      switch (pdu.param[0]) {
        case 0xF0:
          final granted = negotiatedPduSize(pdu).clamp(240, pduSize);
          final param = Uint8List(8);
          param[0] = 0xF0;
          ByteData.sublistView(param)
            ..setUint16(2, 1)
            ..setUint16(4, 1)
            ..setUint16(6, granted);
          socket.add(_ackData(pdu.reference, param, Uint8List(0)));
        case 0x04:
          _handleRead(socket, pdu);
        case 0x05:
          _handleWrite(socket, pdu);
      }
      return;
    }
    if (pdu.rosctr == S7Rosctr.userData) {
      _handleSzl(socket, pdu);
    }
  }

  Uint8List _ackData(
    int reference,
    Uint8List param,
    Uint8List data, {
    int errorClass = 0,
    int errorCode = 0,
  }) {
    final header = Uint8List(12);
    final view = ByteData.sublistView(header);
    header[0] = 0x32;
    header[1] = S7Rosctr.ackData;
    view.setUint16(4, reference);
    view.setUint16(6, param.length);
    view.setUint16(8, data.length);
    header[10] = errorClass;
    header[11] = errorCode;
    return s7Frame(Uint8List.fromList([...header, ...param, ...data]));
  }

  List<({int transport, int count, int db, int area, int bitAddress})> _items(
      Uint8List param) {
    final count = param[1];
    final view = ByteData.sublistView(param);
    return [
      for (var i = 0; i < count; i++)
        (
          transport: param[2 + i * 12 + 3],
          count: view.getUint16(2 + i * 12 + 4),
          db: view.getUint16(2 + i * 12 + 6),
          area: param[2 + i * 12 + 8],
          bitAddress:
              (param[2 + i * 12 + 9] << 16) | view.getUint16(2 + i * 12 + 10),
        ),
    ];
  }

  void _handleRead(Socket socket, S7Pdu pdu) {
    requestCount++;
    if (!putGetEnabled) {
      socket.add(
        _ackData(
          pdu.reference,
          Uint8List.fromList([0x04, 0]),
          Uint8List(0),
          errorClass: 0x81,
          errorCode: 0x04,
        ),
      );
      return;
    }
    final items = _items(pdu.param);
    final data = BytesBuilder();
    for (final (i, item) in items.indexed) {
      final byteStart = item.bitAddress >> 3;
      final byteCount = item.transport == 0x01 ? 1 : item.count;
      readItems.add(
        (area: item.area, db: item.db, start: byteStart, count: byteCount),
      );
      final bank = _area(item.area, item.db);
      if (bank == null) {
        data.add([S7ItemCode.objectMissing, 0, 0, 0]);
        continue;
      }
      if (byteStart + byteCount > bank.length) {
        data.add([S7ItemCode.outOfRange, 0, 0, 0]);
        continue;
      }
      if (item.transport == 0x01) {
        final bit = (bank[byteStart] >> (item.bitAddress & 7)) & 1;
        data.add([S7ItemCode.success, 0x03, 0x00, 0x01, bit]);
        if (i < items.length - 1) data.add([0]);
      } else {
        final lengthBits = byteCount * 8;
        data.add([
          S7ItemCode.success,
          0x04,
          (lengthBits >> 8) & 0xFF,
          lengthBits & 0xFF,
        ]);
        data.add(bank.sublist(byteStart, byteStart + byteCount));
        if (byteCount.isOdd && i < items.length - 1) data.add([0]);
      }
    }
    socket.add(
      _ackData(
        pdu.reference,
        Uint8List.fromList([0x04, items.length]),
        data.toBytes(),
      ),
    );
  }

  void _handleWrite(Socket socket, S7Pdu pdu) {
    requestCount++;
    if (!putGetEnabled) {
      socket.add(
        _ackData(
          pdu.reference,
          Uint8List.fromList([0x05, 0]),
          Uint8List(0),
          errorClass: 0x81,
          errorCode: 0x04,
        ),
      );
      return;
    }
    final item = _items(pdu.param).single;
    final bank = _area(item.area, item.db);
    final byteStart = item.bitAddress >> 3;
    int code;
    if (bank == null) {
      code = S7ItemCode.objectMissing;
    } else if (item.transport == 0x01) {
      if (byteStart >= bank.length) {
        code = S7ItemCode.outOfRange;
      } else {
        final bit = item.bitAddress & 7;
        final on = pdu.data.length > 4 && pdu.data[4] != 0;
        bank[byteStart] =
            on ? bank[byteStart] | (1 << bit) : bank[byteStart] & ~(1 << bit);
        code = S7ItemCode.success;
      }
    } else if (byteStart + item.count > bank.length) {
      code = S7ItemCode.outOfRange;
    } else {
      bank.setRange(byteStart, byteStart + item.count, pdu.data.sublist(4));
      code = S7ItemCode.success;
    }
    socket.add(
      _ackData(
        pdu.reference,
        Uint8List.fromList([0x05, 1]),
        Uint8List.fromList([code]),
      ),
    );
  }

  void _handleSzl(Socket socket, S7Pdu pdu) {
    // Reply to SZL 0x0011 with one module-identification record.
    final record = Uint8List(28);
    final view = ByteData.sublistView(record);
    view.setUint16(0, 0x0001);
    final order = orderNumber.padRight(20).codeUnits;
    record.setRange(2, 22, order);
    // Ausbg1 = hardware issue, Ausbg2 = firmware version — the layout
    // real CPUs use; the parser must prefer Ausbg2.
    record[24] = 0;
    record[25] = 1;
    record[26] = versionMajor;
    record[27] = versionMinor;

    final data = BytesBuilder()
      ..add([0xFF, 0x09])
      ..add([0x00, 0x00]) // patched below
      ..add([0x00, 0x11, 0x00, 0x00]) // SZL id + index
      ..add([0x00, 28, 0x00, 0x01]) // record length + count
      ..add(record);
    final dataBytes = data.toBytes();
    ByteData.sublistView(dataBytes).setUint16(2, dataBytes.length - 4);

    final param = Uint8List.fromList([
      0x00, 0x01, 0x12, 0x08, 0x12, 0x84, 0x01, 0x00, //
      0x00, 0x00, 0x00, 0x00,
    ]);
    final header = Uint8List(10);
    final headerView = ByteData.sublistView(header);
    header[0] = 0x32;
    header[1] = S7Rosctr.userData;
    headerView.setUint16(4, pdu.reference);
    headerView.setUint16(6, param.length);
    headerView.setUint16(8, dataBytes.length);
    socket
        .add(s7Frame(Uint8List.fromList([...header, ...param, ...dataBytes])));
  }
}
