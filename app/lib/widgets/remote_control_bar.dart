/// The remote control bar of an LK On source: where the phone sees what the
/// device's key switch allows, takes control, and — above all — lets go of
/// it. Contract: lk-on/docs/REMOTE_CONTROL_CONTRACT.md §11.2, §11.5,
/// §14 and §19 I4.
///
/// What it never does: present the phone as an emergency stop. While this
/// phone holds control it says, always, "Not an emergency stop."
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../model/models.dart';
import '../share/gateway_devices.dart';
import '../share/gateway_remote.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../util/product_links.dart';
import 'gateway_flows.dart';
import 'write_actions.dart';

/// The page of the device's own web UI that has the Remote control card
/// (`remote_not_configured` sends the person there).
Uri remoteSettingsUri(PlcConnection plc) => GatewayTarget(
  label: plc.name,
  host: plc.host,
  port: plc.lkOnPort,
  serviceKey: 'manual:${plc.host}:${plc.lkOnPort}',
  manual: true,
).appUrl.replace(queryParameters: {'open': 'remote-control'});

/// One bar per LK On source of the open equipment that has something to
/// say about remote control; nothing for equipment without one, and
/// nothing for a device of release 1 (its controls carry the caption).
class RemoteControlBars extends StatelessWidget {
  const RemoteControlBars({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final profile = state.active;
    final plcs = [
      for (final plc in profile?.plcs ?? const <PlcConnection>[])
        if (plc.isLkOn && _hasSomethingToSay(state, profile!, plc)) plc,
    ];
    if (plcs.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Column(
        children: [
          for (final plc in plcs)
            Padding(
              padding: EdgeInsets.only(bottom: plc == plcs.last ? 0 : 8),
              child: RemoteControlBar(
                plc: plc,
                named: (profile?.plcs.length ?? 0) > 1,
              ),
            ),
        ],
      ),
    );
  }

  /// A device with remote control set up always; one that is not set up
  /// only where a control of the equipment would otherwise stay silent.
  static bool _hasSomethingToSay(
    AppState state,
    EquipmentProfile profile,
    PlcConnection plc,
  ) {
    final snapshot = state.remoteSnapshot(plc.id);
    if (snapshot == null || !snapshot.supported) return false;
    final remote = snapshot.state!;
    if (remote.configured || remote.releasePending.isNotEmpty) return true;
    return [
      ...profile.widgets,
      ...profile.panel,
    ].any((w) => w.kind.writes && profile.plcFor(w)?.id == plc.id);
  }
}

class RemoteControlBar extends StatefulWidget {
  const RemoteControlBar({super.key, required this.plc, this.named = false});

  final PlcConnection plc;

  /// Name the source on the bar (equipment with more than one PLC).
  final bool named;

