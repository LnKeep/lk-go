import 'dart:math' as math;
import 'dart:typed_data';

import 'cip/cip_status.dart';
import 'plc_driver.dart';

/// Which virtual controller a [SimulatorDriver] pretends to be. The demo
/// equipment holds one of each, so multi-PLC features are demoable
/// without hardware.
enum SimulatorVariant { line, packager }

/// The in-app Demo PLC: a virtual controller with live-moving values.
/// Used by demo mode ("Try without PLC"), Apple review, and screenshots —
/// and it lets the UI be developed without hardware.
class SimulatorDriver extends PlcDriver {
  SimulatorDriver(
      {this.variant = SimulatorVariant.line,
      DateTime Function()? clock,
      bool idle = false})
      : _clock = clock ?? DateTime.now {
    _epoch = _clock();
    // An idle simulator waits for a start command instead of following
    // the built-in run schedule — the web demo starts machines stopped
    // so "press Start and watch it run" actually shows a transition.
    if (idle) _runLatch = false;
  }

  final SimulatorVariant variant;
  final DateTime Function() _clock;
  late final DateTime _epoch;
  bool _connected = false;

  /// Values written by the user override the simulation.
  final Map<String, Object> _written = {};

  /// Start/Stop commands latch the line; null keeps the built-in schedule
  /// (brief stop every 5 minutes) so an untouched demo still shows life.
  bool? _runLatch;

  double get _t => _clock().difference(_epoch).inMilliseconds / 1000.0;

  @override
  bool get isConnected => _connected;

  @override
  Future<void> connect() async => _connected = true;

  @override
  Future<void> disconnect() async => _connected = false;

  static final List<TagInfo> _lineTags = [
    TagInfo(name: 'Line_Speed', typeName: 'REAL'),
    TagInfo(name: 'Line_Speed_Setpoint', typeName: 'REAL'),
    TagInfo(name: 'Motor_Current', typeName: 'REAL'),
    TagInfo(name: 'Oil_Temperature', typeName: 'REAL'),
    TagInfo(name: 'Running', typeName: 'BOOL'),
    TagInfo(name: 'Alarm_Active', typeName: 'BOOL'),
    TagInfo(name: 'Start_Command', typeName: 'BOOL'),
    // The one obvious "make the line go" tag: latches the line running,
    // like Start_Command.
    TagInfo(name: 'Start_Line', typeName: 'BOOL'),
    TagInfo(name: 'Stop_Command', typeName: 'BOOL'),
    TagInfo(name: 'Jog_Forward', typeName: 'BOOL'),
    // A physical pushbutton on the machine, mirrored into
    // Local:1:I.Data bit 6.
    TagInfo(name: 'Push_Button', typeName: 'BOOL'),
    // Machine state as a status code, the way programs export it to
    // HMIs: 0 stopped, 1 running, 2 jog.
    TagInfo(name: 'Machine_State', typeName: 'INT'),
    TagInfo(name: 'Part_Count', typeName: 'DINT'),
    TagInfo(name: 'Reject_Count', typeName: 'DINT'),
    TagInfo(name: 'Status_Message', typeName: 'STRING'),
    TagInfo(name: 'Zone_Temps', typeName: 'REAL', dimensions: 1),
    TagInfo(name: 'Program:Main.Cycle_Time_Ms', typeName: 'DINT'),
    TagInfo(
      name: 'Mix_Timer',
      typeName: 'TIMER',
      isStructure: true,
      members: [
        TagInfo(name: 'Mix_Timer.PRE', typeName: 'DINT'),
        TagInfo(name: 'Mix_Timer.ACC', typeName: 'DINT'),
        TagInfo(name: 'Mix_Timer.EN', typeName: 'BOOL'),
        TagInfo(name: 'Mix_Timer.TT', typeName: 'BOOL'),
        TagInfo(name: 'Mix_Timer.DN', typeName: 'BOOL'),
      ],
    ),
    TagInfo(
        name: 'Batch_Counter',
        typeName: 'COUNTER',
        isStructure: true,
        members: [
          TagInfo(name: 'Batch_Counter.PRE', typeName: 'DINT'),
          TagInfo(name: 'Batch_Counter.ACC', typeName: 'DINT'),
          TagInfo(name: 'Batch_Counter.DN', typeName: 'BOOL'),
        ]),
    // A shift register: each bit is one station of the filling carousel,
    // set while a cup sits there. Made for the bit-array tile.
    TagInfo(name: 'Cup_Tracker', typeName: 'DINT', members: [
      for (var bit = 0; bit < 32; bit++)
        TagInfo(name: 'Cup_Tracker.$bit', typeName: 'BOOL'),
    ]),
    // The long-line variant: 128 stations across a DINT[4], the way
    // real machines chain shift words.
    TagInfo(name: 'Shift_Regs', typeName: 'DINT', dimensions: 1, members: [
      for (var i = 0; i < 4; i++)
        TagInfo(name: 'Shift_Regs[$i]', typeName: 'DINT'),
    ]),
    // I/O module connections, named the way a real controller names
    // them (the app shows these as "Inputs — slot 1" and so on).
    TagInfo(
      name: 'Local:1:I',
      typeName: 'AB:Embedded_DiscreteIO:I:0',
      isStructure: true,
      members: [
        TagInfo(name: 'Local:1:I.Data', typeName: 'INT', members: [
          for (var bit = 0; bit < 16; bit++)
            TagInfo(name: 'Local:1:I.Data.$bit', typeName: 'BOOL'),
        ]),
      ],
    ),
    TagInfo(
      name: 'Local:1:O',
      typeName: 'AB:Embedded_DiscreteIO:O:0',
      isStructure: true,
      members: [
        TagInfo(name: 'Local:1:O.Data', typeName: 'INT', members: [
          for (var bit = 0; bit < 16; bit++)
            TagInfo(name: 'Local:1:O.Data.$bit', typeName: 'BOOL'),
        ]),
      ],
    ),
    TagInfo(
      name: 'Local:4:I',
      typeName: 'AB:1734_IE2C:I:0',
      isStructure: true,
      members: [
        TagInfo(name: 'Local:4:I.Ch0Data', typeName: 'INT'),
        TagInfo(name: 'Local:4:I.Ch1Data', typeName: 'INT'),
      ],
    ),
  ];

