import 'dart:async';

import 'package:flutter/material.dart';

import '../share/gateway_alarms.dart' show deviceErrorText;
import '../share/gateway_history.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/tiles.dart' show Sparkline;
import 'history_screen.dart'
    show HistoryLockedView, dayTime, formatHistoryValue;

/// "History on device": a chart of one tag as the LineKeeper device
/// recorded it (`POST /api/data/batch`), not as this phone saw it. The
/// device needs its recorder for numeric tags; BOOLs and I/O bits come
/// from its event ring. Read only.
///
/// It is a history feature, so it follows the Pro rule of the History tab:
/// without Pro it shows the same locked view and sends no request.
class DeviceHistoryScreen extends StatefulWidget {
  const DeviceHistoryScreen({
    super.key,
    required this.plcId,
    required this.tag,
    this.label,
  });

  /// The LK On source of the open equipment that holds the history.
  final String plcId;
  final String tag;

  /// The tile's name for the tag, when it was opened from a tile.
  final String? label;

  @override
  State<DeviceHistoryScreen> createState() => _DeviceHistoryScreenState();
}

class _DeviceHistoryScreenState extends State<DeviceHistoryScreen> {
  String _range = deviceHistoryDefaultRange;
  bool _started = false;
  bool _loading = true;
  DeviceHistory? _data;
  Object? _error;

  /// Counts requests: an answer for an older range or an older tap of
  /// Retry is dropped.
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Locked: nothing is asked. Unlocking while the screen is open starts
    // the first request then.
    if (!_started && !AppScope.of(context).historyRequiresPro) {
      _started = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_load());
      });
    }
  }

  Future<void> _load() async {
    final state = AppScope.of(context);
    final access = state.lkOnAccessFor(widget.plcId);
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _data = null;
      _error = null;
    });
    DeviceHistory? data;
    Object? error;
    try {
      if (access == null) {
        throw StateError('This equipment has no LK On source.');
      }
      data = await fetchDeviceHistory(
        access.authorizedRequest,
        widget.tag,
        _range,
      );
    } catch (e) {
      error = e;
    }
    if (!mounted || generation != _generation) return;
    setState(() {
      _loading = false;
      _data = data;
      _error = error;
    });
  }

  void _pick(String range) {
    if (range == _range) return;
    _range = range;
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'History on device',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            Text(
              widget.label == null
                  ? widget.tag
                  : '${widget.label} · ${widget.tag}',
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
      body: state.historyRequiresPro
          ? HistoryLockedView(state: state)
          : _body(state),
    );
  }

  Widget _body(AppState state) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final range in deviceHistoryRanges)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(range),
                      selected: range == _range,
                      onSelected: (_) => _pick(range),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Expanded(child: _content(state)),
      ],
    );
  }

  Widget _content(AppState state) {
    final data = _data;
    final error = _error;
    if (_loading) return const Center(child: AdaptiveSpinner(size: 30));
    if (error != null) {
      return _Message(
        icon: Icons.cloud_off_outlined,
        text: error is StateError ? error.message : deviceErrorText(error),
        onRetry: _load,
      );
    }
    if (data == null) return const SizedBox.shrink();
    if (data.error != null) {
      return _Message(icon: Icons.error_outline, text: data.error!);
    }
    if (data.points.isEmpty) {
      return const _Message(
        icon: Icons.show_chart,
        text: 'No history on the device for this tag in this range.',
      );
    }
    return _Chart(
      points: [
        for (final p in data.points) TrendPoint(p.time.toLocal(), p.value),
      ],
      source: state.plcById(widget.plcId)?.name,
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text, this.onRetry});
  final IconData icon;
  final String text;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 40, color: AppColors.textSecondary),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.textSecondary),
          ),
          if (onRetry != null) ...[
            const SizedBox(height: 16),
            FilledButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ],
      ),
    ),
  );
}

class _Chart extends StatelessWidget {
  const _Chart({required this.points, this.source});
  final List<TrendPoint> points;
  final String? source;

  @override
  Widget build(BuildContext context) {
    final values = [for (final p in points) p.value];
    final low = values.reduce((a, b) => a < b ? a : b);
    final high = values.reduce((a, b) => a > b ? a : b);
    const muted = TextStyle(
      color: AppColors.textSecondary,
      fontSize: 12,
      fontFamily: AppFonts.mono,
      fontFeatures: tabularFigures,
    );
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('max ${formatHistoryValue(high)}', style: muted),
                    Text(
                      'last ${formatHistoryValue(points.last.value)}',
                      style: muted.copyWith(color: AppColors.textPrimary),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 220,
                  child: Sparkline(points: points, byTime: true),
                ),
                const SizedBox(height: 8),
                Text('min ${formatHistoryValue(low)}', style: muted),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(dayTime(points.first.time), style: muted),
                    Text(dayTime(points.last.time), style: muted),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            '${points.length} points, recorded by the LineKeeper device'
            '${source == null ? '' : ' ($source)'}.',
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 12.5,
            ),
          ),
        ),
      ],
    );
  }
}
