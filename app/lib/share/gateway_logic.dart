import 'dart:async';
import 'dart:io';

import 'gateway_access.dart';
import 'gateway_http.dart';

/// "Why is it off?" — the LineKeeper device explains a PLC signal from the
/// ladder program stored on it: every rung that writes the tag, evaluated
/// on the live values, the conditions upstream of each writer (series =
/// AND, parallel legs = OR) and, below the leaves that explain the current
/// state, the tags behind them. A tree, not a verdict.
///
/// Source of truth: the device's `GET /api/diagnose/explain` (the device
/// software is not in this repository). The parser is tolerant on
/// purpose: unknown keys are ignored, a missing optional key never throws,
/// and a malformed child is skipped instead of failing the whole tree —
/// the device and the app are released independently.

// ---- parsing helpers ----

Map<String, Object?>? _map(Object? v) =>
    v is Map ? v.cast<String, Object?>() : null;

List<Object?> _list(Object? v) => v is List ? v : const [];

String? _str(Object? v) => v is String ? v : null;

String _text(Object? v) => v is String ? v : '';

int _int(Object? v, [int fallback = 0]) => v is num ? v.toInt() : fallback;

num? _num(Object? v) => v is num ? v : null;

/// A three-valued condition: true, false, or null when the snapshot
/// cannot judge it.
bool? _tri(Object? v) => switch (v) {
  final bool b => b,
  final num n => n != 0,
  _ => null,
};

List<String> _strings(Object? v) => [
  for (final e in _list(v))
    if (e is String) e,
];

// ---- the response ----

/// The ladder program the explanation came from.
class LogicProgram {
  const LogicProgram({this.sourceFile = '', this.appliedAt = ''});

  factory LogicProgram.fromJson(Object? json) {
    final m = _map(json);
    return LogicProgram(
      sourceFile: _text(m?['source_file']),
      appliedAt: _text(m?['applied_at']),
    );
  }

  final String sourceFile;

  /// ISO timestamp the program was stored on the device.
  final String appliedAt;
}

/// How the program names a tag: its description and the alias tags it
/// declares for the address (Local:1:I.Data.4 → B14_Cups_Lift_Down).
class LogicAlias {
  const LogicAlias({this.names = const [], this.desc});

  final List<String> names;
  final String? desc;
}

/// The name of a signal as the screen prints it: the address always, the
/// description and the program's alias next to it.
class LogicTagName {
  const LogicTagName({
    required this.address,
    this.label,
    this.aliases = const [],
  });

  final String address;
  final String? label;
  final List<String> aliases;
}

class LogicExplanation {
  const LogicExplanation({
    required this.available,
    required this.tag,
    this.message = '',
    this.valuesSource = 'live',
    this.at,
    this.assumedCurrent = const [],
    this.program,
    this.tree,
    this.frontier = const [],
    this.labels = const {},
    this.aliases = const {},
  });

  /// Parses the body of `GET /api/diagnose/explain`. Throws
  /// [FormatException] only when the body is not a JSON object at all.
  factory LogicExplanation.fromJson(Object? json) {
    final m = _map(json);
    if (m == null) {
      throw const FormatException('The explanation is not a JSON object.');
    }
    final tree = _map(m['tree']);
    final labels = <String, String>{};
    for (final e in (_map(m['labels']) ?? const {}).entries) {
      if (e.value is String) labels[e.key] = e.value as String;
    }
    final aliases = <String, LogicAlias>{};
    for (final e in (_map(m['aliases']) ?? const {}).entries) {
      final a = _map(e.value);
      if (a == null) continue;
      aliases[e.key] = LogicAlias(
        names: _strings(a['names']),
        desc: _str(a['desc']),
      );
    }
    return LogicExplanation(
      available: m['available'] == true,
      tag: _text(m['tag']),
      message: _text(m['message']),
      valuesSource: _str(m['values_source']) ?? 'live',
      at: _num(m['at'])?.toDouble(),
      assumedCurrent: _strings(m['assumed_current']),
      program: _map(m['program']) == null
          ? null
          : LogicProgram.fromJson(m['program']),
      tree: tree == null ? null : LogicNode.fromJson(tree),
      frontier: [
        for (final f in _list(m['frontier']))
          if (_map(f) != null) LogicFrontierItem.fromJson(_map(f)!),
      ],
      labels: labels,
      aliases: aliases,
    );
  }

