import 'dart:async';

import 'package:flutter/material.dart';

import '../share/gateway_devices.dart';
import '../share/gateway_logic.dart';
import '../share/gateway_sync.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/gateway_flows.dart';

/// "Why is it off?": the LineKeeper device explains a PLC signal from the
/// ladder program stored on it. What the screen shows, top to bottom: the
/// signal and its state, what holds it (the places the explanation could
/// not go below), then one card per rung that writes it with the
/// conditions in front of the instruction — series is AND, parallel legs
/// are OR, every leaf with its live value. It is a tree, not a verdict, and
/// the wording never names a single cause.
///
/// The values refresh on their own every two seconds while the screen is
/// the one in front; pull down to refresh at once.
class LogicScreen extends StatefulWidget {
  const LogicScreen({
    super.key,
    required this.target,
    required this.session,
    required this.tag,
    this.fetch = fetchExplanation,
    this.refreshInterval = const Duration(seconds: 2),
  });

  final GatewayTarget target;
  final GatewaySession session;
  final String tag;

  /// The request; tests inject a fixture here.
  final LogicFetcher fetch;
  final Duration refreshInterval;

  @override
  State<LogicScreen> createState() => _LogicScreenState();
}

class _LogicScreenState extends State<LogicScreen> with WidgetsBindingObserver {
  late GatewaySession _session = widget.session;
  LogicExplanation? _data;
  Object? _error;
  bool _loading = true;
  bool _authLost = false;
  bool _foreground = true;
  Timer? _timer;
  Future<void>? _pending;
  ModalRoute<Object?>? _route;

