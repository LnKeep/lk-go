import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../driver/driver_factory_stub.dart'
    if (dart.library.io) '../driver/driver_factory_io.dart';
import '../driver/sim_devices.dart';
import '../model/models.dart';
import '../model/scan_result.dart';
import '../state/app_state.dart';
import '../state/seen_devices.dart';
import '../theme.dart';
import '../util/product_links.dart';
import '../util/subnet.dart';
import '../widgets/adaptive.dart';
import '../widgets/lkon_source.dart';
import '../widgets/pro_sheet.dart';
import 'cip_device_screen.dart';
import 'devices_screen.dart';
import 'diagnostics_screen.dart';
import 'drive_screen.dart';
import 'fault_lookup_screen.dart';
import 'machine_screen.dart';
import 'main_shell.dart';

class ConnectScreen extends StatelessWidget {
  const ConnectScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final cupertino = isCupertino(context);
    final icons = AdaptiveIcons.of(context);
    final demo = state.profiles.where((p) => p.isDemo).toList();
    final saved = state.profiles.where((p) => !p.isDemo).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'LineKeeper',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          // Purchase and restore must be reachable without a PLC — for
          // App Review and for restoring on a fresh device.
          if (state.pro.supported)
            IconButton(
              tooltip: 'LineKeeper Pro',
              icon: Icon(icons.pro),
              onPressed: () => showProSheet(context, state.pro, fromHome: true),
            ),
          IconButton(
            tooltip: 'App journal',
            icon: Icon(icons.diagnostics),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const DiagnosticsScreen()),
            ),
          ),
          // iOS idiom: add from the nav bar, no floating button.
          if (cupertino)
            IconButton(
              tooltip: 'Add equipment',
              icon: Icon(icons.add),
              onPressed: () => _showAddSheet(context),
            ),
        ],
      ),
      floatingActionButton: cupertino
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _showAddSheet(context),
              icon: Icon(icons.add),
              label: const Text('Add equipment'),
            ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
        children: [
          if (state.lastCrashReport != null)
            _CrashReportCard(report: state.lastCrashReport!),
          for (final profile in demo) _DemoCard(profile: profile),
          const SizedBox(height: 20),
          const Padding(
            padding: EdgeInsets.only(left: 4, bottom: 8),
            child: Text('EQUIPMENT', style: AppText.label),
          ),
          if (saved.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                    Icon(
                      AdaptiveIcons.of(context).network,
                      size: 36,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'No equipment yet',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Add a machine: give it a name and the IP address of '
                      'its CompactLogix or ControlLogix. More PLCs can be '
                      'added to the same equipment later — one dashboard '
                      'and one panel cover them all.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        FilledButton.icon(
                          onPressed: () => _showAddSheet(context),
                          icon: Icon(icons.add, size: 18),
                          label: const Text('Add equipment'),
                        ),
                        if (state.canUseProfileFiles)
                          OutlinedButton.icon(
                            onPressed: () => importProfile(context, state),
                            icon: Icon(icons.importFile, size: 18),
                            label: const Text('Import from file'),
                          ),
                        // The devices card at the bottom scrolls out of
                        // sight behind this tall empty state on small
                        // phones — keep discovery one tap away here too.
                        OutlinedButton.icon(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const DevicesScreen(),
                            ),
                          ),
                          icon: Icon(icons.gateway, size: 18),
                          label: const Text('Find devices'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            )
          else
            for (final profile in saved) ...[
              _EquipmentCard(profile: profile),
              const SizedBox(height: 10),
            ],
          const SizedBox(height: 14),
          const Padding(
            padding: EdgeInsets.only(left: 4, bottom: 8),
            child: Text('TOOLS', style: AppText.label),
          ),
          Card(
            child: Column(
              children: [
                if (state.canConnectRealPlc)
                  ListTile(
                    leading: Icon(icons.scan, color: AppColors.accent),
                    title: const Text(
                      'Scan network',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: const Text(
                      'Find PLCs, drives and other devices around you',
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                    trailing: Icon(
                      icons.chevronRight,
                      size: 16,
                      color: AppColors.textSecondary,
                    ),
                    onTap: () => _showScanSheet(context),
                  ),
                ListTile(
                  leading: Icon(icons.warning, color: AppColors.amber),
                  title: const Text(
                    'Fault lookup',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  subtitle: const Text(
                    'What a fault code on a drive or PLC means, and what '
                    'to check',
                    style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 12.5,
                    ),
                  ),
                  trailing: Icon(
                    icons.chevronRight,
                    size: 16,
                    color: AppColors.textSecondary,
                  ),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const FaultLookupScreen(),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          const Padding(
            padding: EdgeInsets.only(left: 4, bottom: 8),
            child: Text('LINEKEEPER DEVICES', style: AppText.label),
          ),
          Card(
            child: ListTile(
              leading: Icon(icons.gateway, color: AppColors.accent),
              title: const Text(
                'Find devices on this network',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: const Text(
                'LineKeeper Box and Screen gateways nearby',
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 12.5,
                ),
              ),
              trailing: Icon(
                icons.chevronRight,
                color: AppColors.textSecondary,
                size: 18,
              ),
              onTap: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const DevicesScreen())),
            ),
          ),
          // Last on the page and never in panel/kiosk mode: two quiet rows
          // that open the sister products' pages in the browser.
          if (!state.panelMode) ...[
            const SizedBox(height: 28),
            const Padding(
              padding: EdgeInsets.only(left: 4, bottom: 8),
              child: Text('MORE FROM LINEKEEPER', style: AppText.label),
            ),
            const Card(
              child: Column(
                children: [
                  _ProductLinkRow(name: lkOnName, line: lkOnLine, url: lkOnUrl),
                  Divider(),
                  _ProductLinkRow(name: lkUpName, line: lkUpLine, url: lkUpUrl),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  static Future<void> _showAddSheet(
    BuildContext context, {
    String? name,
    String? host,
    String? protocol,
    int? port,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      builder: (_) => _AddEquipmentSheet(
        initialName: name,
        initialHost: host,
        initialProtocol: protocol,
        initialPort: port,
      ),
    );
  }

  static Future<void> _showScanSheet(BuildContext context) {
    return showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      builder: (_) => const _ScanSheet(),
    );
  }
}

/// One sister product: name, a one-line description, and an
/// open-in-browser mark. The whole row is the tap target.
/// "Add equipment" with [source] already chosen as its data source: the
/// way from a device on the Devices screen to a machine on the home
/// screen. True when the equipment was saved.
Future<bool> showAddLkOnEquipmentSheet(
  BuildContext context,
  LkOnChoice source, {
  String? name,
}) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surface,
    builder: (_) => _AddEquipmentSheet(
      initialName: name,
      initialProtocol: 'lkon',
      initialLkOn: source,
    ),
  );
  return saved ?? false;
}

class _ProductLinkRow extends StatelessWidget {
  const _ProductLinkRow({
    required this.name,
    required this.line,
    required this.url,
  });

  final String name;
  final String line;
  final String url;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(
        name,
        style: const TextStyle(
          color: AppColors.textPrimary,
          fontWeight: FontWeight.w600,
          fontSize: 14,
        ),
      ),
      subtitle: Text(
        line,
        style: const TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
      ),
      trailing: Icon(
        AdaptiveIcons.of(context).openInBrowser,
        size: 18,
        color: AppColors.textSecondary,
      ),
      onTap: () => openProductPage(url),
    );
  }
}

/// Shown once after a run that ended with an uncaught error: the stack
/// can be copied and sent instead of "the app just died".
class _CrashReportCard extends StatelessWidget {
  const _CrashReportCard({required this.report});

  final String report;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final icons = AdaptiveIcons.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icons.warning, size: 18, color: AppColors.amber),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'The last session hit an internal error',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              report.split('\n').take(4).join('\n'),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 11.5,
                fontFamily: AppFonts.mono,
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    await Clipboard.setData(ClipboardData(text: report));
                    messenger.showSnackBar(
                      const SnackBar(content: Text('Error report copied')),
                    );
                  },
                  child: const Text('Copy report'),
                ),
                TextButton(
                  onPressed: state.dismissCrashReport,
                  child: const Text('Dismiss'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ScanSheet extends StatefulWidget {
  const _ScanSheet();

  @override
  State<_ScanSheet> createState() => _ScanSheetState();
}

class _ScanSheetState extends State<_ScanSheet> {
  /// Devices in discovery order, keyed by address — a later hit for the
  /// same address (richer findings) replaces its card in place.
  final Map<String, ScanDevice> _found = {};
  MultiScanResult? _report;
  String _phase = '';
  bool _scanning = false;
  StreamSubscription<MultiScanUpdate>? _subscription;

  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Not initState: AppScope.of needs the inherited widget lookup.
    if (!_started) {
      _started = true;
      _scan();
    }
  }

  @override
  void dispose() {
    // Closing the sheet aborts the sweep.
    _subscription?.cancel();
    super.dispose();
  }

  void _scan() {
    final state = AppScope.of(context);
    _subscription?.cancel();
    setState(() {
      _found.clear();
      _report = null;
      _phase = '';
      _scanning = true;
    });
    _subscription = state.scanNetworkLive().listen(
      (update) {
        if (!mounted) return;
        setState(() {
          if (update.phase != null) _phase = update.phase!;
          final device = update.device;
          if (device != null) _found[device.address] = device;
          final done = update.done;
          if (done != null) {
            _report = done;
            _scanning = false;
          }
        });
      },
      onError: (Object _) {
        if (mounted) setState(() => _scanning = false);
      },
      onDone: () {
        if (mounted && _scanning) setState(() => _scanning = false);
      },
    );
  }

  void _stop() {
    _subscription?.cancel();
    _subscription = null;
    setState(() => _scanning = false);
  }

  String get _emptyExplanation {
    final locals = _report?.localAddresses ?? const [];
    if (locals.isEmpty) {
      return 'This phone has no local network address. Check that WiFi is '
          'connected — and on iOS, that Local Network access is allowed for '
          'LineKeeper (Settings > Privacy & Security > Local Network).';
    }
    final subnets = locals
        .map((a) => '${a.substring(0, a.lastIndexOf('.'))}.x')
        .toSet()
        .join(', ');
    final where = (_report?.sweptWider ?? false)
        ? '$subnets or the wider range around it'
        : subnets;
    return 'No PLCs answered on $where (this phone: ${locals.join(', ')}). '
        'Check that the PLC is powered and on the same network — and on '
        'iOS, that Local Network access is allowed for LineKeeper '
        '(Settings > Privacy & Security > Local Network).';
  }

  @override
  Widget build(BuildContext context) {
    final devices = _found.values.toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Scan network', style: AppText.heading),
          const SizedBox(height: 4),
          const Text(
            'Fingerprinting every PLC on this subnet — EtherNet/IP, '
            'Modbus, Siemens S7, and other open PLC ports',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
          ),
          if (_scanning) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator.adaptive(strokeWidth: 2),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _phase.isEmpty ? 'Starting…' : _phase,
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 12.5,
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          if (devices.isEmpty && !_scanning && _report != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                _emptyExplanation,
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ),
          ],
          if (devices.isNotEmpty)
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  // Found devices are usable right away — tap one to
                  // prefill the add form; no need to wait out the sweep.
                  for (final device in devices) _DeviceCard(device: device),
                ],
              ),
            ),
          const SizedBox(height: 4),
          if (_scanning)
            Center(
              child: TextButton(
                onPressed: _stop,
                child: Text(
                  devices.isEmpty
                      ? 'Stop'
                      : 'Stop — found what I was looking for',
                ),
              ),
            )
          else
            Center(
              child: TextButton(
                onPressed: _scan,
                child: const Text('Scan again'),
              ),
            ),
        ],
      ),
    );
  }
}

