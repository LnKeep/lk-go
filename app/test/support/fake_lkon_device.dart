// A fake LineKeeper device ("LK On") for the gateway-source tests: an
// in-process HttpServer that answers from the canonical examples in
// test/fixtures/lkgo_source_examples.json (copied from
// the device's published examples), the way
// test/gateway_sync_test.dart fakes a gateway.
import 'dart:convert';
import 'dart:io';

/// The examples file, decoded once per call.
Map<String, dynamic> loadLkgoExamples() =>
    jsonDecode(
          File('test/fixtures/lkgo_source_examples.json').readAsStringSync(),
        )
        as Map<String, dynamic>;

/// What the fake sends back.
class FakeReply {
  FakeReply(this.status, this.body, {this.headers = const {}});

  /// A reply taken from the examples file (status, body and headers).
  factory FakeReply.example(Map<String, dynamic> examples, String name) {
    final example = examples[name] as Map<String, dynamic>;
    return FakeReply(
      example['status'] as int,
      example['body'],
      headers: {
        for (final e in ((example['headers'] as Map?) ?? const {}).entries)
          e.key as String: e.value as String,
      },
    );
  }

  final int status;
  final Object? body;
  final Map<String, String> headers;
}

/// One request the fake saw.
class FakeRequest {
  FakeRequest(
    this.method,
    this.path,
    this.token,
    this.body, {
    this.query = const {},
  });
  final String method;
  final String path;

  /// The query parameters (`/api/diagnose/explain?tag=X` -> {tag: X}).
  final Map<String, String> query;

  /// The bearer token, null when the request had none.
  final String? token;
  final Object? body;
}

typedef FakeRoute = FakeReply Function(FakeRequest request);

class FakeLkOnDevice {
  FakeLkOnDevice._(this.server, this.examples) {
    server.listen(_handle);
    _installDefaults();
  }

  static Future<FakeLkOnDevice> start() async => FakeLkOnDevice._(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    loadLkgoExamples(),
  );

  final HttpServer server;
  final Map<String, dynamic> examples;
  int get port => server.port;
  String get host => '127.0.0.1';

  /// Every request, in order.
  final List<FakeRequest> requests = [];

  /// `METHOD /path` -> answer. Tests replace entries to change behaviour.
  final Map<String, FakeRoute> routes = {};

  /// Gets every request first; true when it took the request over (a
  /// WebSocket upgrade, see fake_remote_device.dart). Unset, the fake
  /// answers plain HTTP only.
  Future<bool> Function(HttpRequest request)? upgrade;

  /// Run when the fake closes (WebSockets are no longer the HttpServer's:
  /// whoever opened one closes it here).
  final List<void Function()> onClose = [];

  /// The device id `/api/health` reports.
  String get deviceId =>
      (examples['health']['body'] as Map)['device_id'] as String;

  /// The token `login_viewer` hands out, and the only one the fake accepts
  /// on authenticated routes.
  String get validToken =>
      (examples['login_viewer']['body'] as Map)['token'] as String;

  /// The viewer password the fake accepts (from `login_viewer`).
  String get viewerPassword =>
      (examples['login_viewer']['request']['body'] as Map)['password']
          as String;

  /// False: the fake answers viewer sign-ins with `login_viewer_disabled`.
  bool viewerEnabled = true;

  int count(String method, String path) =>
      requests.where((r) => r.method == method && r.path == path).length;

  FakeReply example(String name) => FakeReply.example(examples, name);

  /// Replaces what `/api/health` answers.
  void setHealth(Map<String, Object?> body) =>
      routes['GET /api/health'] = (_) => FakeReply(200, body);

  /// `/api/health` without `device_id`: a device from before LK On sources.
  void removeDeviceId() {
    final body = Map<String, Object?>.from(
      examples['health']['body'] as Map<String, dynamic>,
    )..remove('device_id');
    setHealth(body);
  }

  void _installDefaults() {
    routes['GET /api/health'] = (_) => example('health');
    routes['POST /api/auth/login'] = (req) {
      final body = (req.body as Map?) ?? const {};
      if (body['role'] == 'viewer') {
        if (!viewerEnabled) return example('login_viewer_disabled');
        if (body['password'] == viewerPassword) return example('login_viewer');
      }
      return example('login_wrong_password');
    };
    routes['GET /api/auth/check'] = _authed(
      (_) => example('auth_check_viewer'),
    );
    routes['GET /api/tags'] = _authed((_) => example('browse_tags'));
    routes['GET /api/io'] = _authed((_) => example('io_modules'));
    routes['POST /api/read'] = _authed((_) => example('read'));
  }

  /// Wraps a route so it needs the valid token (401 otherwise).
  FakeRoute _authed(FakeRoute inner) =>
      (req) => req.token == validToken
      ? inner(req)
      : FakeReply(401, {'detail': 'Invalid or expired token'});

  /// [authed] for tests that install their own route.
  FakeRoute authed(FakeRoute inner) => _authed(inner);

  Future<void> _handle(HttpRequest req) async {
    if (upgrade != null && await upgrade!(req)) return;
    final text = await utf8.decodeStream(req);
    final auth = req.headers.value('authorization');
    final request = FakeRequest(
      req.method,
      req.uri.path,
      auth != null && auth.startsWith('Bearer ') ? auth.substring(7) : null,
      text.isEmpty ? null : jsonDecode(text),
      query: req.uri.queryParameters,
    );
    requests.add(request);
    final route = routes['${req.method} ${req.uri.path}'];
    final reply = route == null
        ? FakeReply(404, {'detail': 'Not Found'})
        : route(request);
    req.response.statusCode = reply.status;
    reply.headers.forEach(req.response.headers.set);
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode(reply.body));
    await req.response.close();
  }

  Future<void> close() {
    for (final close in onClose) {
      close();
    }
    return server.close(force: true);
  }
}
