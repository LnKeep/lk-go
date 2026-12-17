import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:nsd/nsd.dart' as nsd;
import 'package:url_launcher/url_launcher.dart';

import '../model/models.dart';
import '../share/gateway_devices.dart';
import '../share/gateway_search.dart';
import '../share/gateway_sync.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../util/product_links.dart';
import '../widgets/adaptive.dart';
import '../widgets/gateway_flows.dart';
import '../widgets/lkon_source.dart';
import '../widgets/logic_tag_prompt.dart';
import 'connect_screen.dart';
import 'logic_screen.dart';

/// LineKeeper gateways on the local network: discovered via mDNS
/// (_linekeeper._tcp) plus manually added addresses — industrial WiFi
/// often blocks multicast, and the Android emulator NATs it away.
class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key});

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _GatewayInfo {
  _GatewayInfo.discovered(nsd.Service service)
    : _service = service,
      _manualTarget = null,
      swept = false;

  _GatewayInfo.manual(GatewayTarget target)
    : _service = null,
      _manualTarget = target,
      swept = false;

  /// Found by the search by address: listed like a device added by
  /// address, but not saved — the next search finds it again, at
  /// whatever address it has by then.
  _GatewayInfo.swept(GatewayTarget target)
    : _service = null,
      _manualTarget = target,
      swept = true;

  final nsd.Service? _service;
  final GatewayTarget? _manualTarget;
  final bool swept;
  Map<String, dynamic>? health;
  bool unreachable = false;

  bool get manual => _manualTarget != null;

  String _txt(String key) {
    final raw = _service?.txt?[key];
    return raw == null ? '' : utf8.decode(raw, allowMalformed: true);
  }

  bool get isScreen => _txt('model') == 'screen';

  String get modelLabel => manual
      ? _manualTarget!.label
      : (isScreen ? 'LineKeeper Screen' : 'LineKeeper Box');

  /// Numeric address when resolved (reliable everywhere); host name as a
  /// fallback — Android cannot always resolve .local through the system
  /// resolver.
  String get host {
    if (manual) return _manualTarget!.host;
    final addrs = _service?.addresses;
    if (addrs != null && addrs.isNotEmpty) {
      final v4 = addrs.where((a) => a.type == InternetAddressType.IPv4);
      return (v4.isNotEmpty ? v4.first : addrs.first).address;
    }
    return _service?.host ?? '';
  }

  int get port => manual ? _manualTarget!.port : (_service?.port ?? 5000);

  Uri get appUrl => Uri.parse('http://$host:$port/');

  String get key =>
      manual ? _manualTarget!.serviceKey : '${_service?.name}@$host:$port';

  /// Session-store key: the service name survives DHCP address changes.
  String get serviceKey =>
      manual ? _manualTarget!.serviceKey : (_service?.name ?? key);

  /// The id the device reported in `/api/health` (null before the first
  /// answer, or on software that predates it).
  String? get deviceId {
    final id = health?['device_id'];
    return id is String && id.isNotEmpty ? id : null;
  }

  /// Carries the [deviceId] so sign-in and sign-out also reach the
  /// `device:<device_id>` key the LK On sources use.
  GatewayTarget get target => manual
      ? _manualTarget!.withDeviceId(deviceId)
      : GatewayTarget(
          label: modelLabel,
          host: host,
          port: port,
          serviceKey: serviceKey,
          isScreen: isScreen,
          deviceId: deviceId,
        );
}

class _DevicesScreenState extends State<DevicesScreen> {
  nsd.Discovery? _discovery;
  final Map<String, _GatewayInfo> _devices = {};
  final GatewaySessionStore _sessions = GatewaySessionStore();
  final ManualDeviceStore _manualStore = ManualDeviceStore();
  final Map<String, GatewaySession> _sessionCache = {};
  final Set<String> _busy = {};
  Timer? _pollTimer;
  Timer? _searchTimer;
  StreamSubscription<GatewayTarget>? _search;
  String? _error;

  @override
  void initState() {
    super.initState();
    _start();
  }

  /// The device's stored session: under its service key, else under its
  /// device id (signed in through an LK On source).
  Future<GatewaySession?> _readSession(_GatewayInfo info) async {
    final session = await _sessions.read(info.serviceKey);
    if (session != null) return session;
    final id = info.deviceId;
    return id == null ? null : _sessions.read(gatewayDeviceKey(id));
  }

