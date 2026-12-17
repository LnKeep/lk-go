import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:eip_client/core.dart';

import '../model/models.dart' show lkOnDefaultPort;
import '../share/gateway_access.dart';
import '../share/gateway_devices.dart' show gatewayDeviceKey;
import '../share/gateway_http.dart';
import '../share/gateway_remote.dart';
import '../share/gateway_remote_socket.dart';
import '../share/gateway_sync.dart' show GatewaySession, GatewaySessionStore;

/// Looks a stored sign-in up by its session-store key.
typedef GatewaySessionLookup = Future<GatewaySession?> Function(String key);

/// A LineKeeper device ("LK On") used as a data source, next to the direct
/// PLC drivers: the phone talks to the device's HTTP API and the device
/// answers from its own snapshot of the PLC.
///
/// View only until the device has answered `GET /api/remote/state` with
/// `configured: true`: [isReadOnly] is true and [write] refuses, and the UI
/// switches every write control off the way it does for the other
/// read-only drivers. With remote control set up on the device the phone
/// commands through the device and only through it — [pulse],
/// [setValue] (which is what [write] does), a hold session over the
/// command socket — and the device decides, behind its key switch.
/// Contracts: lk-on/docs/LKGO_SOURCE_CONTRACT.md §7 (reading) and
/// lk-on/docs/REMOTE_CONTROL_CONTRACT.md §14 (commands).
///
/// Besides values, the device's alarms, history and explanations are read
/// through [authorizedRequest] — the only way feature code reaches the
/// device, so the token never leaves this class.
class GatewayDriver implements PlcDriver, GatewayAccess, RemoteAccess {
  GatewayDriver(
    this.host, {
    this.port = lkOnDefaultPort,
    this.gatewayKey,
    GatewaySessionLookup? sessionLookup,
    this.loadingRetry = const Duration(seconds: 1),
    this.loadingTimeout = const Duration(seconds: 10),
  }) : _lookup = sessionLookup ?? GatewaySessionStore().read;

  /// Shown when the device has no `device_id`, i.e. runs software from
  /// before it could be a data source.
  static const String updateMessage =
      'Update LK On to use it as a data source.';

  static const String signInMessage = 'Sign in to the device to read its data.';

  static const String expiredMessage =
      'Your sign-in to the device has expired or was refused. Sign in again.';

  static const String differentDeviceMessage =
      'A different LineKeeper device answers at this address now. Edit the '
      'connection and choose the device again.';

  static const String plcOfflineMessage =
      'The device is not connected to a PLC.';

  /// The device reads at most this many names per `POST /api/read`.
  static const int maxBatch = 500;

  /// Longest tag name the device accepts.
  static const int maxNameLength = 256;

  @override
  final String host;
  @override
  final int port;

  /// Session-store key of this device (`device:<device_id>`), as saved on
  /// the connection. Null: derived from the device's own `device_id`.
  final String? gatewayKey;

  /// How long [browse] waits between tries while the device is still
  /// loading its data, and for how long in total.
  final Duration loadingRetry;
  final Duration loadingTimeout;

  final GatewaySessionLookup _lookup;

  bool _connected = false;
  String? _token;
  String? _deviceId;
  String? _role;
  String? _plcStatus;
  String? _readStatus;
  int? _readAgeMs;

  // Remote control (contract §14). Nothing is commanded until the device
  // has said, in this connection, that remote control is set up.
  bool? _remoteSupported;
  bool _remoteConfigured = false;
  RemoteState? _lastRemoteState;
  int _stateEpoch = 0;
  RemoteCommandSocket? _commands;
  final StreamController<RemoteState> _states =
      StreamController<RemoteState>.broadcast(sync: true);

  /// The device's id from `/api/health` (set by [connect]).
  @override
  String? get deviceId => _deviceId;

  /// Role of the signed-in session ("viewer", "operator", "engineer").
  @override
  String? get role => _role;

  /// `plc.status` of the device's last health answer.
  String? get plcStatus => _plcStatus;

  /// `status` of the last read: "online", "reconnecting" (the device
  /// serves its last snapshot) or "emulator".
  String? get readStatus => _readStatus;

  /// Age of the device's snapshot at the last read, in milliseconds.
  int? get readAgeMs => _readAgeMs;

  /// The session-store key in use once connected.
  @override
  String? get sessionKey =>
      gatewayKey ?? (_deviceId == null ? null : gatewayDeviceKey(_deviceId!));

  @override
  bool get isConnected => _connected;