  /// Leaves that are open. Lives here, not in the data, so a refresh
  /// keeps what the person opened.
  final Set<String> _open = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startTimer();
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (foreground == _foreground) return;
    _foreground = foreground;
    if (foreground) {
      _startTimer();
      unawaited(_load());
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _startTimer() {
    _timer?.cancel();
    if (_authLost) return;
    _timer = Timer.periodic(widget.refreshInterval, (_) {
      // Another screen on top (a leaf opened a deeper explanation) is not
      // worth a request every two seconds.
      if (_route != null && !_route!.isCurrent) return;
      unawaited(_load());
    });
  }

  /// One request at a time: a second caller waits for the one in flight.
  Future<void> _load() => _pending ??= _fetch().whenComplete(() {
    _pending = null;
  });

  Future<void> _fetch() async {
    try {
      final data = await widget.fetch(
        widget.target.host,
        widget.target.port,
        _session.token,
        widget.tag,
      );
      if (!mounted) return;
      setState(() {
        _data = data;
        _error = null;
        _authLost = false;
      });
    } on GatewayAuthException catch (e) {
      if (!mounted) return;
      final expired = e.status != 403;
      if (expired) {
        // Same as the other gateway flows: a rejected token is dropped.
        _timer?.cancel();
        _timer = null;
        unawaited(_dropStoredSession());
      }
      setState(() {
        _error = e;
        _authLost = expired;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    } finally {
      if (mounted && _loading) setState(() => _loading = false);
    }
  }

  Future<void> _dropStoredSession() async {
    try {
      await GatewaySessionStore().clear(widget.target.serviceKey);
    } catch (_) {
      // No storage (tests, a locked-down profile): the screen still works.
    }
  }

  Future<void> _signInAgain() async {
    final session = await showGatewaySignIn(
      context,
      widget.target,
      initialRole: _session.role,
    );
    if (session == null || !mounted) return;
    setState(() {
      _session = session;
      _authLost = false;
      _error = null;
      _loading = true;
    });
    _startTimer();
    await _load();
  }

  Future<void> _retry() async {
    setState(() => _loading = _data == null);
    await _load();
  }

  void _toggle(String key) {
    setState(() {
      if (!_open.remove(key)) _open.add(key);
    });
  }

  void _openTag(String tag) {
    if (tag == widget.tag) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LogicScreen(
          target: widget.target,
          session: _session,
          tag: tag,
          fetch: widget.fetch,
          refreshInterval: widget.refreshInterval,
        ),
      ),
    );
  }

  String get _title {
    return switch (_data?.tree?.mode) {
      'on' => 'Why is it on?',
      'value' => 'Why this value?',
      _ => 'Why is it off?',
    };
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final error = _error;
    final Widget body;
    if (data == null && (error == null || _loading)) {
      body = const Center(child: AdaptiveSpinner(size: 30));
    } else if (data == null) {
      body = _scrollable([
        _ErrorBlock(
          error: error!,
          onRetry: _retry,
          onSignIn: _authLost ? _signInAgain : null,
        ),
      ]);
    } else {
      body = _scrollable([
        if (error != null)
          _StaleBanner(
            error: error,
            onRetry: _retry,
            onSignIn: _authLost ? _signInAgain : null,
          ),
        if (!data.available)
          _UnavailableBlock(message: data.message, tag: widget.tag)
        else if (data.tree == null)
          _UnavailableBlock(
            message: 'The device returned no explanation for this tag.',
            tag: widget.tag,
            hint: false,
          )
        else
          ..._explanationBlocks(data, data.tree!),
      ]);
    }

    return Scaffold(
      appBar: AppBar(title: Text(_title)),
      body: SafeArea(child: body),
    );
  }

  Widget _scrollable(List<Widget> children) {
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: children,
      ),
    );
  }

  List<Widget> _explanationBlocks(LogicExplanation data, LogicNode root) {
    final view = _TreeView(
      data: data,
      open: _open,
      onToggle: _toggle,
      onOpenTag: _openTag,
    );
    return [
      _Header(data: data, root: root),
      const _SectionLabel('What holds it'),
      if (data.frontier.isEmpty)
        _Muted(
          root.mode == 'on'
              ? 'No blocking condition was found: the signal is on. The '
                    'rungs below show what energizes it.'
              : 'No single place to check was found. The rungs below show '
                    'every condition in front of the signal.',
        )
      else
        for (final item in data.frontier)
          _FrontierRow(
            item: item,
            name: data.nameOf(item.tag),
            onOpenTag: _openTag,
          ),
      _SectionLabel(
        root.writers.isEmpty ? 'Where it stops' : 'Rungs that write it',
      ),
      if (root.writers.isEmpty)
        _StopCard(node: root)
      else ...[
        for (final w in root.writers)
          view.writerCard(context, w, base: root.tag, nested: false),
        if (root.writersTruncated > 0)
          _Muted('+${root.writersTruncated} more rung(s) not shown'),
      ],
      const SizedBox(height: 18),
      const _Muted(
        'A tree, not a verdict. It follows the conditions that hold the '
        'signal in its current state: for an OFF signal the ones that are '
        'not met, for an ON one the ones that are. Red = not met, green = '
        'met, amber = cannot be judged from a snapshot (a one-shot, a value '
        'the device does not read). It stops at physical inputs and at '
        'signals nothing in the ladder writes.',
      ),
    ];
  }
}

// ---- wording, mirrored from the device's own explain.js ----

const _kindWords = {
  'io_input': 'physical input',
  'io_output': 'physical output',
  'external': 'set outside the ladder',
  'system': 'controller status bit',
  'consumed': 'written by another controller',
  'unknown': 'not in the program export',
  'internal': 'written by the program',
};

const _stopWords = {
  'io_input':
      'This is where the wire comes in: check the sensor and its wiring.',
  'external':
      'Nothing in the ladder writes it: an HMI, a pushbutton or a message does.',
  'no_writer': 'Nothing in the program writes it.',
  'system': 'Set by the controller itself.',
  'consumed': 'Comes from another controller.',
  'depth': 'Deeper levels not shown.',
  'budget': 'The tree was cut short (too many branches).',
};

const _actionWords = {
  'assign': 'sets it while powered',
  'set': 'latches it on',
  'reset': 'clears it',
  'load': 'loads a value into it',
  'on_delay': 'timer',
  'off_delay': 'timer',
  'retentive': 'timer',
  'up': 'counter',
  'down': 'counter',
  'aoi': 'add-on instruction (a black box)',
};

const _compareSigns = {
  'EQU': '=',
  'NEQ': '≠',
  'LES': '<',
  'GRT': '>',
  'LEQ': '≤',
  'GEQ': '≥',
};

