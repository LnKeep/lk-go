import 'dart:async';

import 'package:eip_client/core.dart';
import 'package:flutter/material.dart';

import '../driver/driver_factory_stub.dart'
    if (dart.library.io) '../driver/driver_factory_io.dart';
import '../state/device_params_store.dart';
import '../state/diag_log.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';

/// Read-only card for any EtherNet/IP device the scan identified but
/// the app has no dedicated driver for — overload relays, I/O adapters,
/// HMIs, servo drives. Identity answers "is it even alive?"; manually
/// mapped parameters (`param:1`, `4/101/3`) trend live at one read per
/// second. The app never writes to these devices.
class CipDeviceScreen extends StatefulWidget {
  const CipDeviceScreen({
    super.key,
    required this.address,
    required this.title,
    this.productName,
    this.category,
    this.serial,
    this.revision,
  });

  final String address;
  final String title;
  final String? productName;
  final String? category;
  final String? serial;
  final String? revision;

  @override
  State<CipDeviceScreen> createState() => _CipDeviceScreenState();
}

class _CipDeviceScreenState extends State<CipDeviceScreen> {
  final DeviceParamsStore _store = DeviceParamsStore();
  CipDeviceMonitor? _client;
  Timer? _timer;
  bool _busy = false;
  bool _connected = false;
  String? _error;
  List<CipParamSpec> _params = const [];
  final Map<String, Object> _values = {};
  final Map<String, String> _readErrors = {};

  String get _deviceKey => widget.serial ?? widget.address;

  @override
  void initState() {
    super.initState();
    DiagLog.instance.add(
      'device',
      'device card opened: ${widget.title} at ${widget.address}',
    );
    _load();
  }

  Future<void> _load() async {
    final params = await _store.load(_deviceKey);
    if (!mounted) return;
    setState(() => _params = params);
    if (params.isNotEmpty) _ensurePolling();
  }

  Future<void> _ensurePolling() async {
    if (_connected || !supportsDeviceView) return;
    try {
      final client = createCipDevice(widget.address);
      await client.connect();
      _client = client;
      _connected = true;
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
      DiagLog.instance.add(
        'device',
        'connect to ${widget.address} failed: $error',
      );
      return;
    }
    if (!mounted) return;
    setState(() => _error = null);
    await _poll();
    _timer ??= Timer.periodic(const Duration(seconds: 1), (_) => _poll());
  }

  Future<void> _poll() async {
    final client = _client;
    if (_busy || !mounted || client == null) return;
    _busy = true;
    try {
      for (final spec in _params) {
        try {
          _values[spec.name] = await client.readParam(spec);
          _readErrors.remove(spec.name);
        } catch (error) {
          _readErrors[spec.name] = '$error';
        }
      }
      if (mounted) setState(() {});
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_client?.close().catchError((Object _) {}));
    DiagLog.instance.add('device', 'device card closed: ${widget.address}');
    super.dispose();
  }

  Future<void> _saveParams(List<CipParamSpec> params) async {
    await _store.save(_deviceKey, params);
    if (!mounted) return;
    setState(() {
      _params = params;
      _values.removeWhere((name, _) => !params.any((p) => p.name == name));
      _readErrors.removeWhere((name, _) => !params.any((p) => p.name == name));
    });
    if (params.isNotEmpty) await _ensurePolling();
  }

