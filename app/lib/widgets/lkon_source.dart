import 'dart:async';

import 'package:flutter/material.dart';

import '../driver/gateway_driver.dart';
import '../screens/send_to_device_sheet.dart';
import '../share/gateway_devices.dart';
import '../share/gateway_http.dart';
import '../share/gateway_sync.dart';
import '../theme.dart';
import 'adaptive.dart';
import 'gateway_flows.dart';

/// A LineKeeper device picked as a PLC's data source ("LK On"): reachable,
/// reporting a `device_id`, and signed in (or, for a saved connection that
/// is being edited, simply as saved).
class LkOnChoice {
  const LkOnChoice({
    required this.label,
    required this.host,
    required this.port,
    required this.deviceId,
    this.role,
  });

  /// A connection that was saved earlier; its sign-in is not re-checked
  /// until the user picks the device again.
  factory LkOnChoice.saved({
    required String host,
    required int port,
    required String? gatewayKey,
  }) => LkOnChoice(
    label: 'LineKeeper device',
    host: host,
    port: port,
    deviceId: gatewayDeviceIdOfKey(gatewayKey) ?? '',
  );

  final String label;
  final String host;
  final int port;
  final String deviceId;

  /// Role of the session found or created while choosing; null for a
  /// saved connection.
  final String? role;

  String get address => '$host:$port';

  /// The session-store key to save on the connection; null when the
  /// device id is not known.
  String? get gatewayKey =>
      deviceId.isEmpty ? null : gatewayDeviceKey(deviceId);
}

/// Health check of a device picked as a source: it must answer and report
/// a `device_id` (software that can be a data source). Returns the id;
/// throws a [GatewayException] with a message fit for the user.
Future<String> probeLkOnDevice(GatewayTarget target) async {
  final health = await fetchGatewayHealth(target.host, target.port);
  if (health == null) {
    throw GatewayException(
      'Cannot reach the device at ${target.address}. Check that the phone '
      'is on the same network as the device.',
    );
  }
  final id = health['device_id'];
  if (id is! String || id.isEmpty) {
    throw GatewayException(GatewayDriver.updateMessage);
  }
  return id;
}

/// The stored sign-in for [target] (by device id, then by service key)
/// that the device still accepts; null when there is none or it was
/// refused (then it is dropped). Network failures are thrown.
Future<GatewaySession?> usableLkOnSession(GatewayTarget target) async {
  final store = GatewaySessionStore();
  GatewaySession? session;
  for (final key in [
    if (target.deviceId != null) gatewayDeviceKey(target.deviceId!),
    target.serviceKey,
  ]) {
    session = await store.read(key);
    if (session != null) break;
  }
  if (session == null) return null;
  try {
    await gatewayRequest(
      'GET',
      target.host,
      target.port,
      '/api/auth/check',
      token: session.token,
    );
    return session;
  } on GatewayAuthException {
    await store.clearAll(target.sessionKeys);
    return null;
  }
}

/// Health check, then sign-in when there is no usable session, for a
/// device already picked. Null when the user dismissed the sign-in.
Future<LkOnChoice?> connectLkOnTarget(
  BuildContext context,
  GatewayTarget picked,
) async {
  final id = await probeLkOnDevice(picked);
  final target = picked.withDeviceId(id);
  var session = await usableLkOnSession(target);
  if (session == null) {
    if (!context.mounted) return null;
    session = await showGatewaySignIn(context, target, initialRole: 'viewer');
    if (session == null) return null;
  } else {
    await GatewaySessionStore().writeAll(target.sessionKeys, session);
  }
  return LkOnChoice(
    label: target.label,
    host: target.host,
    port: target.port,
    deviceId: id,
    role: session.role,
  );
}

/// The whole choosing flow: pick a device (found on the network or added
/// by address), health check, sign in when needed.
Future<LkOnChoice?> chooseLkOnSource(BuildContext context) async {
  final picked = await pickGatewayDevice(
    context,
    title: 'Choose a LineKeeper device',
  );
  if (picked == null || !context.mounted) return null;
  return connectLkOnTarget(context, picked);
}

/// Form row of the LK On data source: shows the chosen device and runs
/// the choosing flow. Validates that a device is chosen.
class LkOnSourceField extends StatefulWidget {
  const LkOnSourceField({
    super.key,
    required this.choice,
    required this.onChanged,
  });

  final LkOnChoice? choice;
  final ValueChanged<LkOnChoice?> onChanged;

  @override
  State<LkOnSourceField> createState() => _LkOnSourceFieldState();
}

class _LkOnSourceFieldState extends State<LkOnSourceField> {
  bool _busy = false;
  String? _error;

  Future<void> _choose() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final choice = await chooseLkOnSource(context);
      if (choice != null) widget.onChanged(choice);
    } on GatewayException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on TimeoutException {
      if (mounted) {
        setState(() => _error = 'The device did not answer in time.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final choice = widget.choice;
    final icons = AdaptiveIcons.of(context);
    return FormField<LkOnChoice>(
      initialValue: choice,
      validator: (_) =>
          widget.choice == null ? 'Choose a LineKeeper device' : null,
      builder: (field) {
        final problem = _error ?? field.errorText;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              margin: EdgeInsets.zero,
              child: ListTile(
                leading: Icon(icons.gateway, color: AppColors.accent),
                title: Text(
                  choice == null ? 'Choose a LineKeeper device' : choice.label,
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  choice == null
                      ? 'Found on the network or added by address'
                      : [
                          choice.address,
                          if (choice.role != null)
                            'Signed in as ${gatewayRoleLabel(choice.role!)}',
                        ].join(' · '),
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12.5,
                  ),
                ),
                trailing: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(
                        choice == null ? 'Choose' : 'Change',
                        style: const TextStyle(color: AppColors.accent),
                      ),
                onTap: _busy ? null : _choose,
              ),
            ),
            if (problem != null)
              Padding(
                padding: const EdgeInsets.only(top: 6, left: 4),
                child: Text(
                  problem,
                  style: const TextStyle(color: AppColors.red, fontSize: 12.5),
                ),
              ),
          ],
        );
      },
    );
  }
}
