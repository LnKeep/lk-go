import 'package:flutter/material.dart';

import '../model/models.dart';
import '../state/app_state.dart';
import '../state/device_history.dart';
import '../state/history_store.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/pro_sheet.dart';

/// The History tab: the parameter snapshot of every PLC and the saved
/// change log of dashboard/panel tags. List-based on purpose — the
/// questions this screen answers are "what was it set to" and "when did
/// it change", not "what does the curve look like".
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  Map<String, Map<String, List<HistoryRecord>>> _logs = {};
  Map<String, SnapshotDoc?> _snapshots = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    final state = AppScope.of(context);
    final profile = state.active;
    if (profile == null) return;
    // Push buffered records down first so the freshest changes show.
    await state.flushHistory();
    final logs = <String, Map<String, List<HistoryRecord>>>{};
    final snapshots = <String, SnapshotDoc?>{};
    for (final plc in profile.plcs) {
      logs[plc.id] = await state.historyStore.readAll(profile.id, plc.id);
      snapshots[plc.id] = await state.historyStore.readSnapshot(
        profile.id,
        plc.id,
      );
    }
    // Attached devices keep their own logs (faults, display values,
    // mapped parameters), recorded while the machine is open.
    for (final device in profile.devices) {
      final id = DeviceHistoryService.logId(device);
      logs[id] = await state.historyStore.readAll(profile.id, id);
    }
    if (!mounted) return;
    setState(() {
      _logs = logs;
      _snapshots = snapshots;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final profile = state.active;
    if (profile == null) return const SizedBox.shrink();
    if (state.historyRequiresPro) return HistoryLockedView(state: state);
    if (_loading) return const Center(child: AdaptiveSpinner());

    final multiPlc = profile.plcs.length > 1;
    final tagRows = _tagRows(profile, multiPlc);

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          sectionHeader('MACHINE PARAMETERS'),
          for (final plc in profile.plcs)
            _SnapshotCard(
              plc: plc,
              doc: _snapshots[plc.id],
              onOpen: () => _openSnapshot(plc),
            ),
          const SizedBox(height: 20),
          sectionHeader('TAG HISTORY'),
          if (tagRows.isEmpty)
            const Padding(
              padding: EdgeInsets.all(8),
              child: Text(
                'Value changes of your dashboard and panel tags are saved '
                'here automatically while the app is connected.',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
              ),
            )
          else
            ...tagRows,
        ],
      ),
    );
  }

  Future<void> _openSnapshot(PlcConnection plc) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => SnapshotScreen(plcId: plc.id)));
    // A re-take on the pushed screen changes what this list shows.
    await _load();
  }

  List<Widget> _tagRows(EquipmentProfile profile, bool multiPlc) {
    final entries = <(_TagLogRef, HistoryRecord)>[];
    for (final plc in profile.plcs) {
      final log = _logs[plc.id] ?? const {};
      for (final entry in log.entries) {
        if (entry.key == HistoryStore.markerKey || entry.value.isEmpty) {
          continue;
        }
        entries.add((
          _TagLogRef(
            logId: plc.id,
            sourceName: plc.name,
            tag: entry.key,
            count: entry.value.length,
          ),
          entry.value.last,
        ));
      }
    }
    for (final device in profile.devices) {
      final id = DeviceHistoryService.logId(device);
      final log = _logs[id] ?? const {};
      for (final entry in log.entries) {
        if (entry.key == HistoryStore.markerKey || entry.value.isEmpty) {
          continue;
        }
        entries.add((
          _TagLogRef(
            logId: id,
            sourceName: device.name,
            tag: entry.key,
            count: entry.value.length,
            isDevice: true,
          ),
          entry.value.last,
        ));
      }
    }
    entries.sort((a, b) => b.$2.time.compareTo(a.$2.time));
    return [
      for (final (ref, last) in entries)
        Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            title: Text(
              _labelFor(profile, ref) ?? ref.tag,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Text(
              [
                ref.tag,
                if (multiPlc || ref.isDevice) ref.sourceName,
                'last change ${dayTime(last.time)}',
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 12.5,
                fontFamily: AppFonts.mono,
                fontFeatures: tabularFigures,
              ),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  formatHistoryValue(last.value),
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    fontFamily: AppFonts.mono,
                    fontFeatures: tabularFigures,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  AdaptiveIcons.of(context).chevronRight,
                  size: 18,
                  color: AppColors.textSecondary,
                ),
              ],
            ),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => TagHistoryScreen(
                  plcId: ref.logId,
                  tag: ref.tag,
                  label: _labelFor(profile, ref),
                ),
              ),
            ),
          ),
        ),
    ];
  }

  /// Widget label of the tag when a dashboard/panel widget references
  /// it (bit-array widgets match their element addresses too).
  String? _labelFor(EquipmentProfile profile, _TagLogRef ref) {
    // Device logs: the row names itself after the device.
    if (ref.isDevice) return '${ref.sourceName} — ${ref.tag}';
    for (final config in profile.widgets.followedBy(profile.panel)) {
      final plcId = profile.plcFor(config)?.id ?? config.plcId;
      if (plcId != ref.logId) continue;
      if (config.tag == ref.tag) return config.label;
      if (config.kind.usesBitElements && ref.tag.startsWith('${config.tag}[')) {
        return config.label;
      }
    }
    return null;
  }
}

