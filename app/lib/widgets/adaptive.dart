import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../theme.dart';

/// Platform-native chrome: Cupertino on Apple platforms, Material
/// elsewhere. All new dialogs, nav bars and icons go through here.
bool isCupertino(BuildContext context) {
  final platform = Theme.of(context).platform;
  return platform == TargetPlatform.iOS || platform == TargetPlatform.macOS;
}

/// SF-Symbols-style icons on Apple platforms, Material icons elsewhere.
class AdaptiveIcons {
  AdaptiveIcons._(this._cupertino);
  final bool _cupertino;

  static AdaptiveIcons of(BuildContext context) =>
      AdaptiveIcons._(isCupertino(context));

  IconData get add => _cupertino ? CupertinoIcons.add : Icons.add;
  IconData get edit => _cupertino ? CupertinoIcons.pencil : Icons.edit;
  IconData get chevronRight =>
      _cupertino ? CupertinoIcons.chevron_right : Icons.chevron_right;
  IconData get disconnect =>
      _cupertino ? CupertinoIcons.power : Icons.power_settings_new;
  IconData get search => _cupertino ? CupertinoIcons.search : Icons.search;
  IconData get dashboard =>
      _cupertino ? CupertinoIcons.square_grid_2x2 : Icons.dashboard_outlined;
  IconData get dashboardSelected =>
      _cupertino ? CupertinoIcons.square_grid_2x2_fill : Icons.dashboard;
  IconData get tags =>
      _cupertino ? CupertinoIcons.list_bullet : Icons.data_object_outlined;
  IconData get tagsSelected =>
      _cupertino ? CupertinoIcons.list_bullet_indent : Icons.data_object;
  IconData get plc => _cupertino ? CupertinoIcons.cube_box : Icons.memory;
  IconData get drive =>
      _cupertino ? CupertinoIcons.speedometer : Icons.speed_outlined;
  IconData get device =>
      _cupertino ? CupertinoIcons.dot_radiowaves_left_right : Icons.sensors;
  IconData get demo =>
      _cupertino ? CupertinoIcons.play_circle : Icons.play_circle_outline;
  IconData get network =>
      _cupertino ? CupertinoIcons.wifi_exclamationmark : Icons.lan_outlined;
  IconData get warning => _cupertino
      ? CupertinoIcons.exclamationmark_triangle
      : Icons.warning_amber_rounded;
  IconData get expand =>
      _cupertino ? CupertinoIcons.chevron_down : Icons.expand_more;
  IconData get collapse =>
      _cupertino ? CupertinoIcons.chevron_up : Icons.expand_less;
  IconData get linkOff =>
      _cupertino ? CupertinoIcons.wifi_slash : Icons.link_off;
  IconData get onDashboard =>
      _cupertino ? CupertinoIcons.square_grid_2x2_fill : Icons.dashboard;
  IconData get emptyDashboard => _cupertino
      ? CupertinoIcons.rectangle_grid_2x2
      : Icons.dashboard_customize_outlined;
  IconData get scan => _cupertino
      ? CupertinoIcons.dot_radiowaves_left_right
      : Icons.wifi_find_outlined;
  IconData get share =>
      _cupertino ? CupertinoIcons.square_arrow_up : Icons.ios_share;
  IconData get diagnostics =>
      _cupertino ? CupertinoIcons.doc_text_search : Icons.receipt_long_outlined;
  IconData get importFile => _cupertino
      ? CupertinoIcons.square_arrow_down
      : Icons.file_download_outlined;
  IconData get delete => _cupertino ? CupertinoIcons.trash : Icons.delete;
  IconData get more =>
      _cupertino ? CupertinoIcons.ellipsis_circle : Icons.more_vert;
  IconData get discover =>
      _cupertino ? CupertinoIcons.scope : Icons.center_focus_strong;
  IconData get panelMode => _cupertino
      ? CupertinoIcons.arrow_up_left_arrow_down_right
      : Icons.fullscreen;
  IconData get panel =>
      _cupertino ? CupertinoIcons.slider_horizontal_3 : Icons.tune_outlined;
  IconData get panelSelected =>
      _cupertino ? CupertinoIcons.slider_horizontal_3 : Icons.tune;
  IconData get equipment => _cupertino
      ? CupertinoIcons.gear_alt
      : Icons.precision_manufacturing_outlined;
  IconData get addPlc => _cupertino
      ? CupertinoIcons.plus_square_on_square
      : Icons.add_box_outlined;
  IconData get onPanel =>
      _cupertino ? CupertinoIcons.slider_horizontal_3 : Icons.tune;
  IconData get pages =>
      _cupertino ? CupertinoIcons.rectangle_stack : Icons.layers_outlined;
  IconData get history => _cupertino ? CupertinoIcons.clock : Icons.history;
  IconData get historySelected =>
      _cupertino ? CupertinoIcons.clock_fill : Icons.history;
  IconData get alarms => _cupertino
      ? CupertinoIcons.exclamationmark_triangle
      : Icons.warning_amber_rounded;
  IconData get alarmsSelected => _cupertino
      ? CupertinoIcons.exclamationmark_triangle_fill
      : Icons.warning_rounded;
  IconData get machine => _cupertino
      ? CupertinoIcons.gear_alt
      : Icons.precision_manufacturing_outlined;
  IconData get machineSelected =>
      _cupertino ? CupertinoIcons.gear_alt_fill : Icons.precision_manufacturing;
  IconData get retake =>
      _cupertino ? CupertinoIcons.arrow_clockwise : Icons.refresh;
  IconData get pro =>
      _cupertino ? CupertinoIcons.lock_open : Icons.lock_open_outlined;
  IconData get boxDevice =>
      _cupertino ? CupertinoIcons.cube : Icons.dns_outlined;
  IconData get screenDevice =>
      _cupertino ? CupertinoIcons.device_desktop : Icons.monitor_outlined;
  IconData get gateway => _cupertino
      ? CupertinoIcons.antenna_radiowaves_left_right
      : Icons.router_outlined;
  IconData get openInBrowser =>
      _cupertino ? CupertinoIcons.compass : Icons.open_in_browser;
}