  Future<void> _addOrEdit([CipParamSpec? existing]) async {
    final spec = await showModalBottomSheet<CipParamSpec>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      builder: (_) => _ParamSheet(existing: existing),
    );
    if (spec == null) return;
    final params = [..._params];
    final index = existing == null
        ? -1
        : params.indexWhere((p) => p.name == existing.name);
    if (index >= 0) {
      params[index] = spec;
    } else {
      params.removeWhere((p) => p.name == spec.name);
      params.add(spec);
    }
    DiagLog.instance.add(
      'device',
      'parameter mapped: ${spec.name} = ${spec.address} on ${widget.address}',
    );
    await _saveParams(params);
  }

  void _paramActions(CipParamSpec spec) {
    final icons = AdaptiveIcons.of(context);
    showAdaptiveActions(
      context,
      title: spec.name,
      actions: [
        AdaptiveAction(
          label: 'Edit',
          icon: icons.edit,
          onSelected: () => _addOrEdit(spec),
        ),
        AdaptiveAction(
          label: 'Remove',
          icon: icons.delete,
          destructive: true,
          onSelected: () => _saveParams(
            [..._params]..removeWhere((p) => p.name == spec.name),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final icons = AdaptiveIcons.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.title,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            Text(
              widget.category == null
                  ? widget.address
                  : '${widget.address} · ${widget.category}',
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
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('IDENTITY', style: AppText.labelSmall),
                  const SizedBox(height: 6),
                  _IdentityRow('Product', widget.productName ?? widget.title),
                  if (widget.category != null)
                    _IdentityRow('Category', widget.category!),
                  if (widget.revision != null)
                    _IdentityRow('Firmware', 'rev ${widget.revision}'),
                  if (widget.serial != null)
                    _IdentityRow('Serial', widget.serial!),
                  _IdentityRow('Address', widget.address),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              const Expanded(
                child: Text('PARAMETERS', style: AppText.labelSmall),
              ),
              TextButton.icon(
                onPressed: supportsDeviceView ? () => _addOrEdit() : null,
                icon: Icon(icons.add, size: 18),
                label: const Text('Add parameter'),
              ),
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                _error!,
                style: const TextStyle(color: AppColors.amber, fontSize: 12.5),
              ),
            ),
          if (_params.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No parameters mapped yet. Add one by number from the '
                'device manual — "param:1" reads Parameter Object '
                'instance 1; "4/101/3" reads a raw class/instance/'
                'attribute path (RAW shows the bytes as hex).',
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 12.5,
                ),
              ),
            )
          else
            for (final spec in _params)
              InkWell(
                onLongPress: () => _paramActions(spec),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              spec.name,
                              style: const TextStyle(
                                color: AppColors.textPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              '${spec.address} · ${spec.type}'
                              '${spec.scale == null ? '' : ' × ${spec.scale}'}',
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 11.5,
                                fontFamily: AppFonts.mono,
                                fontFeatures: tabularFigures,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (_readErrors.containsKey(spec.name))
                        const Text(
                          'no reply',
                          style: TextStyle(
                            color: AppColors.amber,
                            fontSize: 12.5,
                          ),
                        )
                      else
                        Text(
                          '${_values[spec.name] ?? '—'}',
                          style: const TextStyle(
                            color: AppColors.textPrimary,
                            fontWeight: FontWeight.w700,
                            fontFamily: AppFonts.mono,
                            fontFeatures: tabularFigures,
                          ),
                        ),
                      IconButton(
                        icon: Icon(
                          icons.more,
                          size: 18,
                          color: AppColors.textSecondary,
                        ),
                        onPressed: () => _paramActions(spec),
                      ),
                    ],
                  ),
                ),
              ),
          const SizedBox(height: 22),
          const Text(
            'Read-only: the app never writes to this device. Parameter '
            'numbering is device-specific — check the wiring or user '
            'manual for the parameter list.',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
          ),
        ],
      ),
    );
  }
}

class _IdentityRow extends StatelessWidget {
  const _IdentityRow(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 86,
            child: Text(
              label,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 13,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontWeight: FontWeight.w600,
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

/// Add/edit one mapped parameter: name, address, type, optional scale.
class _ParamSheet extends StatefulWidget {
  const _ParamSheet({this.existing});

  final CipParamSpec? existing;

  @override
  State<_ParamSheet> createState() => _ParamSheetState();
}

class _ParamSheetState extends State<_ParamSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late final TextEditingController _address = TextEditingController(
    text: widget.existing?.address ?? '',
  );
  late final TextEditingController _scale = TextEditingController(
    text: widget.existing?.scale == null ? '' : '${widget.existing!.scale}',
  );
  late String _type = widget.existing?.type ?? 'INT';

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    _scale.dispose();
    super.dispose();
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final scaleText = _scale.text.trim();
    final spec = CipParamSpec.parse(
      name: _name.text.trim(),
      address: _address.text.trim(),
      type: _type,
      scale: scaleText.isEmpty ? null : double.tryParse(scaleText),
    );
    Navigator.pop(context, spec);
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
              widget.existing == null ? 'Add parameter' : 'Edit parameter',
              style: AppText.heading,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _name,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Name',
                helperText: 'e.g. Avg_Current',
              ),
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'Give the point a name' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _address,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Address',
                helperText: 'param:1 — or class/instance/attr like 4/101/3',
              ),
              validator: (v) {
                try {
                  CipParamSpec.parse(name: 'x', address: (v ?? '').trim());
                  return null;
                } on FormatException catch (error) {
                  return error.message;
                }
              },
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                for (final type in cipParamTypes)
                  ChoiceChip(
                    label: Text(type),
                    selected: _type == type,
                    onSelected: (_) => setState(() => _type = type),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _scale,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Scale (optional)',
                helperText: 'shown = raw × scale, e.g. 0.1',
              ),
              validator: (v) {
                final text = (v ?? '').trim();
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