/// One scanned device: what it is, which protocols answered, and the
/// tap that prefills the add form with the recommended one.
class _DeviceCard extends StatelessWidget {
  const _DeviceCard({required this.device});

  final ScanDevice device;

  @override
  Widget build(BuildContext context) {
    final best = device.recommended;
    final canAdd = best != null && best.supported;
    final canMonitor = device.driveMonitor && supportsDriveMonitor;
    final canView = device.deviceView && supportsDeviceView && !canAdd;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.zero,
        // A drive's primary action is watching it, not adding it as a
        // controller; anything else EtherNet/IP identified at least
        // opens its identity card.
        onTap: canMonitor
            ? () => _monitor(context)
            : canAdd
            ? () => _add(context, best)
            : canView
            ? () => _view(context)
            : null,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(AdaptiveIcons.of(context).plc, color: AppColors.accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          device.title,
                          style: const TextStyle(
                            color: AppColors.textPrimary,
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                        Text(
                          device.category == null
                              ? device.address
                              : '${device.address}  ·  ${device.category}',
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                            fontFamily: AppFonts.mono,
                            fontFeatures: tabularFigures,
                            fontSize: 12.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (canMonitor || canAdd || canView)
                    Icon(
                      AdaptiveIcons.of(context).chevronRight,
                      color: AppColors.textSecondary,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              for (final finding in device.findings)
                _FindingRow(
                  finding: finding,
                  onAdd: finding.supported
                      ? () => _add(context, finding)
                      : null,
                ),
              if (canMonitor)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => _monitor(context),
                    child: const Text('Monitor drive'),
                  ),
                )
              else if (canView)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => _view(context),
                    child: const Text('View device'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _monitor(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DriveScreen(
          address: device.address,
          productName: device.productName ?? device.title,
        ),
      ),
    );
  }

  void _view(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CipDeviceScreen(
          address: device.address,
          title: device.title,
          productName: device.productName,
          category: device.category,
          serial: device.serial,
          revision: device.revision,
        ),
      ),
    );
  }