  @override
  State<RemoteControlBar> createState() => _RemoteControlBarState();
}

class _RemoteControlBarState extends State<RemoteControlBar> {
  Timer? _tick;
  bool _busy = false;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  /// The countdown runs on the phone's own clock between two answers of
  /// the device; a one-second tick redraws it, only while there is one.
  void _syncTick(bool need) {
    if (need && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!need && _tick != null) {
      _tick!.cancel();
      _tick = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final snapshot = state.remoteSnapshot(widget.plc.id);
    final remote = snapshot?.state;
    if (snapshot == null || remote == null) {
      _syncTick(false);
      return const SizedBox.shrink();
    }
    final pulse = state.remotePulseFor(widget.plc.id);
    final remaining = snapshot.remainingSeconds;
    final windowOpen = remote.state == 'remote' || remote.state == 'controlled';
    final warning = _warningLine(snapshot, remote, pulse);
    _syncTick(
      (windowOpen && remaining != null) ||
          remote.warningActive ||
          (pulse?.warnSecondsLeft ?? 0) > 0,
    );

    final mine = remote.isHolder;
    final caption = remoteBlockCaption(remote);
    final canTake =
        remote.state == 'remote' &&
        remote.you.mayTake &&
        remote.releasePending.isEmpty;
    final viewerMustSignIn =
        remote.state == 'remote' &&
        remote.you.role == 'viewer' &&
        remote.releasePending.isEmpty &&
        remote.you.origin != 'vpn';
    final notSetUp = !remote.configured && remote.releasePending.isEmpty;

    final border = mine ? AppColors.amber : AppColors.border;
    return Material(
      color: mine ? AppColors.warnWash : AppColors.surface,
      shape: Border.all(color: border),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  mine ? Icons.settings_remote : Icons.lock_outline,
                  size: 18,
                  color: mine ? AppColors.amber : AppColors.textSecondary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${widget.named ? '${widget.plc.name}: ' : ''}'
                    '${_title(remote)}',
                    style: const TextStyle(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                ),
                if (windowOpen && remaining != null)
                  Text(
                    'Ends in ${formatCountdown(remaining)}',
                    key: const ValueKey('remote-countdown'),
                    style: const TextStyle(
                      color: AppColors.textPrimary,
                      fontFamily: AppFonts.mono,
                      fontFeatures: tabularFigures,
                      fontSize: 13,
                    ),
                  ),
              ],
            ),
            if (caption != null && !canTake) ...[
              const SizedBox(height: 6),
              Text(
                caption,
                key: const ValueKey('remote-caption'),
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ],
            if (warning != null) ...[
              const SizedBox(height: 6),
              Text(
                warning,
                key: const ValueKey('remote-warning'),
                style: const TextStyle(
                  color: AppColors.amber,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ],
            if (mine) ...[
              const SizedBox(height: 6),
              Text(
                RemoteCaptions.notAnEmergencyStop,
                key: const ValueKey('remote-not-estop'),
                style: const TextStyle(
                  color: AppColors.amber,
                  fontWeight: FontWeight.w800,
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 8),
              FilledButton(
                key: const ValueKey('remote-release'),
                // Amber, not the red of a stop button: this is not an
                // emergency stop, and must not look like one.
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.amber,
                  foregroundColor: AppColors.onLamp,
                  minimumSize: const Size.fromHeight(56),
                  textStyle: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                onPressed: _busy ? null : () => _release(state),
                child: const Text(RemoteCaptions.releaseControlButton),
              ),
            ],
            if (canTake) ...[
              const SizedBox(height: 8),
              FilledButton(
                key: const ValueKey('remote-take'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(44),
                ),
                onPressed: _busy ? null : () => _take(state),
                child: const Text(RemoteCaptions.takeControlButton),
              ),
            ],
            if (viewerMustSignIn) ...[
              const SizedBox(height: 8),
              OutlinedButton(
                key: const ValueKey('remote-signin'),
                onPressed: () => signInToLkOnSource(
                  context,
                  state,
                  widget.plc,
                  initialRole: 'operator',
                ),
                child: const Text('Sign in'),
              ),
            ],
            Row(
              children: [
                if (notSetUp)
                  TextButton(
                    key: const ValueKey('remote-settings'),
                    onPressed: () => openProductPage(
                      remoteSettingsUri(widget.plc).toString(),
                    ),
                    child: const Text(RemoteCaptions.openDeviceSettings),
                  ),
                const Spacer(),
                TextButton(
                  key: const ValueKey('remote-notes'),
                  onPressed: () => showRemoteSheet(context),
                  child: const Text('Safety notes'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _title(RemoteState remote) {
    if (remote.releasePending.isNotEmpty) return 'Remote control is blocked';
    if (!remote.configured) return 'Remote control is off';
    if (remote.you.origin == 'vpn' || remote.you.origin == 'screen') {
      return 'Remote control is not available here';
    }
    return switch (remote.state) {
      'local' =>
        remote.key == 'unknown'
            ? 'Key switch cannot be read'
            : 'Key switch at LOCAL',
      'turn_needed' => 'Remote control is off',
      'remote' => 'Remote control is enabled',
      'controlled' =>
        remote.isHolder
            ? 'You are controlling this machine'
            : 'Remote control is in use',
      _ => 'Remote control',
    };
  }

  /// "Starting <label> in 3 s — people at the machine are being warned."
  /// while the device warns: its own countdown when it said one, else the
  /// phone's count from the moment it sent the pulse.
  String? _warningLine(
    RemoteSnapshot snapshot,
    RemoteState remote,
    RemotePulseProgress? pulse,
  ) {
    String? label;
    int? seconds;
    if (remote.warningActive) {
      label = remote.warningLabel ?? remote.warningTag;
      final ms = snapshot.warningMsLeft;
      seconds = ms == null ? null : (ms / 1000).ceil();
    } else if (pulse != null && pulse.warnSecondsLeft > 0) {
      label = pulse.label;
      seconds = pulse.warnSecondsLeft;
    }
    if (label == null) return null;
    return 'Starting $label${seconds == null ? '' : ' in $seconds s'} — '
        'people at the machine are being warned.';
  }

  Future<void> _take(AppState state) async {
    final messenger = ScaffoldMessenger.of(context);
    // Pro first: without it the paywall opens and nothing goes anywhere.
    if (!await ensurePro(context, state)) return;
    if (!mounted) return;
    final name = await showRemoteSheet(
      context,
      savedName: state.remoteControlName,
      taking: true,
    );
    if (name == null || !mounted) return;
    await state.setRemoteControlName(name);
    setState(() => _busy = true);
    try {
      await state.takeRemoteControl(widget.plc.id);
    } catch (error) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(_plain(error))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _release(AppState state) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await state.releaseRemoteControl(widget.plc.id);
    } catch (error) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(_plain(error))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static String _plain(Object error) =>
      error.toString().replaceFirst('Exception: ', '');
}

/// The remote sheet: the disclaimers of contract §11.5, word for word,
/// and — when [taking] — the name for the machine's screen (asked once,
/// kept on the phone) and the button that takes control. Returns the name
/// when control is to be taken, null otherwise.
Future<String?> showRemoteSheet(
  BuildContext context, {
  String? savedName,
  bool taking = false,
}) => showModalBottomSheet<String>(
  context: context,
  isScrollControlled: true,
  backgroundColor: AppColors.surface,
  builder: (_) => _RemoteSheet(savedName: savedName, taking: taking),
);

class _RemoteSheet extends StatefulWidget {
  const _RemoteSheet({required this.savedName, required this.taking});

  final String? savedName;
  final bool taking;

  @override
  State<_RemoteSheet> createState() => _RemoteSheetState();
}

class _RemoteSheetState extends State<_RemoteSheet> {
  late final TextEditingController _name = TextEditingController(
    text: widget.savedName ?? '',
  );

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final asksName = widget.taking && (widget.savedName ?? '').isEmpty;
    final ready = !asksName || _name.text.trim().isNotEmpty;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          20,
          20,
          20 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Remote control', style: AppText.heading),
            const SizedBox(height: 12),
            for (final text in RemoteCaptions.disclaimers)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 2, right: 10),
                      child: Icon(
                        Icons.warning_amber_rounded,
                        size: 16,
                        color: AppColors.amber,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        text,
                        style: const TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (asksName) ...[
              const SizedBox(height: 4),
              TextField(
                key: const ValueKey('remote-name'),
                controller: _name,
                autofocus: true,
                maxLength: 40,
                textCapitalization: TextCapitalization.words,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: "Your name, shown on the machine's screen",
                ),
              ),
            ] else if (widget.taking)
              Text(
                'You will appear on the machine as ${widget.savedName}.',
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                ),
              ),
            const SizedBox(height: 12),
            if (widget.taking)
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      key: const ValueKey('remote-sheet-take'),
                      onPressed: ready
                          ? () => Navigator.pop(
                              context,
                              asksName
                                  ? _name.text.trim()
                                  : widget.savedName!.trim(),
                            )
                          : null,
                      child: const Text(RemoteCaptions.takeControlButton),
                    ),
                  ),
                ],
              )
            else
              OutlinedButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Close'),
              ),
          ],
        ),
      ),
    );
  }
}