  Future<void> _loadSession(_GatewayInfo info) async {
    final session = await _readSession(info);
    if (!mounted || session == null) return;
    setState(() => _sessionCache[info.serviceKey] = session);
  }

  Future<void> _signIn(_GatewayInfo info) async {
    final session = await showGatewaySignIn(context, info.target);
    if (session == null || !mounted) return;
    setState(() => _sessionCache[info.serviceKey] = session);
  }

  Future<void> _signOut(_GatewayInfo info) async {
    // One session per device: signing out drops it under every key.
    await _sessions.clearAll(info.target.sessionKeys);
    if (!mounted) return;
    setState(() => _sessionCache.remove(info.serviceKey));
  }

  Future<void> _dropExpired(_GatewayInfo info, Object error) async {
    await _sessions.clearAll(info.target.sessionKeys);
    if (!mounted) return;
    setState(() => _sessionCache.remove(info.serviceKey));
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('$error Sign in again.')));
  }

  Future<void> _runBusy(
    _GatewayInfo info,
    Future<void> Function() action,
  ) async {
    setState(() => _busy.add(info.serviceKey));
    try {
      await action();
    } on GatewayAuthException catch (e) {
      await _dropExpired(info, e);
    } on GatewayException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busy.remove(info.serviceKey));
    }
  }

  Future<void> _copyFromDevice(_GatewayInfo info) => _runBusy(info, () async {
    final session = _sessionCache[info.serviceKey]!;
    final state = AppScope.of(context);
    final (profile, report) = await gatewayPull(
      info.host,
      info.port,
      session,
      deviceLabel: info.modelLabel,
    );
    if (report.transferred == 0) {
      throw GatewayException(
        report.skipped.isEmpty
            ? 'The device has no dashboards yet.'
            : 'Nothing transferable: every widget was skipped '
                  '(${report.skippedSummary}).',
      );
    }
    final added = await state.addAssembledProfile(profile);
    if (!mounted) return;
    await showGatewayReport(
      context,
      title: 'Copied to this phone',
      body:
          'Equipment "${added.name}": ${report.transferred} widgets on '
          '${report.detail}.'
          '${report.skipped.isEmpty ? '' : '\nSkipped (no phone equivalent): ${report.skippedSummary}.'}'
          '${report.warnings.isEmpty ? '' : '\n\n${report.warnings.join('\n')}'}',
    );
  });

  Future<void> _sendToDevice(_GatewayInfo info) async {
    final state = AppScope.of(context);
    final candidates = state.profiles.where((p) => !p.isDemo).toList();
    if (candidates.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No equipment profiles to send yet.')),
      );
      return;
    }
    EquipmentProfile? chosen;
    await showAdaptiveActions(
      context,
      title: 'Send to ${info.modelLabel}',
      actions: [
        for (final p in candidates)
          AdaptiveAction(
            label: p.name,
            icon: AdaptiveIcons.of(context).equipment,
            onSelected: () => chosen = p,
          ),
      ],
    );
    final profile = chosen;
    if (profile == null || !mounted) return;
    await sendProfileToGateway(context, info.target, profile);
    // The flow may have re-signed-in or dropped the session — refresh.
    await _loadSession(info);
  }

  /// "Why is it off?": pick a tag, then read the device's explanation of
  /// it. Free for both roles — the device lets an operator read it.
  Future<void> _whyIsItOff(_GatewayInfo info) async {
    final session = _sessionCache[info.serviceKey];
    if (session == null) return;
    final tag = await showLogicTagPrompt(context, info.target, session);
    if (tag == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            LogicScreen(target: info.target, session: session, tag: tag),
      ),
    );
    // The screen may have dropped an expired token or signed in again.
    await _syncSession(info);
  }

  Future<void> _syncSession(_GatewayInfo info) async {
    final session = await _readSession(info);
    if (!mounted) return;
    setState(() {
      if (session == null) {
        _sessionCache.remove(info.serviceKey);
      } else {
        _sessionCache[info.serviceKey] = session;
      }
    });
  }

  /// The equipment on the home screen that reads its machine through
  /// [info]: matched by the device id, else by the saved address.
  EquipmentProfile? _homeEquipmentOf(_GatewayInfo info) {
    final id = info.deviceId;
    final key = id == null ? null : gatewayDeviceKey(id);
    for (final profile in AppScope.of(context).profiles) {
      for (final plc in profile.plcs) {
        if (!plc.isLkOn) continue;
        final sameDevice = plc.gatewayKey != null
            ? plc.gatewayKey == key
            : plc.host == info.host &&
                  (plc.port > 0 ? plc.port : lkOnDefaultPort) == info.port;
        if (sameDevice) return profile;
      }
    }
    return null;
  }

  /// Adds the machine behind [info] to the home screen: health check,
  /// sign-in when there is none, then the Add equipment form with this
  /// device as its data source. A device listed here is not on the home
  /// screen by itself — the home screen lists equipment.
  Future<void> _addToHome(_GatewayInfo info) => _runBusy(info, () async {
    final LkOnChoice? source;
    try {
      source = await connectLkOnTarget(context, info.target);
    } on TimeoutException {
      throw GatewayException('The device did not answer in time.');
    }
    // The flow may have signed in — the card shows it either way.
    await _syncSession(info);
    if (source == null || !mounted) return;
    final saved = await showAddLkOnEquipmentSheet(context, source);
    if (saved && mounted) Navigator.of(context).pop();
  });

  Future<void> _addManualDevice() async {
    final target = await showModalBottomSheet<GatewayTarget>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      builder: (_) => _AddDeviceSheet(store: _manualStore),
    );
    if (target == null || !mounted) return;
    final info = _GatewayInfo.manual(target);
    setState(() => _devices[info.key] = info);
    unawaited(_loadSession(info));
    unawaited(_poll(info));
  }

  Future<void> _removeManualDevice(_GatewayInfo info) async {
    await _manualStore.remove(info.target);
    if (!mounted) return;
    setState(() => _devices.remove(info.key));
  }

  Future<void> _start() async {
    final manual = await _manualStore.all();
    if (mounted && manual.isNotEmpty) {
      setState(() {
        for (final target in manual) {
          final info = _GatewayInfo.manual(target);
          _devices[info.key] = info;
          unawaited(_loadSession(info));
        }
      });
    }
    _pollTimer = Timer.periodic(const Duration(seconds: 7), (_) => _pollAll());
    _pollAll();
    _searchTimer = Timer(gatewaySearchDelay, _searchByAddress);

    try {
      final discovery = await nsd.startDiscovery(
        '_linekeeper._tcp',
        ipLookupType: nsd.IpLookupType.any,
      );
      discovery.addServiceListener((service, status) {
        if (!mounted) return;
        final info = _GatewayInfo.discovered(service);
        setState(() {
          if (status == nsd.ServiceStatus.found) {
            _devices[info.key] = info;
          } else {
            _devices.remove(info.key);
          }
        });
        if (status == nsd.ServiceStatus.found) _loadSession(info);
        _pollAll();
      });
      _discovery = discovery;
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
      // No browse at all: nothing to wait for.
      _searchByAddress();
    }
  }

  /// The search by address, once per visit and only while the mDNS
  /// browse has found nothing: on a network that blocks multicast the
  /// browse stays silent for good.
  void _searchByAddress() {
    _searchTimer?.cancel();
    if (!mounted || _search != null) return;
    if (_devices.values.any((d) => !d.manual)) return;
    _search = searchGatewaysByAddress().listen((target) {
      if (!mounted) return;
      final listed = _devices.values.any(
        (d) =>
            (d.host == target.host && d.port == target.port) ||
            (target.deviceId != null && d.deviceId == target.deviceId),
      );
      if (listed) return;
      final info = _GatewayInfo.swept(target);
      setState(() => _devices[info.key] = info);
      unawaited(_loadSession(info));
      unawaited(_poll(info));
    });
  }

  Future<void> _pollAll() async {
    for (final info in List.of(_devices.values)) {
      unawaited(_poll(info));
    }
  }

  Future<void> _poll(_GatewayInfo info) async {
    final health = await fetchGatewayHealth(info.host, info.port);
    if (!mounted) return;
    setState(() {
      info.health = health;
      info.unreachable = health == null;
    });
    // The id only arrives with the health answer: a sign-in made through
    // an LK On source is stored under it.
    if (_sessionCache[info.serviceKey] == null && info.deviceId != null) {
      unawaited(_loadSession(info));
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _searchTimer?.cancel();
    unawaited(_search?.cancel());
    final d = _discovery;
    if (d != null) unawaited(nsd.stopDiscovery(d));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A discovered device wins over a manual entry with the same address.
    final discoveredAddresses = {
      for (final d in _devices.values)
        if (!d.manual) '${d.host}:${d.port}',
    };
    final devices =
        _devices.values
            .where(
              (d) =>
                  !d.manual ||
                  !discoveredAddresses.contains('${d.host}:${d.port}'),
            )
            .toList()
          ..sort((a, b) => a.modelLabel.compareTo(b.modelLabel));

    return Scaffold(
      appBar: AppBar(
        title: const Text('LineKeeper devices'),
        actions: [
          IconButton(
            tooltip: 'Add device by address',
            icon: Icon(AdaptiveIcons.of(context).add),
            onPressed: _addManualDevice,
          ),
        ],
      ),
      body: devices.isEmpty
          ? _EmptyState(error: _error, onAddManual: _addManualDevice)
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                for (final d in devices)
                  _DeviceCard(
                    info: d,
                    session: _sessionCache[d.serviceKey],
                    busy: _busy.contains(d.serviceKey),
                    onSignIn: () => _signIn(d),
                    onSignOut: () => _signOut(d),
                    onCopyFrom: () => _copyFromDevice(d),
                    onSendTo: () => _sendToDevice(d),
                    onWhy: () => _whyIsItOff(d),
                    homeEquipment: _homeEquipmentOf(d)?.name,
                    onAddToHome: () => _addToHome(d),
                    onRemove: d.manual && !d.swept
                        ? () => _removeManualDevice(d)
                        : null,
                  ),
              ],
            ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({this.error, required this.onAddManual});

  final String? error;
  final VoidCallback onAddManual;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (error == null) ...[
              const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator.adaptive(strokeWidth: 2.4),
              ),
              const SizedBox(height: 16),
            ],
            Text(
              error == null
                  ? 'Looking for LineKeeper devices…'
                  : 'Device search is unavailable: $error',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'The phone must be on the same WiFi network as the device. '
              'If the network blocks discovery, add the device by its '
              'address instead.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: onAddManual,
              icon: Icon(AdaptiveIcons.of(context).add, size: 18),
              label: const Text('Add device by address'),
            ),
            // No panel/kiosk mode here, and nothing over the content: one
            // quiet card under the empty state.
            if (!AppScope.of(context).panelMode) ...[
              const SizedBox(height: 28),
              const _LkOnCard(),
            ],
          ],
        ),
      ),
    );
  }
}