  void _add(BuildContext context, ScanFinding finding) {
    // A drive or another non-PLC device joins equipment as a device
    // card, not as a controller connection.
    final memberKind = AppState.scanMemberKind(device);
    if (memberKind != null) {
      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: AppColors.surface,
        builder: (_) => DeviceFormSheet(
          initialName: device.title,
          initialHost: device.address,
          initialKind: memberKind,
          productName: device.productName,
          category: device.category,
          serial: device.serial,
          revision: device.revision,
        ),
      );
      return;
    }
    Navigator.pop(context);
    ConnectScreen._showAddSheet(
      context,
      name: finding.name ?? device.title,
      host: device.address,
      protocol: finding.protocolId.isEmpty ? null : finding.protocolId,
      port: finding.port,
    );
  }
}

/// Opens the right monitor for an attached device: 'drive' -> the drive
/// card (honoring a forced family), anything else -> the generic card.
/// Demo devices ('sim:' hosts) are simulated, so they open everywhere —
/// including the web build, which has no real monitors.
void openEquipmentDevice(BuildContext context, EquipmentDevice device) {
  final sim = isSimDeviceHost(device.host);
  if (device.kind == 'drive' && (supportsDriveMonitor || sim)) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DriveScreen(
          address: device.host,
          productName: device.productName ?? device.name,
          profileKey: device.driveFamily,
        ),
      ),
    );
    return;
  }
  if (supportsDeviceView || sim) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CipDeviceScreen(
          address: device.host,
          title: device.name,
          productName: device.productName,
          category: device.category,
          serial: device.serial,
          revision: device.revision,
        ),
      ),
    );
  }
}

String _agoText(DateTime time) {
  final delta = DateTime.now().difference(time);
  if (delta.inMinutes < 1) return 'just now';
  if (delta.inMinutes < 60) return '${delta.inMinutes} min ago';
  if (delta.inHours < 24) return '${delta.inHours} h ago';
  if (delta.inDays == 1) return 'yesterday';
  return '${delta.inDays} days ago';
}

/// Card-type chips: AC drive (with a family override for misdetected
/// gear) or the generic device card.
class _CardTypeControls extends StatelessWidget {
  const _CardTypeControls({
    required this.kind,
    required this.family,
    required this.onChanged,
  });

  final String kind;
  final String? family;
  final void Function(String kind, String? family) onChanged;

  static const List<(String?, String)> families = [
    (null, 'Auto'),
    ('pf52x', 'PF 520'),
    ('pf75x', 'PF 750'),
    ('pf7', 'PF 70/700'),
    ('pf4', 'PF 4-class'),
  ];

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('CARD TYPE', style: AppText.labelSmall),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          children: [
            ChoiceChip(
              label: const Text('AC drive'),
              selected: kind == 'drive',
              onSelected: (_) => onChanged('drive', family),
            ),
            ChoiceChip(
              label: const Text('Device card'),
              selected: kind == 'cip',
              onSelected: (_) => onChanged('cip', null),
            ),
          ],
        ),
        if (kind == 'drive') ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (key, label) in families)
                ChoiceChip(
                  label: Text(label),
                  selected: family == key,
                  onSelected: (_) => onChanged('drive', key),
                ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'Auto picks the family from the product name — choose one '
            'when detection got it wrong.',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 11.5),
          ),
        ],
      ],
    );
  }
}

/// Add/confirm one attached device: name, address, card type, and —
/// when opened from the scan — which equipment it joins.
class DeviceFormSheet extends StatefulWidget {
  const DeviceFormSheet({
    super.key,
    this.targetProfile,
    this.initialName,
    this.initialHost,
    this.initialKind = 'cip',
    this.productName,
    this.category,
    this.serial,
    this.revision,
    this.hostEditable = false,
  });

  /// Fixed destination; null shows the equipment picker.
  final EquipmentProfile? targetProfile;

  final String? initialName;
  final String? initialHost;
  final String initialKind;
  final String? productName;
  final String? category;
  final String? serial;
  final String? revision;
  final bool hostEditable;

  @override
  State<DeviceFormSheet> createState() => DeviceFormSheetState();
}

