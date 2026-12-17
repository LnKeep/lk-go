import 'package:flutter/material.dart';

import '../model/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/device_alarms_section.dart';
import '../widgets/page_controls.dart' show confirmRemoveWidget;

/// Active alarms + the session journal, HMI-style. Unnamed lines are
/// named right here, when they fire — that is how the message
/// dictionary gets taught over the first days of use.
class AlarmsScreen extends StatelessWidget {
  const AlarmsScreen({
    super.key,
    this.embedded = false,
    this.tabVisible = true,
  });

  /// True when rendered as a MainShell tab: no Scaffold of its own, the
  /// message editor moves into an inline header row.
  final bool embedded;

  /// False while the tab is not the one in front (the shell keeps all
  /// tabs alive): the device alarms are not read then.
  final bool tabVisible;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final active = state.activeAlarms;
    final journal = state.alarmJournal.reversed.toList();
    final alarmWidgets = [
      for (final config
          in (state.active?.widgets ?? const <DashboardWidgetConfig>[])
              .followedBy(state.active?.panel ?? const []))
        if (config.kind == WidgetKind.alarms ||
            config.kind == WidgetKind.status)
          config,
    ];

    final body = ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (embedded && alarmWidgets.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => _pickMessagesTarget(context, alarmWidgets),
              icon: const Icon(Icons.edit_note, size: 18),
              label: const Text('Edit messages'),
            ),
          ),
        // The device's own alarms (LK On sources only; nothing otherwise).
        DeviceAlarmsSection(visible: tabVisible),
        _header('ACTIVE'),
        if (active.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Row(
                children: [
                  Icon(Icons.check_circle_outline, color: AppColors.green),
                  SizedBox(width: 10),
                  Text(
                    'No active alarms',
                    style: TextStyle(color: AppColors.textPrimary),
                  ),
                ],
              ),
            ),
          )
        else
          for (final entry in active) _ActiveAlarmRow(entry: entry),
        const SizedBox(height: 20),
        _header('SESSION JOURNAL'),
        if (journal.isEmpty)
          const Padding(
            padding: EdgeInsets.all(8),
            child: Text(
              'Alarm and status transitions will appear here while the '
              'app is connected.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
            ),
          )
        else
          for (final event in journal) _JournalRow(event: event),
      ],
    );

    if (embedded) return body;
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Alarms',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          if (alarmWidgets.isNotEmpty)
            IconButton(
              tooltip: 'Edit messages',
              icon: const Icon(Icons.edit_note),
              onPressed: () => _pickMessagesTarget(context, alarmWidgets),
            ),
        ],
      ),
      body: body,
    );
  }

  Widget _header(String text) => Padding(
    padding: const EdgeInsets.only(left: 4, bottom: 8),
    child: Text(text, style: AppText.label),
  );

  Future<void> _pickMessagesTarget(
    BuildContext context,
    List<DashboardWidgetConfig> configs,
  ) async {
    final state = AppScope.of(context);
    if (configs.length == 1) {
      return showMessagesSheet(context, state, configs.first);
    }
    return showAdaptiveActions(
      context,
      title: 'Edit messages of…',
      actions: [
        for (final config in configs)
          AdaptiveAction(
            label: config.label,
            icon: config.kind == WidgetKind.alarms
                ? Icons.notification_important_outlined
                : Icons.short_text,
            onSelected: () => showMessagesSheet(context, state, config),
          ),
      ],
    );
  }
}

class _ActiveAlarmRow extends StatelessWidget {
  const _ActiveAlarmRow({required this.entry});
  final AlarmEntry entry;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final unnamed = entry.label == null;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: const Icon(Icons.warning_amber_rounded, color: AppColors.red),
        title: Text(
          state.alarmEntryText(entry),
          style: TextStyle(
            color: AppColors.textPrimary,
            fontWeight: FontWeight.w700,
            fontStyle: unnamed ? FontStyle.italic : null,
          ),
        ),
        subtitle: Text(
          [
            '${entry.config.label} ${state.alarmBitLabel(entry.config, entry.bit)}',
            if (entry.since != null) 'since ${_clock(entry.since!)}',
          ].join(' · '),
          style: const TextStyle(
            color: AppColors.textSecondary,
            fontSize: 12.5,
            fontFamily: AppFonts.mono,
            fontFeatures: tabularFigures,
          ),
        ),
        trailing: unnamed
            ? TextButton(
                onPressed: () => showMessageDialog(
                  context,
                  state,
                  entry.config,
                  '${entry.bit}',
                ),
                child: const Text('Name'),
              )
            : null,
        onTap: unnamed
            ? () => showMessageDialog(
                context,
                state,
                entry.config,
                '${entry.bit}',
              )
            : null,
      ),
    );
  }
}

class _JournalRow extends StatelessWidget {
  const _JournalRow({required this.event});
  final AlarmEvent event;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final (icon, color) = switch (event.on) {
      true => (Icons.arrow_upward, AppColors.red),
      false => (Icons.check, AppColors.green),
      null => (Icons.swap_horiz, AppColors.accent),
    };
    // An alarm line whose bit is still unnamed can be named from the
    // journal too — often the operator opens the app after the fact.
    final unnamed =
        event.on != null && event.config.messages[event.key] == null;
    return InkWell(
      onTap: unnamed
          ? () => showMessageDialog(context, state, event.config, event.key)
          : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _clock(event.time),
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 12.5,
                fontFamily: AppFonts.mono,
                fontFeatures: tabularFigures,
              ),
            ),
            const SizedBox(width: 10),
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                event.on == false ? '${event.text} — cleared' : event.text,
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 13.5,
                  fontStyle: unnamed ? FontStyle.italic : null,
                ),
              ),
            ),
            if (unnamed)
              const Icon(
                Icons.edit_outlined,
                size: 15,
                color: AppColors.textSecondary,
              ),
          ],
        ),
      ),
    );
  }
}

