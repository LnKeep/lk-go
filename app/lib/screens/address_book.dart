import 'dart:async';

import 'package:eip_client/core.dart' show SlcAddress, TagInfo;
import 'package:flutter/material.dart';
import 'package:modbus_client/core.dart';
import 'package:s7_client/core.dart';

import '../model/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/format.dart';
import 'tag_browser_screen.dart' show AddWidgetSheet;

/// Type name of an address string under the connection's protocol, or
/// null when it does not parse — the one place the app dispatches on
/// protocol grammar (the grammars themselves live in the packages).
TagInfo? resolveAddressInfo(PlcConnection plc, String address) {
  if (plc.isS7) return S7Address.tryParse(address)?.tagInfo;
  if (plc.isAbLegacy) {
    final parsed = SlcAddress.tryParse(address);
    if (parsed == null) return null;
    return TagInfo(name: parsed.canonical, typeName: parsed.defaultType);
  }
  return ModbusAddress.tryParse(address)?.tagInfo;
}

/// The Tags screen body for an address-based PLC (Modbus or S7). These
/// protocols have no tag names to browse — points are registers/areas,
/// entered once and named here. The named map lives in the equipment
/// profile: export it and the next shift sees names, not numbers.
class AddressBookList extends StatelessWidget {
  const AddressBookList({super.key, required this.plcId});

  final String plcId;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final plc = state.plcById(plcId);
    final s7 = plc?.isS7 ?? false;
    final plc5 = plc?.isAbPlc5 ?? false;
    final entries = List<NamedAddress>.of(plc?.addressBook ?? const [])
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  plc5
                      ? 'A PLC-5 does not publish its file table — add the '
                            'addresses you care about (N7:0, B3:0/5, '
                            'T4:0.ACC) and name them.'
                      : s7
                      ? 'This PLC speaks S7 — no tag names on the wire. '
                            'Add the DB/M/I/Q addresses you care about and '
                            'name them.'
                      : 'This PLC speaks Modbus — no tag names on the wire. '
                            'Add the registers you care about and name them.',
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12.5,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                onPressed: () => showAddressSheet(context, state, plcId),
                icon: Icon(AdaptiveIcons.of(context).add, size: 18),
                label: const Text('Add address'),
              ),
            ],
          ),
        ),
        Expanded(
          child: entries.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      plc5
                          ? 'No addresses yet.\nAdd a data-table address '
                                'like N7:0, F8:2 or B3:0/5 — the same '
                                'addressing the ladder logic uses.'
                          : s7
                          ? 'No addresses yet.\nAdd an address (e.g. '
                                'DB1.DBD4 or M0.0).'
                          : 'No addresses yet.\nAdd a register (e.g. holding '
                                'register 100).',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AppColors.textSecondary),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => const Divider(),
                  itemBuilder: (context, index) =>
                      _AddressRow(plcId: plcId, entry: entries[index]),
                ),
        ),
      ],
    );
  }
}

class _AddressRow extends StatelessWidget {
  const _AddressRow({required this.plcId, required this.entry});

  final String plcId;
  final NamedAddress entry;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final plc = state.plcById(plcId);
    final info = plc == null ? null : resolveAddressInfo(plc, entry.address);
    final value = state.latest[AppState.valueKey(plcId, entry.address)];
    return ListTile(
      onTap: info == null ? null : () => _showAddWidget(context, state, info),
      onLongPress: () => _showActions(context, state),
      title: Text(
        entry.name.isEmpty ? entry.address : entry.name,
        style: const TextStyle(
          color: AppColors.textPrimary,
          fontWeight: FontWeight.w600,
          fontSize: 15,
        ),
      ),
      subtitle: Text(
        '${entry.address} · ${info?.typeName ?? 'invalid'}'
        '${entry.scale != 1 ? ' · ×${entry.scale}' : ''}',
        style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
      ),
      trailing: Text(
        formatPlcValue(value, scale: entry.scale),
        style: const TextStyle(
          color: AppColors.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w700,
          fontFamily: AppFonts.mono,
          fontFeatures: tabularFigures,
        ),
      ),
    );
  }

  Future<void> _showAddWidget(
    BuildContext context,
    AppState state,
    TagInfo info,
  ) {
    return showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      isScrollControlled: true,
      builder: (_) => AddWidgetSheet(
        info: info,
        state: state,
        plcId: plcId,
        initialScale: entry.scale,
        initialLabel: entry.name,
      ),
    );
  }

  Future<void> _showActions(BuildContext context, AppState state) {
    final icons = AdaptiveIcons.of(context);
    return showAdaptiveActions(
      context,
      title: entry.name.isEmpty ? entry.address : entry.name,
      actions: [
        AdaptiveAction(
          label: 'Edit',
          icon: Icons.edit_outlined,
          onSelected: () =>
              showAddressSheet(context, state, plcId, existing: entry),
        ),
        AdaptiveAction(
          label: 'Remove from the list',
          icon: icons.delete,
          destructive: true,
          onSelected: () => state.removeNamedAddress(plcId, entry),
        ),
      ],
    );
  }
}