class _TagLogRef {
  const _TagLogRef({
    required this.logId,
    required this.sourceName,
    required this.tag,
    required this.count,
    this.isDevice = false,
  });

  /// PLC id, or `device-<id>` for an attached device's log.
  final String logId;
  final String sourceName;
  final String tag;
  final int count;
  final bool isDevice;
}

class _SnapshotCard extends StatelessWidget {
  const _SnapshotCard({required this.plc, required this.doc, this.onOpen});
  final PlcConnection plc;
  final SnapshotDoc? doc;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final doc = this.doc;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: const Icon(
          Icons.inventory_2_outlined,
          color: AppColors.accent,
        ),
        title: Text(
          plc.name,
          style: const TextStyle(
            color: AppColors.textPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text(
          doc == null
              ? 'No snapshot yet'
              : 'Taken ${dayTime(doc.savedAt)} · ${doc.entries.length} tags',
          style: const TextStyle(
            color: AppColors.textSecondary,
            fontSize: 12.5,
            fontFamily: AppFonts.mono,
            fontFeatures: tabularFigures,
          ),
        ),
        trailing: Icon(
          AdaptiveIcons.of(context).chevronRight,
          size: 18,
          color: AppColors.textSecondary,
        ),
        onTap: onOpen,
      ),
    );
  }
}

/// What the History tab shows without Pro; the device history uses the
/// same view.
class HistoryLockedView extends StatelessWidget {
  const HistoryLockedView({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              AdaptiveIcons.of(context).pro,
              size: 48,
              color: AppColors.textSecondary,
            ),
            const SizedBox(height: 16),
            const Text(
              'Machine history is part of Pro',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'The parameter snapshot and every value change of your '
              'dashboard tags are already being saved on this phone — '
              'unlock to view them.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: () => showProSheet(context, state.pro, fromHome: true),
              child: const Text('Unlock Pro'),
            ),
          ],
        ),
      ),
    );
  }
}

/// One PLC's parameter snapshot: searchable tag/value list plus the
/// manual re-take action.
class SnapshotScreen extends StatefulWidget {
  const SnapshotScreen({super.key, required this.plcId});
  final String plcId;

  @override
  State<SnapshotScreen> createState() => _SnapshotScreenState();
}