/// Shown only while no LineKeeper device is found: what LK On is, and one
/// text button to its page in the browser.
class _LkOnCard extends StatelessWidget {
  const _LkOnCard();

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: SizedBox(
        width: double.infinity,
        child: Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(lkOnName, style: AppText.label),
                const SizedBox(height: 6),
                const Text(
                  lkOnLine,
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13,
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () => openProductPage(lkOnUrl),
                    icon: Icon(
                      AdaptiveIcons.of(context).openInBrowser,
                      size: 18,
                    ),
                    label: const Text('About LK On'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Address form for networks without working mDNS.
class _AddDeviceSheet extends StatefulWidget {
  const _AddDeviceSheet({required this.store});

  final ManualDeviceStore store;

  @override
  State<_AddDeviceSheet> createState() => _AddDeviceSheetState();
}

class _AddDeviceSheetState extends State<_AddDeviceSheet> {
  final TextEditingController _address = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final parsed = parseGatewayAddress(_address.text);
    if (parsed == null) {
      setState(
        () => _error = 'Enter an address like lk.local or 192.168.1.38:5000.',
      );
      return;
    }
    final (host, port) = parsed;
    final target = await widget.store.add(host, port);
    if (mounted) Navigator.pop(context, target);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 18,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Add device by address',
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'For networks where device discovery is blocked. The device '
            'name is on its screen or sticker — lk.local — or use its IP '
            'address.',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _address,
            autofocus: true,
            autocorrect: false,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Device address',
              hintText: 'lk.local or 192.168.1.38:5000',
            ),
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              _error!,
              style: const TextStyle(color: AppColors.red, fontSize: 13),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton(onPressed: _submit, child: const Text('Add device')),
        ],
      ),
    );
  }
}

