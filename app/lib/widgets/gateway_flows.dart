import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoDialogAction;
import 'package:flutter/material.dart';

import '../model/models.dart';
import '../share/gateway_devices.dart';
import '../share/gateway_sync.dart';
import '../state/app_state.dart';
import '../theme.dart';
import 'adaptive.dart';

/// Shared gateway UI flows: the sign-in sheet, the confirm-and-push
/// sequence and the transfer report. Used by the Devices screen and by
/// "Send to device…" on an equipment card.

/// Shows the sign-in sheet and persists the session on success. One
/// session per device: it is kept under the target's service key and,
/// when the device reports a `device_id`, under `device:<device_id>` too.
Future<GatewaySession?> showGatewaySignIn(
  BuildContext context,
  GatewayTarget target, {
  String initialRole = 'engineer',
}) async {
  final session = await showModalBottomSheet<GatewaySession>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surface,
    builder: (_) =>
        GatewaySignInSheet(target: target, initialRole: initialRole),
  );
  if (session != null) {
    final store = GatewaySessionStore();
    await store.write(target.serviceKey, session);
    // Learn the device id when the caller did not know it (best effort).
    final known =
        target.deviceId ?? await fetchGatewayDeviceId(target.host, target.port);
    await store.writeAll(target.withDeviceId(known).sessionKeys, session);
  }
  return session;
}

/// The "Sign in" action of an LK On source whose token is missing or
/// expired: the same sheet, then an immediate reconnect.
Future<bool> signInToLkOnSource(
  BuildContext context,
  AppState state,
  PlcConnection plc, {
  String initialRole = 'viewer',
}) async {
  final target = GatewayTarget(
    label: plc.name,
    host: plc.host,
    port: plc.lkOnPort,
    serviceKey: 'manual:${plc.host}:${plc.lkOnPort}',
    manual: true,
    deviceId: gatewayDeviceIdOfKey(plc.gatewayKey),
  );
  final session = await showGatewaySignIn(
    context,
    target,
    initialRole: initialRole,
  );
  if (session == null) return false;
  state.retryConnections();
  return true;
}

/// Returns an Administrator session for the device: the stored one when
/// it already has the role, otherwise via the sign-in sheet.
Future<GatewaySession?> ensureEngineerSession(
  BuildContext context,
  GatewayTarget target,
) async {
  final stored = await GatewaySessionStore().read(target.serviceKey);
  if (stored != null && stored.role == 'engineer') return stored;
  if (!context.mounted) return null;
  return showGatewaySignIn(context, target);
}

/// Confirm → push → report for one profile. Handles expired sessions
/// (drops the stored token and says so) and shows errors as snackbars.
Future<void> sendProfileToGateway(
  BuildContext context,
  GatewayTarget target,
  EquipmentProfile profile,
) async {
  final session = await ensureEngineerSession(context, target);
  if (session == null || !context.mounted) return;

  final panelNames = profile.panel.isEmpty
      ? const <String>[]
      : panelPushNames(profile);
  final panelSentence = panelNames.isEmpty
      ? ''
      : ' and the panel${panelNames.length == 1 ? '' : 's'} '
            '${panelNames.map((n) => '"$n"').join(', ')}';
  final confirmed = await showAdaptiveConfirm(
    context,
    title: 'Send "${profile.name}"?',
    message:
        'This creates or replaces the dashboard named '
        '"${profile.name}"$panelSentence on the device. Other dashboards '
        'and panels on the device are not touched.',
    confirmLabel: 'Send',
    destructive: false,
  );
  if (!confirmed || !context.mounted) return;

  // Block the UI for the few seconds the push takes.
  var pushing = true;
  unawaited(
    showAdaptiveDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: Center(child: AdaptiveSpinner(size: 30)),
      ),
    ).whenComplete(() => pushing = false),
  );

  GatewaySyncReport? report;
  Object? failure;
  try {
    report = await gatewayPush(target.host, target.port, session, profile);
  } catch (e) {
    failure = e;
  }
  if (!context.mounted) return;
  if (pushing) Navigator.of(context, rootNavigator: true).pop();

  if (failure is GatewayAuthException) {
    await GatewaySessionStore().clearAll(target.sessionKeys);
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('$failure Sign in again.')));
    return;
  }
  if (failure != null) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('$failure')));
    return;
  }
  await showGatewayReport(
    context,
    title: 'Sent to the device',
    body:
        '"${profile.name}": ${report!.detail.isEmpty ? '${report.transferred} widgets' : report.detail}.'
        '${report.skipped.isEmpty ? '' : '\nStayed on the phone (no web equivalent): ${report.skippedSummary}.'}'
        '${report.warnings.isEmpty ? '' : '\n\n${report.warnings.join('\n')}'}',
  );
}