class _SnapshotScreenState extends State<SnapshotScreen> {
  SnapshotDoc? _doc;
  bool _loading = true;
  bool _busy = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    final state = AppScope.of(context);
    final profile = state.active;
    if (profile == null) return;
    final doc = await state.historyStore.readSnapshot(profile.id, widget.plcId);
    if (!mounted) return;
    setState(() {
      _doc = doc;
      _loading = false;
    });
  }

  Future<void> _retake() async {
    final state = AppScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (_doc != null) {
      final confirmed = await showAdaptiveConfirm(
        context,
        title: 'Replace the snapshot from ${dayTime(_doc!.savedAt)}?',
        message: 'The old values are discarded.',
        confirmLabel: 'Replace',
      );
      if (!confirmed || !mounted) return;
    }
    setState(() => _busy = true);
    final ok = await state.retakeSnapshot(widget.plcId);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Could not take the snapshot — check that the PLC is online.',
          ),
        ),
      );
      return;
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final plc = state.plcById(widget.plcId);
    final doc = _doc;
    final query = _query.toLowerCase();
    final entries = doc == null
        ? const <SnapshotEntry>[]
        : [
            for (final entry in doc.entries)
              if (query.isEmpty || entry.tag.toLowerCase().contains(query))
                entry,
          ];

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              plc?.name ?? 'Snapshot',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            if (doc != null)
              Text(
                'Snapshot · ${dayTime(doc.savedAt)}',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textSecondary,
                  fontFamily: AppFonts.mono,
                  fontFeatures: tabularFigures,
                ),
              ),
          ],
        ),
        actions: [
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(right: 16),
              child: Center(child: AdaptiveSpinner(size: 18)),
            )
          else
            IconButton(
              tooltip: 'Re-take snapshot',
              icon: Icon(AdaptiveIcons.of(context).retake),
              onPressed: _retake,
            ),
        ],
      ),
      body: _loading
          ? const Center(child: AdaptiveSpinner())
          : doc == null
          ? _empty(state)
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                  child: TextField(
                    onChanged: (v) => setState(() => _query = v),
                    decoration: InputDecoration(
                      prefixIcon: Icon(
                        AdaptiveIcons.of(context).search,
                        color: AppColors.textSecondary,
                      ),
                      hintText: 'Search tags',
                      hintStyle: const TextStyle(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: entries.isEmpty
                      ? Center(
                          child: Text(
                            'Nothing matches "$_query"',
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.only(bottom: 24),
                          itemCount: entries.length + (doc.truncated ? 1 : 0),
                          separatorBuilder: (_, _) => const Divider(),
                          itemBuilder: (context, index) {
                            if (index == entries.length) {
                              return const Padding(
                                padding: EdgeInsets.all(16),
                                child: Text(
                                  'List capped at 2,000 tags.',
                                  style: TextStyle(
                                    color: AppColors.textSecondary,
                                    fontSize: 12.5,
                                  ),
                                ),
                              );
                            }
                            final entry = entries[index];
                            return ListTile(
                              dense: true,
                              title: Text(
                                entry.tag,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AppColors.textPrimary,
                                  fontSize: 14.5,
                                ),
                              ),
                              subtitle: Text(
                                entry.typeName,
                                style: const TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                              trailing: Text(
                                formatHistoryValue(entry.value),
                                style: const TextStyle(
                                  color: AppColors.textPrimary,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  fontFamily: AppFonts.mono,
                                  fontFeatures: tabularFigures,
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }

  Widget _empty(AppState state) {
    final up = state.plcLink[widget.plcId] == true;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.inventory_2_outlined,
              size: 48,
              color: AppColors.textSecondary,
            ),
            const SizedBox(height: 16),
            const Text(
              'No snapshot yet',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              up
                  ? 'A snapshot records every parameter of this PLC so you '
                        'can check later what the machine was set to.'
                  : 'The snapshot is taken automatically the first time '
                        'this PLC answers. You can also take one manually '
                        'once it is online.',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: up && !_busy ? _retake : null,
              child: Text(_busy ? 'Taking snapshot…' : 'Take snapshot'),
            ),
          ],
        ),
      ),
    );
  }
}

/// The change log of one tag, newest first, with connection-loss
/// dividers.
class TagHistoryScreen extends StatefulWidget {
  const TagHistoryScreen({
    super.key,
    required this.plcId,
    required this.tag,
    this.label,
  });

  final String plcId;
  final String tag;
  final String? label;

  @override
  State<TagHistoryScreen> createState() => _TagHistoryScreenState();
}

class _TagHistoryScreenState extends State<TagHistoryScreen> {
  List<HistoryRecord> _rows = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    final state = AppScope.of(context);
    final profile = state.active;
    if (profile == null) return;
    await state.flushHistory();
    final log = await state.historyStore.readAll(profile.id, widget.plcId);
    final rows = [
      ...?log[widget.tag],
      // Whole-PLC gap markers interleave with this tag's records.
      ...?log[HistoryStore.markerKey],
    ]..sort((a, b) => a.time.compareTo(b.time));
    // Leading/trailing markers say nothing about this tag — trim them.
    while (rows.isNotEmpty && rows.first.isMarker) {
      rows.removeAt(0);
    }
    while (rows.isNotEmpty && rows.last.isMarker) {
      rows.removeLast();
    }
    if (!mounted) return;
    setState(() {
      _rows = rows.reversed.toList();
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.label ?? widget.tag,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            if (widget.label != null)
              Text(
                widget.tag,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textSecondary,
                ),
              ),
          ],
        ),
      ),
      body: _loading
          ? const Center(child: AdaptiveSpinner())
          : _rows.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'No changes recorded yet. Values are logged while the '
                  'app is connected to the machine.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                itemCount: _rows.length,
                itemBuilder: (context, index) {
                  final record = _rows[index];
                  if (record.isMarker) return const _GapRow();
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 7,
                      horizontal: 4,
                    ),
                    child: Row(
                      children: [
                        Text(
                          dayTime(record.time),
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 13,
                            fontFamily: AppFonts.mono,
                            fontFeatures: tabularFigures,
                          ),
                        ),
                        if (record.sessionFirst) ...[
                          const SizedBox(width: 8),
                          const Text(
                            'first seen',
                            style: TextStyle(
                              color: AppColors.textSecondary,
                              fontSize: 11,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ],
                        const Spacer(),
                        Text(
                          formatHistoryValue(record.value),
                          style: const TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            fontFamily: AppFonts.mono,
                            fontFeatures: tabularFigures,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
    );
  }
}

class _GapRow extends StatelessWidget {
  const _GapRow();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(child: Divider()),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 10),
            child: Text(
              'connection lost',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 11.5),
            ),
          ),
          Expanded(child: Divider()),
        ],
      ),
    );
  }
}

