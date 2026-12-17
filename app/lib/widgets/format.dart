import 'package:eip_client/core.dart';

/// Type-aware display formatting. REAL keeps one decimal; integer types
/// show no decimals (on the web every Dart int is also a double, so
/// checking the runtime type alone would print "250.0" for a DINT).
///
/// [scale] shows the value the way the machine's own screen does
/// (shown = raw × scale): a ÷10 register keeps one decimal, ÷100 two —
/// otherwise the scaled value would lie by up to a whole unit.
String formatPlcValue(PlcValue? value, {double scale = 1}) {
  final raw = value?.value;
  if (raw == null) return '—';
  if (raw is bool) return raw ? 'ON' : 'OFF';
  if (raw is num) {
    final isReal = value!.typeName == 'REAL' || value.typeName == 'LREAL';
    final shown = raw.toDouble() * scale;
    final decimals = scale >= 1 ? (isReal ? 1 : 0) : (scale >= 0.1 ? 1 : 2);
    return shown.toStringAsFixed(decimals);
  }
  if (raw is List) return '[${raw.length}]';
  if (raw is Map) {
    // TIMER/COUNTER-style structures get their headline numbers.
    final acc = raw['ACC'];
    final pre = raw['PRE'];
    if (acc is num && pre is num) {
      return '${acc.toStringAsFixed(0)}/${pre.toStringAsFixed(0)}';
    }
    return '{${raw.length}}';
  }
  final text = raw.toString();
  return text.length > 14 ? '${text.substring(0, 14)}…' : text;
}
