import 'dart:math' as math;

import 'package:eip_client/core.dart';
import 'package:flutter/material.dart';

import '../model/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import 'format.dart';

/// Shared tile chrome: label on top, content centered, stale-data dimming.
class DashboardTile extends StatelessWidget {
  const DashboardTile({
    super.key,
    required this.config,
    required this.value,
    required this.history,
    required this.stale,
    this.plcName,
    this.held = false,
    this.viewOnly = false,
    this.onViewOnly,
    this.remoteCaption,
    this.remoteNote,
    this.bitValues,
    this.alarmLines,
    this.statusText,
    this.onLongPress,
    this.onToggle,
    this.onEdit,
    this.onPulse,
    this.onLatch,
    this.onHoldStart,
    this.onHoldEnd,
    this.onAlarms,
    this.onStatus,
    this.onHistory,
  });

  final DashboardWidgetConfig config;
  final PlcValue? value;
  final List<TrendPoint> history;

  /// Bit-array tiles: the assembled strip (null cells are unknown).
  final List<bool?>? bitValues;

  /// Alarms tiles: resolved texts of the currently active alarms.
  final List<String>? alarmLines;

  /// Status tiles: dictionary text for the current value, null when the
  /// value has no message yet.
  final String? statusText;

  /// True while this widget's PLC is down — values shown dimmed, not
  /// blank, so the operator still sees the last known state.
  final bool stale;

  /// Shown under the label when the equipment has more than one PLC.
  final String? plcName;

  /// True while a momentary button is pressed (visual feedback).
  final bool held;

  /// The tile cannot send now (an LK On device that is view only, or whose
  /// key, holder or function list do not allow it): write controls are
  /// inert, a tap on one calls [onViewOnly] to say why.
  final bool viewOnly;
  final VoidCallback? onViewOnly;

  /// Why the control is inert (contract §11.2), shown under it; null shows
  /// "VIEW ONLY".
  final String? remoteCaption;

  /// What a hold-to-run control of an LK On source says while it works:
  /// "Keep holding — warning the people at the machine", "Link lost —
  /// released".
  final String? remoteNote;

  final VoidCallback? onLongPress;

  /// Toggle tiles request this bool write; confirmation and the actual
  /// write live in the screen.
  final ValueChanged<bool>? onToggle;

  /// Input tiles open their write dialog through this.
  final VoidCallback? onEdit;

  /// Pulse buttons fire this on tap.
  final VoidCallback? onPulse;

  /// Latch (maintained) buttons fire this on tap — the screen writes
  /// the opposite of the shown value.
  final VoidCallback? onLatch;

  /// Momentary buttons: press and release.
  final VoidCallback? onHoldStart;
  final VoidCallback? onHoldEnd;

  /// Alarms tiles open the Alarms screen through this.
  final VoidCallback? onAlarms;

  /// Status tiles open naming / the message dictionary through this.
  final VoidCallback? onStatus;

  /// Read-only tiles (number, gauge, led, trend, bits) open the tag's
  /// saved history through this — works on stale tiles too, since
  /// history is exactly what a dead link leaves behind.
  final VoidCallback? onHistory;

