import 'dart:async';

import 'package:eip_client/core.dart';
import 'package:flutter/material.dart';

import '../driver/driver_factory_stub.dart'
    if (dart.library.io) '../driver/driver_factory_io.dart';
import '../state/diag_log.dart';
import '../state/seen_devices.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';

/// Live read-only monitor of one VFD found by the scan: the family
/// profile decides which display parameters are polled (once a second)
/// and how they render — hero value, status chips, value rows, and the
/// active fault decoded to text with cause and action. The app never
/// writes to a drive.
class DriveScreen extends StatefulWidget {
  const DriveScreen({
    super.key,
    required this.address,
    required this.productName,
    this.profileKey,
  });

  final String address;
  final String productName;

  /// Forced family key when the user re-carded a misidentified device.
  final String? profileKey;

  @override
  State<DriveScreen> createState() => _DriveScreenState();
}

class _DriveScreenState extends State<DriveScreen> {
  late final DriveMonitor _monitor;
  Timer? _timer;
  bool _busy = false;
  DriveReading? _reading;
  String? _error;
  int _lastFault = 0;

  @override
  void initState() {
    super.initState();
    _monitor = createDriveMonitor(
      widget.address,
      widget.productName,
      profileKey: widget.profileKey,
    );
    DiagLog.instance.add(
      'drive',
      'monitor started: ${widget.productName} at ${widget.address} '
          '(${_monitor.profile.family})',
    );
    _start();
  }

  Future<void> _start() async {
    try {
      await _monitor.connect();
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
      DiagLog.instance.add(
        'drive',
        'connect to ${widget.address} failed: $error',
      );
      return;
    }
    await _poll();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
  }

  Future<void> _poll() async {
    if (_busy || !mounted) return;
    _busy = true;
    try {
      final reading = await _monitor.read();
      if (!mounted) return;
      if (reading.faultCode != _lastFault) {
        _lastFault = reading.faultCode;
        DiagLog.instance.add(
          'drive',
          reading.faultCode == 0
              ? '${widget.address}: fault cleared'
              : '${widget.address}: '
                    '${reading.faulted ? 'FAIL' : 'last fault'} '
                    '${reading.faultText}',
        );
        // The seen-devices card carries an active fault as a red badge.
        unawaited(
          SeenDeviceStore.instance.noteDriveFault(
            widget.address,
            reading.faulted ? reading.faultText : null,
          ),
        );
      }
      setState(() {
        _reading = reading;
        _error = null;
      });
    } catch (error) {
      if (mounted && _reading == null) setState(() => _error = '$error');
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _monitor.close().catchError((Object _) {});
    DiagLog.instance.add('drive', 'monitor stopped: ${widget.address}');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reading = _reading;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.productName,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            Text(
              '${widget.address} · ${_monitor.profile.family}',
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
      ),
      body: _error != null && reading == null
          ? _ErrorState(
              message: _error!,
              onRetry: () {
                setState(() => _error = null);
                _start();
              },
            )
          : reading == null
          ? const Center(child: CircularProgressIndicator())
          : _DriveBody(reading: reading, profile: _monitor.profile),
    );
  }
}

class _DriveBody extends StatelessWidget {
  const _DriveBody({required this.reading, required this.profile});

  final DriveReading reading;
  final DriveProfile profile;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (profile.experimental)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              children: [
                Icon(
                  AdaptiveIcons.of(context).warning,
                  size: 15,
                  color: AppColors.amber,
                ),
                const SizedBox(width: 6),
                const Expanded(
                  child: Text(
                    'Experimental family — not yet verified on real hardware.',
                    style: TextStyle(color: AppColors.amber, fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        if (reading.faulted)
          _FaultCard(reading: reading, active: true)
        else if (reading.faultCode != 0)
          _FaultCard(reading: reading, active: false),
        Center(
          child: Column(
            children: [
              Text(
                reading.heroValue,
                style: const TextStyle(
                  fontSize: 56,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                  fontFamily: AppFonts.mono,
                  fontFeatures: tabularFigures,
                ),
              ),
              Text(
                reading.heroCaption,
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        if (reading.chips.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final chip in reading.chips)
                _StatusChip(label: chip.label, on: chip.active),
            ],
          ),
        ],
        const SizedBox(height: 18),
        for (final row in reading.rows)
          _ValueRow(
            label: row.label,
            value: row.unit == null ? row.value : '${row.value} ${row.unit}',
          ),
        const SizedBox(height: 22),
        Text(
          'Read-only monitor: the app never writes to a drive. '
          '${profile.footnote}',
          style: const TextStyle(
            color: AppColors.textSecondary,
            fontSize: 12.5,
          ),
        ),
      ],
    );
  }
}

/// The fault banner: red for an active fault, neutral for a remembered
/// one (750-series P951 Last Fault Code). Cause and action come from
/// the built-in fault catalog — no manual hunt.
class _FaultCard extends StatelessWidget {
  const _FaultCard({required this.reading, required this.active});

  final DriveReading reading;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final color = active ? AppColors.red : AppColors.textSecondary;
    final title = active
        ? (reading.faultText ?? 'Faulted')
        : 'Last fault: ${reading.faultText ?? reading.faultCode}';
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.zero,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                active ? Icons.warning_amber_rounded : Icons.history,
                color: color,
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
            ],
          ),
          if (reading.faultCause != null) ...[
            const SizedBox(height: 8),
            Text(
              reading.faultCause!,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontSize: 12.5,
              ),
            ),
          ],
          if (reading.faultAction != null) ...[
            const SizedBox(height: 4),
            Text(
              'What to check: ${reading.faultAction}',
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 12.5,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ValueRow extends StatelessWidget {
  const _ValueRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          ),
          Text(
            value,
            style: const TextStyle(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w700,
              fontFamily: AppFonts.mono,
              fontFeatures: tabularFigures,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.on});

  final String label;
  final bool on;

  @override
  Widget build(BuildContext context) {
    final color = on ? AppColors.green : AppColors.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.zero,
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w700,
          fontSize: 12.5,
        ),
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              AdaptiveIcons.of(context).warning,
              color: AppColors.amber,
              size: 34,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 14),
            FilledButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}