class _DeviceCard extends StatelessWidget {
  const _DeviceCard({
    required this.info,
    required this.session,
    required this.busy,
    required this.onSignIn,
    required this.onSignOut,
    required this.onCopyFrom,
    required this.onSendTo,
    required this.onWhy,
    required this.homeEquipment,
    required this.onAddToHome,
    this.onRemove,
  });

  final _GatewayInfo info;
  final GatewaySession? session;
  final bool busy;
  final VoidCallback onSignIn;
  final VoidCallback onSignOut;
  final VoidCallback onCopyFrom;
  final VoidCallback onSendTo;
  final VoidCallback onWhy;

  /// Name of the equipment on the home screen that reads through this
  /// device; null when there is none yet.
  final String? homeEquipment;
  final VoidCallback onAddToHome;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final icons = AdaptiveIcons.of(context);
    final health = info.health;
    final plcStatus =
        (health?['plc'] as Map<String, dynamic>?)?['status'] as String?;
    final collector =
        (health?['collector'] as Map<String, dynamic>?)?['running'] == true;
    final disk = health?['disk'] as Map<String, dynamic>?;
    final version = health?['version'] as String?;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  info.isScreen ? icons.screenDevice : icons.boxDevice,
                  color: AppColors.accent,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        info.modelLabel,
                        style: const TextStyle(
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '${info.host}:${info.port}',
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                ),
                _StatusChip(
                  label: info.unreachable
                      ? 'offline'
                      : (health == null ? '…' : 'online'),
                  color: info.unreachable
                      ? AppColors.red
                      : (health == null
                            ? AppColors.textSecondary
                            : AppColors.green),
                ),
                if (onRemove != null)
                  IconButton(
                    tooltip: 'Remove this device',
                    iconSize: 17,
                    color: AppColors.textSecondary,
                    onPressed: onRemove,
                    icon: Icon(icons.delete),
                  ),
              ],
            ),
            if (health != null) ...[
              const SizedBox(height: 12),
              _InfoRow(
                label: 'PLC',
                value: plcStatus ?? 'unknown',
                good: plcStatus == 'connected',
              ),
              _InfoRow(
                label: 'Collector',
                value: collector ? 'running' : 'stopped',
                good: collector,
              ),
              if (disk != null)
                _InfoRow(
                  label: 'Disk free',
                  value: '${disk['free_gb']} GB (${disk['free_pct']}%)',
                  good: (disk['free_pct'] as num? ?? 100) > 10,
                ),
              if (version != null)
                _InfoRow(label: 'Version', value: version, good: true),
              const SizedBox(height: 10),
              if (homeEquipment != null)
                Text(
                  'On the home screen as "$homeEquipment"',
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12.5,
                  ),
                )
              else
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: busy ? null : onAddToHome,
                    icon: Icon(icons.add, size: 18),
                    label: const Text('Add to home screen'),
                  ),
                ),
            ],
            const SizedBox(height: 10),
            if (session == null)
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Sign in to copy dashboards',
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: info.unreachable ? null : onSignIn,
                    child: const Text('Sign in'),
                  ),
                ],
              )
            else
              Wrap(
                spacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    gatewayRoleLabel(session!.role),
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 12.5,
                    ),
                  ),
                  TextButton(
                    onPressed: busy ? null : onWhy,
                    child: const Text('Why is it off?'),
                  ),
                  TextButton(
                    onPressed: busy ? null : onCopyFrom,
                    child: const Text('Copy dashboards'),
                  ),
                  TextButton(
                    onPressed: busy || session!.role != 'engineer'
                        ? null
                        : onSendTo,
                    child: const Text('Send…'),
                  ),
                  IconButton(
                    tooltip: 'Sign out',
                    iconSize: 17,
                    color: AppColors.textSecondary,
                    onPressed: busy ? null : onSignOut,
                    icon: Icon(AdaptiveIcons.of(context).disconnect),
                  ),
                ],
              ),
            if (busy) const LinearProgressIndicator(minHeight: 2),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => launchUrl(
                  info.appUrl,
                  mode: LaunchMode.externalApplication,
                ),
                icon: Icon(icons.openInBrowser, size: 18),
                label: const Text('Open in browser'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.zero,
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value, this.good});

  final String label;
  final String value;
  final bool? good;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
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
              style: TextStyle(
                color: good == null
                    ? AppColors.textPrimary
                    : (good! ? AppColors.green : AppColors.amber),
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