/// Opens the change log of a widget's tag — the tile tap and long-press
/// entry points. Locked history routes to the paywall instead.
Future<void> openTagHistory(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config,
) {
  if (state.historyRequiresPro) {
    return showProSheet(context, state.pro, fromHome: true);
  }
  final profile = state.active;
  final plcId = profile?.plcFor(config)?.id ?? config.plcId;
  // Bit-array widgets log their element addresses; open the first one.
  final tag = config.kind.usesBitElements
      ? state.bitSourceAddresses(plcId, config).first
      : config.tag;
  return Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) =>
          TagHistoryScreen(plcId: plcId, tag: tag, label: config.label),
    ),
  );
}

/// Section header in the AlarmsScreen style.
Widget sectionHeader(String text) => Padding(
  padding: const EdgeInsets.only(left: 4, bottom: 8),
  child: Text(text, style: AppText.label),
);

/// "6 Aug 14:32:05" — compact day + time for history rows.
String dayTime(DateTime time) {
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  String two(int v) => v.toString().padLeft(2, '0');
  return '${time.day} ${months[time.month - 1]} '
      '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
}

/// History records store plain JSON values (no PlcValue type info):
/// whole numbers drop the decimals, everything else keeps two.
String formatHistoryValue(Object? value) {
  if (value == null) return '—';
  if (value is bool) return value ? 'ON' : 'OFF';
  if (value is num) {
    final d = value.toDouble();
    if (d == d.roundToDouble()) return d.toStringAsFixed(0);
    return d.toStringAsFixed(2);
  }
  return value.toString();
}
