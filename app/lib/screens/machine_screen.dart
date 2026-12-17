import 'package:flutter/material.dart';

import '../model/models.dart';
import '../state/app_state.dart';
import '../state/seen_devices.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import 'connect_screen.dart';
import 'send_to_device_sheet.dart';
import 'tag_browser_screen.dart';

/// The Machine tab: what the equipment is made of and everything that
/// manages it — PLCs with their link state (tap one for its tags),
/// attached devices (tap for the monitor card), adding members, and the
/// machine-level actions that used to hide in three separate menus.
class MachineScreen extends StatelessWidget {
  const MachineScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final profile = state.active;
    if (profile == null) return const SizedBox.shrink();
    final icons = AdaptiveIcons.of(context);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        _header('PLCS'),
        if (profile.plcs.isEmpty)
          const Padding(
            padding: EdgeInsets.all(8),
            child: Text(
              'No controllers — this machine is device cards only.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
            ),
          )
        else
          for (final plc in profile.plcs) _PlcRow(profile: profile, plc: plc),
        const SizedBox(height: 18),
        _header('DEVICES'),
        if (profile.devices.isEmpty)
          const Padding(
            padding: EdgeInsets.all(8),
            child: Text(
              'Drives and other EtherNet/IP devices attached to this '
              'machine will appear here.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
            ),
          )
        else
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
              child: Column(
                children: [
                  for (final device in profile.devices)
                    AttachedDeviceRow(profile: profile, device: device),
                ],
              ),
            ),
          ),
        const SizedBox(height: 12),
        FilledButton.tonalIcon(
          onPressed: () => _add(context, state, profile),
          icon: Icon(icons.add, size: 18),
          label: const Text('Add PLC or device'),
        ),
        const SizedBox(height: 24),
        _header('MACHINE'),
        Card(
          child: Column(
            children: [
              _action(
                context,
                icon: icons.edit,
                label: 'Rename',
                onTap: () => _rename(context, state, profile),
              ),
              if (state.canUseProfileFiles)
                _action(
                  context,
                  icon: icons.share,
                  label: 'Save to file / Share',
                  onTap: () => state.exportProfile(profile),
                ),
              _action(
                context,
                icon: icons.gateway,
                label: 'Send to device…',
                onTap: () => showSendToDeviceSheet(context, profile),
              ),
              _action(
                context,
                icon: icons.delete,
                label: 'Delete machine',
                destructive: true,
                onTap: () => _delete(context, state, profile),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _header(String text) => Padding(
    padding: const EdgeInsets.only(left: 4, bottom: 8),
    child: Text(text, style: AppText.label),
  );

  Widget _action(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool destructive = false,
  }) {
    final color = destructive ? AppColors.red : AppColors.textPrimary;
    return ListTile(
      dense: true,
      leading: Icon(icon, size: 20, color: color),
      title: Text(label, style: TextStyle(color: color, fontSize: 14)),
      trailing: Icon(
        AdaptiveIcons.of(context).chevronRight,
        size: 16,
        color: AppColors.textSecondary,
      ),
      onTap: onTap,
    );
  }

  void _add(BuildContext context, AppState state, EquipmentProfile profile) {
    final icons = AdaptiveIcons.of(context);
    showAdaptiveActions(
      context,
      title: 'Add to "${profile.name}"',
      actions: [
        AdaptiveAction(
          label: 'PLC',
          icon: icons.plc,
          onSelected: () => showModalBottomSheet(
            context: context,
            isScrollControlled: true,
            backgroundColor: AppColors.surface,
            builder: (_) => PlcFormSheet(
              title: 'Add PLC',
              onSubmit:
                  (
                    name,
                    host,
                    slot, {
                    protocol = 'eip',
                    port = 0,
                    unitId = 1,
                    gatewayKey,
                  }) => state.addPlc(
                    profile,
                    name,
                    host,
                    slot,
                    protocol: protocol,
                    port: port,
                    unitId: unitId,
                    gatewayKey: gatewayKey,
                  ),
            ),
          ),
        ),
        AdaptiveAction(
          label: 'Drive or other device',
          icon: icons.drive,
          onSelected: () => showModalBottomSheet(
            context: context,
            isScrollControlled: true,
            backgroundColor: AppColors.surface,
            builder: (_) => AddDeviceSheet(profile: profile),
          ),
        ),
      ],
    );
  }

  Future<void> _rename(
    BuildContext context,
    AppState state,
    EquipmentProfile profile,
  ) async {
    final controller = TextEditingController(text: profile.name);
    final name = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      builder: (sheet) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          20,
          20,
          20 + MediaQuery.of(sheet).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Rename machine', style: AppText.heading),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => Navigator.of(sheet).pop(controller.text.trim()),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (name != null && name.isNotEmpty) {
      await state.renameProfile(profile, name);
    }
  }

  Future<void> _delete(
    BuildContext context,
    AppState state,
    EquipmentProfile profile,
  ) async {
    final navigator = Navigator.of(context);
    final ok = await showAdaptiveConfirm(
      context,
      title: 'Delete "${profile.name}"?',
      message: 'Its dashboards, panel and history references go with it.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!ok) return;
    await state.disconnect();
    await state.deleteProfile(profile);
    if (navigator.canPop()) navigator.pop();
  }
}

class _PlcRow extends StatelessWidget {
  const _PlcRow({required this.profile, required this.plc});

  final EquipmentProfile profile;
  final PlcConnection plc;

  void _actions(BuildContext context, AppState state) {
    final icons = AdaptiveIcons.of(context);
    showAdaptiveActions(
      context,
      title: plc.name,
      actions: [
        AdaptiveAction(
          label: 'Tags',
          icon: icons.tags,
          onSelected: () => _openTags(context),
        ),
        AdaptiveAction(
          label: 'Edit connection',
          icon: icons.edit,
          onSelected: () => showEditPlcSheet(context, state, profile, plc),
        ),
        if (profile.plcs.length > 1 || profile.devices.isNotEmpty)
          AdaptiveAction(
            label: 'Remove from machine',
            icon: icons.delete,
            destructive: true,
            onSelected: () async {
              final ok = await showAdaptiveConfirm(
                context,
                title: 'Remove "${plc.name}"?',
                message: 'Widgets bound to this PLC are removed too.',
                confirmLabel: 'Remove',
                destructive: true,
              );
              if (ok) await state.removePlc(profile, plc);
            },
          ),
      ],
    );
  }

  void _openTags(BuildContext context) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => TagBrowserScreen(plcId: plc.id)));
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final icons = AdaptiveIcons.of(context);
    final up = state.plcLink[plc.id];
    return Card(
      child: ListTile(
        onTap: () => _openTags(context),
        onLongPress: () => _actions(context, state),
        leading: Icon(icons.plc, color: AppColors.accent),
        title: Row(
          children: [
            Flexible(
              child: Text(
                plc.name,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 14.5,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: up == null
                    ? AppColors.textSecondary
                    : (up ? AppColors.green : AppColors.red),
              ),
            ),
          ],
        ),
        subtitle: Text(
          up == false ? '${plcSummary(plc)} — not answering' : plcSummary(plc),
          style: TextStyle(
            color: up == false ? AppColors.red : AppColors.textSecondary,
            fontSize: 12.5,
            fontFamily: AppFonts.mono,
            fontFeatures: tabularFigures,
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(icons.more, size: 18, color: AppColors.textSecondary),
              onPressed: () => _actions(context, state),
            ),
            Icon(icons.chevronRight, size: 16, color: AppColors.textSecondary),
          ],
        ),
      ),
    );
  }
}

/// Red one-liner under a machine card on Home when an attached drive's
/// last known state is a fault — tap goes straight to the monitor.
class DeviceFaultRow extends StatelessWidget {
  const DeviceFaultRow({super.key, required this.device, required this.fault});

  final EquipmentDevice device;
  final String fault;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => openEquipmentDevice(context, device),
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          children: [
            const SizedBox(width: 4),
            Icon(
              AdaptiveIcons.of(context).warning,
              size: 16,
              color: AppColors.red,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${device.name} — $fault',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.red,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Icon(
              AdaptiveIcons.of(context).chevronRight,
              size: 14,
              color: AppColors.red,
            ),
          ],
        ),
      ),
    );
  }
}

/// Last known fault of an attached device, from the seen-devices store
/// (noted by the drive monitor when a fault is read). Null when clean.
String? deviceFaultLabel(EquipmentDevice device) {
  for (final seen in SeenDeviceStore.instance.devices) {
    final sameSerial = device.serial != null && seen.serial == device.serial;
    if (sameSerial || seen.address == device.host) return seen.lastFaultLabel;
  }
  return null;
}
