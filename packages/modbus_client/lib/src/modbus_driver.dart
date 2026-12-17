import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:eip_client/core.dart';

import 'address.dart';
import 'frame.dart';

/// What a device says it is (FC43/14 basic objects).
class ModbusDeviceIdentity {
  const ModbusDeviceIdentity({
    required this.vendor,
    required this.product,
    required this.revision,
  });

  final String vendor;
  final String product;
  final String revision;

  @override
  String toString() => [
        if (vendor.isNotEmpty) vendor,
        if (product.isNotEmpty) product,
        if (revision.isNotEmpty) revision,
      ].join(' ');
}

/// Modbus TCP driver behind the app's protocol-agnostic [PlcDriver]
/// seam. One socket, one request in flight at a time (many field
/// devices cannot pipeline), addresses in the package's shared grammar
/// ("hr100", "co34", "hr100:f32", "hr100.3" — see address.dart).
///
/// [readMany] coalesces contiguous addresses into block reads (up to
/// 125 registers per FC3/FC4, 2000 bits per FC1/FC2) — a 500-address
/// sweep costs a handful of requests instead of hundreds.
/// When a device rejects part of a block (ILLEGAL DATA ADDRESS), the
/// block splits in half recursively so existing points keep reading;
/// dead addresses are remembered until the next [connect] and cost
/// nothing afterwards.
class ModbusDriver extends PlcDriver {
  ModbusDriver(
    this.host, {
    this.port = 502,
    this.unitId = 1,
    this.swapWords = false,
    this.timeout = const Duration(seconds: 2),
  });

  final String host;
  final int port;

  /// Unit/slave ID; 1 for most standalone devices, meaningful behind
  /// serial gateways.
  final int unitId;

  /// 32-bit word order: false = the first register holds the HIGH word
  /// (the common convention), true = low word first. Mutable so the
  /// address screen's live preview can flip it without reconnecting.
  bool swapWords;

  /// Per-request reply deadline.
  final Duration timeout;

  Socket? _socket;
  final BytesBuilder _buffer = BytesBuilder();
  int _transactionId = 0;
  Completer<ModbusResponse>? _pending;
  int _pendingId = -1;
  int _pendingFunction = -1;
  Future<void> _queue = Future.value();