/// "ON" / "OFF" for a bit, the number itself for anything else (a DINT
/// step word at 0 is "0", not "OFF"), "unknown" when it was not read.
String logicValueWord(Object? value, {String? type}) {
  if (value == null) return 'unknown';
  if (type != null && type != 'BOOL') return _plain(value);
  if (value == true || value == 1 || value == '1') return 'ON';
  if (value == false || value == 0 || value == '0') return 'OFF';
  return _plain(value);
}

String _plain(Object value) {
  if (value is double) {
    if (value.isFinite && value == value.truncateToDouble()) {
      return value.toInt().toString();
    }
    final fixed = value.toStringAsFixed(3);
    return fixed.replaceFirst(RegExp(r'\.?0+$'), '');
  }
  return '$value';
}

/// "B14_Cups_Lift_Down" for "Program:MainProgram.B14_Cups_Lift_Down": the
/// program scope is noise next to an address.
String _shortName(String tag) =>
    tag.replaceFirst(RegExp(r'^Program:[^.]+\.'), '');

bool? _truth(Object? value) {
  if (value == null) return null;
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value == '1') return true;
  if (value == '0') return false;
  return null;
}

bool _isBitLike(Object? value, String? type) =>
    (type == null || type == 'BOOL') &&
    (value == null ||
        value is bool ||
        value == 0 ||
        value == 1 ||
        value == '0' ||
        value == '1');

/// Colour of a three-valued condition: not met = stop, met = run, cannot
/// be judged = warn.
Color _condColor(bool? met) => switch (met) {
  true => AppColors.accent,
  false => AppColors.red,
  null => AppColors.amber,
};

Color _valueColor(Object? value, String? type) {
  if (value == null) return AppColors.amber;
  if (!_isBitLike(value, type)) return AppColors.textPrimary;
  return _truth(value) == true ? AppColors.accent : AppColors.textSecondary;
}

// ---- small pieces ----

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 22, bottom: 8),
    child: Text(text.toUpperCase(), style: AppText.label),
  );
}

class _Muted extends StatelessWidget {
  const _Muted(this.text, {this.size = 12.5});

  final String text;
  final double size;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Text(
      text,
      style: TextStyle(
        color: AppColors.textSecondary,
        fontSize: size,
        height: 1.4,
      ),
    ),
  );
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      border: Border.all(color: color.withValues(alpha: 0.35)),
    ),
    child: Text(
      label,
      style: TextStyle(
        color: color,
        fontSize: 11.5,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

/// The state lamp of a signal: lit in the run colour when on, dim when
/// off, an amber ring when the device could not read it.
class _Lamp extends StatelessWidget {
  const _Lamp({required this.on, this.size = 14});

  final bool? on;
  final double size;

  @override
  Widget build(BuildContext context) {
    final lit = on == true;
    final unknown = on == null;
    return Semantics(
      container: true,
      label: lit ? 'on' : (unknown ? 'unknown' : 'off'),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: lit ? AppColors.accent : (unknown ? null : AppColors.relief),
          border: Border.all(
            color: lit
                ? AppColors.accentEdge
                : (unknown ? AppColors.amber : AppColors.hairline3),
            width: 1.5,
          ),
        ),
      ),
    );
  }
}

/// The dot in front of a condition leaf: its state colour.
class _Dot extends StatelessWidget {
  const _Dot({required this.met});

  final bool? met;

  @override
  Widget build(BuildContext context) {
    final color = _condColor(met);
    return Semantics(
      container: true,
      label: met == true ? 'met' : (met == false ? 'not met' : 'unknown'),
      child: Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: met == null ? null : color,
          border: Border.all(color: color, width: 1.5),
        ),
      ),
    );
  }
}

/// A signal's name: the description in bold when there is one, the
/// program's alias next to the address — the address is always there.
class _TagLine extends StatelessWidget {
  const _TagLine({required this.name, this.onTap, this.large = false});