/// Native confirm dialog: CupertinoAlertDialog on Apple platforms.
/// Returns true when the user confirms.
Future<bool> showAdaptiveConfirm(
  BuildContext context, {
  required String title,
  String? message,
  required String confirmLabel,
  bool destructive = true,
}) async {
  final confirmed = await showAdaptiveDialog<bool>(
    context: context,
    builder: (context) => AlertDialog.adaptive(
      backgroundColor: isCupertino(context) ? null : AppColors.surface,
      title: Text(title),
      content: message == null ? null : Text(message),
      actions: isCupertino(context)
          ? [
              CupertinoDialogAction(
                isDefaultAction: true,
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              CupertinoDialogAction(
                isDestructiveAction: destructive,
                onPressed: () => Navigator.pop(context, true),
                child: Text(confirmLabel),
              ),
            ]
          : [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(
                  confirmLabel,
                  style: TextStyle(color: destructive ? AppColors.red : null),
                ),
              ),
            ],
    ),
  );
  return confirmed == true;
}

/// One entry of an adaptive action menu.
class AdaptiveAction {
  const AdaptiveAction({
    required this.label,
    required this.icon,
    required this.onSelected,
    this.destructive = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onSelected;
  final bool destructive;
}

/// Native action menu: CupertinoActionSheet on Apple platforms,
/// a Material bottom sheet elsewhere. Runs the chosen action after
/// the menu is dismissed.
Future<void> showAdaptiveActions(
  BuildContext context, {
  required String title,
  required List<AdaptiveAction> actions,
}) async {
  if (isCupertino(context)) {
    final chosen = await showCupertinoModalPopup<AdaptiveAction>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(title),
        actions: [
          for (final action in actions)
            CupertinoActionSheetAction(
              isDestructiveAction: action.destructive,
              onPressed: () => Navigator.pop(context, action),
              child: Text(action.label),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          isDefaultAction: true,
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ),
    );
    chosen?.onSelected();
    return;
  }
  final chosen = await showModalBottomSheet<AdaptiveAction>(
    context: context,
    backgroundColor: AppColors.surface,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              title,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          for (final action in actions)
            ListTile(
              leading: Icon(
                action.icon,
                color: action.destructive
                    ? AppColors.red
                    : AppColors.textPrimary,
              ),
              title: Text(
                action.label,
                style: TextStyle(
                  color: action.destructive
                      ? AppColors.red
                      : AppColors.textPrimary,
                ),
              ),
              onTap: () => Navigator.pop(context, action),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  chosen?.onSelected();
}

/// Spinner that renders a UIActivityIndicator look-alike on Apple platforms.
class AdaptiveSpinner extends StatelessWidget {
  const AdaptiveSpinner({super.key, this.size = 22});
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: const CircularProgressIndicator.adaptive(strokeWidth: 2.5),
    );
  }
}

/// Bottom navigation: CupertinoTabBar on Apple platforms, Material 3
/// NavigationBar elsewhere.
class AdaptiveBottomNav extends StatelessWidget {
  const AdaptiveBottomNav({
    super.key,
    required this.selectedIndex,
    required this.onSelected,
    this.alarmCount = 0,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;

  /// Active alarms — rendered as a red badge on the Alarms tab.
  final int alarmCount;

  Widget _badged(Widget icon) {
    if (alarmCount == 0) return icon;
    return Badge.count(
      count: alarmCount,
      backgroundColor: AppColors.red,
      child: icon,
    );
  }

  @override
  Widget build(BuildContext context) {
    final icons = AdaptiveIcons.of(context);
    if (isCupertino(context)) {
      return CupertinoTabBar(
        currentIndex: selectedIndex,
        onTap: onSelected,
        backgroundColor: AppColors.background,
        activeColor: AppColors.accent,
        inactiveColor: AppColors.textSecondary,
        border: const Border(top: BorderSide(color: AppColors.border)),
        items: [
          BottomNavigationBarItem(
            icon: Icon(icons.dashboard),
            activeIcon: Icon(icons.dashboardSelected),
            label: 'Dashboard',
          ),
          BottomNavigationBarItem(
            icon: Icon(icons.panel),
            activeIcon: Icon(icons.panelSelected),
            label: 'Panel',
          ),
          BottomNavigationBarItem(
            icon: _badged(Icon(icons.alarms)),
            activeIcon: _badged(Icon(icons.alarmsSelected)),
            label: 'Alarms',
          ),
          BottomNavigationBarItem(
            icon: Icon(icons.history),
            activeIcon: Icon(icons.historySelected),
            label: 'History',
          ),
          BottomNavigationBarItem(
            icon: Icon(icons.machine),
            activeIcon: Icon(icons.machineSelected),
            label: 'Machine',
          ),
        ],
      );
    }
    return DecoratedBox(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: NavigationBar(
        selectedIndex: selectedIndex,
        onDestinationSelected: onSelected,
        destinations: [
          NavigationDestination(
            icon: Icon(icons.dashboard),
            selectedIcon: Icon(icons.dashboardSelected),
            label: 'Dashboard',
          ),
          NavigationDestination(
            icon: Icon(icons.panel),
            selectedIcon: Icon(icons.panelSelected),
            label: 'Panel',
          ),
          NavigationDestination(
            icon: _badged(Icon(icons.alarms)),
            selectedIcon: _badged(Icon(icons.alarmsSelected)),
            label: 'Alarms',
          ),
          NavigationDestination(
            icon: Icon(icons.history),
            selectedIcon: Icon(icons.historySelected),
            label: 'History',
          ),
          NavigationDestination(
            icon: Icon(icons.machine),
            selectedIcon: Icon(icons.machineSelected),
            label: 'Machine',
          ),
        ],
      ),
    );
  }
}
