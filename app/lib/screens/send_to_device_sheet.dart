import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:nsd/nsd.dart' as nsd;

import '../model/models.dart';
import '../share/gateway_devices.dart';
import '../share/gateway_search.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/gateway_flows.dart';

/// "Send to device…" from an equipment card: pick a LineKeeper gateway
/// (live discovery + manually added addresses), then run the shared
/// sign-in → confirm → push flow.
Future<void> showSendToDeviceSheet(
  BuildContext context,
  EquipmentProfile profile,
) async {
  final target = await pickGatewayDevice(
    context,
    title: 'Send "${profile.name}" to device',
  );
  if (target == null || !context.mounted) return;
  await sendProfileToGateway(context, target, profile);
}

/// The device picker on its own: live discovery plus the manually added
/// addresses, with "Add device by address". Returns the tapped device,
/// null when dismissed. Shared by "Send to device…" and by choosing an
/// LK On data source for a PLC.
Future<GatewayTarget?> pickGatewayDevice(
  BuildContext context, {
  required String title,
}) {
  return showModalBottomSheet<GatewayTarget>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surface,
    builder: (_) => _DevicePickerSheet(title: title),
  );
}

class _DevicePickerSheet extends StatefulWidget {
  const _DevicePickerSheet({required this.title});

  final String title;

  @override
  State<_DevicePickerSheet> createState() => _DevicePickerSheetState();
}

class _DevicePickerSheetState extends State<_DevicePickerSheet> {
  nsd.Discovery? _discovery;
  final ManualDeviceStore _manualStore = ManualDeviceStore();
  final Map<String, GatewayTarget> _discovered = {};
  List<GatewayTarget> _manual = const [];

  /// Found by the search by address (the mDNS browse stayed silent).
  final Map<String, GatewayTarget> _swept = {};
  Timer? _searchTimer;
  StreamSubscription<GatewayTarget>? _search;
  bool _browsing = true;
  bool _sweeping = false;

  bool get _searching => _browsing || _sweeping;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final manual = await _manualStore.all();
    if (!mounted) return;
    setState(() => _manual = manual);
    _searchTimer = Timer(gatewaySearchDelay, _searchByAddress);
    try {
      final discovery = await nsd.startDiscovery(
        '_linekeeper._tcp',
        ipLookupType: nsd.IpLookupType.any,
      );
      discovery.addServiceListener((service, status) {
        if (!mounted) return;
        final target = _targetFrom(service);
        if (target == null) return;
        setState(() {
          if (status == nsd.ServiceStatus.found) {
            _discovered[target.serviceKey] = target;
          } else {
            _discovered.remove(target.serviceKey);
          }
        });
      });
      _discovery = discovery;
    } catch (_) {
      // Discovery unavailable (blocked multicast, emulator) — the
      // manual list and "add by address" below still work.
      if (!mounted) return;
      setState(() => _browsing = false);
      _searchByAddress();
    }
  }

  /// The search by address, once per sheet and only while the mDNS
  /// browse has found nothing.
  void _searchByAddress() {
    _searchTimer?.cancel();
    if (!mounted || _search != null || _discovered.isNotEmpty) return;
    setState(() => _sweeping = true);
    _search = searchGatewaysByAddress().listen(
      (target) {
        if (mounted) setState(() => _swept[target.address] = target);
      },
      onDone: () {
        if (mounted) setState(() => _sweeping = false);
      },
    );
  }

  GatewayTarget? _targetFrom(nsd.Service service) {
    String host = service.host ?? '';
    final addrs = service.addresses;
    if (addrs != null && addrs.isNotEmpty) {
      final v4 = addrs.where((a) => a.type == InternetAddressType.IPv4);
      host = (v4.isNotEmpty ? v4.first : addrs.first).address;
    }
    if (host.isEmpty) return null;
    final txtModel = service.txt?['model'];
    final isScreen =
        txtModel != null &&
        utf8.decode(txtModel, allowMalformed: true) == 'screen';
    return GatewayTarget(
      label: isScreen ? 'LineKeeper Screen' : 'LineKeeper Box',
      host: host,
      port: service.port ?? 5000,
      serviceKey: service.name ?? '$host:${service.port ?? 5000}',
      isScreen: isScreen,
    );
  }

  Future<void> _addByAddress() async {
    final controller = TextEditingController();
    final target = await showAdaptiveDialog<GatewayTarget>(
      context: context,
      builder: (dialogContext) => AlertDialog.adaptive(
        backgroundColor: isCupertino(dialogContext) ? null : AppColors.surface,
        title: const Text('Device address'),
        content: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: TextField(
            controller: controller,
            autofocus: true,
            autocorrect: false,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              hintText: 'lk.local or 192.168.1.38:5000',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              final parsed = parseGatewayAddress(controller.text);
              if (parsed == null) return;
              final (host, port) = parsed;
              Navigator.pop(
                dialogContext,
                GatewayTarget.manual(host: host, port: port),
              );
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (target == null || !mounted) return;
    await _manualStore.add(target.host, target.port);
    if (!mounted) return;
    setState(() {
      _manual = [..._manual, target];
    });
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    unawaited(_search?.cancel());
    final d = _discovery;
    if (d != null) unawaited(nsd.stopDiscovery(d));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icons = AdaptiveIcons.of(context);
    final discoveredAddresses = {for (final t in _discovered.values) t.address};
    final manual = _manual
        .where((t) => !discoveredAddresses.contains(t.address))
        .toList();
    final listedAddresses = {
      ...discoveredAddresses,
      for (final t in manual) t.address,
    };
    final rows = [
      ..._discovered.values,
      ...manual,
      ..._swept.values.where((t) => !listedAddresses.contains(t.address)),
    ];

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.title,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Text(
                    rows.isEmpty && !_searching
                        ? 'No devices found on this network.'
                        : 'LineKeeper devices on this network:',
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ),
                if (_searching)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator.adaptive(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            for (final target in rows)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  target.manual
                      ? icons.gateway
                      : (target.isScreen
                            ? icons.screenDevice
                            : icons.boxDevice),
                  color: AppColors.accent,
                ),
                title: Text(
                  target.label,
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  target.address,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12.5,
                  ),
                ),
                trailing: Icon(
                  icons.chevronRight,
                  color: AppColors.textSecondary,
                  size: 18,
                ),
                onTap: () => Navigator.pop(context, target),
              ),
            const SizedBox(height: 4),
            OutlinedButton.icon(
              onPressed: _addByAddress,
              icon: Icon(icons.add, size: 18),
              label: const Text('Add device by address'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