  final LogicTagName name;
  final VoidCallback? onTap;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final decorated = name.label != null || name.aliases.isNotEmpty;
    final address = Text(
      name.address,
      style: AppText.mono.copyWith(
        fontSize: large ? 14 : 12.5,
        color: decorated ? AppColors.textDim : AppColors.textPrimary,
        fontWeight: decorated ? FontWeight.w400 : FontWeight.w600,
        decoration: onTap == null ? null : TextDecoration.underline,
        decorationColor: AppColors.hairline3,
      ),
    );
    return Wrap(
      spacing: 8,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (name.label != null)
          Text(
            name.label!,
            style: TextStyle(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w600,
              fontSize: large ? 15 : 13.5,
              height: 1.3,
            ),
          ),
        if (name.aliases.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              border: Border.all(color: AppColors.border),
            ),
            child: Text(
              _shortName(name.aliases.first) +
                  (name.aliases.length > 1
                      ? ' +${name.aliases.length - 1}'
                      : ''),
              style: AppText.mono.copyWith(fontSize: 11.5),
            ),
          ),
        if (onTap == null)
          address
        else
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: address,
            ),
          ),
      ],
    );
  }
}

// ---- header ----

class _Header extends StatelessWidget {
  const _Header({required this.data, required this.root});

  final LogicExplanation data;
  final LogicNode root;

  @override
  Widget build(BuildContext context) {
    final name = data.nameOf(root.tag, node: root);
    final program = data.program;
    final applied = (program?.appliedAt ?? '').length >= 10
        ? program!.appliedAt.substring(0, 10)
        : '';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: _Lamp(on: _truth(root.value), size: 16),
                ),
                const SizedBox(width: 12),
                Expanded(child: _TagLine(name: name, large: true)),
                const SizedBox(width: 10),
                Text(
                  logicValueWord(root.value, type: root.type),
                  key: const ValueKey('header-state'),
                  style: AppText.value.copyWith(
                    fontSize: 18,
                    color: _valueColor(root.value, root.type),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (data.isLive)
                  const _Chip(label: 'LIVE VALUES', color: AppColors.accent)
                else
                  const _Chip(label: 'RECORDED VALUES', color: AppColors.amber),
                _Chip(
                  label: (_kindWords[root.kind] ?? root.kind).toUpperCase(),
                  color: AppColors.textSecondary,
                ),
                if (root.unmapped)
                  const _Chip(
                    label: 'NOT ON THIS CONTROLLER',
                    color: AppColors.amber,
                  ),
              ],
            ),
            if (program != null && program.sourceFile.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Program ${program.sourceFile}'
                '${applied.isEmpty ? '' : ' · stored $applied'}',
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 12.5,
                ),
              ),
            ],
            if (!data.isLive && data.assumedCurrent.isNotEmpty)
              _Muted(
                '${data.assumedCurrent.length} value(s) were not recorded '
                '(numbers) and are shown as they are now.',
              ),
            if (root.contradiction != null) _Contradiction(root.contradiction!),
          ],
        ),
      ),
    );
  }
}

class _Contradiction extends StatelessWidget {
  const _Contradiction(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(top: 10),
    padding: const EdgeInsets.all(10),
    color: AppColors.warnWash,
    child: Text(
      'Note: $text. The stored program may not be the one running.',
      style: const TextStyle(
        color: AppColors.amber,
        fontSize: 12.5,
        height: 1.4,
      ),
    ),
  );
}

// ---- what holds it ----

class _FrontierRow extends StatelessWidget {
  const _FrontierRow({
    required this.item,
    required this.name,
    required this.onOpenTag,
  });

  final LogicFrontierItem item;
  final LogicTagName name;
  final void Function(String tag) onOpenTag;

  String get _what {
    if (item.unmapped) return 'Not on this controller: its value is unknown.';
    return switch (item.kind) {
      'io_input' => 'Input: check the sensor, its adjustment and wiring.',
      'external' =>
        'Set outside the ladder${item.button == null ? '' : ' (${item.button})'}.',
      _ => 'A condition inside the program.',
    };
  }