  /// Addresses the device refused with ILLEGAL DATA ADDRESS / ILLEGAL
  /// FUNCTION — skipped in later sweeps. Cleared on [connect].
  final Set<String> _dead = {};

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
  }

  @override
  Future<void> disconnect() async {
    final socket = _socket;
    _socket = null;
    _failPending(ModbusError('connection closed'));
    if (socket != null) {
      try {
        socket.destroy();
      } catch (_) {}
    }
  }

  void _dropSocket() {
    _socket?.destroy();
    _socket = null;
    _failPending(ModbusError('connection lost'));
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
      final length = ModbusResponse.frameLength(bytes);
      if (length == null) return;
      _buffer.clear();
      _buffer.add(Uint8List.sublistView(bytes, length));
      final frame = Uint8List.sublistView(bytes, 0, length);
      final pending = _pending;
      if (pending == null || pending.isCompleted) continue;
      // Match the MBAP transaction id (and the echoed function code)
      // BEFORE decoding: decode throws on exception frames, and a stale
      // exception from a timed-out request must be dropped, not allowed
      // to fail the current waiter with someone else's error.
      if (ByteData.sublistView(frame).getUint16(0) != _pendingId) continue;
      if (frame.length >= 8 && frame[7] & 0x7F != _pendingFunction) continue;
      try {
        final response = ModbusResponse.decode(frame);
        _pending = null;
        pending.complete(response);
      } on ModbusError catch (error) {
        _pending = null;
        pending.completeError(error);
      }
    }
  }

  /// Sends one frame and awaits its reply. Serialized: the next request
  /// goes out only after the previous one answered or timed out.
  Future<ModbusResponse> _request(
    Uint8List Function(int transactionId) build,
  ) {
    final result = _queue.then((_) async {
      final socket = _socket;
      if (socket == null) throw ModbusError('not connected');
      final id = _transactionId = (_transactionId + 1) & 0xFFFF;
      final completer = Completer<ModbusResponse>();
      final frame = build(id);
      _pending = completer;
      _pendingId = id;
      _pendingFunction = frame[7] & 0x7F;
      socket.add(frame);
      try {
        return await completer.future.timeout(
          timeout,
          onTimeout: () {
            if (identical(_pending, completer)) _pending = null;
            throw ModbusError('no reply from $host (unit $unitId)');
          },
        );
      } finally {
        if (identical(_pending, completer)) _pending = null;
      }
    });
    // Keep the queue alive whatever this request's outcome.
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  // ---- reads ----

  @override
  Future<List<TagInfo>> browse() async => const [];

  @override
  Future<PlcValue> read(String address) async {
    final parsed = ModbusAddress.parse(address);
    if (parsed.area.isRegister) {
      final words = await _readRegisterBlock(
        parsed.area,
        parsed.offset,
        parsed.count,
      );
      return _registerValue(address, parsed, words);
    }
    final bits = await _readBitBlock(parsed.area, parsed.offset, 1);
    return PlcValue(
      address: address,
      typeName: 'BOOL',
      value: bits.first,
      raw: [bits.first ? 1 : 0],
    );
  }

  Future<List<int>> _readRegisterBlock(
    ModbusArea area,
    int start,
    int count,
  ) async {
    final response = await _request(
      (id) => ModbusRequest.readRegisters(
        id,
        unitId,
        inputRegisters: area == ModbusArea.inputRegister,
        start: start,
        count: count,
      ),
    );
    final words = response.registers();
    if (words.length < count) {
      throw ModbusError('device returned ${words.length}/$count registers');
    }
    return words;
  }

  Future<List<bool>> _readBitBlock(
      ModbusArea area, int start, int count) async {
    final response = await _request(
      (id) => ModbusRequest.readBits(
        id,
        unitId,
        discreteInputs: area == ModbusArea.discreteInput,
        start: start,
        count: count,
      ),
    );
    return response.bits(count);
  }

  PlcValue _registerValue(
    String address,
    ModbusAddress parsed,
    List<int> words,
  ) {
    final raw = <int>[];
    for (final word in words) {
      raw
        ..add(word >> 8)
        ..add(word & 0xFF);
    }
    if (parsed.bit != null) {
      final on = (words.first >> parsed.bit!) & 1 == 1;
      return PlcValue(address: address, typeName: 'BOOL', value: on, raw: raw);
    }
    final value = switch (parsed.type) {
      ModbusType.uint16 => words.first,
      ModbusType.int16 => words.first.toSigned(16),
      ModbusType.uint32 => _combine(words),
      ModbusType.int32 => _combine(words).toSigned(32),
      ModbusType.float32 => _float(_combine(words)),
      ModbusType.bit => words.first & 1 == 1,
    };
    return PlcValue(
      address: address,
      typeName: parsed.typeName,
      value: value,
      raw: raw,
    );
  }

  int _combine(List<int> words) =>
      swapWords ? (words[1] << 16) | words[0] : (words[0] << 16) | words[1];

  double _float(int combined) {
    final bytes = ByteData(4)..setUint32(0, combined);
    return bytes.getFloat32(0);
  }

  List<int> _split(int combined) => swapWords
      ? [combined & 0xFFFF, (combined >> 16) & 0xFFFF]
      : [(combined >> 16) & 0xFFFF, combined & 0xFFFF];

  // ---- writes ----

  @override
  Future<void> write(String address, Object value) async {
    final parsed = ModbusAddress.parse(address);
    if (!parsed.writable) {
      throw ModbusError(
        '${parsed.area == ModbusArea.discreteInput ? 'Discrete inputs' : 'Input registers'} '
        'are read-only in the device.',
      );
    }
    if (parsed.area == ModbusArea.coil) {
      final on = switch (value) {
        final bool v => v,
        final num v => v != 0,
        _ => throw ModbusError('A coil takes ON or OFF, not "$value".'),
      };
      await _request(
        (id) =>
            ModbusRequest.writeCoil(id, unitId, address: parsed.offset, on: on),
      );
      return;
    }
    if (parsed.bit != null) {
      // Bit inside a holding register: read-modify-write. Note this
      // races the PLC program the same way any Modbus RMW does.
      final on = switch (value) {
        final bool v => v,
        final num v => v != 0,
        _ => throw ModbusError('A bit takes ON or OFF, not "$value".'),
      };
      final words = await _readRegisterBlock(parsed.area, parsed.offset, 1);
      final mask = 1 << parsed.bit!;
      final updated = on ? words.first | mask : words.first & ~mask;
      await _request(
        (id) => ModbusRequest.writeRegister(
          id,
          unitId,
          address: parsed.offset,
          value: updated,
        ),
      );
      return;
    }
    if (value is! num) {
      throw ModbusError('A register takes a number, not "$value".');
    }
    switch (parsed.type) {
      case ModbusType.float32:
        final bytes = ByteData(4)..setFloat32(0, value.toDouble());
        final combined = bytes.getUint32(0);
        await _writeTwo(parsed.offset, _split(combined));
      case ModbusType.int32 || ModbusType.uint32:
        final raw = _wholeNumber(value, parsed);
        _checkRange(
          raw,
          parsed,
          parsed.type == ModbusType.int32 ? -2147483648 : 0,
          parsed.type == ModbusType.int32 ? 2147483647 : 4294967295,
        );
        await _writeTwo(parsed.offset, _split(raw & 0xFFFFFFFF));
      case ModbusType.int16 || ModbusType.uint16 || ModbusType.bit:
        final raw = _wholeNumber(value, parsed);
        _checkRange(
          raw,
          parsed,
          parsed.type == ModbusType.int16 ? -32768 : 0,
          parsed.type == ModbusType.int16 ? 32767 : 65535,
        );
        await _request(
          (id) => ModbusRequest.writeRegister(
            id,
            unitId,
            address: parsed.offset,
            value: raw & 0xFFFF,
          ),
        );
    }
  }

  int _wholeNumber(num value, ModbusAddress parsed) {
    final asDouble = value.toDouble();
    if ((asDouble - asDouble.roundToDouble()).abs() > 1e-6) {
      throw ModbusError('${parsed.typeName} takes whole numbers only.');
    }
    return asDouble.round();
  }

  void _checkRange(int raw, ModbusAddress parsed, int min, int max) {
    if (raw < min || raw > max) {
      throw ModbusError(
        '$raw does not fit ${parsed.typeName} ($min..$max).',
      );
    }
  }

  Future<void> _writeTwo(int start, List<int> words) => _request(
        (id) => ModbusRequest.writeRegisters(id, unitId,
            start: start, values: words),
      );

  /// FC15 — writes [values] to consecutive coils starting at coil
  /// [start], chunked to the per-request limit.
  Future<void> writeCoils(int start, List<bool> values) async {
    for (var done = 0; done < values.length;) {
      final chunk = values.sublist(
        done,
        (done + ModbusLimits.coilsPerWrite).clamp(0, values.length),
      );
      await _request(
        (id) => ModbusRequest.writeCoils(id, unitId,
            start: start + done, values: chunk),
      );
      done += chunk.length;
    }
  }

  // ---- identification ----

  /// FC43/14 basic device identification — vendor, product code and
  /// revision, for the network-scan card. Throws [ModbusError] (many
  /// devices answer ILLEGAL FUNCTION — which still proves Modbus).
  Future<ModbusDeviceIdentity> readDeviceIdentification() async {
    final response = await _request(
      (id) => ModbusRequest.deviceIdentification(id, unitId),
    );
    final objects = response.deviceIdentification();
    return ModbusDeviceIdentity(
      vendor: objects[0]?.trim() ?? '',
      product: objects[1]?.trim() ?? '',
      revision: objects[2]?.trim() ?? '',
    );
  }

  // ---- batched reads ----

  @override
  Future<List<PlcBatchEntry>> readMany(List<String> addresses) async {
    final entries = <String, PlcBatchEntry>{};
    final byArea = <ModbusArea, List<ModbusAddress>>{};
    final spellings = <ModbusArea, Map<String, ModbusAddress>>{};
    for (final address in addresses) {
      if (entries.containsKey(address)) continue;
      final parsed = ModbusAddress.tryParse(address);
      if (parsed == null) {
        entries[address] = PlcBatchEntry.failed(
          address,
          ModbusError('Not a Modbus address: "$address"'),
        );
        continue;
      }
      if (_dead.contains(address)) {
        entries[address] = PlcBatchEntry.failed(
          address,
          ModbusError('no such register or coil in the device',
              exceptionCode: 0x02),
        );
        continue;
      }
      byArea.putIfAbsent(parsed.area, () => []).add(parsed);
      spellings.putIfAbsent(parsed.area, () => {})[address] = parsed;
    }

    for (final area in byArea.keys) {
      final requested = spellings[area]!;
      final runs = _coalesce(
        requested.values,
        maxPerRequest: area.isRegister
            ? ModbusLimits.registersPerRead
            : ModbusLimits.bitsPerRead,
      );
      for (final run in runs) {
        await _readRun(area, run, requested, entries);
      }
    }
    return [
      for (final address in addresses)
        entries[address] ??
            PlcBatchEntry.failed(address, ModbusError('not read')),
    ];
  }

  /// Groups sorted spans into contiguous runs capped by the per-request
  /// limit. A run is (start, count).
  List<({int start, int count})> _coalesce(
    Iterable<ModbusAddress> points, {
    required int maxPerRequest,
  }) {
    final spans = points
        .map((p) => (start: p.offset, end: p.offset + p.count - 1))
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    final runs = <({int start, int count})>[];
    int? start;
    int? end;
    for (final span in spans) {
      if (start == null ||
          end == null ||
          span.start > end + 1 ||
          span.end - start + 1 > maxPerRequest) {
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

  /// Reads one run and fills entries for every requested address inside
  /// it. On ILLEGAL DATA ADDRESS the run splits in half so the part the
  /// device does have keeps working; single dead addresses are cached.
  Future<void> _readRun(
    ModbusArea area,
    ({int start, int count}) run,
    Map<String, ModbusAddress> requested,
    Map<String, PlcBatchEntry> entries,
  ) async {
    List<int>? words;
    List<bool>? bits;
    try {
      if (area.isRegister) {
        words = await _readRegisterBlock(area, run.start, run.count);
      } else {
        bits = await _readBitBlock(area, run.start, run.count);
      }
    } on ModbusError catch (error) {
      final splittable =
          (error.isIllegalDataAddress || error.isIllegalFunction) &&
              run.count > 1;
      if (splittable) {
        final half = run.count ~/ 2;
        await _readRun(
            area, (start: run.start, count: half), requested, entries);
        await _readRun(
          area,
          (start: run.start + half, count: run.count - half),
          requested,
          entries,
        );
        return;
      }
      for (final entry in requested.entries) {
        final parsed = entry.value;
        final inside = parsed.offset >= run.start &&
            parsed.offset + parsed.count - 1 <= run.start + run.count - 1;
        if (!inside || entries.containsKey(entry.key)) continue;
        if (error.exceptionCode != null) _dead.add(entry.key);
        entries[entry.key] = PlcBatchEntry.failed(entry.key, error);
      }
      return;
    }

    for (final entry in requested.entries) {
      final parsed = entry.value;
      final offset = parsed.offset - run.start;
      final last = offset + parsed.count - 1;
      if (offset < 0 || entries.containsKey(entry.key)) continue;
      if (area.isRegister) {
        if (last >= words!.length) continue;
        entries[entry.key] = PlcBatchEntry.ok(
          _registerValue(
            entry.key,
            parsed,
            words.sublist(offset, offset + parsed.count),
          ),
        );
      } else {
        if (last >= bits!.length) continue;
        entries[entry.key] = PlcBatchEntry.ok(
          PlcValue(
            address: entry.key,
            typeName: 'BOOL',
            value: bits[offset],
            raw: [bits[offset] ? 1 : 0],
          ),
        );
      }
    }
  }
}
