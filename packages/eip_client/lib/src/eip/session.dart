import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'encapsulation.dart';

/// A registered EtherNet/IP session over TCP 44818.
///
/// One request in flight at a time: requests are serialized through an
/// internal queue, which is all the MVP polling loop needs.
class EipSession {
  EipSession(this.host,
      {this.port = 44818,
      this.connectTimeout = const Duration(seconds: 5),
      this.requestTimeout = const Duration(seconds: 5),
      this.keepAliveInterval = const Duration(seconds: 30)});

  final String host;
  final int port;
  final Duration connectTimeout;
  final Duration requestTimeout;

  /// Logix drops idle encapsulation sessions after ~1 minute; a NOP is
  /// sent when nothing else went out for this long. Null disables it.
  final Duration? keepAliveInterval;

  Socket? _socket;
  int _sessionHandle = 0;
  final BytesBuilder _rxBuffer = BytesBuilder();
  Completer<EncapPacket>? _pending;
  Future<void> _queue = Future.value();
  Timer? _keepAliveTimer;
  DateTime _lastActivity = DateTime.now();

  bool get isConnected => _socket != null && _sessionHandle != 0;
  int get sessionHandle => _sessionHandle;

  Future<void> connect() async {
    if (isConnected) return;
    final socket = await Socket.connect(host, port, timeout: connectTimeout);
    socket.setOption(SocketOption.tcpNoDelay, true);
    _socket = socket;
    socket.listen(_onData, onError: _onSocketDown, onDone: _onSocketDown);

    final reply = await _sendReceive(EncapPacket.registerSession());
    if (reply.status != 0) {
      await close();
      throw EipError(
          'RegisterSession rejected, status 0x${reply.status.toRadixString(16)}');
    }
    _sessionHandle = reply.sessionHandle;

    final interval = keepAliveInterval;
    if (interval != null) {
      _keepAliveTimer = Timer.periodic(interval, (_) {
        if (isConnected &&
            DateTime.now().difference(_lastActivity) >= interval) {
          nop();
        }
      });
    }
  }

  /// Sends a CIP request via SendRRData and returns the CIP reply payload.
  Future<Uint8List> sendRRData(Uint8List cip) async {
    if (!isConnected) throw EipError('session is not connected');
    final reply =
        await _sendReceive(EncapPacket.sendRRData(_sessionHandle, cip));
    if (reply.status != 0) {
      throw EipError(
          'SendRRData failed, status 0x${reply.status.toRadixString(16)}');
    }
    return reply.unpackSendRRData();
  }

  /// Cheap keep-alive; a NOP gets no reply.
  Future<void> nop() async {
    _lastActivity = DateTime.now();
    _socket?.add(EncapPacket(command: EncapCommand.nop).encode());
  }

  Future<void> close() async {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    final socket = _socket;
    if (socket != null && _sessionHandle != 0) {
      try {
        socket.add(EncapPacket.unregisterSession(_sessionHandle).encode());
        await socket.flush();
      } catch (_) {
        // The session is going away either way.
      }
    }
    _sessionHandle = 0;
    _socket = null;
    _rxBuffer.clear();
    await socket?.close();
  }

  Future<EncapPacket> _sendReceive(EncapPacket request) {
    final result = _queue.then((_) async {
      final socket = _socket;
      if (socket == null) throw EipError('socket is closed');
      final completer = Completer<EncapPacket>();
      _pending = completer;
      _lastActivity = DateTime.now();
      socket.add(request.encode());
      try {
        return await completer.future.timeout(requestTimeout,
            onTimeout: () =>
                throw EipError('no reply from $host in $requestTimeout'));
      } finally {
        _pending = null;
      }
    });
    // Keep the queue alive even when this request fails.
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  void _onData(Uint8List chunk) {
    _rxBuffer.add(chunk);
    var bytes = _rxBuffer.toBytes();
    while (true) {
      final length = EncapPacket.packetLength(bytes);
      if (length == null) break;
      final packet = EncapPacket.decode(bytes);
      bytes = Uint8List.sublistView(bytes, length);
      _pending?.complete(packet);
    }
    _rxBuffer.clear();
    _rxBuffer.add(bytes);
  }

  void _onSocketDown([Object? error, StackTrace? _]) {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    _sessionHandle = 0;
    _socket = null;
    final pending = _pending;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(EipError(
          'connection to $host lost${error == null ? '' : ': $error'}'));
    }
  }
}