  /// False when the device has no PLC program to explain from; [message]
  /// then says what to do.
  final bool available;
  final String tag;
  final String message;

  /// "live" (the device's last snapshot) or "recorded" (values replayed
  /// from the event recorder at [at]).
  final String valuesSource;
  final double? at;

  /// Tags whose value could not be replayed for [at] and was taken from
  /// the present.
  final List<String> assumedCurrent;
  final LogicProgram? program;
  final LogicNode? tree;

  /// The deepest blocking leaves: what a person can go and check.
  final List<LogicFrontierItem> frontier;
  final Map<String, String> labels;
  final Map<String, LogicAlias> aliases;

  bool get isLive => valuesSource != 'recorded';

  /// The label, the program's aliases and the address of [tag]. [node]
  /// adds what the tree itself knows when the top-level maps do not.
  LogicTagName nameOf(String tag, {LogicNode? node}) {
    final alias = aliases[tag];
    final label = labels[tag] ?? alias?.desc ?? node?.desc;
    final names = {
      ...?alias?.names.where((a) => a != tag),
      ...?node?.aliases.where((a) => a != tag),
    }.toList();
    return LogicTagName(
      address: tag,
      label: label == null || label.isEmpty || label == tag ? null : label,
      aliases: names,
    );
  }
}

/// A place to check: a blocking leaf the explanation could not go below.
class LogicFrontierItem {
  const LogicFrontierItem({
    required this.tag,
    this.kind,
    this.value,
    this.stop,
    this.button,
    this.unmapped = false,
    this.text,
    this.rung,
    this.via = const [],
  });

  factory LogicFrontierItem.fromJson(Map<String, Object?> m) =>
      LogicFrontierItem(
        tag: _text(m['tag']),
        kind: _str(m['kind']),
        value: m['value'],
        stop: _str(m['stop']),
        button: _str(m['button']),
        unmapped: m['unmapped'] == true,
        text: _str(m['text']),
        rung: _str(m['rung']),
        via: _strings(m['via']),
      );

  final String tag;

  /// internal / io_input / io_output / external / system / consumed /
  /// unknown.
  final String? kind;
  final Object? value;
  final String? stop;
  final String? button;

  /// The connected controller has no such point: its value is unknown.
  final bool unmapped;
  final String? text;

  /// `Program/Routine:rung` of the writer the item blocks.
  final String? rung;

  /// The tags the explanation went through to reach this one.
  final List<String> via;
}

// ---- the tree ----

/// One signal in the tree, with the rungs that write it.
class LogicNode {
  const LogicNode({
    required this.tag,
    this.value,
    this.kind = 'unknown',
    this.type,
    this.desc,
    this.aliasOf,
    this.aliases = const [],
    this.unmapped = false,
    this.isRef = false,
    this.isLoop = false,
    this.stop,
    this.mode,
    this.button,
    this.parameter = false,
    this.writerCount = 0,
    this.writersTruncated = 0,
    this.contradiction,
    this.writers = const [],
  });

  factory LogicNode.fromJson(Map<String, Object?> m) => LogicNode(
    tag: _text(m['tag']),
    value: m['value'],
    kind: _str(m['kind']) ?? 'unknown',
    type: _str(m['type']),
    desc: _str(m['desc']),
    aliasOf: _str(m['alias_of']),
    aliases: _strings(m['aliases']),
    unmapped: m['unmapped'] == true,
    isRef: m['ref'] == true,
    isLoop: m['loop'] == true,
    stop: _str(m['stop']),
    mode: _str(m['mode']),
    button: _str(m['button']),
    parameter: m['parameter'] == true,
    writerCount: _int(m['writer_count']),
    writersTruncated: _int(m['writers_truncated']),
    contradiction: _str(m['contradiction']),
    writers: [
      for (final w in _list(m['writers']))
        if (_map(w) != null) LogicWriter.fromJson(_map(w)!),
    ],
  );