/// Transfer report dialog (platform-native OK button).
Future<void> showGatewayReport(
  BuildContext context, {
  required String title,
  required String body,
}) {
  return showAdaptiveDialog<void>(
    context: context,
    builder: (context) => AlertDialog.adaptive(
      backgroundColor: isCupertino(context) ? null : AppColors.surface,
      title: Text(title),
      content: Text(body),
      actions: [
        isCupertino(context)
            ? CupertinoDialogAction(
                isDefaultAction: true,
                onPressed: () => Navigator.pop(context),
                child: const Text('OK'),
              )
            : TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('OK'),
              ),
      ],
    ),
  );
}

/// Role + password sheet for one device.
class GatewaySignInSheet extends StatefulWidget {
  const GatewaySignInSheet({
    super.key,
    required this.target,
    this.initialRole = 'engineer',
  });

  final GatewayTarget target;
  final String initialRole;

  @override
  State<GatewaySignInSheet> createState() => _GatewaySignInSheetState();
}

class _GatewaySignInSheetState extends State<GatewaySignInSheet> {
  final TextEditingController _password = TextEditingController();
  late String _role = widget.initialRole;
  String? _error;
  bool _busy = false;

  /// Seconds left of a sign-in lock the device announced (429).
  int _lockSeconds = 0;
  Timer? _lockTimer;

  @override
  void dispose() {
    _lockTimer?.cancel();
    _password.dispose();
    super.dispose();
  }

  void _startLock(int seconds) {
    _lockTimer?.cancel();
    _lockSeconds = seconds;
    _lockTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return;
      setState(() {
        _lockSeconds -= 1;
        if (_lockSeconds <= 0) {
          _lockSeconds = 0;
          timer.cancel();
        }
      });
    });
  }

  Future<void> _submit() async {
    if (_busy || _lockSeconds > 0) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final session = await gatewayLogin(
        widget.target.host,
        widget.target.port,
        role: _role,
        password: _password.text,
      );
      if (mounted) Navigator.pop(context, session);
    } on GatewayAuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        // "Viewer access is turned off on this device" is shown as the
        // device wrote it; a plain wrong password keeps the app's text.
        final detail = e.detail;
        _error =
            e.status == 401 && detail != null && detail != 'Invalid password'
            ? detail
            : 'Wrong password for this role.';
      });
    } on GatewayException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
      // Too many attempts: the message says how long, the button waits.
      final wait = e.status == 429 ? e.retryAfterSeconds : null;
      if (wait != null && wait > 0) _startLock(wait > 300 ? 300 : wait);
    } on TimeoutException {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'The device did not answer in time.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 18,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Sign in to ${widget.target.label}',
            style: const TextStyle(
              color: AppColors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 14),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'viewer', label: Text('Viewer')),
              ButtonSegment(value: 'operator', label: Text('Operator')),
              ButtonSegment(value: 'engineer', label: Text('Administrator')),
            ],
            selected: {_role},
            onSelectionChanged: (s) => setState(() => _role = s.first),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _password,
            obscureText: true,
            autofocus: true,
            enabled: !_busy,
            decoration: const InputDecoration(labelText: 'Device password'),
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              _error!,
              style: const TextStyle(color: AppColors.red, fontSize: 13),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy || _lockSeconds > 0 ? null : _submit,
            child: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(
                    _lockSeconds > 0
                        ? 'Try again in $_lockSeconds s'
                        : 'Sign in',
                  ),
          ),
        ],
      ),
    );
  }
}
