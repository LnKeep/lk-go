import 'dart:async';

import 'package:flutter/material.dart';

import '../model/models.dart';
import '../screens/history_screen.dart' show dayTime;
import '../share/gateway_alarms.dart';
import '../state/app_state.dart';
import '../theme.dart';
import 'adaptive.dart';
import 'lkon_device_actions.dart';

/// "On the device" on the Alarms screen: the alarms the LineKeeper device
/// itself raised on the PLC it reads — the active ones first, then the
/// recently cleared ones. Shown only while the open equipment has a
/// connected LK On source; nothing here exists for direct PLC
/// connections. Read only: there is no acknowledge in this version.
///
/// Reads on open and every [interval] while the section is visible (its
/// tab or screen in front, the app in the foreground), with at most one
/// request in flight. A tap on an alarm opens "Why is it off?" for the
/// tag the alarm watches.
class DeviceAlarmsSection extends StatefulWidget {
  const DeviceAlarmsSection({
    super.key,
    this.visible = true,
    this.interval = const Duration(seconds: 10),
  });

  /// False while the screen holding the section is a tab behind another
  /// one (an IndexedStack keeps it alive but out of sight): nothing is
  /// read then. A screen covered by another route is detected on its own.
  final bool visible;

  final Duration interval;

  /// Most cleared alarms listed.
  static const int clearedShown = 20;

  @override
  State<DeviceAlarmsSection> createState() => _DeviceAlarmsSectionState();
}

class _DeviceAlarmsSectionState extends State<DeviceAlarmsSection>
    with WidgetsBindingObserver {
  final Map<String, DeviceAlarmList> _data = {};
  final Map<String, Object> _errors = {};
  Timer? _timer;
  Future<void>? _pending;
  bool _foreground = true;
  bool _covered = false;
  String _lastKey = '';

  bool get _active => _foreground && widget.visible && !_covered;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(widget.interval, (_) {
      if (_active) unawaited(_load());
    });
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
    if (_active) unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A screen under another screen has its tickers off.
    _covered = !TickerMode.valuesOf(context).enabled;
    _readOnChange();
  }

  @override
  void didUpdateWidget(DeviceAlarmsSection old) {
    super.didUpdateWidget(old);
    _readOnChange();
  }

  /// Reads when the section becomes visible or the set of connected
  /// sources changes — not on every state notification (the values change
  /// twice a second).
  void _readOnChange() {
    final ids = [
      for (final plc in AppScope.of(context).connectedLkOnSources) plc.id,
    ];
    final key = '$_active|${ids.join(',')}';
    if (key == _lastKey) return;
    _lastKey = key;
    if (_active && ids.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _active) unawaited(_load());
      });
    }
  }

  /// One round over the connected sources; a caller during a round waits
  /// for it.
  Future<void> _load() => _pending ??= _fetchAll().whenComplete(() {
    _pending = null;
  });

  Future<void> _fetchAll() async {
    final state = AppScope.of(context);
    final sources = state.connectedLkOnSources;
    for (final plc in sources) {
      final access = state.lkOnAccessFor(plc.id);
      if (access == null) continue;
      try {
        final list = await fetchDeviceAlarms(access.authorizedRequest);
        if (!mounted) return;
        setState(() {
          _data[plc.id] = list;
          _errors.remove(plc.id);
        });
      } catch (e) {
        if (!mounted) return;
        setState(() => _errors[plc.id] = e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final sources = state.connectedLkOnSources;
    if (sources.isEmpty) return const SizedBox.shrink();
    final icons = AdaptiveIcons.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Row(
            children: [
              Icon(icons.gateway, size: 16, color: AppColors.textSecondary),
              const SizedBox(width: 8),
              const Text('On the device', style: AppText.label),
            ],
          ),
        ),
        for (final plc in sources)
          ..._source(context, state, plc, named: sources.length > 1),
        const SizedBox(height: 20),
      ],
    );
  }

  List<Widget> _source(
    BuildContext context,
    AppState state,
    PlcConnection plc, {
    required bool named,
  }) {
    final data = _data[plc.id];
    final error = _errors[plc.id];
    return [
      if (named)
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: Text(plc.name, style: AppText.labelSmall),
        ),
      // A tab behind another one keeps its widgets alive: its spinner
      // would keep animating, and asking for frames, out of sight.
      if (data == null && error == null && _active)
        const Padding(
          padding: EdgeInsets.all(12),
          child: Center(child: AdaptiveSpinner()),
        ),
      if (error != null)
        _Problem(text: deviceErrorText(error), stale: data != null),
      if (data != null) ...[
        if (data.active.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Row(
                children: [
                  Icon(Icons.check_circle_outline, color: AppColors.green),
                  SizedBox(width: 10),
                  Text(
                    'No active alarms on the device',
                    style: TextStyle(color: AppColors.textPrimary),
                  ),
                ],
              ),
            ),
          )
        else
          for (final alarm in data.active)
            _DeviceAlarmRow(alarm: alarm, plc: plc),
        if (data.cleared.isNotEmpty) ...[
          const Padding(
            padding: EdgeInsets.only(left: 4, top: 8, bottom: 6),
            child: Text('Cleared recently', style: AppText.labelSmall),
          ),
          for (final alarm in data.cleared.take(
            DeviceAlarmsSection.clearedShown,
          ))
            _DeviceAlarmRow(alarm: alarm, plc: plc),
        ],
      ],
    ];
  }
}

