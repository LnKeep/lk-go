import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:eip_client/core.dart';

import 'address.dart';
import 'frame.dart';

/// What the CPU says it is (SZL 0x0011).
class S7Identity {
  const S7Identity({
    required this.model,
    required this.orderNumber,
    required this.version,
  });

  /// Family guess from the order number: "S7-1500", "S7-300", …
  final String model;
  final String orderNumber;
  final String version;

  @override
  String toString() => '$model ($orderNumber, $version)';
}

/// S7comm driver behind the app's protocol-agnostic [PlcDriver] seam.
/// S7-300/400 out of the box; S7-1200/1500 need non-optimized DBs and
/// PUT/GET enabled — refusals carry the TIA Portal steps ([S7Error]).
///
/// Addresses use the package's shared grammar ("DB1.DBD4:f32", "M0.0",
/// "IW2" — see address.dart). [readMany] coalesces contiguous bytes of
/// one area into multi-item Read Var requests packed to the negotiated
/// PDU size; missing spans split in half so the part the CPU does have
/// keeps reading, and dead addresses are remembered until reconnect.
class S7Driver extends PlcDriver {
  S7Driver(
    this.host, {
    this.port = 102,
    this.rack = 0,
    this.slot = 1,
    this.timeout = const Duration(seconds: 2),
  });

  final String host;
  final int port;

  /// Rack/slot select the CPU: 0/1 for S7-1200/1500, 0/2 for S7-300.
  final int rack;
  final int slot;

  final Duration timeout;

  Socket? _socket;
  final BytesBuilder _buffer = BytesBuilder();
  int _reference = 0;
  Completer<Uint8List>? _pending;
  Future<void> _queue = Future.value();
  int _pduSize = 240;

  /// Addresses the CPU refused (missing DB, past area end) — skipped in
  /// later sweeps. Cleared on [connect].
  final Set<String> _dead = {};

  /// The PDU size negotiated at connect (bounds request packing).
  int get pduSize => _pduSize;

  @override
  bool get isConnected => _socket != null;

  @override
  Future<void> connect() async {
    if (_socket != null) return;
    _dead.clear();
    final socket = await Socket.connect(host, port, timeout: timeout);
    socket.setOption(SocketOption.tcpNoDelay, true);
    _socket = socket;
    _buffer.clear();
    socket.listen(_onData, onError: (_) => _dropSocket(), onDone: _dropSocket);

    try {
      // COTP connect, then S7 setup communication.
      final confirm = await _exchange(
        cotpConnectRequest(rack: rack, slot: slot),
      );
      if (!isCotpConnectConfirm(confirm)) {
        throw S7Error(
          'The CPU refused the connection — check rack/slot '
          '($rack/$slot; S7-1200/1500 use 0/1, S7-300 uses 0/2).',
        );
      }
      final reply = await _exchange(
        setupRequest(reference: _nextReference(), pduSize: 960),
      );
      final pdu = _decodeS7(reply);
      pdu.checkHeaderError();
      _pduSize = negotiatedPduSize(pdu);
    } catch (_) {
      await disconnect();
      rethrow;
    }
  }

  @override
  Future<void> disconnect() async {
    final socket = _socket;
    _socket = null;
    _failPending(S7Error('connection closed'));
    if (socket != null) {
      try {
        socket.destroy();
      } catch (_) {}
    }
  }

  void _dropSocket() {
    _socket?.destroy();
    _socket = null;
    _failPending(S7Error('connection lost'));
  }