class DeviceFormSheetState extends State<DeviceFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.initialName ?? '');
  late final _host = TextEditingController(text: widget.initialHost ?? '');
  late final _newEquipmentName = TextEditingController(
    text: widget.initialName ?? '',
  );
  late String _kind = widget.initialKind;
  String? _family;

  /// Selected destination profile id; empty string = new equipment.
  String? _targetId;

  @override
  void dispose() {
    _name.dispose();
    _host.dispose();
    _newEquipmentName.dispose();
    super.dispose();
  }

  Future<void> _submit(AppState state) async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    var profile = widget.targetProfile;
    if (profile == null) {
      if (_targetId == null || _targetId!.isEmpty) {
        profile = await state.addEquipmentShell(_newEquipmentName.text.trim());
      } else {
        profile = state.profiles.firstWhere((p) => p.id == _targetId);
      }
    }
    await state.addDeviceToEquipment(
      profile,
      EquipmentDevice(
        id: '',
        name: _name.text.trim(),
        host: _host.text.trim(),
        kind: _kind,
        driveFamily: _kind == 'drive' ? _family : null,
        productName: widget.productName,
        category: widget.category,
        serial: widget.serial,
        revision: widget.revision,
      ),
    );
    navigator.pop();
    messenger.showSnackBar(
      SnackBar(content: Text('Added to "${profile.name}"')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final saved = state.profiles.where((p) => !p.isDemo).toList();
    final pickTarget = widget.targetProfile == null;
    _targetId ??= saved.isEmpty ? '' : saved.first.id;
    final insets = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + insets),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Add device', style: AppText.heading),
              if (widget.category != null || widget.productName != null) ...[
                const SizedBox(height: 4),
                Text(
                  [
                    if (widget.productName != null) widget.productName!,
                    if (widget.category != null) widget.category!,
                  ].join(' · '),
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12.5,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              TextFormField(
                controller: _name,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Device name',
                  helperText: 'e.g. Conveyor drive',
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'Give the device a name'
                    : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _host,
                readOnly: !widget.hostEditable,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(labelText: 'IP address'),
                validator: (v) {
                  final host = (v ?? '').trim();
                  if (!RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host)) {
                    return 'Enter an IPv4 address like 192.168.1.10';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 14),
              _CardTypeControls(
                kind: _kind,
                family: _family,
                onChanged: (kind, family) => setState(() {
                  _kind = kind;
                  _family = family;
                }),
              ),
              if (pickTarget) ...[
                const SizedBox(height: 14),
                const Text('ADD TO', style: AppText.labelSmall),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final profile in saved)
                      ChoiceChip(
                        label: Text(profile.name),
                        selected: _targetId == profile.id,
                        onSelected: (_) =>
                            setState(() => _targetId = profile.id),
                      ),
                    ChoiceChip(
                      label: const Text('New equipment'),
                      selected: _targetId == '',
                      onSelected: (_) => setState(() => _targetId = ''),
                    ),
                  ],
                ),
                if (_targetId == '') ...[
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _newEquipmentName,
                    decoration: const InputDecoration(
                      labelText: 'Equipment name',
                      helperText: 'e.g. Packaging line',
                    ),
                    validator: (v) =>
                        _targetId == '' && (v == null || v.trim().isEmpty)
                        ? 'Name the equipment'
                        : null,
                  ),
                ],
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => _submit(state),
                child: const Text('Add'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Add device" from the equipment menu: devices remembered from the
/// LAST network scan (the list resets when a new scan starts — a new
/// scan may be a different network), plus manual entry.
class AddDeviceSheet extends StatefulWidget {
  const AddDeviceSheet({super.key, required this.profile});

  final EquipmentProfile profile;

  @override
  State<AddDeviceSheet> createState() => AddDeviceSheetState();
}

class AddDeviceSheetState extends State<AddDeviceSheet> {
  @override
  void initState() {
    super.initState();
    SeenDeviceStore.instance.load();
  }

  void _pick(BuildContext context, AppState state, SeenDevice seen) {
    Navigator.pop(context);
    if (seen.memberKind == null) {
      // A controller — reuse the PLC form, prefilled from the scan.
      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: AppColors.surface,
        builder: (_) => PlcFormSheet(
          title: 'Add PLC to "${widget.profile.name}"',
          initial: PlcConnection(
            id: '',
            name: seen.title,
            host: seen.address,
            protocol: seen.protocolId ?? 'eip',
            port: seen.port,
          ),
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
                widget.profile,
                name,
                host,
                slot,
                protocol: protocol,
                port: port,
                unitId: unitId,
                gatewayKey: gatewayKey,
              ),
        ),
      );
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      builder: (_) => DeviceFormSheet(
        targetProfile: widget.profile,
        initialName: seen.title,
        initialHost: seen.address,
        initialKind: seen.memberKind!,
        productName: seen.productName,
        category: seen.category,
        serial: seen.serial,
        revision: seen.revision,
      ),
    );
  }

  void _manual(BuildContext context) {
    Navigator.pop(context);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      builder: (_) =>
          DeviceFormSheet(targetProfile: widget.profile, hostEditable: true),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final icons = AdaptiveIcons.of(context);
    return ListenableBuilder(
      listenable: SeenDeviceStore.instance,
      builder: (context, _) {
        final seen = SeenDeviceStore.instance.devices;
        return Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Add a device to "${widget.profile.name}"',
                style: AppText.heading,
              ),
              const SizedBox(height: 4),
              const Text(
                'Devices from the last network scan — no rescan needed. '
                'The list resets when a new scan starts.',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
              ),
              const SizedBox(height: 8),
              if (seen.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: Text(
                    'Nothing from a scan yet — run "Scan network" on the '
                    'home screen, or add the device by address below.',
                    style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 12.5,
                    ),
                  ),
                )
              else
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final device in seen)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(switch (device.memberKind) {
                            'drive' => icons.drive,
                            'cip' => icons.device,
                            _ => icons.plc,
                          }, color: AppColors.accent),
                          title: Text(
                            device.title,
                            style: const TextStyle(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            [
                              device.address,
                              if (device.category != null) device.category!,
                              _agoText(device.lastSeen),
                            ].join('  ·  '),
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                              fontSize: 12,
                              fontFamily: AppFonts.mono,
                              fontFeatures: tabularFigures,
                            ),
                          ),
                          trailing: Icon(
                            icons.chevronRight,
                            color: AppColors.textSecondary,
                            size: 18,
                          ),
                          onTap: () => _pick(context, state, device),
                        ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => _manual(context),
                icon: Icon(icons.add, size: 18),
                label: const Text('Add device by address'),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Re-cards a saved device: the scan can misidentify gear, so the card
/// type (and drive family) is the user's call in the end.
class ChangeCardSheet extends StatefulWidget {
  const ChangeCardSheet({
    super.key,
    required this.profile,
    required this.device,
  });

  final EquipmentProfile profile;
  final EquipmentDevice device;

  @override
  State<ChangeCardSheet> createState() => ChangeCardSheetState();
}

class ChangeCardSheetState extends State<ChangeCardSheet> {
  late String _kind = widget.device.kind;
  late String? _family = widget.device.driveFamily;

  Future<void> _save(AppState state) async {
    final navigator = Navigator.of(context);
    widget.device.kind = _kind;
    widget.device.driveFamily = _kind == 'drive' ? _family : null;
    await state.updateDevice(widget.profile);
    navigator.pop();
  }

  void _convertToPlc(AppState state) {
    final device = widget.device;
    Navigator.pop(context);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      builder: (_) => PlcFormSheet(
        title: 'Add "${device.name}" as a PLC',
        initial: PlcConnection(id: '', name: device.name, host: device.host),
        onSubmit:
            (
              name,
              host,
              slot, {
              protocol = 'eip',
              port = 0,
              unitId = 1,
              gatewayKey,
            }) async {
              await state.addPlc(
                widget.profile,
                name,
                host,
                slot,
                protocol: protocol,
                port: port,
                unitId: unitId,
                gatewayKey: gatewayKey,
              );
              await state.removeDevice(widget.profile, device);
            },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Card type — ${widget.device.name}', style: AppText.heading),
          const SizedBox(height: 4),
          const Text(
            'Identification can get it wrong — pick the card this device '
            'should open with.',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 14),
          _CardTypeControls(
            kind: _kind,
            family: _family,
            onChanged: (kind, family) => setState(() {
              _kind = kind;
              _family = family;
            }),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => _save(state),
            child: const Text('Save'),
          ),
          TextButton(
            onPressed: () => _convertToPlc(state),
            child: const Text('This is actually a PLC…'),
          ),
        ],
      ),
    );
  }
}

/// Rename one attached device.
class RenameDeviceSheet extends StatefulWidget {
  const RenameDeviceSheet({
    super.key,
    required this.profile,
    required this.device,
  });

  final EquipmentProfile profile;
  final EquipmentDevice device;

  @override
  State<RenameDeviceSheet> createState() => RenameDeviceSheetState();
}