  static final List<TagInfo> _packagerTags = [
    TagInfo(name: 'Conveyor_Speed', typeName: 'REAL'),
    TagInfo(name: 'Sealer_Temperature', typeName: 'REAL'),
    TagInfo(name: 'Film_Remaining_Pct', typeName: 'REAL'),
    TagInfo(name: 'Boxes_Packed', typeName: 'DINT'),
    TagInfo(name: 'Packager_Running', typeName: 'BOOL'),
    TagInfo(name: 'Jam_Detected', typeName: 'BOOL'),
    TagInfo(name: 'Reset_Jam', typeName: 'BOOL'),
    // Alarm words the way factory programs keep them: every bit is one
    // alarm, texts live in the HMI (here: the app's message dictionary).
    TagInfo(name: 'Alarm_Words', typeName: 'DINT', dimensions: 1, members: [
      for (var i = 0; i < 2; i++)
        TagInfo(name: 'Alarm_Words[$i]', typeName: 'DINT'),
    ]),
  ];

  /// Tags that accept writes in demo mode (union of both variants —
  /// names do not overlap).
  static const Set<String> writableTags = {
    'Line_Speed_Setpoint',
    'Running',
    'Start_Command',
    'Start_Line',
    'Stop_Command',
    'Jog_Forward',
    'Push_Button',
    'Reset_Jam',
    'Mix_Timer.PRE',
  };

  List<TagInfo> get _tagList =>
      variant == SimulatorVariant.line ? _lineTags : _packagerTags;

  @override
  Future<List<TagInfo>> browse() async {
    _ensureConnected();
    return _tagList;
  }

  @override
  Future<PlcValue> read(String address) async {
    _ensureConnected();
    final value = _currentValue(address);
    if (value == null) {
      throw CipError(0x05, const [], address); // path destination unknown
    }
    return PlcValue(
        address: address,
        typeName: _findInfo(address, _tagList)?.typeName ?? _inferType(value),
        value: value,
        raw: Uint8List(0));
  }

  TagInfo? _findInfo(String address, List<TagInfo> tags) {
    for (final tag in tags) {
      if (tag.name == address) return tag;
      final nested = _findInfo(address, tag.members);
      if (nested != null) return nested;
    }
    return null;
  }

  String _inferType(Object value) => switch (value) {
        bool() => 'BOOL',
        int() => 'DINT',
        double() => 'REAL',
        String() => 'STRING',
        _ => 'STRUCT',
      };

  @override
  Future<void> write(String address, Object value) async {
    _ensureConnected();
    if (_currentValue(address) == null) {
      throw CipError(0x05, const [], address);
    }
    if (!writableTags.contains(address)) {
      throw CipError(0x0F, const [], address); // privilege violation
    }
    // Command bits act like PLC logic would: consume the rising edge.
    if (value == true &&
        (address == 'Start_Command' || address == 'Start_Line')) {
      _runLatch = true;
    }
    if (value == true && address == 'Stop_Command') _runLatch = false;
    if (value == true && address == 'Reset_Jam') _jamClearedAt = _t;
    if (value is bool && address == 'Running') _runLatch = value;
    _written[address] = value;
  }