  @override
  Widget build(BuildContext context) {
    if (config.kind.isAction) return _buildActionTile(context);
    return Semantics(
      label: '${config.label}: ${_valueText()}',
      child: GestureDetector(
        onTap: switch (config.kind) {
          WidgetKind.input || WidgetKind.toggle when viewOnly => onViewOnly,
          WidgetKind.input when !stale => onEdit,
          WidgetKind.alarms => onAlarms,
          WidgetKind.status when !stale => onStatus,
          WidgetKind.number ||
          WidgetKind.gauge ||
          WidgetKind.led ||
          WidgetKind.trend ||
          WidgetKind.bits => onHistory,
          _ => null,
        },
        onLongPress: onLongPress,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: stale ? 0.45 : 1.0,
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _labelRow(),
                  const SizedBox(height: 4),
                  Expanded(child: Center(child: _body())),
                  if (viewOnly && remoteCaption != null)
                    Text(
                      remoteCaption!,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 10,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _labelRow() => Row(
    children: [
      Expanded(
        child: Text(
          config.label.toUpperCase(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppText.labelSmall.copyWith(letterSpacing: 0.9),
        ),
      ),
      if (plcName != null)
        Text(
          plcName!,
          maxLines: 1,
          style: TextStyle(
            color: AppColors.textSecondary.withValues(alpha: 0.7),
            fontSize: 10,
            fontWeight: FontWeight.w600,
          ),
        ),
    ],
  );

  /// Momentary and pulse buttons: the whole tile is the button.
  Widget _buildActionTile(BuildContext context) {
    final color = switch (config.accent) {
      WidgetAccent.green => AppColors.green,
      WidgetAccent.red => AppColors.red,
      WidgetAccent.blue => AppColors.neutral,
    };
    final momentary = config.kind == WidgetKind.button;
    final latch = config.kind == WidgetKind.latch;
    // Latch buttons light up while their tag is ON — the button IS the
    // state indicator, like an illuminated maintained pushbutton.
    final active = momentary ? held : latch && value?.value == true;

    final inert = stale || viewOnly;
    final tile = AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      decoration: BoxDecoration(
        color: active ? color : color.withValues(alpha: inert ? 0.06 : 0.12),
        borderRadius: BorderRadius.circular(2),
        border: Border.all(
          color: active ? color : color.withValues(alpha: inert ? 0.25 : 0.45),
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              momentary
                  ? Icons.pan_tool_alt_outlined
                  : latch
                  ? Icons.power_settings_new
                  : Icons.bolt_outlined,
              size: 26,
              color: active ? AppColors.onLamp : color,
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Text(
                config.label.toUpperCase(),
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AppFonts.wide,
                  color: active ? AppColors.onLamp : AppColors.textPrimary,
                  fontWeight: FontWeight.w800,
                  fontSize: 14,
                  letterSpacing: 1.1,
                ),
              ),
            ),
            const SizedBox(height: 3),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                viewOnly
                    ? (remoteCaption ?? 'VIEW ONLY')
                    : (remoteNote ??
                          (momentary
                              ? 'HOLD'
                              : latch
                              ? (active ? 'ON' : 'OFF')
                              : 'PUSH')),
                textAlign: TextAlign.center,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: AppText.labelSmall.copyWith(
                  color: !viewOnly && remoteNote != null
                      ? AppColors.amber
                      : active
                      ? AppColors.onLamp.withValues(alpha: 0.8)
                      : AppColors.textSecondary,
                  fontSize: 9.5,
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return Semantics(
      button: true,
      label:
          '${config.label} '
          '(${momentary
              ? 'hold-to-run'
              : latch
              ? 'latch'
              : 'pulse'} button)',
      child: Opacity(
        opacity: stale || viewOnly ? 0.45 : 1.0,
        child: viewOnly
            ? GestureDetector(
                onTap: onViewOnly,
                // Claims long-press so holding STOP never exits kiosk.
                onLongPress: onLongPress ?? () {},
                child: tile,
              )
            : momentary
            ? _MomentaryGesture(
                enabled: !stale,
                onHoldStart: onHoldStart,
                onHoldEnd: onHoldEnd,
                child: tile,
              )
            : GestureDetector(
                onTap: stale ? null : (latch ? onLatch : onPulse),
                // Claims long-press so holding STOP never exits kiosk.
                onLongPress: onLongPress ?? () {},
                child: tile,
              ),
      ),
    );
  }

  String _valueText() => formatPlcValue(value, scale: config.scale);

  Widget _body() => switch (config.kind) {
    WidgetKind.number => _NumberBody(config: config, text: _valueText()),
    WidgetKind.gauge => _GaugeBody(config: config, value: _numeric()),
    WidgetKind.led => _LedBody(value: value?.value),
    WidgetKind.trend => _TrendBody(
      config: config,
      points: history,
      text: _valueText(),
    ),
    WidgetKind.toggle => _ToggleBody(
      value: value?.value,
      onToggle: stale || viewOnly ? null : onToggle,
    ),
    WidgetKind.input => _InputBody(
      config: config,
      text: _valueText(),
      viewOnly: viewOnly,
    ),
    WidgetKind.bits => _BitsBody(config: config, bits: bitValues ?? const []),
    WidgetKind.alarms => _AlarmsBody(lines: alarmLines ?? const []),
    WidgetKind.status => _StatusBody(text: statusText, fallback: _valueText()),
    // Handled by _buildActionTile before _body is reached.
    WidgetKind.button ||
    WidgetKind.pulse ||
    WidgetKind.latch => const SizedBox.shrink(),
  };

  /// Gauge needle and limits work in on-screen units, like the label.
  double? _numeric() => switch (value?.value) {
    final double v => v * config.scale,
    final int v => v * config.scale,
    _ => null,
  };
}

/// Press/release tracking for hold-to-run buttons. A plain [Listener]
/// would also let the surrounding kiosk long-press fire mid-hold, so an
/// (optionally no-op) long-press recognizer claims the gesture arena.
class _MomentaryGesture extends StatelessWidget {
  const _MomentaryGesture({
    required this.enabled,
    required this.onHoldStart,
    required this.onHoldEnd,
    required this.child,
  });

  final bool enabled;
  final VoidCallback? onHoldStart;
  final VoidCallback? onHoldEnd;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return Listener(
      onPointerDown: (_) => onHoldStart?.call(),
      onPointerUp: (_) => onHoldEnd?.call(),
      onPointerCancel: (_) => onHoldEnd?.call(),
      // Claims long-press so panel-mode's exit gesture (long-press
      // anywhere) never triggers while the operator is jogging.
      child: GestureDetector(onLongPress: () {}, child: child),
    );
  }
}

/// Active alarm lines, HMI-style: count on top, texts below. Quiet
/// machine shows a calm check mark instead of an empty red list.
class _AlarmsBody extends StatelessWidget {
  const _AlarmsBody({required this.lines});
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    if (lines.isEmpty) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.check_circle_outline,
            size: 26,
            color: AppColors.green.withValues(alpha: 0.7),
          ),
          const SizedBox(height: 4),
          const Text(
            'No alarms',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
          ),
        ],
      );
    }
    final shown = lines.take(3).toList();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              size: 18,
              color: AppColors.red,
            ),
            const SizedBox(width: 6),
            Text(
              '${lines.length}',
              style: AppText.value.copyWith(color: AppColors.red, fontSize: 16),
            ),
          ],
        ),
        const SizedBox(height: 4),
        for (final line in shown)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              line,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        if (lines.length > shown.length)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '+${lines.length - shown.length} more',
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 12,
              ),
            ),
          ),
      ],
    );
  }
}