class RenameDeviceSheetState extends State<RenameDeviceSheet> {
  late final _name = TextEditingController(text: widget.device.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final insets = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + insets),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Device name'),
          ),
          const SizedBox(height: 14),
          FilledButton(
            onPressed: () async {
              final navigator = Navigator.of(context);
              final name = _name.text.trim();
              if (name.isEmpty) return;
              widget.device.name = name;
              await state.updateDevice(widget.profile);
              navigator.pop();
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}

/// One protocol line inside a device card, with its confidence and the
/// access-closed / instruction sheet.
class _FindingRow extends StatelessWidget {
  const _FindingRow({required this.finding, this.onAdd});

  final ScanFinding finding;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final (color, label) = switch (finding.confidence) {
      ScanConfidence.confirmed => (AppColors.green, 'ready'),
      ScanConfidence.accessClosed => (AppColors.amber, 'access closed'),
      ScanConfidence.portOpen => (AppColors.textSecondary, 'port open'),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${finding.protocolLabel} · $label'
                  '${finding.port > 0 ? '  ·  :${finding.port}' : ''}',
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (finding.detail != null)
                  Text(
                    finding.detail!,
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 11.5,
                    ),
                  ),
              ],
            ),
          ),
          if (finding.confidence == ScanConfidence.accessClosed)
            TextButton(
              onPressed: () => _showAccessClosed(context, finding),
              child: const Text('Fix'),
            )
          else if (onAdd != null)
            TextButton(onPressed: onAdd, child: const Text('Add')),
        ],
      ),
    );
  }

  void _showAccessClosed(BuildContext context, ScanFinding finding) {
    final steps = switch (finding.protocolId) {
      's7' =>
        'For a Siemens CPU: in TIA Portal, CPU Properties → Protection & '
            'Security → Connection mechanisms → enable "Permit access with '
            'PUT/GET communication from remote partner", then download the '
            'hardware configuration and restart the CPU. Non-optimized DBs '
            'are also required for absolute addressing.',
      'modbus' =>
        'The device accepts the connection but does not answer Modbus '
            'requests. Try the unit ID from the vendor manual (some '
            'gateways expect 0 or 255), and check the allowed-clients or '
            'firewall list in the device configuration — many controllers '
            'only answer IPs registered there.',
      'eip' || 'ab_slc' || 'ab_plc5' =>
        'Port 44818 is open but the device refused EtherNet/IP messaging. '
            'Check that the controller permits Class 3 (explicit) '
            'connections and that no CIP security policy blocks this '
            'client.',
      _ => 'The device refused data access over this protocol.',
    };
    showAdaptiveConfirm(
      context,
      title: '${finding.protocolLabel} — access closed',
      message: '${finding.detail ?? 'The PLC refused data access.'}\n\n$steps',
      confirmLabel: 'Got it',
      destructive: false,
    );
  }
}

/// One-line connection summary of a PLC, protocol-aware.
String plcSummary(PlcConnection plc) {
  final port = plc.port > 0 ? ':${plc.port}' : '';
  return switch (plc.protocol) {
    'modbus' => '${plc.host}$port · Modbus unit ${plc.unitId}',
    's7' => '${plc.host}$port · S7 rack ${plc.rack}/slot ${plc.slot}',
    'ab_slc' => '${plc.host}$port · SLC / MicroLogix',
    'ab_plc5' => '${plc.host}$port · PLC-5 (experimental)',
    'lkon' => '${plc.host}$port · LK On',
    _ => '${plc.host} · slot ${plc.slot}',
  };
}

/// Picks a `.plcdash.json` file and adds it as a new equipment profile.
/// Shared by the header button, the empty state and the profile actions.
Future<void> importProfile(BuildContext context, AppState state) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final imported = await state.importProfileFromFile();
    if (imported == null) return; // picker cancelled
    messenger.showSnackBar(
      SnackBar(content: Text('Imported "${imported.name}"')),
    );
  } on FormatException catch (error) {
    messenger.showSnackBar(SnackBar(content: Text(error.message)));
  }
}

Future<void> connectAndOpen(
  BuildContext context,
  AppState state,
  EquipmentProfile profile,
) async {
  final navigator = Navigator.of(context);
  // Open immediately — connection comes up in the background. When a
  // PLC is unreachable the shell shows the offline banner with a
  // Reconnect button, and cached tag lists keep the editors usable.
  await state.openEquipment(profile);
  await navigator.push(MaterialPageRoute(builder: (_) => const MainShell()));
  await state.disconnect();
}

class _DemoCard extends StatelessWidget {
  const _DemoCard({required this.profile});
  final EquipmentProfile profile;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.zero,
            onTap: state.connecting
                ? null
                : () => connectAndOpen(context, state, profile),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: _heroRow(context, state),
            ),
          ),
          // Home shows status, not structure — the demo's devices live
          // on its Machine tab; only an active fault earns a row here.
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
            child: _CardFaultRows(profile: profile),
          ),
        ],
      ),
    );
  }

  Widget _heroRow(BuildContext context, AppState state) {
    return Row(
      children: [
        Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: AppColors.amber.withValues(alpha: 0.15),
            borderRadius: BorderRadius.zero,
          ),
          child: Icon(
            AdaptiveIcons.of(context).demo,
            color: AppColors.amber,
            size: 28,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Try the demo line',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Two virtual PLCs, drives, operator panel — '
                'no hardware needed',
                style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
        if (state.connecting)
          const AdaptiveSpinner()
        else
          Icon(
            AdaptiveIcons.of(context).chevronRight,
            color: AppColors.textSecondary,
          ),
      ],
    );
  }
}

class _EquipmentCard extends StatelessWidget {
  const _EquipmentCard({required this.profile});
  final EquipmentProfile profile;

  String get _subtitle {
    final plcs = profile.plcs;
    final devices = profile.devices;
    if (plcs.isEmpty && devices.length == 1) {
      final device = devices.first;
      final category = device.category;
      return '${device.host}${category == null ? '' : ' · $category'}';
    }
    final parts = <String>[
      if (plcs.length == 1)
        plcSummary(plcs.first)
      else if (plcs.length > 1)
        '${plcs.length} PLCs: ${plcs.map((p) => p.name).join(' · ')}',
      if (devices.isNotEmpty)
        '${devices.length} ${devices.length == 1 ? 'device' : 'devices'}',
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.zero,
        onTap: state.connecting
            ? null
            : () => connectAndOpen(context, state, profile),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: AppColors.accent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.zero,
                    ),
                    child: Icon(
                      profile.plcs.isEmpty && profile.devices.isNotEmpty
                          ? (profile.devices.first.kind == 'drive'
                                ? AdaptiveIcons.of(context).drive
                                : AdaptiveIcons.of(context).device)
                          : AdaptiveIcons.of(context).plc,
                      color: AppColors.accent,
                      size: 26,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          profile.name,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppColors.textSecondary,
                            fontFamily: AppFonts.mono,
                            fontFeatures: tabularFigures,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    AdaptiveIcons.of(context).chevronRight,
                    color: AppColors.textSecondary,
                  ),
                ],
              ),
              // Home shows status, not structure: attached devices live
              // on the Machine tab — only a device whose last known
              // state is a fault earns a red row here.
              _CardFaultRows(profile: profile),
            ],
          ),
        ),
      ),
    );
  }
}

/// Red rows under an equipment card, one per attached device whose last
/// known state is a fault — tap goes straight to its monitor. Healthy
/// devices stay off the home screen (they live on the Machine tab).
class _CardFaultRows extends StatefulWidget {
  const _CardFaultRows({required this.profile});

  final EquipmentProfile profile;

  @override
  State<_CardFaultRows> createState() => _CardFaultRowsState();
}

class _CardFaultRowsState extends State<_CardFaultRows> {
  @override
  void initState() {
    super.initState();
    SeenDeviceStore.instance.load();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: SeenDeviceStore.instance,
      builder: (context, _) {
        final rows = <Widget>[
          for (final device in widget.profile.devices)
            if (deviceFaultLabel(device) case final fault?)
              DeviceFaultRow(device: device, fault: fault),
        ];
        if (rows.isEmpty) return const SizedBox.shrink();
        return Column(children: rows);
      },
    );
  }
}