  /// True until the device has answered `/api/remote/state` with
  /// `configured: true` in this connection.
  @override
  bool get isReadOnly => !_remoteConfigured;

  @override
  bool? get remoteSupported => _remoteSupported;

  @override
  RemoteState? get lastRemoteState => _lastRemoteState;

  @override
  Stream<RemoteState> get remoteStates => _states.stream;

  @override
  Future<void> connect() async {
    _connected = false;
    // A new connection asks again before anything is commanded.
    _remoteConfigured = false;
    final health = await _call('GET', '/api/health');
    final id = health is Map ? health['device_id'] : null;
    if (id is! String || id.isEmpty) {
      throw GatewayException(updateMessage);
    }
    final expected = gatewayKey;
    if (expected != null && expected != gatewayDeviceKey(id)) {
      // Never hand one device's token to another one.
      throw GatewayException(differentDeviceMessage);
    }
    _deviceId = id;
    final plc = health['plc'];
    _plcStatus = plc is Map && plc['status'] is String
        ? plc['status'] as String
        : null;

    final session = await _lookup(expected ?? gatewayDeviceKey(id));
    if (session == null) {
      throw GatewayAuthException(signInMessage, status: 401);
    }
    final check = await _call('GET', '/api/auth/check', token: session.token);
    _token = session.token;
    _role = check is Map && check['role'] is String
        ? check['role'] as String
        : session.role;
    _connected = true;
  }

  @override
  Future<void> disconnect() async {
    // Every hold ends first: the device writes 0 on a closed socket too.
    await releaseHolds();
    _connected = false;
    _token = null;
  }

  @override
  Future<PlcValue> read(String address) async {
    final entry = (await readMany([address])).single;
    if (!entry.isOk) throw entry.error!;
    return entry.value!;
  }

  /// A setpoint, through the device ([setValue]); refused here, without a
  /// request, until the device has said remote control is set up.
  @override
  Future<void> write(String address, Object value) async {
    _requireRemote();
    await setValue(address, value);
  }

  @override
  Future<List<PlcBatchEntry>> readMany(List<String> addresses) async {
    if (addresses.isEmpty) return const [];
    final token = _requireToken();
    final results = List<PlcBatchEntry?>.filled(addresses.length, null);
    final sendable = <int>[];
    for (var i = 0; i < addresses.length; i++) {
      final name = addresses[i].trim();
      if (name.isEmpty || name.length > maxNameLength) {
        // The device refuses the whole call for such a name.
        results[i] = PlcBatchEntry.failed(
          addresses[i],
          GatewayTagError('unknown_tag'),
        );
      } else {
        sendable.add(i);
      }
    }
    for (var start = 0; start < sendable.length; start += maxBatch) {
      final indexes = sendable.sublist(
        start,
        math.min(start + maxBatch, sendable.length),
      );
      final names = [for (final i in indexes) addresses[i]];
      final reply = await _call(
        'POST',
        '/api/read',
        token: token,
        body: {'tags': names},
      );
      final entries = _parseRead(names, reply);
      for (var k = 0; k < indexes.length; k++) {
        results[indexes[k]] = entries[k];
      }
    }
    return [for (final r in results) r!];
  }

  /// Matches the device's `values` to the asked names (request order,
  /// duplicates answered each time) and types them.
  List<PlcBatchEntry> _parseRead(List<String> names, Object? reply) {
    final values = reply is Map ? reply['values'] : null;
    if (reply is! Map || values is! List) {
      throw GatewayException('The device sent a reply the app cannot read.');
    }
    final status = reply['status'];
    _readStatus = status is String ? status : null;
    final age = reply['age_ms'];
    _readAgeMs = age is num ? age.toInt() : null;

    final byTag = <String, List<Map>>{};
    for (final value in values) {
      if (value is Map && value['tag'] is String) {
        byTag.putIfAbsent(value['tag'] as String, () => []).add(value);
      }
    }
    return [
      for (final name in names)
        _entryOf(
          name,
          (byTag[name]?.isEmpty ?? true) ? null : byTag[name]!.removeAt(0),
        ),
    ];
  }

  PlcBatchEntry _entryOf(String address, Map? entry) {
    if (entry == null) {
      return PlcBatchEntry.failed(address, GatewayTagError('missing_in_reply'));
    }
    final error = entry['error'];
    if (error is String) {
      return PlcBatchEntry.failed(address, GatewayTagError(error));
    }
    final type = entry['type'] is String ? entry['type'] as String : '';
    final value = _typed(type, entry['value']);
    if (value == null) {
      return PlcBatchEntry.failed(
        address,
        GatewayTagError('unsupported_value'),
      );
    }
    return PlcBatchEntry.ok(
      PlcValue(
        address: address,
        typeName: type.isNotEmpty ? type : _inferredType(value),
        value: value,
        raw: const [],
      ),
    );
  }