String _clock(DateTime time) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
}

/// Status tile tap: name the current value when it has no text yet,
/// otherwise open the dictionary.
Future<void> statusTapAction(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config,
) {
  final value = state.valueFor(config)?.value;
  if (value is int && config.messages['$value'] == null) {
    return showMessageDialog(context, state, config, '$value');
  }
  return showMessagesSheet(context, state, config);
}

/// Names one dictionary entry (bit or value). Empty text removes it.
Future<void> showMessageDialog(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config,
  String key,
) async {
  final isAlarm = config.kind == WidgetKind.alarms;
  final keyLabel = isAlarm
      ? state.alarmBitLabel(config, int.tryParse(key) ?? 0)
      : 'value $key';
  final controller = TextEditingController(text: config.messages[key] ?? '');
  final text = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: AppColors.surface,
      title: Text(isAlarm ? 'Name this alarm' : 'Name this state'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${config.label} · $keyLabel',
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: controller,
            autofocus: true,
            textCapitalization: TextCapitalization.sentences,
            onSubmitted: (v) => Navigator.pop(context, v),
            decoration: InputDecoration(
              labelText: isAlarm ? 'Alarm text' : 'State text',
              helperText: isAlarm
                  ? 'What the factory HMI shows, e.g. "Sealer overtemp"'
                  : 'e.g. RUNNING, CHANGEOVER',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, controller.text),
          child: const Text('Save'),
        ),
      ],
    ),
  );
  controller.dispose();
  if (text == null) return;
  await state.setMessage(config, key, text);
}

/// The full dictionary of one alarms/status widget: edit, delete, add.
Future<void> showMessagesSheet(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config,
) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surface,
    builder: (_) => _MessagesSheet(config: config),
  );
}

class _MessagesSheet extends StatefulWidget {
  const _MessagesSheet({required this.config});
  final DashboardWidgetConfig config;

  @override
  State<_MessagesSheet> createState() => _MessagesSheetState();
}

class _MessagesSheetState extends State<_MessagesSheet> {
  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final config = widget.config;
    final isAlarm = config.kind == WidgetKind.alarms;
    final keys = config.messages.keys.toList()
      ..sort((a, b) => (int.tryParse(a) ?? 0).compareTo(int.tryParse(b) ?? 0));
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        20,
        20,
        20 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('${config.label} — messages', style: AppText.heading),
          const SizedBox(height: 4),
          Text(
            isAlarm
                ? 'Each bit of ${config.tag} is one alarm.'
                : 'Each value of ${config.tag} is one machine state.',
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 8),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final key in keys)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Text(
                      isAlarm
                          ? state.alarmBitLabel(config, int.tryParse(key) ?? 0)
                          : key,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontFamily: AppFonts.mono,
                        fontFeatures: tabularFigures,
                        fontSize: 14,
                      ),
                    ),
                    title: Text(
                      config.messages[key]!,
                      style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    trailing: IconButton(
                      tooltip: 'Remove message',
                      icon: const Icon(
                        Icons.close,
                        size: 18,
                        color: AppColors.textSecondary,
                      ),
                      onPressed: () async {
                        await state.setMessage(config, key, '');
                        setState(() {});
                      },
                    ),
                    onTap: () async {
                      await showMessageDialog(context, state, config, key);
                      setState(() {});
                    },
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Add message'),
            onPressed: () async {
              final key = await _askKey(context, isAlarm);
              if (key == null || !context.mounted) return;
              await showMessageDialog(context, state, config, key);
              setState(() {});
            },
          ),
          const SizedBox(height: 8),
          // The escape hatch for "picked the wrong tag": removes the
          // widget (and its dictionary) after a confirmation. The same
          // long-press removal as other tiles also works, but nobody
          // finds that on an implicitly created alarms widget.
          TextButton.icon(
            icon: const Icon(
              Icons.delete_outline,
              size: 18,
              color: AppColors.red,
            ),
            label: Text(
              'Remove this widget (${config.tag})',
              style: const TextStyle(color: AppColors.red),
            ),
            onPressed: () async {
              final navigator = Navigator.of(context);
              await confirmRemoveWidget(context, state, config);
              final gone = !state.active!.widgets
                  .followedBy(state.active!.panel)
                  .any((w) => w.id == config.id);
              if (gone) navigator.pop();
            },
          ),
        ],
      ),
    );
  }

  /// Asks which bit ("5" or "2.5" = word 2 bit 5) or value to name.
  Future<String?> _askKey(BuildContext context, bool isAlarm) async {
    final state = AppScope.of(context);
    final controller = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text(isAlarm ? 'Which bit?' : 'Which value?'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onSubmitted: (v) => Navigator.pop(context, v),
          decoration: InputDecoration(
            labelText: isAlarm ? 'Bit' : 'Value',
            helperText: isAlarm ? 'e.g. 5, or 2.5 for word 2 bit 5' : 'e.g. 2',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Next'),
          ),
        ],
      ),
    );
    controller.dispose();
    final text = raw?.trim();
    if (text == null || text.isEmpty) return null;
    if (isAlarm && text.contains('.')) {
      final parts = text.split('.');
      final word = int.tryParse(parts[0].replaceAll(RegExp(r'[\[\]]'), ''));
      final bit = int.tryParse(parts[1]);
      if (word == null || bit == null) return null;
      final width = state.alarmWordWidth(widget.config);
      return '${word * width + bit}';
    }
    final value = int.tryParse(text);
    return value == null ? null : '$value';
  }
}