/// One attached device inside an equipment card: tap opens its monitor,
/// long-press (or the trailing dots) manages it.
class AttachedDeviceRow extends StatelessWidget {
  const AttachedDeviceRow({
    super.key,
    required this.profile,
    required this.device,
  });

  final EquipmentProfile profile;
  final EquipmentDevice device;

  void _actions(BuildContext context, AppState state) {
    final icons = AdaptiveIcons.of(context);
    showAdaptiveActions(
      context,
      title: device.name,
      actions: [
        AdaptiveAction(
          label: 'Open',
          icon: device.kind == 'drive' ? icons.drive : icons.device,
          onSelected: () => openEquipmentDevice(context, device),
        ),
        AdaptiveAction(
          label: 'Rename',
          icon: icons.edit,
          onSelected: () => showModalBottomSheet(
            context: context,
            isScrollControlled: true,
            backgroundColor: AppColors.surface,
            builder: (_) => RenameDeviceSheet(profile: profile, device: device),
          ),
        ),
        AdaptiveAction(
          label: 'Change card type',
          icon: icons.retake,
          onSelected: () => showModalBottomSheet(
            context: context,
            isScrollControlled: true,
            backgroundColor: AppColors.surface,
            builder: (_) => ChangeCardSheet(profile: profile, device: device),
          ),
        ),
        AdaptiveAction(
          label: 'Remove from equipment',
          icon: icons.delete,
          destructive: true,
          onSelected: () => state.removeDevice(profile, device),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final icons = AdaptiveIcons.of(context);
    final category = device.category;
    return InkWell(
      borderRadius: BorderRadius.zero,
      onTap: () => openEquipmentDevice(context, device),
      onLongPress: () => _actions(context, state),
      child: Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Row(
          children: [
            const SizedBox(width: 4),
            Icon(
              device.kind == 'drive' ? icons.drive : icons.device,
              size: 18,
              color: AppColors.accent,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    device.name,
                    style: const TextStyle(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 13.5,
                    ),
                  ),
                  Text(
                    '${device.host}${category == null ? '' : '  ·  $category'}',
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
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(icons.more, size: 16, color: AppColors.textSecondary),
              onPressed: () => _actions(context, state),
            ),
            Icon(icons.chevronRight, size: 16, color: AppColors.textSecondary),
          ],
        ),
      ),
    );
  }
}

/// Opens the connection form prefilled with [plc] — submit rewrites the
/// connection in place (same id), so widgets stay bound.
Future<void> showEditPlcSheet(
  BuildContext context,
  AppState state,
  EquipmentProfile profile,
  PlcConnection plc,
) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surface,
    builder: (_) => PlcFormSheet(
      title: 'Edit "${plc.name}"',
      initial: plc,
      onSubmit:
          (
            name,
            host,
            slot, {
            protocol = 'eip',
            port = 0,
            unitId = 1,
            gatewayKey,
          }) => state.updatePlcConnection(
            profile,
            plc,
            name: name,
            host: host,
            slot: slot,
            protocol: protocol,
            port: port,
            unitId: unitId,
            gatewayKey: gatewayKey,
          ),
    ),
  );
}

/// PLC list editor: tap a PLC to edit its connection; remove extra PLCs
/// (their widgets go too).
class ManagePlcsSheet extends StatelessWidget {
  const ManagePlcsSheet({super.key, required this.profile});
  final EquipmentProfile profile;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final icons = AdaptiveIcons.of(context);
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('PLCs in "${profile.name}"', style: AppText.heading),
          const SizedBox(height: 4),
          const Text(
            'Tap a PLC to edit its connection — the dashboard and panel '
            'keep working.',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 8),
          for (final plc in profile.plcs)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(icons.plc, color: AppColors.accent),
              title: Text(
                plc.name,
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                plcSummary(plc),
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontFamily: AppFonts.mono,
                  fontFeatures: tabularFigures,
                ),
              ),
              onTap: () {
                Navigator.pop(context);
                showEditPlcSheet(context, state, profile, plc);
              },
              trailing: profile.plcs.length > 1
                  ? IconButton(
                      tooltip: 'Remove PLC',
                      icon: Icon(icons.delete, color: AppColors.red),
                      onPressed: () => _confirmRemove(context, state, plc),
                    )
                  : null,
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Future<void> _confirmRemove(
    BuildContext context,
    AppState state,
    PlcConnection plc,
  ) async {
    final navigator = Navigator.of(context);
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Remove "${plc.name}"?',
      message:
          'Dashboard and panel widgets bound to this PLC will be '
          'removed as well.',
      confirmLabel: 'Remove',
    );
    if (!confirmed) return;
    await state.removePlc(profile, plc);
    navigator.pop();
  }
}

/// Values of one PLC's connection fields, shared by the Add-equipment
/// and Add-PLC sheets.
class _PlcFieldsController {
  _PlcFieldsController({
    String? protocol,
    int? port,
    String? host,
    int? slot,
    int? unitId,
    String? gatewayKey,
  }) : protocol = protocol ?? 'eip',
       lkOn = protocol == 'lkon' && (host ?? '').isNotEmpty
           ? LkOnChoice.saved(
               host: host!,
               port: port != null && port > 0 ? port : lkOnDefaultPort,
               gatewayKey: gatewayKey,
             )
           : null,
       host = TextEditingController(text: host ?? ''),
       slot = TextEditingController(text: '${slot ?? 0}'),
       unitId = TextEditingController(text: '${unitId ?? 1}'),
       port = TextEditingController(
         text: '${port != null && port > 0 ? port : _defaultPort(protocol)}',
       );

  String protocol;
  final TextEditingController host;
  final TextEditingController slot;
  final TextEditingController port;
  final TextEditingController unitId;

  /// The LK On source: a device picked from the network list, checked
  /// and signed in — instead of an IP address typed in.
  LkOnChoice? lkOn;

  static int _defaultPort(String? protocol) => switch (protocol) {
    'modbus' => 502,
    's7' => 102,
    'lkon' => lkOnDefaultPort,
    _ => 44818,
  };

  /// The address to save: the picked device for LK On, else the field.
  String get hostValue =>
      protocol == 'lkon' ? (lkOn?.host ?? '') : host.text.trim();

  /// The session-store key to save (LK On only).
  String? get gatewayKeyValue => protocol == 'lkon' ? lkOn?.gatewayKey : null;

  int get slotValue =>
      int.tryParse(slot.text.trim()) ?? (protocol == 's7' ? 1 : 0);

  int get portValue {
    if (protocol == 'lkon') {
      final picked = lkOn?.port ?? lkOnDefaultPort;
      return picked == lkOnDefaultPort ? 0 : picked;
    }
    final parsed = int.tryParse(port.text.trim());
    if (parsed == null || parsed == _defaultPort(protocol)) return 0;
    return parsed;
  }

  int get unitIdValue => int.tryParse(unitId.text.trim()) ?? 1;

