import 'package:flutter/material.dart';

import '../model/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/page_controls.dart';
import '../widgets/remote_control_bar.dart';
import '../widgets/tiles.dart';
import '../widgets/write_actions.dart';
import 'alarms_screen.dart';
import 'history_screen.dart';

/// The operator panel: large controls — start/stop buttons, hold-to-run,
/// setpoints and status lamps — shared across the equipment's PLCs.
/// In panel (kiosk) mode this screen fills the display.
class PanelScreen extends StatefulWidget {
  const PanelScreen({super.key});

  @override
  State<PanelScreen> createState() => _PanelScreenState();
}

class _PanelScreenState extends State<PanelScreen> {
  bool _editing = false;
  AppState? _state;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _state = AppScope.of(context);
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final profile = state.active;
    final widgets = profile?.panel ?? const <DashboardWidgetConfig>[];
    final kiosk = state.panelMode;

    if (widgets.isEmpty && (profile?.pageCountOf(panel: true) ?? 1) == 1) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                AdaptiveIcons.of(context).panel,
                size: 48,
                color: AppColors.textSecondary,
              ),
              const SizedBox(height: 16),
              const Text(
                'Your panel is empty',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'The panel is for operating: start/stop buttons, hold-to-run, '
                'setpoints and status lamps. Add controls from the Tags '
                'screen.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      children: [
        const RemoteControlBars(),
        if (!kiosk)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _editing
                        ? 'Tap a control to move or remove it'
                        : 'Operator panel',
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _editing = !_editing),
                  child: Text(_editing ? 'Done' : 'Edit'),
                ),
                IconButton(
                  tooltip: 'Pages',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    AdaptiveIcons.of(context).pages,
                    size: 20,
                    color: AppColors.textSecondary,
                  ),
                  onPressed: () =>
                      showManagePagesSheet(context, state, panel: true),
                ),
              ],
            ),
          ),
        Expanded(
          child: PagedLayoutView(
            state: state,
            panel: true,
            showManageButton: false,
            gridBuilder: (context, configs) =>
                _grid(context, state, configs, kiosk: kiosk),
          ),
        ),
      ],
    );
  }

  Widget _grid(
    BuildContext context,
    AppState state,
    List<DashboardWidgetConfig> configs, {
    required bool kiosk,
  }) {
    final profile = state.active;
    final multiPlc = (profile?.plcs.length ?? 0) > 1;
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        // Bigger targets than the dashboard: this screen is operated
        // standing at the machine, possibly with gloves.
        maxCrossAxisExtent: 260,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: 1.25,
      ),
      itemCount: configs.length,
      itemBuilder: (context, index) {
        final config = configs[index];
        final tile = DashboardTile(
          config: config,
          value: state.valueFor(config),
          history: state.historyFor(config),
          bitValues: config.kind == WidgetKind.bits
              ? state.bitsFor(config)
              : null,
          alarmLines: config.kind == WidgetKind.alarms
              ? [
                  for (final entry in state.activeAlarmsFor(config))
                    state.alarmEntryText(entry),
                ]
              : null,
          statusText: config.kind == WidgetKind.status
              ? state.statusTextFor(config)
              : null,
          stale: !state.plcUpFor(config),
          viewOnly: state.isViewOnly(config),
          remoteCaption: state.remoteCaptionFor(config),
          remoteNote: state.remoteHoldNote(config),
          onViewOnly: () => showViewOnlyNotice(context, state, config),
          plcName: multiPlc ? profile?.plcFor(config)?.name : null,
          held: state.isHeld(config),
          onLongPress: kiosk || config.kind.isAction
              ? null
              : () =>
                    showWidgetActionsSheet(context, state, config, panel: true),
          onToggle: (requested) =>
              writeBoolWidget(context, state, config, requested),
          onEdit: () => writeNumberWidget(context, state, config),
          onPulse: () => pulseWidgetAction(context, state, config),
          onLatch: () => latchWidgetAction(context, state, config),
          onHoldStart: () => _holdStart(state, config),
          onHoldEnd: () => state.endHold(config),
          onAlarms: () => Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => const AlarmsScreen())),
          onStatus: () => statusTapAction(context, state, config),
          // No pushed routes from kiosk mode.
          onHistory: kiosk
              ? null
              : () => openTagHistory(context, state, config),
        );
        if (!_editing || kiosk) return tile;
        return _EditOverlay(
          onTap: () =>
              showWidgetActionsSheet(context, state, config, panel: true),
          onRemove: () => confirmRemoveWidget(context, state, config),
          child: tile,
        );
      },
    );
  }

  Future<void> _holdStart(AppState state, DashboardWidgetConfig config) async {
    if (!await ensureWriteAllowedFor(context, state, config)) return;
    try {
      await state.startHold(config);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.toString().replaceFirst('Exception: ', '')),
        ),
      );
    }
  }

  @override
  void deactivate() {
    // Leaving the panel releases any held hold-to-run button.
    _state?.releaseAllHolds();
    super.deactivate();
  }
}

/// Edit mode: controls are inert; tapping one opens the move/remove
/// menu, the badge stays as the quick remove.
class _EditOverlay extends StatelessWidget {
  const _EditOverlay({
    required this.onTap,
    required this.onRemove,
    required this.child,
  });

  final VoidCallback onTap;
  final VoidCallback onRemove;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AbsorbPointer(child: child),
        ),
        Positioned(
          top: 4,
          right: 4,
          child: Material(
            color: AppColors.red,
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(2)),
            ),
            child: InkWell(
              customBorder: const RoundedRectangleBorder(
                borderRadius: BorderRadius.all(Radius.circular(2)),
              ),
              onTap: onRemove,
              child: const Padding(
                padding: EdgeInsets.all(6),
                child: Icon(Icons.close, size: 16, color: AppColors.onLamp),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