  final String tag;

  /// The raw value: bool, number, string or null (not read).
  final Object? value;

  /// internal / io_input / io_output / external / system / consumed /
  /// unknown.
  final String kind;

  /// The declared data type (BOOL, DINT, ...), when the program has one.
  final String? type;
  final String? desc;
  final String? aliasOf;
  final List<String> aliases;
  final bool unmapped;

  /// Already explained higher up in the tree (a reference, not a copy).
  final bool isRef;

  /// The reference points back at an ancestor: a seal-in or a step word.
  final bool isLoop;

  /// Why the explanation ends here: io_input / external / no_writer /
  /// system / consumed / depth / budget.
  final String? stop;

  /// on / off / value: which side of the tag the rungs below explain.
  final String? mode;
  final String? button;
  final bool parameter;
  final int writerCount;
  final int writersTruncated;

  /// The snapshot and the stored program disagree.
  final String? contradiction;
  final List<LogicWriter> writers;
}

/// Where a rung sits in the program, as the device reports it.
class LogicRung {
  const LogicRung({
    this.program = '',
    this.routine = '',
    this.number = 0,
    this.ref = '',
    this.text = '',
    this.comment,
  });

  factory LogicRung.fromJson(Object? json) {
    final m = _map(json);
    return LogicRung(
      program: _text(m?['program']),
      routine: _text(m?['routine']),
      number: _int(m?['n']),
      ref: _text(m?['ref']),
      text: _text(m?['text']),
      comment: _str(m?['comment']),
    );
  }

  final String program;
  final String routine;

  /// The rung number the ladder editor shows.
  final int number;

  /// `Program/Routine:rung`
  final String ref;
  final String text;
  final String? comment;
}

/// A timer or counter written by the rung.
class LogicTimer {
  const LogicTimer({this.pre, this.acc, this.done, this.timing});

  factory LogicTimer.fromJson(Map<String, Object?> m) => LogicTimer(
    pre: _num(m['pre']),
    acc: _num(m['acc']),
    done: _tri(m['dn']),
    timing: _tri(m['tt']),
  );

  final num? pre;
  final num? acc;
  final bool? done;
  final bool? timing;
}

/// A value shown next to an instruction operand or an AOI interface.
class LogicTaggedValue {
  const LogicTaggedValue({required this.text, this.tag, this.value});

  final String text;
  final String? tag;
  final Object? value;
}

/// A rung that calls the routine the writer lives in.
class LogicCallSite {
  const LogicCallSite({
    required this.routine,
    required this.number,
    this.power,
  });

  final String routine;
  final int number;
  final bool? power;
}

/// One rung that writes a tag: an instruction and the conditions in front
/// of it.
class LogicWriter {
  const LogicWriter({
    required this.rung,
    this.op = '',
    this.kind = '',
    this.action = '',
    this.text = '',
    this.idx = 0,
    this.power,
    this.active,
    this.note,
    this.relevant = true,
    this.cond,
    this.blockingCount = 0,
    this.unknownCount = 0,
    this.satisfiedCount = 0,
    this.timer,
    this.source = const [],
    this.interface = const [],
    this.calledFrom = const [],
    this.blackBox = false,
  });

  factory LogicWriter.fromJson(Map<String, Object?> m) {
    final timer = _map(m['timer']) ?? _map(m['counter']);
    return LogicWriter(
      rung: LogicRung.fromJson(m['rung']),
      op: _text(m['op']),
      kind: _text(m['kind']),
      action: _text(m['action']),
      text: _text(m['text']),
      idx: _int(m['idx']),
      power: _tri(m['power']),
      active: _tri(m['active']),
      note: _str(m['note']),
      relevant: m['relevant'] != false,
      cond: LogicCond.tryParse(m['cond']),
      // The device repeats the leaves in these lists; only how many leaves
      // there are matters here, they all live inside [cond].
      blockingCount: _list(m['blocking']).length,
      unknownCount: _list(m['unknown']).length,
      satisfiedCount: _list(m['satisfied']).length,
      timer: timer == null ? null : LogicTimer.fromJson(timer),
      source: _taggedValues(m['source']),
      interface: _taggedValues(m['interface']),
      calledFrom: [
        for (final c in _list(m['called_from']))
          if (_map(c) != null)
            LogicCallSite(
              routine: _text(_map(_map(c)!['rung'])?['routine']),
              number: _int(_map(_map(c)!['rung'])?['n']),
              power: _tri(_map(c)!['power']),
            ),
      ],
      blackBox: m['black_box'] == true,
    );
  }