  @override
  Widget build(BuildContext context) {
    final kind = _kindWords[item.kind];
    return Container(
      key: ValueKey('frontier:${item.tag}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: _Lamp(on: _truth(item.value), size: 12),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _TagLine(name: name, onTap: () => onOpenTag(item.tag)),
                const SizedBox(height: 2),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (kind != null)
                      _Chip(
                        label: kind.toUpperCase(),
                        color: AppColors.textSecondary,
                      ),
                    Text(
                      _what,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
                if (item.via.isNotEmpty)
                  _Muted('via ${item.via.join(' → ')}', size: 12),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            logicValueWord(item.value),
            style: AppText.value.copyWith(
              fontSize: 14,
              color: _valueColor(item.value, null),
            ),
          ),
        ],
      ),
    );
  }
}

class _StopCard extends StatelessWidget {
  const _StopCard({required this.node});

  final LogicNode node;

  @override
  Widget build(BuildContext context) {
    final text = [
      _stopWords[node.stop] ?? '',
      if (node.button != null) '(${node.button})',
      if (node.parameter) '(a setpoint / parameter)',
      if (node.writerCount > 0) '${node.writerCount} rung(s) write it.',
    ].where((s) => s.isNotEmpty).join(' ');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Text(
          text.isEmpty ? 'No rung in the program writes this tag.' : text,
          style: const TextStyle(
            color: AppColors.textDim,
            fontSize: 13.5,
            height: 1.4,
          ),
        ),
      ),
    );
  }
}

// ---- the tree ----

/// Builds the rung cards and condition rows. Keeps no state of its own:
/// what is open lives in the screen and survives refreshes.
class _TreeView {
  const _TreeView({
    required this.data,
    required this.open,
    required this.onToggle,
    required this.onOpenTag,
  });

  final LogicExplanation data;
  final Set<String> open;
  final void Function(String key) onToggle;
  final void Function(String tag) onOpenTag;