  /// When the user switches protocol, refresh the port default (unless
  /// they typed a custom one) and the slot default for S7.
  void onProtocolChanged(String next) {
    final wasDefault = int.tryParse(port.text.trim()) == _defaultPort(protocol);
    protocol = next;
    if (wasDefault || port.text.trim().isEmpty) {
      port.text = '${_defaultPort(next)}';
    }
    if (next == 's7' && (slot.text.trim().isEmpty || slot.text.trim() == '0')) {
      slot.text = '1';
    }
  }

  void dispose() {
    host.dispose();
    slot.dispose();
    port.dispose();
    unitId.dispose();
  }
}

/// Protocol picker + IP + protocol-specific fields (CPU slot for
/// EtherNet/IP; rack/slot for S7; port and unit ID for Modbus). Lives
/// inside the parent's [Form], so its validators run with the submit.
class _PlcFields extends StatefulWidget {
  const _PlcFields({required this.controller, required this.localAddresses});

  final _PlcFieldsController controller;
  final List<String> localAddresses;

  @override
  State<_PlcFields> createState() => _PlcFieldsState();
}

class _PlcFieldsState extends State<_PlcFields> {
  @override
  Widget build(BuildContext context) {
    final fields = widget.controller;
    final protocol = fields.protocol;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'eip', label: Text('EtherNet/IP')),
              ButtonSegment(value: 'modbus', label: Text('Modbus')),
              ButtonSegment(value: 's7', label: Text('Siemens S7')),
              ButtonSegment(value: 'ab_slc', label: Text('SLC / MicroLogix')),
              ButtonSegment(value: 'ab_plc5', label: Text('PLC-5')),
              ButtonSegment(
                value: 'lkon',
                label: Text('LineKeeper device (LK On)'),
              ),
            ],
            selected: {protocol},
            onSelectionChanged: (s) =>
                setState(() => fields.onProtocolChanged(s.first)),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            switch (protocol) {
              'modbus' =>
                'Schneider, VFDs, energy meters, gateways — anything '
                    'speaking Modbus TCP. No tag names: points are '
                    'registers, named in the app.',
              's7' =>
                'Siemens S7-300/400, and S7-1200/1500 with PUT/GET '
                    'enabled and non-optimized DBs. Points are absolute '
                    'addresses (DB1.DBD4, M0.0), named in the app.',
              'ab_slc' =>
                'Allen-Bradley SLC-500 and MicroLogix on Ethernet. Data '
                    'files (N7, B3, T4, F8…) appear in the tag browser '
                    'automatically.',
              'ab_plc5' =>
                'Allen-Bradley PLC-5 on Ethernet — experimental, not yet '
                    'verified on real hardware. No discovery: points are '
                    'addresses like N7:0 or B3:0/5, named in the app.',
              'lkon' =>
                'Read the machine through a LineKeeper device on the '
                    'network instead of reaching the PLC directly. View '
                    'only unless the device has remote control set up: '
                    'commands then go through the device, behind its key '
                    'switch.',
              _ => 'Allen-Bradley CompactLogix / ControlLogix.',
            },
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 12,
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (protocol == 'lkon')
          LkOnSourceField(
            choice: fields.lkOn,
            onChanged: (choice) => setState(() => fields.lkOn = choice),
          )
        else ...[
          TextFormField(
            controller: fields.host,
            // The plain number pad on iOS has no "." key.
            keyboardType: TextInputType.url,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
            ],
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'IP address',
              helperText: 'e.g. 192.168.1.10',
            ),
            onChanged: (_) => setState(() {}),
            validator: (v) {
              final host = (v ?? '').trim();
              final ipPattern = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');
              if (!ipPattern.hasMatch(host)) {
                return 'Enter an IPv4 address like 192.168.1.10';
              }
              return null;
            },
          ),
          _SubnetHint(
            host: fields.host.text,
            localAddresses: widget.localAddresses,
          ),
          const SizedBox(height: 12),
          switch (protocol) {
            'eip' => TextFormField(
              controller: fields.slot,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'CPU slot',
                helperText: '0 for CompactLogix; chassis slot for ControlLogix',
              ),
              validator: _slotValidator,
            ),
            's7' => Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextFormField(
                    controller: fields.slot,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'CPU slot',
                      helperText: '1 for S7-1200/1500, 2 for S7-300',
                    ),
                    validator: _slotValidator,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: fields.port,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Port',
                      helperText: '102 unless changed',
                    ),
                    validator: _portValidator,
                  ),
                ),
              ],
            ),
            'ab_slc' || 'ab_plc5' => TextFormField(
              controller: fields.port,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Port',
                helperText: '44818 unless changed',
              ),
              validator: _portValidator,
            ),
            _ => Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextFormField(
                    controller: fields.port,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Port',
                      helperText: '502 unless changed',
                    ),
                    validator: _portValidator,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: fields.unitId,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Unit ID',
                      helperText: '1 for most devices',
                    ),
                    validator: (v) {
                      final unit = int.tryParse((v ?? '').trim());
                      if (unit == null || unit < 0 || unit > 255) {
                        return 'Unit ID 0–255';
                      }
                      return null;
                    },
                  ),
                ),
              ],
            ),
          },
        ],
      ],
    );
  }

  String? _slotValidator(String? v) {
    final slot = int.tryParse((v ?? '').trim());
    if (slot == null || slot < 0 || slot > 16) {
      return 'Slot must be a number from 0 to 16';
    }
    return null;
  }

  String? _portValidator(String? v) {
    final port = int.tryParse((v ?? '').trim());
    if (port == null || port < 1 || port > 65535) return 'Port 1–65535';
    return null;
  }
}

/// Amber note under an IP field when the typed address is outside the
/// range the scan can reach from this phone — the /22 around each local
/// address, the same window the network scan sweeps ([sameSweepWindow]).
/// Not a validation error: the PLC may still be reachable through NAT.
class _SubnetHint extends StatelessWidget {
  const _SubnetHint({required this.host, required this.localAddresses});

  final String host;
  final List<String> localAddresses;

  static String? _prefix(String address) =>
      RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(address)
      ? address.substring(0, address.lastIndexOf('.'))
      : null;

  @override
  Widget build(BuildContext context) {
    final typed = host.trim();
    final target = _prefix(typed);
    final local = localAddresses.map(_prefix).whereType<String>().toSet();
    if (target == null ||
        local.isEmpty ||
        localAddresses.any((a) => sameSweepWindow(a, typed))) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            AdaptiveIcons.of(context).warning,
            size: 15,
            color: AppColors.amber,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'Your phone is on ${local.first}.x, but $target.x looks like '
              'a different network. If the connection times out, join the '
              "machine's WiFi or double-check the address.",
              style: const TextStyle(fontSize: 12, color: AppColors.amber),
            ),
          ),
        ],
      ),
    );
  }
}

class _AddEquipmentSheet extends StatefulWidget {
  const _AddEquipmentSheet({
    this.initialName,
    this.initialHost,
    this.initialProtocol,
    this.initialPort,
    this.initialLkOn,
  });

  /// Prefilled when the controller was picked from a network scan.
  final String? initialName;
  final String? initialHost;
  final String? initialProtocol;
  final int? initialPort;