  static const _realTypes = {'REAL', 'LREAL'};

  /// bool / int / double / String for a JSON value of the device type
  /// [type]; null when the value is none of those. A whole number typed
  /// REAL arrives as a JSON integer and becomes a double.
  static Object? _typed(String type, Object? json) {
    if (type == 'BOOL' && json is num) return json != 0;
    return switch (json) {
      bool b => b,
      int i => _realTypes.contains(type) ? i.toDouble() : i,
      double d => d,
      String s => s,
      _ => null,
    };
  }

  static String _inferredType(Object value) => switch (value) {
    bool _ => 'BOOL',
    int _ => 'DINT',
    double _ => 'REAL',
    _ => 'STRING',
  };

  @override
  Future<List<TagInfo>> browse() async {
    final token = _requireToken();
    final clock = Stopwatch()..start();
    Object? tags;
    while (true) {
      try {
        tags = await _call('GET', '/api/tags', token: token);
        break;
      } on GatewayException catch (e) {
        if (e.status == 400) throw GatewayException(plcOfflineMessage);
        if (e.status == 503 && clock.elapsed < loadingTimeout) {
          await Future<void>.delayed(loadingRetry);
          continue;
        }
        rethrow;
      }
    }
    Object? io;
    try {
      io = await _call('GET', '/api/io', token: token);
    } on GatewayAuthException {
      rethrow;
    } on GatewayException {
      // The I/O list is a bonus: a device without it still has its tags.
    }
    return buildTagTree(tags, io);
  }

  /// One authorised request to the device (contract §14 A1: a viewer may
  /// read the alarm, history and explain endpoints). Same error mapping
  /// as the driver's own reads. A connection dropped by a refused token is
  /// re-established first, which reads the stored sign-in again — so a
  /// sign-in made since is used at once.
  @override
  Future<dynamic> authorizedRequest(
    String method,
    String path, {
    Object? body,
  }) async {
    if (!_connected) await connect();
    return _call(method, path, token: _requireToken(), body: body);
  }

  /// [authorizedRequest] for a remote control command, which may take
  /// longer to answer than a read (a pulse waits out the motion warning).
  Future<dynamic> commandRequest(
    String method,
    String path, {
    Object? body,
    Duration? timeout,
  }) async {
    if (!_connected) await connect();
    return _call(
      method,
      path,
      token: _requireToken(),
      body: body,
      timeout: timeout,
    );
  }

  String _requireToken() {
    final token = _token;
    if (!_connected || token == null) {
      throw GatewayAuthException(signInMessage, status: 401);
    }
    return token;
  }

  /// One request to the device with its failures in the app's terms: a
  /// refused token drops the connection (the poller then reconnects and
  /// finds the sign-in missing), timeouts and unreadable replies become
  /// [GatewayException]s.
  Future<dynamic> _call(
    String method,
    String path, {
    String? token,
    Object? body,
    Duration? timeout,
  }) async {
    try {
      return await gatewayRequest(
        method,
        host,
        port,
        path,
        token: token,
        body: body,
        answerTimeout: timeout ?? const Duration(seconds: 8),
      );
    } on GatewayAuthException catch (e) {
      if (e.status == 401) {
        _connected = false;
        throw GatewayAuthException(
          expiredMessage,
          status: 401,
          detail: e.detail,
        );
      }
      rethrow;
    } on TimeoutException {
      throw GatewayException('The device did not answer in time.');
    } on HttpException {
      throw GatewayException('The device closed the connection.');
    } on FormatException {
      throw GatewayException('The device sent a reply the app cannot read.');
    }
  }

  // ---- remote control (contract §14) ----

  /// Said once, before anything is sent: why a command is not possible.
  String get _readOnlyReason => switch (_remoteSupported) {
    false => RemoteCaptions.updateDevice,
    true when _lastRemoteState?.configured == false =>
      RemoteCaptions.notConfigured,
    _ => RemoteCaptions.checking,
  };

  /// The phone never commands a device that has not said, in this
  /// connection, that remote control is set up.
  void _requireRemote() {
    if (isReadOnly) throw UnsupportedError(_readOnlyReason);
  }

  void _noteRemoteState(RemoteState state) {
    _remoteSupported = true;
    _remoteConfigured = state.configured;
    _lastRemoteState = state;
    _stateEpoch++;
    _states.add(state);
  }

