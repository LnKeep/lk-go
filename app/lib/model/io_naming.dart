import 'package:eip_client/core.dart';

/// Friendly presentation of Logix I/O module tags for people who never
/// opened Studio 5000: "Local:2:I (AB:1734_DI8:I:0)" reads as
/// "Inputs — slot 2" over a "1734-DI8" module. Works for digital and
/// analog modules alike — the members differ (Data bits vs ChxData
/// values), the naming does not.
class IoTagLabel {
  const IoTagLabel({
    required this.title,
    required this.module,
    required this.kind,
    required this.adapter,
    required this.slot,
  });

  /// "Inputs — slot 2", "Outputs — Rack2 slot 1", "Module config — slot 3".
  final String title;

  /// Humanized module type: "1734-DI8", "Embedded Discrete IO"; empty
  /// when the template name is not the usual `AB:module:kind:n` shape.
  final String module;

  /// 'I', 'O' or 'C'.
  final String kind;

  /// "Local" for the controller's own chassis, else the adapter tag.
  final String adapter;

  /// Chassis slot; -1 for adapter-level connections ("Adapter:I").
  final int slot;

  /// `Local:2:I`, `Rack2:1:O`, `Adapter:I` — with an optional connection
  /// suffix digit (`Local:1:I1`).
  static final RegExp _name = RegExp(
    r'^([A-Za-z0-9_]+):(?:(\d+):)?([IOC])\d*$',
  );

  /// Module-defined template names: "AB:1734_DI8:I:0", "AB:5069_IB16:I1:0".
  static final RegExp _type = RegExp(r'^AB:(.+?):[IOC]\d*:\d+$');

  static IoTagLabel? of(TagInfo info) {
    final name = _name.firstMatch(info.name);
    if (name == null) return null;
    final adapter = name.group(1)!;
    final slot = int.tryParse(name.group(2) ?? '') ?? -1;
    final kind = name.group(3)!;
    final type = _type.firstMatch(info.typeName);
    final what = switch (kind) {
      'I' => 'Inputs',
      'O' => 'Outputs',
      _ => 'Module config',
    };
    final where = [
      if (adapter != 'Local') adapter,
      if (slot >= 0) 'slot $slot',
    ].join(' ');
    return IoTagLabel(
      title: where.isEmpty ? what : '$what — $where',
      module: type == null ? '' : _humanizeModule(type.group(1)!),
      kind: kind,
      adapter: adapter,
      slot: slot,
    );
  }

  /// Catalog numbers keep dashes ("1734-DI8"); descriptive names get
  /// spaces ("Embedded Discrete IO").
  static String _humanizeModule(String raw) {
    if (RegExp(r'^\d').hasMatch(raw)) return raw.replaceAll('_', '-');
    return raw
        .replaceAll('_', ' ')
        .replaceAllMapped(RegExp(r'(?<=[a-z])(?=[A-Z])'), (_) => ' ');
  }

  /// Inputs first, then outputs, then config; local chassis before
  /// remote adapters, then by slot.
  int compareTo(IoTagLabel other) {
    int rank(String kind) => switch (kind) {
      'I' => 0,
      'O' => 1,
      _ => 2,
    };
    final byKind = rank(kind) - rank(other.kind);
    if (byKind != 0) return byKind;
    if (adapter != other.adapter) {
      if (adapter == 'Local') return -1;
      if (other.adapter == 'Local') return 1;
      return adapter.compareTo(other.adapter);
    }
    return slot - other.slot;
  }
}