  final LogicRung rung;

  /// The mnemonic (OTE, OTL, MOV, TON, ...).
  final String op;
  final String kind;

  /// assign / set / reset / load / on_delay / off_delay / retentive /
  /// up / down / aoi.
  final String action;

  /// The instruction as written, `OTE(Gate_Extend_Cmd)`.
  final String text;
  final int idx;

  /// Whether power reaches the instruction; null when the snapshot cannot
  /// judge it.
  final bool? power;

  /// Whether the routine is scanned; false = it is never called or its
  /// call is de-energized.
  final bool? active;
  final String? note;

  /// False when this writer does not explain the tag's current state (a
  /// latch that is already set, a load of the value it already holds).
  final bool relevant;
  final LogicCond? cond;
  final int blockingCount;
  final int unknownCount;
  final int satisfiedCount;
  final LogicTimer? timer;
  final List<LogicTaggedValue> source;
  final List<LogicTaggedValue> interface;
  final List<LogicCallSite> calledFrom;
  final bool blackBox;
}

List<LogicTaggedValue> _taggedValues(Object? v) => [
  for (final e in _list(v))
    if (_map(e) != null)
      LogicTaggedValue(
        text: _text(_map(e)!['text']),
        tag: _str(_map(e)!['tag']),
        value: _map(e)!['value'],
      ),
];

// ---- conditions ----

/// A condition in front of a writer. Series is [LogicAnd], parallel legs
/// are [LogicOr]; every contact or comparison is a [LogicLeaf]. [value]
/// is three-valued: true = met, false = holds the rung off, null = cannot
/// be judged from a snapshot.
sealed class LogicCond {
  const LogicCond(this.value);

  final bool? value;

  /// Null for a shape this app does not know.
  static LogicCond? tryParse(Object? json) {
    final m = _map(json);
    if (m == null) return null;
    final value = _tri(m['value']);
    switch (m['k']) {
      case 'and':
        return LogicAnd(value, _children(m['items']));
      case 'or':
        return LogicOr(value, _children(m['legs']));
      case 'pass':
        return LogicPass(value);
      case 'leaf':
        return LogicLeaf.fromJson(m);
    }
    return null;
  }

  static List<LogicCond> _children(Object? v) => [
    for (final c in _list(v)) ?tryParse(c),
  ];
}

/// Every item must hold (rungs in series).
class LogicAnd extends LogicCond {
  const LogicAnd(super.value, this.items);

  final List<LogicCond> items;
}

/// Any leg may hold (parallel branches).
class LogicOr extends LogicCond {
  const LogicOr(super.value, this.legs);

  final List<LogicCond> legs;
}

/// A branch leg with no conditions: it always passes.
class LogicPass extends LogicCond {
  const LogicPass(super.value);
}

/// One contact or comparison with the value it was judged on.
class LogicLeaf extends LogicCond {
  const LogicLeaf({
    required bool? value,
    this.kind = '',
    this.op = '',
    this.text = '',
    this.idx = 0,
    this.negated = false,
    this.operands = const [],
    this.note,
    this.explain = const [],
  }) : super(value);

  factory LogicLeaf.fromJson(Map<String, Object?> m) => LogicLeaf(
    value: _tri(m['value']),
    kind: _text(m['kind']),
    op: _text(m['op']),
    text: _text(m['text']),
    idx: _int(m['idx']),
    negated: m['negated'] == true,
    operands: [
      for (final o in _list(m['operands']))
        if (_map(o) != null) LogicOperand.fromJson(_map(o)!),
    ],
    note: _str(m['note']),
    explain: [
      for (final n in _list(m['explain']))
        if (_map(n) != null) LogicNode.fromJson(_map(n)!),
    ],
  );