/// Status code as text ("CHANGEOVER"); unknown values fall back to the
/// number with a hint to name them.
class _StatusBody extends StatelessWidget {
  const _StatusBody({required this.text, required this.fallback});
  final String? text;
  final String fallback;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            text ?? fallback,
            style: AppText.status.copyWith(
              fontSize: 28,
              color: AppColors.textPrimary,
            ),
          ),
        ),
        if (text == null)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              'tap to name',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
            ),
          ),
      ],
    );
  }
}

class _NumberBody extends StatelessWidget {
  const _NumberBody({required this.config, required this.text});
  final DashboardWidgetConfig config;
  final String text;

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(text, style: AppText.value.copyWith(fontSize: 42)),
          if (config.unit.isNotEmpty)
            Text(
              config.unit,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 14,
              ),
            ),
        ],
      ),
    );
  }
}

class _GaugeBody extends StatelessWidget {
  const _GaugeBody({required this.config, required this.value});
  final DashboardWidgetConfig config;
  final double? value;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final side = math.min(
          constraints.maxWidth,
          constraints.maxHeight * 1.6,
        );
        return CustomPaint(
          size: Size(side, side / 1.6),
          painter: _GaugePainter(
            value: value,
            min: config.min,
            max: config.max,
          ),
          child: SizedBox(
            width: side,
            height: side / 1.6,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    value == null ? '—' : value!.toStringAsFixed(1),
                    style: AppText.value.copyWith(fontSize: 26),
                  ),
                  if (config.unit.isNotEmpty)
                    Text(
                      config.unit,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _GaugePainter extends CustomPainter {
  _GaugePainter({required this.value, required this.min, required this.max});
  final double? value;
  final double min;
  final double max;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height * 0.95);
    final radius = math.min(size.width / 2, size.height * 0.9) - 6;
    const start = math.pi; // 180°
    const sweep = math.pi; // half circle

    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10
      ..strokeCap = StrokeCap.butt
      ..color = AppColors.relief;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      start,
      sweep,
      false,
      track,
    );

    final v = value;
    if (v == null || max <= min) return;
    final fraction = ((v - min) / (max - min)).clamp(0.0, 1.0);
    final fill = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10
      ..strokeCap = StrokeCap.butt
      ..color = fraction > 0.9 ? AppColors.amber : AppColors.accent;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      start,
      sweep * fraction,
      false,
      fill,
    );
  }

  @override
  bool shouldRepaint(_GaugePainter old) =>
      old.value != value || old.min != min || old.max != max;
}

