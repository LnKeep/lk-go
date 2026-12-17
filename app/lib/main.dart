import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'model/models.dart';
import 'screens/connect_screen.dart';
import 'share/import_link.dart';
import 'share/link_codec.dart';
import 'state/app_state.dart';
import 'state/crash_log.dart';
import 'state/diag_log.dart';
import 'theme.dart';
import 'widgets/adaptive.dart';

/// Build-time switch for screenshots/demos: connects to the Demo PLC on
/// launch. Enable with: flutter build/run --dart-define=AUTO_DEMO=true
const bool kAutoDemo = bool.fromEnvironment('AUTO_DEMO');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Journal uncaught errors and keep running where possible; the report
  // shows as a banner on the next launch.
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    CrashLog.record(details.exception, details.stack);
    DiagLog.instance.add('error', details.exception.toString());
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    CrashLog.record(error, stack);
    DiagLog.instance.add('error', error.toString());
    return true;
  };
  final state = AppState();
  state.load();
  runApp(PlcDashboardApp(state: state));
}

class PlcDashboardApp extends StatefulWidget {
  const PlcDashboardApp({super.key, required this.state});

  final AppState state;

  @override
  State<PlcDashboardApp> createState() => _PlcDashboardAppState();
}

class _PlcDashboardAppState extends State<PlcDashboardApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  final _messengerKey = GlobalKey<ScaffoldMessengerState>();

  @override
  void initState() {
    super.initState();
    if (!kIsWeb) {
      ImportLinks.listen(_handleLink);
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final url = await ImportLinks.initialLink();
        if (url != null && mounted) await _handleLink(url);
      });
    }
  }

  /// A machine profile arrived as a link (QR from the site converter, or
  /// a shared URL): confirm, then add it next to the existing equipment.
  Future<void> _handleLink(String url) async {
    final context = _navigatorKey.currentContext;
    if (context == null) return;
    final String? json;
    try {
      json = profileJsonFromLink(url);
      if (json == null) return; // not an import link — nothing to do
      final peek = profileFromShareJson(json);
      final widgetCount = peek.panel.length + peek.widgets.length;
      final ok = await showAdaptiveConfirm(
        context,
        title: 'Import "${peek.name}"?',
        message:
            'A machine profile with $widgetCount widgets. You will pick the '
            'PLC address on the equipment card after import.',
        confirmLabel: 'Import',
        destructive: false,
      );
      if (!ok || !mounted) return;
      final imported = await widget.state.importProfileFromText(json);
      _messengerKey.currentState?.showSnackBar(
        SnackBar(content: Text('Imported "${imported.name}"')),
      );
    } on FormatException catch (error) {
      _messengerKey.currentState?.showSnackBar(
        SnackBar(content: Text(error.message)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: widget.state,
      child: MaterialApp(
        title: 'LineKeeper',
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(),
        navigatorKey: _navigatorKey,
        scaffoldMessengerKey: _messengerKey,
        home: kAutoDemo ? const _AutoDemoLauncher() : const ConnectScreen(),
      ),
    );
  }
}

class _AutoDemoLauncher extends StatefulWidget {
  const _AutoDemoLauncher();

  @override
  State<_AutoDemoLauncher> createState() => _AutoDemoLauncherState();
}

class _AutoDemoLauncherState extends State<_AutoDemoLauncher> {
  bool _started = false;

  @override
  Widget build(BuildContext context) {
    if (!_started) {
      _started = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _start());
    }
    return const ConnectScreen();
  }

  Future<void> _start() async {
    final state = AppScope.of(context);
    while (mounted && state.profiles.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (!mounted) return;
    final demo = state.profiles.firstWhere((p) => p.isDemo);
    await connectAndOpen(context, state, demo);
  }
}
