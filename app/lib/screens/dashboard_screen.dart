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

class DashboardScreen extends StatelessWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final profile = state.active;
    final widgets = profile?.widgets ?? const <DashboardWidgetConfig>[];

    if (widgets.isEmpty && (profile?.pageCountOf(panel: false) ?? 1) == 1) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                AdaptiveIcons.of(context).emptyDashboard,
                size: 48,
                color: AppColors.textSecondary,
              ),
              const SizedBox(height: 16),
              const Text(
                'Your dashboard is empty',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Open the Tags screen, tap any tag and choose a widget — '
                'it will appear here.',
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
        Expanded(
          child: PagedLayoutView(
            state: state,
            panel: false,
            gridBuilder: (context, configs) => _grid(context, state, configs),
          ),
        ),
      ],
    );
  }

  Widget _grid(
    BuildContext context,
    AppState state,
    List<DashboardWidgetConfig> configs,
  ) {
    final profile = state.active;
    final multiPlc = (profile?.plcs.length ?? 0) > 1;
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 220,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 1.15,
      ),
      itemCount: configs.length,
      itemBuilder: (context, index) {
        final config = configs[index];
        return DashboardTile(
          config: config,
          value: state.valueFor(config),
          history: state.historyFor(config),
          bitValues: config.kind == WidgetKind.bits
              ? state.bitsFor(config)
              : null,
          stale: !state.plcUpFor(config),
          viewOnly: state.isViewOnly(config),
          remoteCaption: state.remoteCaptionFor(config),
          onViewOnly: () => showViewOnlyNotice(context, state, config),
          plcName: multiPlc ? profile?.plcFor(config)?.name : null,
          // Layout editing is disabled in panel mode: the phone hangs by
          // the machine and gets poked with gloves on.
          onLongPress: state.panelMode
              ? null
              : () => showWidgetActionsSheet(
                  context,
                  state,
                  config,
                  panel: false,
                ),
          alarmLines: config.kind == WidgetKind.alarms
              ? [
                  for (final entry in state.activeAlarmsFor(config))
                    state.alarmEntryText(entry),
                ]
              : null,
          statusText: config.kind == WidgetKind.status
              ? state.statusTextFor(config)
              : null,
          onToggle: (requested) =>
              writeBoolWidget(context, state, config, requested),
          onEdit: () => writeNumberWidget(context, state, config),
          onAlarms: () => Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => const AlarmsScreen())),
          onStatus: () => statusTapAction(context, state, config),
          // No pushed routes from kiosk mode — gloves poke the screen.
          onHistory: state.panelMode
              ? null
              : () => openTagHistory(context, state, config),
        );
      },
    );
  }
}
