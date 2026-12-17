import 'package:flutter/material.dart';

import '../state/app_state.dart';
import '../state/diag_log.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import 'fault_lookup_screen.dart';

/// Session journal: connection events, tag writes and their outcomes,
/// scan summaries. Read-only view over [DiagLog]; the share button hands
/// the report to the system share sheet (mail, messengers, Files) — the
/// app never uploads anything by itself.
class DiagnosticsScreen extends StatelessWidget {
  const DiagnosticsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final icons = AdaptiveIcons.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('App journal'),
        actions: [
          IconButton(
            tooltip: 'Fault codes',
            icon: Icon(icons.warning),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const FaultLookupScreen()),
            ),
          ),
          if (state.canShareDiagnostics)
            // Builder: the share sheet needs the button's own rect as its
            // anchor (iOS rejects a zero origin; iPad points the popover).
            Builder(
              builder: (buttonContext) => IconButton(
                tooltip: 'Share report',
                icon: Icon(icons.share),
                onPressed: () {
                  final box = buttonContext.findRenderObject() as RenderBox?;
                  final origin = box == null
                      ? null
                      : box.localToGlobal(Offset.zero) & box.size;
                  state.shareDiagnostics(origin: origin);
                },
              ),
            ),
          IconButton(
            tooltip: 'Clear',
            icon: Icon(icons.delete),
            onPressed: DiagLog.instance.clear,
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: DiagLog.instance,
        builder: (context, _) {
          final entries = DiagLog.instance.entries;
          if (entries.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Nothing yet — connect to a PLC and the session journal '
                  'will fill in: connections, writes, scans.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ),
            );
          }
          // Newest first, so the line for the tap the user just made is
          // at the top when they open this screen right after a repro.
          return ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: entries.length,
            itemBuilder: (context, index) {
              final e = entries[entries.length - 1 - index];
              final bad =
                  e.message.contains('FAIL') ||
                  e.message.contains('DOWN') ||
                  e.message.contains('failed') ||
                  e.category == 'error';
              return Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 3,
                ),
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '${DiagLog.formatTime(e.time)} ',
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontFamily: AppFonts.mono,
                          fontFeatures: tabularFigures,
                        ),
                      ),
                      TextSpan(
                        text: '[${e.category}] ',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: bad ? AppColors.red : AppColors.textSecondary,
                        ),
                      ),
                      TextSpan(
                        text: e.message,
                        style: TextStyle(
                          color: bad ? AppColors.red : AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                  style: const TextStyle(fontSize: 12.5, height: 1.35),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
