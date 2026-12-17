/// Paywall for the one-time LineKeeper Pro purchase (tag writes +
/// machine history). Shown the first time a locked user taps any write
/// control on a real controller, from the locked History tab, and from
/// the lock button on the equipment screen (purchase and restore must be
/// reachable without a PLC connection).
library;

import 'package:flutter/material.dart';

import '../state/pro_unlock.dart';
import '../theme.dart';

/// Shows the Pro sheet and returns when it closes. Whether the user
/// actually bought is read from [unlock.unlocked] afterwards.
///
/// [fromHome] — opened from the equipment screen rather than a blocked
/// feature: an already-owned purchase renders as a confirmation instead
/// of the sheet dismissing itself.
Future<void> showProSheet(
  BuildContext context,
  ProUnlock unlock, {
  bool fromHome = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    isScrollControlled: true,
    builder: (context) => _ProSheet(unlock: unlock, fromHome: fromHome),
  );
}

class _ProSheet extends StatelessWidget {
  const _ProSheet({required this.unlock, required this.fromHome});

  final ProUnlock unlock;
  final bool fromHome;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: unlock,
      builder: (context, _) {
        if (unlock.unlocked && fromHome) {
          return const _OwnedState();
        }
        // Close by itself the moment the entitlement lands.
        if (unlock.unlocked) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted && Navigator.canPop(context)) {
              Navigator.pop(context);
            }
          });
        }
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              left: 24,
              right: 24,
              top: 20,
              bottom: 20 + MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.lock_open, size: 40, color: AppColors.accent),
                const SizedBox(height: 12),
                Text(
                  'Unlock LineKeeper Pro',
                  textAlign: TextAlign.center,
                  style: AppText.heading.copyWith(fontSize: 22),
                ),
                const SizedBox(height: 10),
                const Text(
                  'One-time purchase — no subscription. '
                  'Pro unlocks, on all your machines:',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 14,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 12),
                const _FeatureRow(
                  icon: Icons.edit_outlined,
                  text:
                      'Tag writes — setpoints, switches, pulse, hold-to-run '
                      'and latch buttons on real controllers.',
                ),
                const SizedBox(height: 8),
                const _FeatureRow(
                  icon: Icons.history,
                  text:
                      'Machine history — a parameter snapshot taken at first '
                      'connection, and every value change of your dashboard '
                      'tags, saved on this phone.',
                ),
                const SizedBox(height: 12),
                const Text(
                  'Browsing tags, dashboards and live values stay free. '
                  'The demo line includes every Pro feature to try.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 14,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 18),
                if (unlock.error != null) ...[
                  Text(
                    unlock.error!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.red, fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                ] else if (unlock.restoreFoundNothing) ...[
                  const Text(
                    'No previous purchase was found for this Apple ID.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                FilledButton(
                  onPressed: unlock.busy ? null : unlock.buy,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: unlock.busy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(
                          unlock.price == null
                              ? 'Unlock Pro'
                              : 'Unlock Pro — ${unlock.price}',
                          style: const TextStyle(fontSize: 16),
                        ),
                ),
                TextButton(
                  onPressed: unlock.busy ? null : unlock.restore,
                  child: const Text('Restore purchase'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _FeatureRow extends StatelessWidget {
  const _FeatureRow({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: AppColors.accent),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              color: AppColors.textPrimary,
              fontSize: 14,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }
}

/// Shown from the equipment screen when the purchase is already owned.
class _OwnedState extends StatelessWidget {
  const _OwnedState();

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Icon(Icons.check_circle, size: 40, color: AppColors.green),
            const SizedBox(height: 12),
            Text(
              'LineKeeper Pro is unlocked',
              textAlign: TextAlign.center,
              style: AppText.heading.copyWith(fontSize: 22),
            ),
            const SizedBox(height: 10),
            const Text(
              'Tag writes and machine history are enabled on real '
              'controllers, on all your machines.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppColors.textSecondary,
                fontSize: 14,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 18),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: const Text('Close', style: TextStyle(fontSize: 16)),
            ),
          ],
        ),
      ),
    );
  }
}