  void _failPending(Object error) {
    final pending = _pending;
    _pending = null;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(error);
    }
  }

  void _onData(Uint8List chunk) {
    _buffer.add(chunk);
    while (true) {
      final bytes = _buffer.toBytes();
      final length = tpktFrameLength(bytes);
      if (length == null) return;
      if (length < 0) {
        _dropSocket();
        return;
      }
      _buffer.clear();
      _buffer.add(Uint8List.sublistView(bytes, length));
      final frame = Uint8List.sublistView(bytes, 0, length);
      final pending = _pending;
      if (pending == null || pending.isCompleted) continue;
      _pending = null;
      pending.complete(frame);
    }
  }

  int _nextReference() => _reference = (_reference + 1) & 0xFFFF;

  /// Sends one TPKT frame and awaits the next reply frame. Serialized —
  /// one request in flight.
  Future<Uint8List> _exchange(Uint8List frame) {
    final result = _queue.then((_) async {
      final socket = _socket;
      if (socket == null) throw S7Error('not connected');
      final completer = Completer<Uint8List>();
      _pending = completer;
      socket.add(frame);
      try {
        return await completer.future.timeout(
          timeout,
          onTimeout: () {
            if (identical(_pending, completer)) _pending = null;
            throw S7Error('no reply from $host');
          },
        );
      } finally {
        if (identical(_pending, completer)) _pending = null;
      }
    });
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  S7Pdu _decodeS7(Uint8List frame) {
    final payload = s7Payload(frame);
    if (payload == null) throw S7Error('unexpected reply framing');
    return S7Pdu.decode(payload);
  }

  // ---- reads ----

  @override
  Future<List<TagInfo>> browse() async => const [];

  @override
  Future<PlcValue> read(String address) async {
    final parsed = S7Address.parse(address);
    final reply = await _exchange(
      readRequest(
        reference: _nextReference(),
        items: [(parsed, parsed.byteLength)],
      ),
    );
    final items = parseReadItems(_decodeS7(reply), 1);
    final item = items.single;
    if (!item.ok) throw S7ItemCode.toError(item.code, parsed);
    return _value(address, parsed, item.bytes);
  }

  PlcValue _value(String address, S7Address parsed, Uint8List bytes) {
    if (bytes.length < (parsed.isBit ? 1 : parsed.byteLength)) {
      throw S7Error('short read at ${parsed.canonical}');
    }
    final view = ByteData.sublistView(bytes);
    final Object value = switch (parsed.typeName) {
      'BOOL' => bytes[0] & 1 == 1,
      'USINT' => bytes[0],
      'INT' => view.getInt16(0),
      'UINT' => view.getUint16(0),
      'DINT' => view.getInt32(0),
      'UDINT' => view.getUint32(0),
      'REAL' => view.getFloat32(0),
      _ => bytes[0],
    };
    return PlcValue(
      address: address,
      typeName: parsed.typeName,
      value: value,
      raw: bytes,
    );
  }

  // ---- writes ----

  @override
  Future<void> write(String address, Object value) async {
    final parsed = S7Address.parse(address);
    if (!parsed.writable) {
      throw S7Error('Inputs are read-only from outside the CPU.');
    }
    final Uint8List bytes;
    var asBit = false;
    if (parsed.isBit) {
      final on = switch (value) {
        final bool v => v,
        final num v => v != 0,
        _ => throw S7Error('A bit takes ON or OFF, not "$value".'),
      };
      bytes = Uint8List.fromList([on ? 1 : 0]);
      asBit = true;
    } else {
      if (value is! num) {
        throw S7Error('${parsed.canonical} takes a number, not "$value".');
      }
      bytes = _encode(parsed, value);
    }
    final reply = await _exchange(
      writeRequest(
        reference: _nextReference(),
        address: parsed,
        bytes: bytes,
        asBit: asBit,
      ),
    );
    checkWriteReply(_decodeS7(reply), parsed);
  }

  Uint8List _encode(S7Address parsed, num value) {
    final bytes = Uint8List(parsed.byteLength);
    final view = ByteData.sublistView(bytes);
    if (parsed.typeName == 'REAL') {
      view.setFloat32(0, value.toDouble());
      return bytes;
    }
    final asDouble = value.toDouble();
    if ((asDouble - asDouble.roundToDouble()).abs() > 1e-6) {
      throw S7Error('${parsed.typeName} takes whole numbers only.');
    }
    final raw = asDouble.round();
    final (min, max) = switch (parsed.typeName) {
      'USINT' => (0, 255),
      'INT' => (-32768, 32767),
      'UINT' => (0, 65535),
      'DINT' => (-2147483648, 2147483647),
      'UDINT' => (0, 4294967295),
      _ => (0, 255),
    };
    if (raw < min || raw > max) {
      throw S7Error('$raw does not fit ${parsed.typeName} ($min..$max).');
    }
    switch (parsed.byteLength) {
      case 1:
        bytes[0] = raw & 0xFF;
      case 2:
        view.setUint16(0, raw & 0xFFFF);
      default:
        view.setUint32(0, raw & 0xFFFFFFFF);
    }
    return bytes;
  }

  // ---- batched reads ----

  @override
  Future<List<PlcBatchEntry>> readMany(List<String> addresses) async {
    final entries = <String, PlcBatchEntry>{};
    // Group by area+DB; each group coalesces into byte runs.
    final groups = <(S7Area, int), Map<String, S7Address>>{};
    for (final address in addresses) {
      if (entries.containsKey(address)) continue;
      final parsed = S7Address.tryParse(address);
      if (parsed == null) {
        entries[address] = PlcBatchEntry.failed(
          address,
          S7Error('Not an S7 address: "$address"'),
        );
        continue;
      }
      if (_dead.contains(address)) {
        entries[address] = PlcBatchEntry.failed(
          address,
          S7Error('${parsed.canonical} is not readable in this CPU.'),
        );
        continue;
      }
      groups.putIfAbsent((parsed.area, parsed.dbNumber), () => {})[address] =
          parsed;
    }

    for (final group in groups.values) {
      // Runs of contiguous bytes, capped so one item's data fits the
      // negotiated PDU with headroom for headers.
      final maxRun = _pduSize - 32;
      final runs = _coalesce(group.values, maxRun: maxRun);
      // Pack runs into requests: item specs cost 12 bytes each in the
      // request, replies cost 4 + data (+pad) each.
      var batch = <({int start, int count})>[];
      var requestBytes = 12 + 2;
      var replyBytes = 14 + 2;
      Future<void> flush() async {
        if (batch.isEmpty) return;
        await _readRuns(group, batch, entries);
        batch = [];
        requestBytes = 12 + 2;
        replyBytes = 14 + 2;
      }

      for (final run in runs) {
        final itemReply = 4 + run.count + (run.count.isOdd ? 1 : 0);
        if (batch.length >= 20 ||
            requestBytes + 12 > _pduSize ||
            replyBytes + itemReply > _pduSize) {
          await flush();
        }
        batch.add(run);
        requestBytes += 12;
        replyBytes += itemReply;
      }
      await flush();
    }

    return [
      for (final address in addresses)
        entries[address] ?? PlcBatchEntry.failed(address, S7Error('not read')),
    ];
  }

  List<({int start, int count})> _coalesce(
    Iterable<S7Address> points, {
    required int maxRun,
  }) {
    final spans = points
        .map((p) => (start: p.byteOffset, end: p.byteOffset + p.byteLength - 1))
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    final runs = <({int start, int count})>[];
    int? start;
    int? end;
    for (final span in spans) {
      if (start == null ||
          end == null ||
          span.start > end + 1 ||
          span.end - start + 1 > maxRun) {
        if (start != null && end != null) {
          runs.add((start: start, count: end - start + 1));
        }
        start = span.start;
        end = span.end;
      } else if (span.end > end) {
        end = span.end;
      }
    }
    if (start != null && end != null) {
      runs.add((start: start, count: end - start + 1));
    }
    return runs;
  }

  /// Reads a batch of runs of one area/DB group in a single multi-item
  /// request and distributes the bytes to the requested addresses.
  Future<void> _readRuns(
    Map<String, S7Address> group,
    List<({int start, int count})> runs,
    Map<String, PlcBatchEntry> entries,
  ) async {
    final sample = group.values.first;
    final items = [
      for (final run in runs)
        (
          S7Address(
            area: sample.area,
            dbNumber: sample.dbNumber,
            byteOffset: run.start,
            width: S7Width.byte,
          ),
          run.count,
        ),
    ];
    final List<S7ReadItem> replies;
    try {
      final reply = await _exchange(
        readRequest(reference: _nextReference(), items: items),
      );
      replies = parseReadItems(_decodeS7(reply), items.length);
    } on S7Error catch (error) {
      for (final entry in group.entries) {
        for (final run in runs) {
          if (_inside(entry.value, run) && !entries.containsKey(entry.key)) {
            entries[entry.key] = PlcBatchEntry.failed(entry.key, error);
          }
        }
      }
      return;
    }

    for (var i = 0; i < runs.length; i++) {
      final run = runs[i];
      final item = i < replies.length
          ? replies[i]
          : S7ReadItem(code: 0, bytes: Uint8List(0));
      if (!item.ok) {
        final code = item.code;
        final splittable = (code == S7ItemCode.outOfRange ||
                code == S7ItemCode.objectMissing) &&
            run.count > 1;
        if (splittable) {
          // Part of the run may exist (a CPU with a smaller M area, a
          // shorter DB) — split in half and retry each side.
          final half = run.count ~/ 2;
          await _readRuns(group, [(start: run.start, count: half)], entries);
          await _readRuns(
            group,
            [(start: run.start + half, count: run.count - half)],
            entries,
          );
          continue;
        }
        for (final entry in group.entries) {
          if (_inside(entry.value, run) && !entries.containsKey(entry.key)) {
            _dead.add(entry.key);
            entries[entry.key] = PlcBatchEntry.failed(
              entry.key,
              S7ItemCode.toError(code, entry.value),
            );
          }
        }
        continue;
      }
      for (final entry in group.entries) {
        final parsed = entry.value;
        if (!_inside(parsed, run) || entries.containsKey(entry.key)) continue;
        final offset = parsed.byteOffset - run.start;
        if (offset + parsed.byteLength > item.bytes.length) continue;
        var bytes = Uint8List.sublistView(
          item.bytes,
          offset,
          offset + parsed.byteLength,
        );
        if (parsed.isBit) {
          bytes = Uint8List.fromList([
            (bytes[0] >> parsed.bit!) & 1,
          ]);
        }
        entries[entry.key] = PlcBatchEntry.ok(_value(entry.key, parsed, bytes));
      }
    }
  }

  bool _inside(S7Address address, ({int start, int count}) run) =>
      address.byteOffset >= run.start &&
      address.byteOffset + address.byteLength - 1 <= run.start + run.count - 1;

  // ---- identification ----

  /// Reads SZL 0x0011 (module identification) — used by the network
  /// scan to label the card "S7-1500 (6ES7 …, V2.9)".
  Future<S7Identity> identify() async {
    final reply = await _exchange(
      szlReadRequest(reference: _nextReference(), szlId: 0x0011),
    );
    final records = parseSzlModuleRecords(_decodeS7(reply));
    if (records.isEmpty) {
      throw S7Error('the CPU returned no identification data');
    }
    final module = records.firstWhere(
      (r) => r.index == 0x0001,
      orElse: () => records.first,
    );
    return S7Identity(
      model: modelFromOrderNumber(module.orderNumber),
      orderNumber: module.orderNumber,
      version: module.version,
    );
  }

  /// "6ES7 515-…" → "S7-1500" and friends.
  static String modelFromOrderNumber(String orderNumber) {
    final match = RegExp(r'6ES7\s*(\d)').firstMatch(orderNumber);
    return switch (match?.group(1)) {
      '2' => 'S7-1200',
      '3' => 'S7-300',
      '4' => 'S7-400',
      '5' => 'S7-1500',
      '1' => 'ET 200 CPU',
      _ => 'S7 PLC',
    };
  }
}