  /// contact / compare / edge / afi / ...
  final String kind;

  /// XIC, XIO, EQU, GRT, LIM, ...
  final String op;

  /// The instruction as written, `XIC(Conveyor_Running)`.
  final String text;

  /// The element's index inside its rung: stable between refreshes.
  final int idx;

  /// XIO and other inverted contacts.
  final bool negated;
  final List<LogicOperand> operands;

  /// Why the leaf cannot be judged (a one-shot, an expression).
  final String? note;

  /// The signals behind this leaf, explained one level down.
  final List<LogicNode> explain;
}

/// An operand of a leaf: a tag with its live value, a literal, or an
/// expression over several tags.
class LogicOperand {
  const LogicOperand({
    this.text = '',
    this.kind = '',
    this.tag,
    this.value,
    this.tags = const [],
  });

  factory LogicOperand.fromJson(Map<String, Object?> m) => LogicOperand(
    text: _text(m['text']),
    kind: _text(m['kind']),
    tag: _str(m['tag']),
    value: m['value'],
    tags: _strings(m['tags']),
  );

  final String text;

  /// tag / literal / expr / name.
  final String kind;
  final String? tag;
  final Object? value;
  final List<String> tags;
}

// ---- requests ----

/// Signature of [fetchExplanation]; screens take it as a parameter so
/// tests can feed a fixture without a network.
typedef LogicFetcher =
    Future<LogicExplanation> Function(
      String host,
      int port,
      String token,
      String tag, {
      int depth,
    });

/// Asks the device why [tag] is in its current state. [depth] (1..6) is
/// how many levels of the tree to build. Raises [GatewayAuthException]
/// when the token is not accepted and [GatewayException] for everything
/// else that goes wrong, including an unreadable answer.
Future<LogicExplanation> fetchExplanation(
  String host,
  int port,
  String token,
  String tag, {
  int depth = 6,
}) async {
  final level = depth.clamp(1, 6);
  try {
    final res = await gatewayRequest(
      'GET',
      host,
      port,
      '/api/diagnose/explain?tag=${Uri.encodeQueryComponent(tag)}&depth=$level',
      token: token,
    );
    return LogicExplanation.fromJson(res);
  } on TimeoutException {
    throw GatewayException('The device did not answer in time.');
  } on HttpException {
    throw GatewayException('The device answered with something unreadable.');
  } on FormatException {
    throw GatewayException('The device answered with something unreadable.');
  }
}

/// [LogicFetcher] that asks through an authorised door to the device
/// ([GatewayAccess.authorizedRequest]) instead of a token it is handed —
/// the token never reaches the screen. The `host`, `port` and `token` the
/// screen passes are ignored. Same errors as [fetchExplanation].
LogicFetcher explanationThrough(GatewayRequester request) =>
    (host, port, token, tag, {int depth = 6}) async {
      final level = depth.clamp(1, 6);
      try {
        final res = await request(
          'GET',
          '/api/diagnose/explain?tag=${Uri.encodeQueryComponent(tag)}'
              '&depth=$level',
        );
        return LogicExplanation.fromJson(res);
      } on FormatException {
        throw GatewayException(
          'The device answered with something unreadable.',
        );
      }
    };

/// The tag names the connected controller exposes (`GET /api/tags/list`:
/// names and types from the device's cache, no PLC reads) — the same list
/// the device's own screens offer when you pick a tag. Empty when the
/// device has no controller connected yet.
Future<List<String>> fetchGatewayTagNames(
  String host,
  int port,
  String token,
) async {
  try {
    final res = await gatewayRequest(
      'GET',
      host,
      port,
      '/api/tags/list',
      token: token,
    );
    final tags = _map(res)?['tags'];
    return [
      for (final t in _list(tags))
        if (_str(_map(t)?['name']) case final name?)
          if (name.isNotEmpty) name,
    ];
  } on GatewayException {
    // "No PLC connection" and friends: nothing to suggest.
    return const [];
  } on TimeoutException {
    return const [];
  } on FormatException {
    return const [];
  }
}