  RemoteState _parseState(Object? body) {
    try {
      return RemoteState.fromJson(body);
    } on FormatException {
      throw GatewayException('The device sent a reply the app cannot read.');
    }
  }

  /// Runs a remote call; a 4xx with `detail.code` becomes a
  /// [RemoteRefusal] (code, message and state kept, the state also noted),
  /// a plain 404 means the device has no remote control. Everything else,
  /// a 401 included, passes unchanged.
  Future<T> _remote<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on GatewayException catch (e) {
      if (e is RemoteRefusal) rethrow;
      if (e.status == 404 && e.code == null) {
        _remoteSupported = false;
        _remoteConfigured = false;
        _lastRemoteState = null;
        throw RemoteRefusal(
          code: 'remote_unavailable',
          message: RemoteCaptions.updateDevice,
          status: 404,
        );
      }
      if (e.code != null) {
        final refusal = RemoteRefusal.fromException(e);
        final state = refusal.state;
        if (state != null) _noteRemoteState(state);
        throw refusal;
      }
      rethrow;
    }
  }

  @override
  Future<RemoteState?> remoteState() async {
    final epoch = _stateEpoch;
    final Object? reply;
    try {
      reply = await authorizedRequest('GET', '/api/remote/state');
    } on GatewayException catch (e) {
      if (e.status == 404 && e.code == null) {
        _remoteSupported = false;
        _remoteConfigured = false;
        _lastRemoteState = null;
        return null;
      }
      rethrow;
    }
    final state = _parseState(reply);
    // A newer state arrived while this one was on its way: keep that.
    if (_stateEpoch != epoch) return _lastRemoteState ?? state;
    _noteRemoteState(state);
    return state;
  }

  @override
  Future<RemoteState> take(String name) async {
    _requireRemote();
    // The device cleans the name up as well (1–40 characters).
    final cleaned = name.trim().length > 40
        ? name.trim().substring(0, 40)
        : name.trim();
    return _remote(() async {
      final reply = await commandRequest(
        'POST',
        '/api/remote/take',
        body: {'name': cleaned, 'client': 'lkgo'},
      );
      final state = _parseState(reply is Map ? reply['state'] : null);
      _noteRemoteState(state);
      return state;
    });
  }

  /// Not behind [_requireRemote]: ending control is the fail-safe
  /// direction and is always sent.
  @override
  Future<RemoteState?> release() async {
    // Holds first, so the 0 is on its way whatever the request does.
    await releaseHolds();
    return _remote(() async {
      final reply = await commandRequest(
        'POST',
        '/api/remote/release',
        body: const <String, Object?>{},
      );
      final body = reply is Map ? reply['state'] : null;
      if (body == null) return null;
      final state = _parseState(body);
      _noteRemoteState(state);
      return state;
    });
  }

  @override
  Future<RemotePulseResult> pulse(String tag) async {
    _requireRemote();
    // One request, one pulse on the device (1, a pause, 0). The call
    // returns when the device is done: up to the motion warning plus the
    // pulse, hence the longer wait.
    return _remote(() async {
      final reply = await commandRequest(
        'POST',
        '/api/remote/pulse',
        body: {'tag': tag},
        timeout: const Duration(seconds: 20),
      );
      final map = reply is Map ? reply : const {};
      return RemotePulseResult(
        pulseMs: map['pulse_ms'] is num ? (map['pulse_ms'] as num).toInt() : 0,
        warnedMs: map['warned_ms'] is num
            ? (map['warned_ms'] as num).toInt()
            : 0,
        endedEarly: map['ended_early'] is String
            ? map['ended_early'] as String
            : null,
      );
    });
  }

  @override
  Future<RemoteSetResult> setValue(String tag, Object value) async {
    _requireRemote();
    return _remote(() async {
      final reply = await commandRequest(
        'POST',
        '/api/remote/set',
        body: {'tag': tag, 'value': value is bool ? value : '$value'},
        // A setpoint can wait out the motion warning as well.
        timeout: const Duration(seconds: 20),
      );
      final map = reply is Map ? reply : const {};
      return RemoteSetResult(
        value: map['value'] ?? value,
        warnedMs: map['warned_ms'] is num
            ? (map['warned_ms'] as num).toInt()
            : 0,
      );
    });
  }

  @override
  RemoteHold holdStart(String tag, {String? label}) {
    _requireRemote();
    final commands = _commands ??= RemoteCommandSocket(
      open: _openCommandLink,
      onState: _noteRemoteState,
      // The device did not accept the token: the next call asks for a
      // sign-in again.
      onAuthLost: () => _connected = false,
    );
    return commands.start(tag, label: label);
  }

  Future<RemoteSocketLink> _openCommandLink() {
    // The token goes in the header, never in the URL.
    final token = _requireToken();
    return openRemoteSocketLink(
      Uri(scheme: 'ws', host: host, port: port, path: '/ws/command'),
      {'Authorization': 'Bearer $token'},
    );
  }

  @override
  Future<void> releaseHolds() async => _commands?.releaseAll();

  /// Categories whose entries are structures (timers, counters, UDTs).
  static const _structCategories = {
    'TIMER',
    'COUNTER',
    'UDT',
    'TIMER_ARRAY',
    'COUNTER_ARRAY',
    'UDT_ARRAY',
  };
  static const _structArrayCategories = {
    'TIMER_ARRAY',
    'COUNTER_ARRAY',
    'UDT_ARRAY',
  };

  /// The tag tree the tag browser shows, from the bodies of `GET
  /// /api/tags` and `GET /api/io` — the same tree LogixDriver builds for
  /// a PLC it talks to directly (contract §7, "browse()").
  static List<TagInfo> buildTagTree(Object? tagsReply, Object? ioReply) {
    final out = <TagInfo>[];
    final categories = tagsReply is Map ? tagsReply['tags'] : null;
    if (categories is Map) {
      for (final MapEntry(key: category, value: list) in categories.entries) {
        // I/O channels come from /api/io, one node per module.
        if (category == 'IO' || category == 'MODULE' || list is! List) continue;
        for (final entry in list) {
          if (entry is Map) out.add(_tagOf('$category', entry));
        }
      }
    }
    if (ioReply is List) {
      for (final module in ioReply) {
        if (module is Map) out.add(_ioModuleOf(module));
      }
    }
    return out;
  }

  static String _str(Object? v) => v is String ? v : '';

  static TagInfo _tagOf(String category, Map entry) {
    final name = _str(entry['name']);
    final type = _str(entry['type']);
    final structure = _structCategories.contains(category);
    if (entry['is_array'] == true) {
      final elements = entry['elements'];
      return TagInfo(
        name: name,
        typeName: type,
        dimensions: 1,
        isStructure: _structArrayCategories.contains(category),
        members: [
          if (elements is List)
            for (final element in elements)
              if (element is Map) _elementOf(category, element),
        ],
      );
    }
    final fields = entry['fields'];
    if (fields is List) {
      return TagInfo(
        name: name,
        typeName: type,
        isStructure: true,
        members: _leavesOf(fields),
      );
    }
    // A structure the device did not expand (a UDT past its cap).
    if (structure) {
      return TagInfo(name: name, typeName: type, isStructure: true);
    }
    return TagInfo(
      name: name,
      typeName: type,
      members: TagInfo.bitChildren(name, type),
    );
  }

  static TagInfo _elementOf(String category, Map element) {
    final name = _str(element['name']);
    final type = _str(element['type']);
    final fields = element['fields'];
    return TagInfo(
      name: name,
      typeName: type,
      isStructure: fields != null || _structArrayCategories.contains(category),
      members: fields is List
          ? _leavesOf(fields)
          : TagInfo.bitChildren(name, type),
    );
  }

  /// Member rows; a field's `name` is already its full address.
  static List<TagInfo> _leavesOf(List fields) => [
    for (final field in fields)
      if (field is Map)
        TagInfo(
          name: _str(field['name']),
          typeName: _str(field['type']),
          members: TagInfo.bitChildren(
            _str(field['name']),
            _str(field['type']),
          ),
        ),
  ];

  static TagInfo _ioModuleOf(Map module) {
    TagInfo channel(Object? ch, String type) =>
        TagInfo(name: ch is Map ? _str(ch['tag']) : '', typeName: type);
    List<Object?> list(String key) {
      final v = module[key];
      return v is List ? v : const [];
    }

    final inputType = module['input_type'];
    final outputType = module['output_type'];
    return TagInfo(
      name: _str(module['name']),
      typeName: inputType is String
          ? inputType
          : (outputType is String ? outputType : ''),
      isStructure: true,
      members: [
        for (final ch in [...list('inputs'), ...list('outputs')])
          channel(ch, 'BOOL'),
        for (final ch in [...list('analog_inputs'), ...list('analog_outputs')])
          channel(ch, 'REAL'),
      ],
    );
  }
}