class _Problem extends StatelessWidget {
  const _Problem({required this.text, required this.stale});
  final String text;

  /// True when older data is still shown below.
  final bool stale;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
    child: Text(
      stale ? 'Could not refresh: $text' : text,
      style: const TextStyle(color: AppColors.amber, fontSize: 13),
    ),
  );
}

(IconData, Color) _severity(DeviceAlarmSeverity severity) => switch (severity) {
  DeviceAlarmSeverity.critical => (Icons.error, AppColors.red),
  DeviceAlarmSeverity.warning => (Icons.warning_amber_rounded, AppColors.amber),
  DeviceAlarmSeverity.info => (Icons.info_outline, AppColors.accent),
};

/// A device time (UTC) in the phone's local time: the clock for today, the
/// day and clock otherwise. [now] is a seam for tests.
String deviceTimeText(DateTime utc, {DateTime? now}) {
  final local = utc.toLocal();
  final today = (now ?? DateTime.now()).toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  final sameDay =
      local.year == today.year &&
      local.month == today.month &&
      local.day == today.day;
  return sameDay
      ? '${two(local.hour)}:${two(local.minute)}:${two(local.second)}'
      : dayTime(local);
}

class _DeviceAlarmRow extends StatelessWidget {
  const _DeviceAlarmRow({required this.alarm, required this.plc});
  final DeviceAlarm alarm;
  final PlcConnection plc;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final (icon, color) = alarm.active
        ? _severity(alarm.severity)
        : (Icons.check, AppColors.green);
    final on = alarm.tsOn;
    final off = alarm.tsOff;
    final when = alarm.active
        ? (on == null ? null : 'since ${deviceTimeText(on)}')
        : [
            if (on != null) 'on ${deviceTimeText(on)}',
            if (off != null) 'off ${deviceTimeText(off)}',
          ].join(' · ');
    final subtitle = [
      ?alarm.detail,
      if (alarm.tagName.isNotEmpty) alarm.tagName,
      if (when != null && when.isNotEmpty) when,
    ].join(' · ');
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        dense: !alarm.active,
        leading: Icon(icon, color: color),
        title: Text(
          alarm.title,
          style: TextStyle(
            color: AppColors.textPrimary,
            fontWeight: alarm.active ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
        subtitle: subtitle.isEmpty
            ? null
            : Text(
                subtitle,
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 12.5,
                  fontFamily: AppFonts.mono,
                  fontFeatures: tabularFigures,
                ),
              ),
        trailing: alarm.tagName.isEmpty
            ? null
            : Icon(
                AdaptiveIcons.of(context).chevronRight,
                size: 18,
                color: AppColors.textSecondary,
              ),
        onTap: alarm.tagName.isEmpty
            ? null
            : () => openWhyIsItOff(context, state, plc.id, alarm.tagName),
      ),
    );
  }
}