  Widget writerCard(
    BuildContext context,
    LogicWriter w, {
    required String base,
    required bool nested,
  }) {
    final key = '$base|${w.rung.ref}#${w.idx}';
    final (powerLabel, powerColor) = switch ((w.active, w.power)) {
      (false, _) => ('ROUTINE NOT CALLED', AppColors.red),
      (_, true) => ('POWERED', AppColors.accent),
      (_, false) => ('NOT POWERED', AppColors.red),
      _ => ('POWER UNKNOWN', AppColors.amber),
    };
    final timer = w.timer;
    return Container(
      key: ValueKey('rung:$key'),
      margin: EdgeInsets.only(bottom: nested ? 6 : 10, top: nested ? 6 : 0),
      padding: EdgeInsets.fromLTRB(12, nested ? 8 : 12, 12, nested ? 8 : 12),
      decoration: BoxDecoration(
        color: nested ? AppColors.surfaceRaised : AppColors.surface,
        border: Border.all(color: AppColors.border),
      ),
      child: Opacity(
        opacity: w.relevant ? 1 : 0.62,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    '${w.rung.program} / ${w.rung.routine} · rung ${w.rung.number}',
                    style: AppText.mono.copyWith(fontSize: 12),
                  ),
                ),
                const SizedBox(width: 8),
                _Chip(label: powerLabel, color: powerColor),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  w.text,
                  style: AppText.mono.copyWith(
                    fontSize: 13,
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  _actionWords[w.action] ?? w.action,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12.5,
                  ),
                ),
              ],
            ),
            if ((w.rung.comment ?? '').isNotEmpty)
              _Muted(w.rung.comment!, size: 12),
            if (w.note != null) _Muted(w.note!, size: 12),
            if (timer != null)
              _Muted(
                'ACC ${timer.acc == null ? '?' : _plain(timer.acc!)} / '
                'PRE ${timer.pre == null ? '?' : _plain(timer.pre!)}'
                '${timer.done == true ? ' · done' : (timer.timing == true ? ' · timing' : '')}',
                size: 12,
              ),
            if (w.source.isNotEmpty)
              _Muted(
                'from ${w.source.map((s) => '${s.text}${s.tag != null && s.value != null ? ' = ${_plain(s.value!)}' : ''}').join(', ')}',
                size: 12,
              ),
            if (w.blackBox && w.interface.isNotEmpty)
              _Muted(
                'interface: ${w.interface.map((o) => '${o.text}${o.value != null ? ' = ${_plain(o.value!)}' : ''}').join(' · ')}',
                size: 12,
              ),
            if (w.calledFrom.isNotEmpty)
              _Muted(
                'called from ${w.calledFrom.map((c) => '${c.routine} rung ${c.number} (${c.power == true ? 'powered' : (c.power == false ? 'not powered' : 'unknown')})').join(', ')}',
                size: 12,
              ),
            if (!w.relevant)
              const _Muted('Does not explain the current state.', size: 12)
            else ...[
              _CondSummary(writer: w),
              if (w.cond != null)
                _cond(context, w.cond!, key, root: true)
              else if (w.note == null)
                const _Muted('No conditions could be read for this rung.'),
            ],
          ],
        ),
      ),
    );
  }

  Widget _cond(
    BuildContext context,
    LogicCond c,
    String base, {
    bool root = false,
  }) {
    switch (c) {
      case LogicLeaf():
        return _leaf(context, c, base);
      case LogicPass():
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              const _Dot(met: true),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'A branch with no conditions: it always passes.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12.5,
                  ),
                ),
              ),
            ],
          ),
        );
      case LogicAnd():
        if (c.items.isEmpty) {
          return root
              ? const _Muted('No conditions: the rung is always powered.')
              : const SizedBox.shrink();
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (c.items.length > 1)
              _GroupCaption(text: 'all of these', met: c.value),
            for (final item in c.items) _cond(context, item, base),
          ],
        );
      case LogicOr():
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _GroupCaption(
              text: 'any one of these',
              met: c.value,
              verdict: switch (c.value) {
                true => 'one holds',
                false => 'none holds',
                null => null,
              },
            ),
            for (final leg in c.legs)
              Container(
                margin: const EdgeInsets.only(left: 2, top: 2, bottom: 2),
                padding: const EdgeInsets.only(left: 10),
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(
                      color: _condColor(leg.value).withValues(alpha: 0.55),
                      width: 2,
                    ),
                  ),
                ),
                child: _cond(context, leg, base),
              ),
          ],
        );
    }
  }

  Widget _leaf(BuildContext context, LogicLeaf leaf, String base) {
    final key = '$base|L${leaf.idx}';
    final expandable = leaf.explain.isNotEmpty;
    final isOpen = open.contains(key);
    final shape = _LeafShape.of(leaf, data);
    final color = _condColor(leaf.value);
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: _Dot(met: leaf.value),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (shape.name != null)
                  _TagLine(
                    name: shape.name!,
                    onTap: shape.tag == null
                        ? null
                        : () => onOpenTag(shape.tag!),
                  )
                else
                  Text(
                    leaf.text,
                    style: AppText.mono.copyWith(color: AppColors.textPrimary),
                  ),
                if (shape.needs != null)
                  Text(
                    shape.needs!,
                    style: TextStyle(
                      color: leaf.value == true
                          ? AppColors.textSecondary
                          : color,
                      fontSize: 12.5,
                    ),
                  ),
                if (leaf.note != null) _Muted(leaf.note!, size: 12),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 110),
            child: Text(
              leaf.value == null && shape.word == null
                  ? 'unknown'
                  : (shape.word ?? ''),
              textAlign: TextAlign.right,
              style: AppText.value.copyWith(fontSize: 13.5, color: color),
            ),
          ),
          if (expandable) ...[
            const SizedBox(width: 4),
            Icon(
              isOpen
                  ? AdaptiveIcons.of(context).collapse
                  : AdaptiveIcons.of(context).expand,
              size: 18,
              color: AppColors.textSecondary,
            ),
          ],
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          key: ValueKey('leaf:$key'),
          onTap: expandable ? () => onToggle(key) : null,
          child: row,
        ),
        if (expandable && isOpen)
          Container(
            margin: const EdgeInsets.only(left: 4, bottom: 4),
            padding: const EdgeInsets.only(left: 12),
            decoration: const BoxDecoration(
              border: Border(left: BorderSide(color: AppColors.hairline3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final n in leaf.explain)
                  _node(context, n, '$key>${n.tag}'),
              ],
            ),
          ),
      ],
    );
  }

  Widget _node(BuildContext context, LogicNode n, String base) {
    final name = data.nameOf(n.tag, node: n);
    final kind = _kindWords[n.kind];
    final Widget body;
    if (n.isRef) {
      body = _Muted(
        n.isLoop
            ? 'Refers back to a signal above (a loop: a seal-in or a step word).'
            : 'Explained above.',
      );
    } else if (n.stop != null) {
      body = _Muted(
        [
          _stopWords[n.stop] ?? '',
          if (n.button != null) '(${n.button})',
          if (n.parameter) '(a setpoint / parameter)',
          if (n.writerCount > 0) '${n.writerCount} rung(s) write it.',
        ].where((s) => s.isNotEmpty).join(' '),
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final w in n.writers)
            writerCard(context, w, base: base, nested: true),
          if (n.writersTruncated > 0)
            _Muted('+${n.writersTruncated} more rung(s) not shown'),
        ],
      );
    }
    return Padding(
      key: ValueKey('node:$base'),
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: _Lamp(on: _truth(n.value), size: 11),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _TagLine(name: name, onTap: () => onOpenTag(n.tag)),
              ),
              const SizedBox(width: 8),
              Text(
                logicValueWord(n.value, type: n.type),
                style: AppText.value.copyWith(
                  fontSize: 13,
                  color: _valueColor(n.value, n.type),
                ),
              ),
            ],
          ),
          if (kind != null || n.unmapped || n.aliasOf != null)
            Padding(
              padding: const EdgeInsets.only(top: 3, left: 19),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  if (kind != null)
                    _Chip(
                      label: kind.toUpperCase(),
                      color: AppColors.textSecondary,
                    ),
                  if (n.unmapped)
                    const _Chip(
                      label: 'NOT ON THIS CONTROLLER',
                      color: AppColors.amber,
                    ),
                  if (n.aliasOf != null)
                    Text(
                      'alias of ${n.aliasOf}',
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                ],
              ),
            ),
          if (n.contradiction != null) _Contradiction(n.contradiction!),
          Padding(padding: const EdgeInsets.only(left: 19), child: body),
        ],
      ),
    );
  }
}