class _LedBody extends StatelessWidget {
  const _LedBody({required this.value});
  final Object? value;

  @override
  Widget build(BuildContext context) {
    final bool? on = switch (value) {
      final bool b => b,
      final int i => i != 0,
      _ => null,
    };
    final color = on == null
        ? AppColors.surfaceRaised
        : on
        ? AppColors.green
        : AppColors.relief;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color,
            border: on == null ? Border.all(color: AppColors.border) : null,
            // Lamp glow: the halo of a lit lamp is the one light on the
            // board.
            boxShadow: on == true
                ? [
                    BoxShadow(
                      color: AppColors.green.withValues(alpha: 0.14),
                      spreadRadius: 3,
                    ),
                    BoxShadow(
                      color: AppColors.green.withValues(alpha: 0.7),
                      blurRadius: 14,
                    ),
                  ]
                : null,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          on == null
              ? '—'
              : on
              ? 'ON'
              : 'OFF',
          style: AppText.status.copyWith(
            color: AppColors.textPrimary,
            fontSize: 15,
          ),
        ),
      ],
    );
  }
}

class _ToggleBody extends StatelessWidget {
  const _ToggleBody({required this.value, required this.onToggle});
  final Object? value;
  final ValueChanged<bool>? onToggle;

  @override
  Widget build(BuildContext context) {
    final bool? on = switch (value) {
      final bool b => b,
      final int i => i != 0,
      _ => null,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Transform.scale(
          scale: 1.25,
          child: Switch.adaptive(
            value: on ?? false,
            activeTrackColor: AppColors.green,
            onChanged: on == null || onToggle == null
                ? null
                : (requested) => onToggle!(requested),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          on == null
              ? '—'
              : on
              ? 'ON'
              : 'OFF',
          style: AppText.status.copyWith(
            color: AppColors.textPrimary,
            fontSize: 15,
          ),
        ),
      ],
    );
  }
}

/// A shift register as the operator thinks of it: one numbered cell per
/// bit (station), lit while the product sits there.
class _BitsBody extends StatelessWidget {
  const _BitsBody({required this.config, required this.bits});
  final DashboardWidgetConfig config;
  final List<bool?> bits;

  static const double _cell = 24;

