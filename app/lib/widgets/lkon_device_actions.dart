import 'package:flutter/material.dart';

import '../screens/device_history_screen.dart';
import '../screens/logic_screen.dart';
import '../share/gateway_devices.dart';
import '../share/gateway_logic.dart';
import '../share/gateway_sync.dart' show GatewaySession;
import '../state/app_state.dart';
import 'adaptive.dart';

/// Entry points to what a LineKeeper device ("LK On") knows about the
/// machine it reads: "Why is it off?" and the history it recorded. Both
/// are read only, and both are offered only for a tag whose PLC is an LK
/// On source — equipment with direct PLC connections never sees them.

/// True when [plcId] is an LK On source of the open equipment.
bool isLkOnPlc(AppState state, String? plcId) =>
    plcId != null && (state.plcById(plcId)?.isLkOn ?? false);

/// Opens "Why is it off?" for [tag] on the device behind [plcId]. The
/// explanation is read through the driver's authorised door; the screen
/// is handed a sign-in without a token, so none leaves the driver.
Future<void> openWhyIsItOff(
  BuildContext context,
  AppState state,
  String plcId,
  String tag,
) async {
  final access = state.lkOnAccessFor(plcId);
  if (access == null) return;
  final key = access.sessionKey;
  final target = GatewayTarget(
    label: 'LineKeeper device',
    host: access.host,
    port: access.port,
    // The key the driver reads its sign-in from, so a refused token is
    // dropped (and a new sign-in saved) where the driver will find it.
    serviceKey: key ?? 'manual:${access.host}:${access.port}',
    manual: true,
    deviceId: access.deviceId ?? gatewayDeviceIdOfKey(key),
  );
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => LogicScreen(
        target: target,
        session: GatewaySession(token: '', role: access.role ?? 'viewer'),
        tag: tag,
        fetch: explanationThrough(access.authorizedRequest),
      ),
    ),
  );
}

/// Opens the history the device recorded for [tag] (Pro, like every
/// history in the app: without it the screen shows the locked view).
Future<void> openDeviceHistory(
  BuildContext context,
  String plcId,
  String tag, {
  String? label,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => DeviceHistoryScreen(plcId: plcId, tag: tag, label: label),
  ),
);

/// The two device actions for one tag, for an action menu. Empty unless
/// [plcId] is an LK On source.
List<AdaptiveAction> lkOnDeviceActions(
  BuildContext context,
  AppState state,
  String? plcId,
  String tag, {
  String? label,
}) {
  if (plcId == null || !isLkOnPlc(state, plcId)) return const [];
  return [
    AdaptiveAction(
      label: 'Why is it off?',
      icon: Icons.help_outline,
      onSelected: () => openWhyIsItOff(context, state, plcId, tag),
    ),
    AdaptiveAction(
      label: 'History on device',
      icon: Icons.show_chart,
      onSelected: () => openDeviceHistory(context, plcId, tag, label: label),
    ),
  ];
}