/// Opens the add/edit form for one named address — the Modbus register
/// form or the S7 area form, by the connection's protocol.
Future<void> showAddressSheet(
  BuildContext context,
  AppState state,
  String plcId, {
  NamedAddress? existing,
}) {
  final plc = state.plcById(plcId);
  final s7 = plc?.isS7 ?? false;
  final abLegacy = plc?.isAbLegacy ?? false;
  return showModalBottomSheet(
    context: context,
    backgroundColor: AppColors.surface,
    isScrollControlled: true,
    builder: (_) => abLegacy
        ? _SlcAddressSheet(state: state, plcId: plcId, existing: existing)
        : s7
        ? _S7AddressSheet(state: state, plcId: plcId, existing: existing)
        : _ModbusAddressSheet(state: state, plcId: plcId, existing: existing),
  );
}

/// Add/edit one named SLC/PLC-5 data-table address: free-text address
/// with the parser's own error messages, plus a display scale.
class _SlcAddressSheet extends StatefulWidget {
  const _SlcAddressSheet({
    required this.state,
    required this.plcId,
    this.existing,
  });

  final AppState state;
  final String plcId;
  final NamedAddress? existing;

  @override
  State<_SlcAddressSheet> createState() => _SlcAddressSheetState();
}

class _SlcAddressSheetState extends State<_SlcAddressSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late final TextEditingController _address = TextEditingController(
    text: widget.existing?.address ?? '',
  );
  late final TextEditingController _scale = TextEditingController(
    text: widget.existing == null || widget.existing!.scale == 1
        ? ''
        : '${widget.existing!.scale}',
  );

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    _scale.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final navigator = Navigator.of(context);
    final parsed = SlcAddress.parse(_address.text.trim());
    final scaleText = _scale.text.trim().replaceAll(',', '.');
    final entry = NamedAddress(
      name: _name.text.trim(),
      address: parsed.canonical,
      scale: scaleText.isEmpty ? 1 : (double.tryParse(scaleText) ?? 1),
    );
    final existing = widget.existing;
    if (existing != null && existing.address != entry.address) {
      await widget.state.removeNamedAddress(widget.plcId, existing);
    }
    await widget.state.saveNamedAddress(widget.plcId, entry);
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        20,
        20,
        20 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.existing == null ? 'Add address' : 'Edit address',
              style: AppText.heading,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _name,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Name',
                helperText: 'e.g. Batch_Count',
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _address,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Address',
                helperText: 'N7:0 · B3:0/5 · T4:0.ACC · F8:2 · I:1.0/4',
              ),
              validator: (v) {
                try {
                  SlcAddress.parse((v ?? '').trim());
                  return null;
                } on FormatException catch (error) {
                  return error.message;
                }
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _scale,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Display scale (optional)',
                helperText: 'shown = raw × scale, e.g. 0.1',
              ),
              validator: (v) {
                final text = (v ?? '').trim().replaceAll(',', '.');
                if (text.isEmpty) return null;
                final parsed = double.tryParse(text);
                if (parsed == null || parsed <= 0) return 'A number above 0';
                return null;
              },
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _submit,
              child: Text(widget.existing == null ? 'Add' : 'Save'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModbusAddressSheet extends StatefulWidget {
  const _ModbusAddressSheet({
    required this.state,
    required this.plcId,
    this.existing,
  });

  final AppState state;
  final String plcId;
  final NamedAddress? existing;

  @override
  State<_ModbusAddressSheet> createState() => _ModbusAddressSheetState();
}

class _ModbusAddressSheetState extends State<_ModbusAddressSheet> {
  ModbusArea _area = ModbusArea.holdingRegister;
  ModbusType _type = ModbusType.uint16;
  final _number = TextEditingController();
  final _name = TextEditingController();
  final _scale = TextEditingController(text: '1');

  Timer? _previewTimer;
  Object? _previewValue;
  String? _previewError;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    if (existing != null) {
      _name.text = existing.name;
      _scale.text = _fmtScale(existing.scale);
      final parsed = ModbusAddress.tryParse(existing.address);
      if (parsed != null) {
        _area = parsed.area;
        _type = parsed.type;
        _number.text = '${parsed.offset}';
      }
    }
    // Live preview: reads the entered address every second, so the
    // operator can flip the word order until the number looks sane.
    _previewTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _refreshPreview(),
    );
  }

  @override
  void dispose() {
    _previewTimer?.cancel();
    _number.dispose();
    _name.dispose();
    _scale.dispose();
    super.dispose();
  }

  ModbusAddress? get _address {
    final offset = int.tryParse(_number.text.trim());
    if (offset == null || offset < 0 || offset > 0xFFFF) return null;
    return ModbusAddress(
      area: _area,
      offset: offset,
      type: _area.isRegister ? _type : ModbusType.uint16,
    );
  }

  double get _scaleValue {
    final parsed = double.tryParse(_scale.text.trim().replaceAll(',', '.'));
    return (parsed != null && parsed > 0 && parsed.isFinite) ? parsed : 1;
  }

  Future<void> _refreshPreview() async {
    final address = _address;
    if (address == null || !mounted) return;
    try {
      final value = await widget.state.readTag(widget.plcId, address.canonical);
      if (!mounted) return;
      setState(() {
        _previewValue = value;
        _previewError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _previewValue = null;
        _previewError = AppState.friendlyError(error);
      });
    }
  }

  static String _fmtScale(double scale) => scale == scale.roundToDouble()
      ? scale.toInt().toString()
      : scale.toString();

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.of(context).viewInsets.bottom;
    final plc = widget.state.plcById(widget.plcId);
    final address = _address;
    final wide = _area.isRegister && _type.registerCount == 2;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + insets),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.existing == null ? 'Add address' : 'Edit address',
              style: AppText.heading,
            ),
            const SizedBox(height: 12),
            SegmentedButton<ModbusArea>(
              segments: const [
                ButtonSegment(
                  value: ModbusArea.holdingRegister,
                  label: Text('Holding'),
                ),
                ButtonSegment(
                  value: ModbusArea.inputRegister,
                  label: Text('Input'),
                ),
                ButtonSegment(value: ModbusArea.coil, label: Text('Coil')),
                ButtonSegment(
                  value: ModbusArea.discreteInput,
                  label: Text('Discrete'),
                ),
              ],
              selected: {_area},
              onSelectionChanged: (s) => setState(() => _area = s.first),
            ),
            if (!_area.writable)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'This area is read-only in the device.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
            const SizedBox(height: 12),
            TextField(
              controller: _number,
              keyboardType: TextInputType.number,
              autofocus: widget.existing == null,
              style: const TextStyle(
                fontFamily: AppFonts.mono,
                fontFeatures: tabularFigures,
              ),
              decoration: InputDecoration(
                labelText: _area.isRegister ? 'Register number' : 'Bit number',
                helperText:
                    'Zero-based — hr0 is what some docs call 40001. '
                    'Also accepts %MW numbering.',
              ),
              onChanged: (_) => setState(() => _previewValue = null),
            ),
            if (_area.isRegister) ...[
              const SizedBox(height: 12),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SegmentedButton<ModbusType>(
                  segments: const [
                    ButtonSegment(
                      value: ModbusType.uint16,
                      label: Text('UInt'),
                    ),
                    ButtonSegment(value: ModbusType.int16, label: Text('Int')),
                    ButtonSegment(
                      value: ModbusType.int32,
                      label: Text('Int32'),
                    ),
                    ButtonSegment(
                      value: ModbusType.uint32,
                      label: Text('UInt32'),
                    ),
                    ButtonSegment(
                      value: ModbusType.float32,
                      label: Text('Float'),
                    ),
                  ],
                  selected: {_type},
                  onSelectionChanged: (s) => setState(() {
                    _type = s.first;
                    _previewValue = null;
                  }),
                ),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Name',
                helperText: 'What the operator should see, e.g. "Line speed"',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _scale,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              style: const TextStyle(
                fontFamily: AppFonts.mono,
                fontFeatures: tabularFigures,
              ),
              decoration: const InputDecoration(
                labelText: 'Display scale',
                helperText:
                    'Shown = register × scale. A ÷10 register (620 shown '
                    'as 62.0) takes 0.1. Leave 1 for none.',
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 14),
            _previewRow(address),
            if (wide && plc != null) ...[
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text(
                  'Swap word order',
                  style: TextStyle(color: AppColors.textPrimary, fontSize: 14),
                ),
                subtitle: const Text(
                  'Whole-connection setting: flip it until the live value '
                  'looks sane.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
                value: plc.swapWords,
                onChanged: (v) async {
                  await widget.state.setWordSwap(widget.plcId, v);
                  unawaited(_refreshPreview());
                  setState(() {});
                },
              ),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: address == null
                  ? null
                  : () async {
                      final navigator = Navigator.of(context);
                      final existing = widget.existing;
                      if (existing != null &&
                          existing.address != address.canonical) {
                        await widget.state.removeNamedAddress(
                          widget.plcId,
                          existing,
                        );
                      }
                      await widget.state.saveNamedAddress(
                        widget.plcId,
                        NamedAddress(
                          name: _name.text.trim(),
                          address: address.canonical,
                          scale: _scaleValue,
                        ),
                      );
                      navigator.pop();
                    },
              child: Text(widget.existing == null ? 'Add' : 'Save'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _previewRow(ModbusAddress? address) {
    final String text;
    if (address == null) {
      text = 'Enter a number to preview the live value.';
    } else if (_previewError != null) {
      text = _previewError!;
    } else if (_previewValue == null) {
      text = '${address.canonical} — reading…';
    } else {
      final raw = _previewValue!;
      final scaled = raw is num
          ? (raw * _scaleValue)
          : raw is bool
          ? (raw ? 'ON' : 'OFF')
          : raw;
      text = '${address.canonical} = $scaled';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        children: [
          Icon(
            _previewError == null
                ? Icons.visibility_outlined
                : Icons.error_outline,
            size: 16,
            color: _previewError == null
                ? AppColors.textSecondary
                : AppColors.amber,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: _previewError == null
                    ? AppColors.textPrimary
                    : AppColors.amber,
                fontSize: 13,
                fontFamily: AppFonts.mono,
                fontFeatures: tabularFigures,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The add/edit form for one S7 address: area (DB / M / I / Q), DB
/// number, byte offset, optional bit, width, name and scale — with a
/// 1-second live preview and the PUT/GET or optimized-DB guide when a
/// read is refused.
class _S7AddressSheet extends StatefulWidget {
  const _S7AddressSheet({
    required this.state,
    required this.plcId,
    this.existing,
  });

  final AppState state;
  final String plcId;
  final NamedAddress? existing;

  @override
  State<_S7AddressSheet> createState() => _S7AddressSheetState();
}

/// The width choices offered in the UI (bit is implied by a bit number).
enum _S7Kind { byte, word, dword }

class _S7AddressSheetState extends State<_S7AddressSheet> {
  S7Area _area = S7Area.flags;
  _S7Kind _kind = _S7Kind.word;
  bool _isBit = false;
  bool _float = false;
  bool _unsigned = false;

  final _db = TextEditingController(text: '1');
  final _byte = TextEditingController();
  final _bit = TextEditingController(text: '0');
  final _name = TextEditingController();
  final _scale = TextEditingController(text: '1');

  Timer? _previewTimer;
  Object? _previewValue;
  String? _previewError;
  String? _previewHint;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    if (existing != null) {
      _name.text = existing.name;
      _scale.text = _fmtScale(existing.scale);
      final parsed = S7Address.tryParse(existing.address);
      if (parsed != null) {
        _area = parsed.area;
        _db.text = '${parsed.dbNumber == 0 ? 1 : parsed.dbNumber}';
        _byte.text = '${parsed.byteOffset}';
        _isBit = parsed.isBit;
        if (parsed.bit != null) _bit.text = '${parsed.bit}';
        _kind = switch (parsed.width) {
          S7Width.dword => _S7Kind.dword,
          S7Width.byte => _S7Kind.byte,
          _ => _S7Kind.word,
        };
        _float = parsed.typeName == 'REAL';
        _unsigned = parsed.typeName == 'UINT' || parsed.typeName == 'UDINT';
      }
    }
    _previewTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _refreshPreview(),
    );
  }

  @override
  void dispose() {
    _previewTimer?.cancel();
    _db.dispose();
    _byte.dispose();
    _bit.dispose();
    _name.dispose();
    _scale.dispose();
    super.dispose();
  }

  static String _fmtScale(double scale) => scale == scale.roundToDouble()
      ? scale.toInt().toString()
      : scale.toString();

  double get _scaleValue {
    final parsed = double.tryParse(_scale.text.trim().replaceAll(',', '.'));
    return (parsed != null && parsed > 0 && parsed.isFinite) ? parsed : 1;
  }

  /// Builds the canonical address string from the form, or null when it
  /// is incomplete/invalid.
  String? get _address {
    final byte = int.tryParse(_byte.text.trim());
    if (byte == null || byte < 0 || byte > 0xFFFF) return null;
    final db = _area == S7Area.dataBlock ? int.tryParse(_db.text.trim()) : 0;
    if (_area == S7Area.dataBlock && (db == null || db < 1)) return null;

    final String spec;
    if (_isBit) {
      final bit = int.tryParse(_bit.text.trim());
      if (bit == null || bit < 0 || bit > 7) return null;
      spec = _area == S7Area.dataBlock
          ? 'DB$db.DBX$byte.$bit'
          : '${_area.prefix}$byte.$bit';
    } else {
      final letter = switch (_kind) {
        _S7Kind.byte => 'B',
        _S7Kind.word => 'W',
        _S7Kind.dword => 'D',
      };
      final suffix = _float
          ? ':f32'
          : _unsigned
          ? (_kind == _S7Kind.dword ? ':u32' : ':u16')
          : '';
      spec = _area == S7Area.dataBlock
          ? 'DB$db.DB$letter$byte$suffix'
          : '${_area.prefix}$letter$byte$suffix';
    }
    return S7Address.tryParse(spec)?.canonical;
  }

  Future<void> _refreshPreview() async {
    final address = _address;
    if (address == null || !mounted) return;
    try {
      final value = await widget.state.readTag(widget.plcId, address);
      if (!mounted) return;
      setState(() {
        _previewValue = value;
        _previewError = null;
        _previewHint = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _previewValue = null;
        _previewError = AppState.friendlyError(error);
        _previewHint = S7GuideText.of(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.of(context).viewInsets.bottom;
    final address = _address;
    final wide = !_isBit && _kind != _S7Kind.byte;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + insets),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.existing == null ? 'Add S7 address' : 'Edit S7 address',
              style: AppText.heading,
            ),
            const SizedBox(height: 12),
            SegmentedButton<S7Area>(
              segments: const [
                ButtonSegment(value: S7Area.dataBlock, label: Text('DB')),
                ButtonSegment(value: S7Area.flags, label: Text('M')),
                ButtonSegment(value: S7Area.inputs, label: Text('I')),
                ButtonSegment(value: S7Area.outputs, label: Text('Q')),
              ],
              selected: {_area},
              onSelectionChanged: (s) => setState(() {
                _area = s.first;
                _previewValue = null;
              }),
            ),
            if (!_area.writable)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'Inputs are read-only from outside the CPU.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_area == S7Area.dataBlock) ...[
                  SizedBox(
                    width: 90,
                    child: TextField(
                      controller: _db,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(
                        fontFamily: AppFonts.mono,
                        fontFeatures: tabularFigures,
                      ),
                      decoration: const InputDecoration(labelText: 'DB'),
                      onChanged: (_) => setState(() => _previewValue = null),
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: TextField(
                    controller: _byte,
                    keyboardType: TextInputType.number,
                    autofocus: widget.existing == null,
                    style: const TextStyle(
                      fontFamily: AppFonts.mono,
                      fontFeatures: tabularFigures,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Byte offset',
                      helperText: 'e.g. 4 for DBD4 / MB4',
                    ),
                    onChanged: (_) => setState(() => _previewValue = null),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text(
                'Single bit',
                style: TextStyle(color: AppColors.textPrimary, fontSize: 14),
              ),
              value: _isBit,
              onChanged: (v) => setState(() {
                _isBit = v;
                _previewValue = null;
              }),
            ),
            if (_isBit)
              SizedBox(
                width: 120,
                child: TextField(
                  controller: _bit,
                  keyboardType: TextInputType.number,
                  style: const TextStyle(
                    fontFamily: AppFonts.mono,
                    fontFeatures: tabularFigures,
                  ),
                  decoration: const InputDecoration(labelText: 'Bit (0–7)'),
                  onChanged: (_) => setState(() => _previewValue = null),
                ),
              )
            else ...[
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SegmentedButton<_S7Kind>(
                  segments: const [
                    ButtonSegment(value: _S7Kind.byte, label: Text('Byte')),
                    ButtonSegment(value: _S7Kind.word, label: Text('Word')),
                    ButtonSegment(value: _S7Kind.dword, label: Text('DWord')),
                  ],
                  selected: {_kind},
                  onSelectionChanged: (s) => setState(() {
                    _kind = s.first;
                    if (_kind != _S7Kind.dword) _float = false;
                    _previewValue = null;
                  }),
                ),
              ),
              if (_kind != _S7Kind.byte) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    if (_kind == _S7Kind.dword)
                      _flagChip('Float (REAL)', _float, (v) {
                        setState(() {
                          _float = v;
                          if (v) _unsigned = false;
                          _previewValue = null;
                        });
                      }),
                    if (!_float)
                      _flagChip('Unsigned', _unsigned, (v) {
                        setState(() {
                          _unsigned = v;
                          _previewValue = null;
                        });
                      }),
                  ],
                ),
              ],
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Name',
                helperText: 'What the operator should see, e.g. "Line speed"',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _scale,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              style: const TextStyle(
                fontFamily: AppFonts.mono,
                fontFeatures: tabularFigures,
              ),
              decoration: const InputDecoration(
                labelText: 'Display scale',
                helperText: 'Shown = value × scale. Leave 1 for none.',
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 14),
            _previewRow(address),
            if (_previewHint != null) ...[
              const SizedBox(height: 8),
              Text(
                _previewHint!,
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 12,
                ),
              ),
            ],
            if (wide)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'S7 words are big-endian; no word-swap needed.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 11.5,
                  ),
                ),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: address == null
                  ? null
                  : () async {
                      final navigator = Navigator.of(context);
                      final existing = widget.existing;
                      if (existing != null && existing.address != address) {
                        await widget.state.removeNamedAddress(
                          widget.plcId,
                          existing,
                        );
                      }
                      await widget.state.saveNamedAddress(
                        widget.plcId,
                        NamedAddress(
                          name: _name.text.trim(),
                          address: address,
                          scale: _scaleValue,
                        ),
                      );
                      navigator.pop();
                    },
              child: Text(widget.existing == null ? 'Add' : 'Save'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _flagChip(String label, bool value, ValueChanged<bool> onChanged) =>
      Padding(
        padding: const EdgeInsets.only(right: 8),
        child: FilterChip(
          label: Text(label),
          selected: value,
          onSelected: onChanged,
        ),
      );

  Widget _previewRow(String? address) {
    final String text;
    if (address == null) {
      text = 'Fill the address to preview the live value.';
    } else if (_previewError != null) {
      text = _previewError!;
    } else if (_previewValue == null) {
      text = '$address — reading…';
    } else {
      final raw = _previewValue!;
      final scaled = raw is num
          ? (raw * _scaleValue)
          : raw is bool
          ? (raw ? 'ON' : 'OFF')
          : raw;
      text = '$address = $scaled';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        children: [
          Icon(
            _previewError == null
                ? Icons.visibility_outlined
                : Icons.error_outline,
            size: 16,
            color: _previewError == null
                ? AppColors.textSecondary
                : AppColors.amber,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: _previewError == null
                    ? AppColors.textPrimary
                    : AppColors.amber,
                fontSize: 13,
                fontFamily: AppFonts.mono,
                fontFeatures: tabularFigures,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Resolves the built-in TIA Portal guide text for an S7 error, when it
/// carries a hint — used by the address preview and connection errors.
class S7GuideText {
  static String? of(Object? error) {
    if (error is S7Error && error.hint != S7Hint.none) {
      return S7Error.guideFor(error.hint);
    }
    // AppState wraps driver errors in Exception('…'); the hint is lost,
    // so match the message the driver produced.
    final text = error?.toString() ?? '';
    if (text.contains('PUT/GET') || text.contains('function not allowed')) {
      return S7Error.guideFor(S7Hint.putGet);
    }
    return null;
  }
}