  /// The LK On source already chosen (and signed in) on the Devices
  /// screen.
  final LkOnChoice? initialLkOn;

  @override
  State<_AddEquipmentSheet> createState() => _AddEquipmentSheetState();
}

class _AddEquipmentSheetState extends State<_AddEquipmentSheet> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.initialName ?? '');
  final _plcName = TextEditingController(text: 'Main PLC');
  final _deviceName = TextEditingController();
  final _deviceHost = TextEditingController();
  late final _fields = _PlcFieldsController(
    protocol: widget.initialProtocol,
    port: widget.initialPort,
  );
  List<String> _localAddresses = const [];

  /// First member of the new equipment: a controller connection ('plc')
  /// or a monitored device card ('drive' | 'cip').
  String _memberKind = 'plc';
  String? _driveFamily;

  @override
  void initState() {
    super.initState();
    _fields.host.text = widget.initialHost ?? '';
    _fields.lkOn = widget.initialLkOn;
    if (widget.initialProtocol == 's7') _fields.slot.text = '1';
    localIpv4Addresses().then((addresses) {
      if (mounted) setState(() => _localAddresses = addresses);
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _plcName.dispose();
    _deviceName.dispose();
    _deviceHost.dispose();
    _fields.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final insets = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + insets),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Add equipment', style: AppText.heading),
              const SizedBox(height: 4),
              Text(
                _memberKind == 'plc'
                    ? 'A machine with one PLC to start — add more PLCs to it later.'
                    : 'A machine with one device card to start — add PLCs and more devices later.',
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                ),
              ),
              // Devices need a live monitor, which the web build lacks.
              if (supportsDeviceView) ...[
                const SizedBox(height: 14),
                const Text('DEVICE TYPE', style: AppText.labelSmall),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('PLC'),
                      selected: _memberKind == 'plc',
                      onSelected: (_) => setState(() => _memberKind = 'plc'),
                    ),
                    ChoiceChip(
                      label: const Text('AC drive'),
                      selected: _memberKind == 'drive',
                      onSelected: (_) => setState(() => _memberKind = 'drive'),
                    ),
                    ChoiceChip(
                      label: const Text('Device card'),
                      selected: _memberKind == 'cip',
                      onSelected: (_) => setState(() => _memberKind = 'cip'),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 16),
              TextFormField(
                controller: _name,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Equipment name',
                  helperText: 'e.g. Packaging line',
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Enter a name' : null,
              ),
              const SizedBox(height: 12),
              if (_memberKind == 'plc') ...[
                TextFormField(
                  controller: _plcName,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: 'PLC name',
                    helperText: 'e.g. Main PLC, Filler, Palletizer',
                  ),
                  validator: (v) => (v == null || v.trim().isEmpty)
                      ? 'Enter a PLC name'
                      : null,
                ),
                const SizedBox(height: 12),
                _PlcFields(
                  controller: _fields,
                  localAddresses: _localAddresses,
                ),
              ] else ...[
                TextFormField(
                  controller: _deviceName,
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: 'Device name',
                    helperText: _memberKind == 'drive'
                        ? 'e.g. Conveyor drive'
                        : 'e.g. Load cell',
                  ),
                  validator: (v) => (v == null || v.trim().isEmpty)
                      ? 'Give the device a name'
                      : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _deviceHost,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(labelText: 'IP address'),
                  validator: (v) {
                    final host = (v ?? '').trim();
                    if (!RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host)) {
                      return 'Enter an IPv4 address like 192.168.1.10';
                    }
                    return null;
                  },
                ),
                if (_memberKind == 'drive') ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (key, label) in _CardTypeControls.families)
                        ChoiceChip(
                          label: Text(label),
                          selected: _driveFamily == key,
                          onSelected: (_) => setState(() => _driveFamily = key),
                        ),
                    ],
                  ),
                ],
              ],
              const SizedBox(height: 20),
              FilledButton(
                onPressed: () async {
                  if (!_formKey.currentState!.validate()) return;
                  final navigator = Navigator.of(context);
                  if (_memberKind == 'plc') {
                    await state.addEquipment(
                      _name.text.trim(),
                      _plcName.text.trim(),
                      _fields.hostValue,
                      _fields.slotValue,
                      protocol: _fields.protocol,
                      port: _fields.portValue,
                      unitId: _fields.unitIdValue,
                      gatewayKey: _fields.gatewayKeyValue,
                    );
                  } else {
                    final profile = await state.addEquipmentShell(
                      _name.text.trim(),
                    );
                    await state.addDeviceToEquipment(
                      profile,
                      EquipmentDevice(
                        id: '',
                        name: _deviceName.text.trim(),
                        host: _deviceHost.text.trim(),
                        kind: _memberKind,
                        driveFamily: _memberKind == 'drive'
                            ? _driveFamily
                            : null,
                      ),
                    );
                  }
                  navigator.pop(true);
                },
                child: const Text('Save'),
              ),
              if (state.canUseProfileFiles) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(context).pop();
                    importProfile(context, state);
                  },
                  icon: Icon(AdaptiveIcons.of(context).importFile, size: 18),
                  label: const Text('Import from file'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Shared name/protocol/IP form used by "Add PLC" and "Edit connection".
class PlcFormSheet extends StatefulWidget {
  const PlcFormSheet({
    super.key,
    required this.title,
    required this.onSubmit,
    this.initial,
  });

  final String title;

  /// Prefills every field when editing an existing PLC's connection.
  final PlcConnection? initial;
  final Future<void> Function(
    String name,
    String host,
    int slot, {
    String protocol,
    int port,
    int unitId,
    String? gatewayKey,
  })
  onSubmit;

  @override
  State<PlcFormSheet> createState() => PlcFormSheetState();
}

class PlcFormSheetState extends State<PlcFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.initial?.name ?? '');
  late final _fields = _PlcFieldsController(
    protocol: widget.initial?.protocol,
    port: widget.initial?.port,
    host: widget.initial?.host,
    slot: widget.initial?.slot,
    unitId: widget.initial?.unitId,
    gatewayKey: widget.initial?.gatewayKey,
  );
  List<String> _localAddresses = const [];

  @override
  void initState() {
    super.initState();
    localIpv4Addresses().then((addresses) {
      if (mounted) setState(() => _localAddresses = addresses);
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _fields.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + insets),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.title, style: AppText.heading),
              const SizedBox(height: 16),
              TextFormField(
                controller: _name,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'PLC name',
                  helperText: 'e.g. Filler, Palletizer',
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Enter a PLC name' : null,
              ),
              const SizedBox(height: 12),
              _PlcFields(controller: _fields, localAddresses: _localAddresses),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: () async {
                  if (!_formKey.currentState!.validate()) return;
                  final navigator = Navigator.of(context);
                  await widget.onSubmit(
                    _name.text.trim(),
                    _fields.hostValue,
                    _fields.slotValue,
                    protocol: _fields.protocol,
                    port: _fields.portValue,
                    unitId: _fields.unitIdValue,
                    gatewayKey: _fields.gatewayKeyValue,
                  );
                  navigator.pop();
                },
                child: const Text('Save'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