/// "all of these" / "any one of these": names the ladder structure for a
/// person who does not read ladder.
class _GroupCaption extends StatelessWidget {
  const _GroupCaption({required this.text, required this.met, this.verdict});

  final String text;
  final bool? met;
  final String? verdict;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Text(
      verdict == null ? text : '$text · $verdict',
      style: AppText.labelSmall.copyWith(
        color: met == null ? AppColors.textSecondary : _condColor(met),
      ),
    ),
  );
}

/// "2 conditions are not met": how many leaves hold the rung off and how
/// many cannot be judged — a count, never a pick.
class _CondSummary extends StatelessWidget {
  const _CondSummary({required this.writer});

  final LogicWriter writer;

  @override
  Widget build(BuildContext context) {
    final parts = [
      if (writer.blockingCount > 0)
        '${writer.blockingCount} condition(s) not met',
      if (writer.unknownCount > 0) '${writer.unknownCount} cannot be judged',
    ];
    if (parts.isEmpty) return const SizedBox(height: 4);
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: Text(
        parts.join(' · '),
        style: TextStyle(
          color: writer.blockingCount > 0 ? AppColors.red : AppColors.amber,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// What a leaf row says: which signal, its value, what the instruction
/// needs. Contacts and comparisons get plain words; anything else falls
/// back to the instruction text.
class _LeafShape {
  const _LeafShape({this.name, this.tag, this.word, this.needs});

  final LogicTagName? name;
  final String? tag;

  /// The live value as a word; null = use the leaf's own state.
  final String? word;
  final String? needs;

  static _LeafShape of(LogicLeaf leaf, LogicExplanation data) {
    final ops = leaf.operands;
    LogicTagName? nameOf(LogicOperand o) {
      final tag = o.tag;
      if (tag != null) {
        LogicNode? node;
        for (final n in leaf.explain) {
          if (n.tag == tag) node = n;
        }
        return data.nameOf(tag, node: node);
      }
      return o.text.isEmpty ? null : LogicTagName(address: o.text);
    }

    if (leaf.kind == 'contact' && ops.isNotEmpty) {
      final o = ops.first;
      return _LeafShape(
        name: nameOf(o),
        tag: o.tag,
        word: logicValueWord(o.value),
        needs: leaf.value == true
            ? 'needs ${leaf.negated ? 'OFF' : 'ON'}: met'
            : 'needs ${leaf.negated ? 'OFF' : 'ON'}',
      );
    }
    if (leaf.kind == 'compare' && ops.isNotEmpty) {
      final a = ops.first;
      String show(LogicOperand o) => o.tag != null
          ? '${_shortName(o.tag!)} (${o.value == null ? 'unknown' : _plain(o.value!)})'
          : o.text;
      final sign = _compareSigns[leaf.op];
      String? needs;
      if (sign != null && ops.length == 2) {
        needs =
            '${leaf.value == true ? '' : 'needs '}$sign ${show(ops[1])}'
            '${leaf.value == true ? ': met' : ''}';
      } else if (leaf.op == 'LIM' && ops.length == 3) {
        needs = 'needs to be between ${ops[0].text} and ${ops[2].text}';
      } else {
        needs = leaf.op;
      }
      final subject = leaf.op == 'LIM' && ops.length == 3 ? ops[1] : a;
      return _LeafShape(
        name: nameOf(subject),
        tag: subject.tag,
        word: subject.tag == null
            ? null
            : (subject.value == null ? 'unknown' : _plain(subject.value!)),
        needs: needs,
      );
    }
    return _LeafShape(
      word: leaf.value == null
          ? 'unknown'
          : (leaf.value == true ? 'met' : 'not met'),
    );
  }
}

// ---- states other than data ----

class _UnavailableBlock extends StatelessWidget {
  const _UnavailableBlock({
    required this.message,
    required this.tag,
    this.hint = true,
  });

  final String message;
  final String tag;
  final bool hint;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  AdaptiveIcons.of(context).diagnostics,
                  color: AppColors.amber,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    tag,
                    style: AppText.mono.copyWith(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              message.isEmpty ? 'The device cannot explain this tag.' : message,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontSize: 14,
                height: 1.4,
              ),
            ),
            if (hint) ...[
              const SizedBox(height: 10),
              const Text(
                "Upload the controller's L5X export on the device: "
                'Diagnose → Ladder',
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                  height: 1.4,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ErrorBlock extends StatelessWidget {
  const _ErrorBlock({
    required this.error,
    required this.onRetry,
    this.onSignIn,
  });

  final Object error;
  final VoidCallback onRetry;

  /// Set when the sign-in is what failed.
  final VoidCallback? onSignIn;

  @override
  Widget build(BuildContext context) {
    final expired = onSignIn != null;
    return Padding(
      padding: const EdgeInsets.only(top: 48),
      child: Column(
        children: [
          Icon(
            AdaptiveIcons.of(context).warning,
            color: AppColors.amber,
            size: 30,
          ),
          const SizedBox(height: 14),
          Text(
            expired
                ? 'Your sign-in to the device expired.'
                : 'Could not load the explanation.',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w600,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            expired ? 'Sign in again to keep reading it.' : '$error',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 18),
          if (expired)
            FilledButton(
              onPressed: onSignIn,
              child: const Text('Sign in again'),
            )
          else
            OutlinedButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    );
  }
}

/// The last values stay on screen when a refresh fails.
class _StaleBanner extends StatelessWidget {
  const _StaleBanner({
    required this.error,
    required this.onRetry,
    this.onSignIn,
  });

  final Object error;
  final VoidCallback onRetry;
  final VoidCallback? onSignIn;

  @override
  Widget build(BuildContext context) {
    final expired = onSignIn != null;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      color: AppColors.warnWash,
      child: Row(
        children: [
          Expanded(
            child: Text(
              expired
                  ? 'Your sign-in to the device expired. These are the last '
                        'values it gave.'
                  : 'Could not refresh: $error These are the last values.',
              style: const TextStyle(color: AppColors.amber, fontSize: 12.5),
            ),
          ),
          TextButton(
            onPressed: expired ? onSignIn : onRetry,
            child: Text(expired ? 'Sign in again' : 'Retry'),
          ),
        ],
      ),
    );
  }
}
