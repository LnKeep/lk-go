import 'package:flutter/material.dart';

import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/gateway_flows.dart';
import 'alarms_screen.dart';
import 'dashboard_screen.dart';
import 'diagnostics_screen.dart';
import 'history_screen.dart';
import 'machine_screen.dart';
import 'panel_screen.dart';

/// Post-connect scaffold. Five tabs, one per question a mechanic asks:
/// Dashboard (what is happening), Panel (act), Alarms (what went
/// wrong), History (what happened before), Machine (what it is made of
/// and its management). Connection health lives in the app bar.
class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> with WidgetsBindingObserver {
  int _tab = 0;
  AppState? _state;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _state = AppScope.of(context);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The app going to background must never leave a hold-to-run bit set
    // (through an LK On device: `release` and the command socket closed;
    // control itself is kept), and buffered history should reach disk
    // before a possible kill.
    if (state != AppLifecycleState.resumed) {
      _state?.releaseAllHolds();
      _state?.flushHistory();
      _state?.pauseDeviceAlarms();
      _state?.pauseRemoteControl();
    } else {
      _state?.resumeDeviceAlarms();
      _state?.resumeRemoteControl();
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final profile = state.active;
    if (profile == null) {
      // Disconnected externally — fall back to the connect screen.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      });
      return const SizedBox.shrink();
    }

    if (state.panelMode) return _buildPanelMode(context, state);

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            _LinkDot(up: state.linkUp),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    profile.name,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (profile.plcs.length > 1)
                    Text(
                      '${profile.plcs.length} PLCs',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'App journal',
            icon: Icon(AdaptiveIcons.of(context).diagnostics),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const DiagnosticsScreen()),
            ),
          ),
          IconButton(
            tooltip: 'Panel mode',
            icon: Icon(AdaptiveIcons.of(context).panelMode),
            onPressed: () => _enterPanelMode(context, state),
          ),
          IconButton(
            tooltip: 'Disconnect',
            icon: Icon(AdaptiveIcons.of(context).disconnect),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      body: Column(
        children: [
          // Device-only machines have no PLC link to be "offline" about.
          if (profile.plcs.isNotEmpty && !state.linkUp)
            _OfflineStrip(state: state),
          // The banner is a shortcut to the Alarms tab, not on that tab
          // itself — there it would just duplicate the list below it.
          if (_tab != 2)
            _AlarmBanner(state: state, onOpen: () => setState(() => _tab = 2)),
          Expanded(
            child: IndexedStack(
              index: _tab,
              children: [
                const DashboardScreen(),
                const PanelScreen(),
                AlarmsScreen(embedded: true, tabVisible: _tab == 2),
                // Mounted only while open, so each visit re-reads the
                // history files instead of showing the connect-time state.
                if (_tab == 3)
                  const HistoryScreen()
                else
                  const SizedBox.shrink(),
                const MachineScreen(),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: AdaptiveBottomNav(
        selectedIndex: _tab,
        onSelected: (i) => setState(() => _tab = i),
        alarmCount: state.alarmCount,
      ),
    );
  }

  void _enterPanelMode(BuildContext context, AppState state) {
    state.setPanelMode(true);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Panel mode — long-press any empty spot to exit'),
        duration: Duration(seconds: 3),
      ),
    );
  }

  /// Kiosk: no bars, screen stays awake (see AppState), only a slim
  /// status strip. Shows the operator panel when it has controls, the
  /// dashboard otherwise. Long-press on any non-button spot exits —
  /// deliberate enough to survive gloves and accidental taps.
  Widget _buildPanelMode(BuildContext context, AppState state) {
    final hasPanel = state.active?.panel.isNotEmpty ?? false;
    return Scaffold(
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPress: () => state.setPanelMode(false),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Row(
                  children: [
                    _LinkDot(up: state.linkUp),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        state.active?.name ?? '',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (state.alarmCount > 0)
                      Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: Text(
                          '⚠ ${state.alarmCount}',
                          style: const TextStyle(
                            color: AppColors.red,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            fontFamily: AppFonts.mono,
                            fontFeatures: tabularFigures,
                          ),
                        ),
                      ),
                    if (!state.linkUp)
                      Text(
                        state.downPlcNames.length ==
                                (state.active?.plcs.length ?? 1)
                            ? 'NO LINK'
                            : 'NO LINK: '
                                  '${state.downPlcNames.join(", ").toUpperCase()}',
                        style: AppText.status.copyWith(
                          color: AppColors.red,
                          fontSize: 13,
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: hasPanel ? const PanelScreen() : const DashboardScreen(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Red strip over the tab content while any alarm is active — the way
/// a factory HMI keeps the alarm line always in sight. Tap opens the
/// Alarms screen.
/// Slim offline strip: one short line + Reconnect. The full error text
/// is long (subnet hints, PUT/GET guides) — it unfolds on tap instead
/// of eating half the screen.
class _OfflineStrip extends StatefulWidget {
  const _OfflineStrip({required this.state});

  final AppState state;

  @override
  State<_OfflineStrip> createState() => _OfflineStripState();
}

class _OfflineStripState extends State<_OfflineStrip> {
  bool _expanded = false;

  String get _shortLabel {
    final names = widget.state.downPlcNames;
    if (names.isEmpty) return 'Offline — connecting…';
    final signIn = widget.state.plcsNeedingSignIn;
    if (signIn.isNotEmpty) {
      final total = widget.state.active?.plcs.length ?? 1;
      return total == 1
          ? 'Sign in to the device'
          : 'Sign in: ${signIn.map((p) => p.name).join(', ')}';
    }
    final total = widget.state.active?.plcs.length ?? 1;
    if (total == 1) return 'PLC offline';
    return '${names.join(', ')} offline';
  }

  @override
  Widget build(BuildContext context) {
    final detail = widget.state.connectionError;
    return Material(
      color: AppColors.stopWash,
      shape: const Border(bottom: BorderSide(color: AppColors.border)),
      child: InkWell(
        onTap: detail == null
            ? null
            : () => setState(() => _expanded = !_expanded),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    AdaptiveIcons.of(context).linkOff,
                    color: AppColors.red,
                    size: 16,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _shortLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (detail != null)
                    Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      color: AppColors.textSecondary,
                      size: 18,
                    ),
                  // An LK On source whose token is missing or expired:
                  // the same sign-in sheet as the Devices screen, then
                  // an immediate reconnect.
                  if (widget.state.plcsNeedingSignIn.isNotEmpty)
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => signInToLkOnSource(
                        context,
                        widget.state,
                        widget.state.plcsNeedingSignIn.first,
                      ),
                      child: const Text('Sign in'),
                    ),
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () {
                      widget.state.retryConnections();
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Connecting…'),
                          duration: Duration(seconds: 2),
                        ),
                      );
                    },
                    child: const Text('Reconnect'),
                  ),
                ],
              ),
              if (_expanded && detail != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 12, 6),
                  child: Text(
                    detail,
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 12.5,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AlarmBanner extends StatelessWidget {
  const _AlarmBanner({required this.state, required this.onOpen});
  final AppState state;

  /// Switches the shell to the Alarms tab (no push — the tab bar stays).
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final active = state.activeAlarms;
    final total = state.alarmCount;
    if (total == 0) return const SizedBox.shrink();
    // The app's own alarm words come first; alarms that are only on the
    // device are named as such.
    final device = state.deviceAlarmHeadline;
    final first = active.isNotEmpty
        ? state.alarmEntryText(active.first)
        : device?.title ?? 'Alarm on the device';
    final text = total == 1
        ? (active.isEmpty ? 'On the device: $first' : first)
        : '$total alarms — $first…';
    return Material(
      color: AppColors.stopWash,
      shape: const Border(bottom: BorderSide(color: AppColors.border)),
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              const Icon(
                Icons.warning_amber_rounded,
                size: 18,
                color: AppColors.red,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Icon(
                AdaptiveIcons.of(context).chevronRight,
                size: 18,
                color: AppColors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LinkDot extends StatelessWidget {
  const _LinkDot({required this.up});
  final bool up;

  @override
  Widget build(BuildContext context) {
    final color = up ? AppColors.green : AppColors.red;
    return Semantics(
      label: up ? 'Connected' : 'Disconnected',
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: 10,
        height: 10,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color,
          boxShadow: [
            BoxShadow(color: color.withValues(alpha: 0.14), spreadRadius: 3),
            BoxShadow(color: color.withValues(alpha: 0.7), blurRadius: 14),
          ],
        ),
      ),
    );
  }
}
