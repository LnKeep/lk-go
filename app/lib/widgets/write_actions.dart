/// Write flows shared by the Dashboard and Panel screens: the one-time
/// disclaimer, the toggle confirmation, the numeric write dialog, and
/// error reporting.
library;

import 'package:flutter/material.dart';

import '../model/models.dart';
import '../share/gateway_remote.dart' show RemoteCaptions;
import '../state/app_state.dart';
import '../theme.dart';
import 'adaptive.dart';
import 'format.dart';
import 'pro_sheet.dart';

/// Says why a control of an LK On source does nothing now: the caption of
/// contract §11.2 for this control.
void showViewOnlyNotice(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config,
) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(
          state.remoteCaptionFor(config) ?? RemoteCaptions.updateDevice,
        ),
      ),
    );
}

/// The Pro purchase in front of a write (real controllers only — the demo
/// line writes free). False when the person did not buy.
Future<bool> ensurePro(BuildContext context, AppState state) async {
  if (state.writesRequirePro) {
    await showProSheet(context, state.pro);
    if (!context.mounted || state.writesRequirePro) return false;
  }
  return true;
}

/// Single gate in front of every write control: the Pro purchase (real
/// controllers only — the demo line writes free), then the one-time
/// safety disclaimer. Controls an LK On source cannot run now never get
/// this far: [ensureWriteAllowedFor] stops them first.
Future<bool> ensureWriteAllowed(BuildContext context, AppState state) async {
  if (!await ensurePro(context, state)) return false;
  if (!context.mounted) return false;
  return ensureWriteDisclaimer(context, state);
}

/// [ensureWriteAllowed] for the widget about to write: false, with the
/// reason shown, when its source cannot take the command now.
Future<bool> ensureWriteAllowedFor(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config,
) async {
  if (state.isViewOnly(config)) {
    showViewOnlyNotice(context, state, config);
    return false;
  }
  return ensureWriteAllowed(context, state);
}

/// One-time acknowledgement before the very first write.
Future<bool> ensureWriteDisclaimer(BuildContext context, AppState state) async {
  if (state.writeDisclaimerAccepted) return true;
  final accepted = await showAdaptiveConfirm(
    context,
    title: 'Writing to a controller',
    message:
        'This changes values inside a running PLC and the machine will '
        'react. Make sure it is safe. You are responsible for what '
        'you write.',
    confirmLabel: 'I understand',
    destructive: false,
  );
  if (accepted) await state.acceptWriteDisclaimer();
  return accepted;
}

Future<void> writeBoolWidget(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config,
  bool requested,
) async {
  if (!await ensureWriteAllowedFor(context, state, config)) return;
  if (!context.mounted) return;
  final confirmed = await showAdaptiveConfirm(
    context,
    title: 'Turn ${config.label} ${requested ? 'ON' : 'OFF'}?',
    message: 'Writes ${requested ? '1' : '0'} to ${config.tag}.',
    confirmLabel: requested ? 'Turn ON' : 'Turn OFF',
    destructive: false,
  );
  if (!confirmed || !context.mounted) return;
  await performWrite(context, state, config, requested);
}

Future<void> writeNumberWidget(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config,
) async {
  if (!await ensureWriteAllowedFor(context, state, config)) return;
  if (!context.mounted) return;
  final typeName = state.valueFor(config)?.typeName;
  if (typeName == null) return;
  final value = await showDialog<Object>(
    context: context,
    builder: (context) => _WriteValueDialog(
      config: _withDeviceLimits(state, config),
      state: state,
      typeName: typeName,
      current: formatPlcValue(state.valueFor(config), scale: config.scale),
    ),
  );
  if (value == null || !context.mounted) return;
  await performWrite(context, state, config, value);
}

/// A setpoint of an LK On source is limited by the device's own function
/// (min, max, unit), not by the widget's gauge scale.
DashboardWidgetConfig _withDeviceLimits(
  AppState state,
  DashboardWidgetConfig config,
) {
  final function = state.remoteControlFor(config).function;
  final min = function?.min;
  final max = function?.max;
  if (function == null || min == null || max == null) return config;
  return DashboardWidgetConfig(
    id: config.id,
    tag: config.tag,
    kind: config.kind,
    plcId: config.plcId,
    label: config.label,
    unit: function.unit ?? config.unit,
    min: min * config.scale,
    max: max * config.scale,
    scale: config.scale,
    page: config.page,
    accent: config.accent,
  );
}

/// Pulse buttons: no per-press confirmation — the button was configured
/// deliberately and the disclaimer already covers writes.
Future<void> pulseWidgetAction(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config,
) async {
  if (!await ensureWriteAllowedFor(context, state, config)) return;
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  try {
    await state.pulseWidget(config);
  } catch (error) {
    messenger.showSnackBar(
      SnackBar(content: Text(error.toString().replaceFirst('Exception: ', ''))),
    );
  }
}

/// Latch (maintained) buttons: one tap writes the opposite of the shown
/// value and it stays — switch semantics with a button face. Like pulse,
/// no per-press confirmation: the disclaimer already covers writes.
Future<void> latchWidgetAction(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config,
) async {
  if (!await ensureWriteAllowedFor(context, state, config)) return;
  if (!context.mounted) return;
  final on = state.valueFor(config)?.value == true;
  await performWrite(context, state, config, !on);
}

Future<void> performWrite(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config,
  Object value,
) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await state.writeWidget(config, value);
  } catch (error) {
    messenger.showSnackBar(
      SnackBar(content: Text(error.toString().replaceFirst('Exception: ', ''))),
    );
  }
}

/// Numeric write dialog — the dialog itself is the confirmation step.
class _WriteValueDialog extends StatefulWidget {
  const _WriteValueDialog({
    required this.config,
    required this.state,
    required this.typeName,
    required this.current,
  });

  final DashboardWidgetConfig config;
  final AppState state;
  final String typeName;
  final String current;

  @override
  State<_WriteValueDialog> createState() => _WriteValueDialogState();
}

class _WriteValueDialogState extends State<_WriteValueDialog> {
  final _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      final value = widget.state.parseWriteValue(
        _controller.text,
        widget.typeName,
        min: widget.config.min,
        max: widget.config.max,
        scale: widget.config.scale,
      );
      Navigator.pop(context, value);
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = widget.config;
    final hasRange = config.min < config.max;
    return AlertDialog(
      backgroundColor: AppColors.surface,
      title: Text(config.label),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${config.tag} (${widget.typeName}) — now ${widget.current}',
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: 'New value',
              suffixText: config.unit.isEmpty ? null : config.unit,
              helperText: hasRange
                  ? 'Allowed: ${config.min} – ${config.max}'
                  : null,
              errorText: _error,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Write')),
      ],
    );
  }
}