  void _ensureConnected() {
    if (!_connected) {
      throw CipError.client('demo PLC is not connected');
    }
  }

  bool get _running => _runLatch ?? _t % 300 < 280; // brief stop every 5 min

  bool get _jogging => _written['Jog_Forward'] == true && !_running;

  double _jamClearedAt = -1000;

  /// A jam appears every ~4 minutes and stays until Reset_Jam is pulsed
  /// (or 60 s pass, so an untouched demo recovers by itself).
  bool get _jammed {
    final t = _t;
    final phase = t % 240;
    final active = phase >= 150 && phase < 210;
    if (!active) return false;
    final jamStartedAt = t - (phase - 150);
    return _jamClearedAt < jamStartedAt;
  }

  Object? _currentValue(String address) {
    final direct = variant == SimulatorVariant.line
        ? _lineValue(address)
        : _packagerValue(address);
    if (direct != null) return direct;
    // "Tag.5" reads bit 5 of an integer tag, like the Logix driver does.
    final match = RegExp(r'^(.+)\.(\d{1,2})$').firstMatch(address);
    if (match == null) return null;
    final parent = _currentValue(match.group(1)!);
    if (parent is! int) return null;
    return (parent >> int.parse(match.group(2)!)) & 1 == 1;
  }

  Object? _lineValue(String address) {
    final override = _written[address];
    final t = _t;
    final running = _running;
    switch (address) {
      case 'Line_Speed':
        final setpoint =
            (_written['Line_Speed_Setpoint'] as num?)?.toDouble() ?? 62.0;
        if (_jogging) return 12.0;
        if (!running) return 0.0;
        return _round(setpoint + 2.5 * math.sin(t / 7) + _noise(t, 0.8));
      case 'Line_Speed_Setpoint':
        return override ?? 62.0;
      case 'Motor_Current':
        if (_jogging) return 4.2;
        return running ? _round(11.3 + 1.2 * math.sin(t / 5)) : 0.4;
      case 'Oil_Temperature':
        return _round(48.0 + 6.0 * math.sin(t / 90) + _noise(t, 0.3));
      case 'Running':
        return running;
      case 'Alarm_Active':
        return !running;
      case 'Start_Command':
      case 'Start_Line':
      case 'Stop_Command':
      case 'Jog_Forward':
      case 'Push_Button':
        return override ?? false;
      case 'Machine_State':
        if (_jogging) return 2;
        return running ? 1 : 0;
      case 'Part_Count':
        return (t * 0.8).floor();
      case 'Reject_Count':
        return (t * 0.013).floor();
      case 'Status_Message':
        if (_jogging) return 'JOG - MANUAL';
        return running ? 'RUNNING - AUTO' : 'STOPPED - CHANGEOVER';
      case 'Zone_Temps':
        return List<Object>.generate(
            8, (i) => _round(180.0 + i * 2.5 + 4.0 * math.sin(t / 30 + i)));
      case 'Program:Main.Cycle_Time_Ms':
        return running ? 1240 + (40 * math.sin(t / 3)).round() : 0;
      case 'Mix_Timer':
        return {
          'PRE': _mixPre,
          'ACC': _mixAcc,
          'EN': running,
          'TT': running && _mixAcc < _mixPre,
          'DN': _mixAcc >= _mixPre,
        };
      case 'Mix_Timer.PRE':
        return _mixPre;
      case 'Mix_Timer.ACC':
        return _mixAcc;
      case 'Mix_Timer.EN':
        return running;
      case 'Mix_Timer.TT':
        return running && _mixAcc < _mixPre;
      case 'Mix_Timer.DN':
        return _mixAcc >= _mixPre;
      case 'Batch_Counter':
        return {
          'PRE': 24,
          'ACC': _batchAcc,
          'DN': _batchAcc >= 24,
        };
      case 'Batch_Counter.PRE':
        return 24;
      case 'Batch_Counter.ACC':
        return _batchAcc;
      case 'Batch_Counter.DN':
        return _batchAcc >= 24;
      case 'Cup_Tracker':
        return _cupTracker;
      case 'Shift_Regs':
        return [for (var i = 0; i < 4; i++) _shiftReg(i)];
      case 'Local:1:I':
        return {'Data': _inputWord};
      case 'Local:1:I.Data':
        return _inputWord;
      case 'Local:1:O':
        return {'Data': _outputWord};
      case 'Local:1:O.Data':
        return _outputWord;
      case 'Local:4:I':
        return {'Ch0Data': _analogCh0, 'Ch1Data': _analogCh1};
      case 'Local:4:I.Ch0Data':
        return _analogCh0;
      case 'Local:4:I.Ch1Data':
        return _analogCh1;
      default:
        final element = RegExp(r'^Shift_Regs\[(\d)\]$').firstMatch(address);
        if (element != null) {
          final index = int.parse(element.group(1)!);
          return index < 4 ? _shiftReg(index) : null;
        }
        return null;
    }
  }

