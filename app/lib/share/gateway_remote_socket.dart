/// The dart:io side of the command socket (`WS /ws/command`): a
/// [RemoteSocketLink] over a `WebSocket`. Kept apart from
/// `gateway_remote.dart` so app state stays platform-neutral.
library;

import 'dart:async';
import 'dart:io';

import 'gateway_remote.dart';

/// Opens the command socket of the device at [url] with [headers]
/// (`Authorization: Bearer <token>` — the token never goes in the URL).
/// A refused upgrade (a Viewer token is closed before it is accepted)
/// raises a [WebSocketException]; so does a device that does not answer
/// within [timeout].
Future<RemoteSocketLink> openRemoteSocketLink(
  Uri url,
  Map<String, String> headers, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final socket = await WebSocket.connect(
    url.toString(),
    headers: headers,
  ).timeout(timeout);
  return _IoLink(socket);
}

class _IoLink implements RemoteSocketLink {
  _IoLink(this._socket);

  final WebSocket _socket;

  @override
  void listen({
    required void Function(String frame) onFrame,
    required void Function(int? closeCode) onClosed,
  }) {
    _socket.listen(
      (event) {
        if (event is String) onFrame(event);
      },
      onError: (_) {},
      onDone: () => onClosed(_socket.closeCode),
      cancelOnError: false,
    );
  }

  @override
  void send(String frame) {
    if (_socket.readyState == WebSocket.open) _socket.add(frame);
  }

  @override
  Future<void> close() => _socket.close();
}