  @override
  Widget build(BuildContext context) {
    if (bits.isEmpty) {
      return const Text('—', style: TextStyle(color: AppColors.textSecondary));
    }
    final accent = switch (config.accent) {
      WidgetAccent.green => AppColors.green,
      WidgetAccent.red => AppColors.red,
      WidgetAccent.blue => AppColors.neutral,
    };
    // Near-square block: FittedBox scales it to whatever the tile gives.
    final perRow = math.max(4, math.sqrt(bits.length * 1.6).ceil());
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: SizedBox(
        width: perRow * (_cell + 4),
        child: Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (var i = 0; i < bits.length; i++) _bitCell(i, bits[i], accent),
          ],
        ),
      ),
    );
  }

  Widget _bitCell(int index, bool? on, Color accent) => AnimatedContainer(
    duration: const Duration(milliseconds: 150),
    width: _cell,
    height: _cell,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: on == true ? accent : Colors.transparent,
      borderRadius: BorderRadius.zero,
      border: Border.all(
        color: on == null
            ? AppColors.border.withValues(alpha: 0.5)
            : on
            ? accent
            : AppColors.border,
      ),
    ),
    child: Text(
      '$index',
      style: TextStyle(
        fontFamily: AppFonts.mono,
        fontSize: 9,
        fontWeight: FontWeight.w700,
        fontFeatures: tabularFigures,
        color: on == true
            ? AppColors.onLamp
            : AppColors.textSecondary.withValues(alpha: on == null ? 0.4 : 1),
      ),
    ),
  );
}

class _InputBody extends StatelessWidget {
  const _InputBody({
    required this.config,
    required this.text,
    this.viewOnly = false,
  });
  final DashboardWidgetConfig config;
  final String text;
  final bool viewOnly;

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(text, style: AppText.value.copyWith(fontSize: 36)),
              const SizedBox(width: 8),
              Icon(
                viewOnly ? Icons.lock_outline : Icons.edit_outlined,
                size: 20,
                color: viewOnly ? AppColors.textSecondary : AppColors.accent,
              ),
            ],
          ),
          if (config.unit.isNotEmpty)
            Text(
              config.unit,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 14,
              ),
            ),
        ],
      ),
    );
  }
}

class _TrendBody extends StatelessWidget {
  const _TrendBody({
    required this.config,
    required this.points,
    required this.text,
  });
  final DashboardWidgetConfig config;
  final List<TrendPoint> points;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(text, style: AppText.value.copyWith(fontSize: 24)),
            if (config.unit.isNotEmpty) ...[
              const SizedBox(width: 4),
              Text(
                config.unit,
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 12,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        Expanded(
          child: CustomPaint(
            size: Size.infinite,
            painter: _SparklinePainter(points),
          ),
        ),
      ],
    );
  }
}

/// The tile trend line as a widget of its own, for screens that chart one
/// tag (the device history). [byTime] spaces the points by their time
/// instead of evenly — right for samples that are not evenly spaced.
class Sparkline extends StatelessWidget {
  const Sparkline({super.key, required this.points, this.byTime = false});

  final List<TrendPoint> points;
  final bool byTime;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.infinite,
    painter: _SparklinePainter(points, byTime: byTime),
  );
}

class _SparklinePainter extends CustomPainter {
  _SparklinePainter(this.points, {this.byTime = false});
  final List<TrendPoint> points;
  final bool byTime;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    var minV = points.first.value, maxV = points.first.value;
    for (final p in points) {
      minV = math.min(minV, p.value);
      maxV = math.max(maxV, p.value);
    }
    final span = (maxV - minV).abs() < 1e-9 ? 1.0 : maxV - minV;

    final t0 = points.first.time.microsecondsSinceEpoch;
    final timeSpan = points.last.time.microsecondsSinceEpoch - t0;
    final spaced = byTime && timeSpan > 0;

    final path = Path();
    for (var i = 0; i < points.length; i++) {
      final x = spaced
          ? (points[i].time.microsecondsSinceEpoch - t0) / timeSpan * size.width
          : i / (points.length - 1) * size.width;
      final y =
          size.height -
          ((points[i].value - minV) / span) * (size.height - 4) -
          2;
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeJoin = StrokeJoin.round
        ..color = AppColors.accent,
    );

    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..style = PaintingStyle.fill
        ..color = AppColors.accent.withValues(alpha: 0.06),
    );
  }

  @override
  bool shouldRepaint(_SparklinePainter old) => true;
}