  /// Discrete input word: run/stop selector, guards, a photocell that
  /// blinks with the part flow.
  int get _inputWord {
    var word = 0x0005; // selector in RUN + guard closed
    if (_running) word |= 0x0002; // motor feedback
    if (_running && _t.floor().isEven) word |= 0x0008; // photocell
    if (_written['Push_Button'] == true) word |= 0x0040; // operator button
    return word;
  }

  /// Discrete output word tracks the line state.
  int get _outputWord {
    var word = 0;
    if (_running) word |= 0x0001; // main motor
    if (_running) word |= 0x0010; // green beacon
    if (!_running) word |= 0x0020; // red beacon
    return word;
  }

  /// Analog channels in raw module counts (0..31208 ~ 4..20 mA).
  int get _analogCh0 =>
      _running ? 6200 + (900 * math.sin(_t / 4)).round() : 1560;
  int get _analogCh1 => 12400 + (400 * math.sin(_t / 9)).round();

  /// One word of the 128-station strip: ten cups spaced 13 stations
  /// apart, advancing one station per second while the line runs.
  int _shiftReg(int index) {
    if (!_running) return 0;
    final step = _t.floor();
    var value = 0;
    for (var cup = 0; cup < 10; cup++) {
      final position = (step + cup * 13) % 128;
      if (position ~/ 32 == index) value |= 1 << (position % 32);
    }
    return value;
  }

  /// Cups advancing one station per second across a 28-station carousel;
  /// a new cup enters every 7 stations. Frozen while the line is down.
  int get _cupTracker {
    if (!_running) return 0x00000111; // three cups parked
    final step = (_t * 1000).toInt() ~/ 1000;
    var value = 0;
    for (var cup = 0; cup < 4; cup++) {
      value |= 1 << ((step + cup * 7) % 28);
    }
    return value;
  }

  /// A 30 s (by default) mixing timer that runs while the line runs,
  /// sits done for 5 s, then restarts.
  int get _mixPre => (_written['Mix_Timer.PRE'] as num?)?.toInt() ?? 30000;

  int get _mixAcc {
    if (!_running) return 0;
    final phase = (_t * 1000).toInt() % (_mixPre + 5000);
    return phase > _mixPre ? _mixPre : phase;
  }

  /// Boxes in the current batch of 24; tracks Part_Count's pace.
  int get _batchAcc => (_t * 0.8).floor() % 25;

  Object? _packagerValue(String address) {
    final override = _written[address];
    final t = _t;
    final running = _running && !_jammed;
    switch (address) {
      case 'Conveyor_Speed':
        return running ? _round(24.0 + 1.5 * math.sin(t / 6)) : 0.0;
      case 'Sealer_Temperature':
        return _round(142.0 + 5.0 * math.sin(t / 60) + _noise(t, 0.4));
      case 'Film_Remaining_Pct':
        return _round(100.0 - (t / 36) % 100);
      case 'Boxes_Packed':
        return (t * 0.35).floor();
      case 'Packager_Running':
        return running;
      case 'Jam_Detected':
        return _jammed;
      case 'Reset_Jam':
        return override ?? false;
      case 'Alarm_Words':
        return [_alarmWord0, 0];
      case 'Alarm_Words[0]':
        return _alarmWord0;
      case 'Alarm_Words[1]':
        return 0;
      default:
        return null;
    }
  }

  /// Packager alarm word: bit 0 jam, bit 1 stopped, bit 2 sealer
  /// overtemp. Bit 2 fires in waves (sealer temperature rides a slow
  /// sine over 145 degrees) — the demo profile leaves it unnamed, so
  /// "name the alarm when it fires" can be demonstrated live.
  int get _alarmWord0 {
    var word = 0;
    if (_jammed) word |= 0x1;
    if (!_running || _jammed) word |= 0x2;
    final sealer = 142.0 + 5.0 * math.sin(_t / 60) + _noise(_t, 0.4);
    if (sealer > 145.0) word |= 0x4;
    return word;
  }

  /// Deterministic pseudo-noise so tests stay reproducible.
  double _noise(double t, double amplitude) =>
      amplitude * math.sin(t * 3.7) * math.cos(t * 1.3);

  double _round(double v) => (v * 10).roundToDouble() / 10;
}
