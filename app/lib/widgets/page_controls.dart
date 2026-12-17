/// Multi-page dashboard/panel: the page chip row, the swipeable page
/// host, page management (add/rename/reorder/delete) and the per-widget
/// move/remove actions. Real equipment carries ~40 parameters and ~40
/// buttons — one scrolling grid is unusable at the machine, so each
/// surface splits into named pages ("Filler", "Capper", "Conveyors").
library;

import 'package:flutter/material.dart';

import '../model/models.dart';
import '../screens/history_screen.dart' show openTagHistory;
import '../state/app_state.dart';
import '../theme.dart';
import 'adaptive.dart';
import 'lkon_device_actions.dart';

/// Display names for a surface's pages; a surface without named pages
/// acts as one page with a default name.
List<String> resolvedPageNames(
  EquipmentProfile profile, {
  required bool panel,
}) {
  final names = profile.pageNamesOf(panel: panel);
  if (names.length > 1) return names;
  return [panel ? 'Panel' : 'Main'];
}

/// Chips + swipeable pages hosting one grid per page. The chip row
/// lives outside the grid, so hold-to-run buttons and the kiosk exit
/// long-press are unaffected; in kiosk mode the chips grow to glove
/// size. [gridBuilder] renders one page's widgets.
class PagedLayoutView extends StatefulWidget {
  const PagedLayoutView({
    super.key,
    required this.state,
    required this.panel,
    required this.gridBuilder,
    this.showManageButton = true,
  });

  final AppState state;
  final bool panel;
  final Widget Function(BuildContext, List<DashboardWidgetConfig>) gridBuilder;

  /// Trailing "manage pages" button in the chip row. The panel screen
  /// hosts the button in its own header instead.
  final bool showManageButton;

  @override
  State<PagedLayoutView> createState() => _PagedLayoutViewState();
}

class _PagedLayoutViewState extends State<PagedLayoutView> {
  PageController? _controller;

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final profile = state.active;
    if (profile == null) return const SizedBox.shrink();
    final pageCount = profile.pageCountOf(panel: widget.panel);
    final kiosk = state.panelMode;
    final current = state
        .currentPage(panel: widget.panel)
        .clamp(0, pageCount - 1);

    final controller = _controller ??= PageController(initialPage: current);
    // An external page change (chips on another surface, page deleted)
    // must move the view too — but never mid-swipe or mid-animation,
    // when position and state disagree for a moment by design.
    if (controller.hasClients &&
        (controller.page?.round() ?? current) != current) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !controller.hasClients) return;
        if ((controller.page?.round() ?? current) != current) {
          controller.jumpToPage(current);
        }
      });
    }

    final showChips = pageCount > 1;
    final showManage = widget.showManageButton && !kiosk;
    return Column(
      children: [
        if (showChips || showManage)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 6, 0),
            child: Row(
              children: [
                Expanded(
                  child: showChips
                      ? PageChips(
                          names: resolvedPageNames(
                            profile,
                            panel: widget.panel,
                          ),
                          selected: current,
                          large: kiosk,
                          onSelected: (index) => controller.animateToPage(
                            index,
                            duration: const Duration(milliseconds: 250),
                            curve: Curves.easeOut,
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                if (showManage)
                  IconButton(
                    tooltip: 'Pages',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      AdaptiveIcons.of(context).pages,
                      size: 20,
                      color: AppColors.textSecondary,
                    ),
                    onPressed: () => showManagePagesSheet(
                      context,
                      state,
                      panel: widget.panel,
                    ),
                  ),
              ],
            ),
          ),
        Expanded(
          child: pageCount == 1
              ? _page(context, profile, 0)
              : PageView.builder(
                  controller: controller,
                  onPageChanged: (index) =>
                      state.setCurrentPage(index, panel: widget.panel),
                  itemCount: pageCount,
                  itemBuilder: (context, index) =>
                      _page(context, profile, index),
                ),
        ),
      ],
    );
  }

  Widget _page(BuildContext context, EquipmentProfile profile, int index) {
    final configs = profile.widgetsOnPage(index, panel: widget.panel);
    if (configs.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
            'This page is empty.\nAdd widgets from Tags, or move some here.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary, fontSize: 14),
          ),
        ),
      );
    }
    return widget.gridBuilder(context, configs);
  }
}

/// The page switcher row. [large] renders glove-sized chips for kiosk
/// mode.
class PageChips extends StatelessWidget {
  const PageChips({
    super.key,
    required this.names,
    required this.selected,
    required this.onSelected,
    this.large = false,
  });

  final List<String> names;
  final int selected;
  final ValueChanged<int> onSelected;
  final bool large;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < names.length; i++)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(
                  names[i],
                  style: TextStyle(
                    fontSize: large ? 17 : 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                padding: large
                    ? const EdgeInsets.symmetric(horizontal: 20, vertical: 16)
                    : null,
                selected: i == selected,
                onSelected: (_) => onSelected(i),
              ),
            ),
        ],
      ),
    );
  }
}

/// Long-press (dashboard) / edit-mode tap (panel) menu for one widget:
/// move to another page, or remove.
Future<void> showWidgetActionsSheet(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config, {
  required bool panel,
}) async {
  final profile = state.active;
  if (profile == null) return;
  final pageCount = profile.pageCountOf(panel: panel);
  // A tile read through an LK On device also offers what the device
  // knows; direct PLC tiles get exactly the menu they always had.
  final plcId = profile.plcFor(config)?.id ?? config.plcId;
  final deviceTag = !isLkOnPlc(state, plcId)
      ? config.tag
      : config.kind.usesBitElements
      ? state.bitSourceAddresses(plcId, config).first
      : config.tag;
  await showAdaptiveActions(
    context,
    title: config.label,
    actions: [
      AdaptiveAction(
        label: 'History',
        icon: AdaptiveIcons.of(context).history,
        onSelected: () => openTagHistory(context, state, config),
      ),
      ...lkOnDeviceActions(
        context,
        state,
        plcId,
        deviceTag,
        label: config.label,
      ),
      if (pageCount > 1)
        AdaptiveAction(
          label: 'Move to another page',
          icon: Icons.drive_file_move_outlined,
          onSelected: () => _pickPage(context, state, config, panel: panel),
        ),
      AdaptiveAction(
        label: panel ? 'Remove from panel' : 'Remove from dashboard',
        icon: AdaptiveIcons.of(context).delete,
        destructive: true,
        onSelected: () => confirmRemoveWidget(context, state, config),
      ),
    ],
  );
}

Future<void> _pickPage(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config, {
  required bool panel,
}) async {
  final profile = state.active;
  if (profile == null) return;
  final names = resolvedPageNames(profile, panel: panel);
  final current = profile.pageOf(config, panel: panel);
  await showAdaptiveActions(
    context,
    title: 'Move "${config.label}" to',
    actions: [
      for (var i = 0; i < names.length; i++)
        if (i != current)
          AdaptiveAction(
            label: names[i],
            icon: AdaptiveIcons.of(context).pages,
            onSelected: () => state.moveWidgetToPage(config, i, panel: panel),
          ),
    ],
  );
}

/// Remove-widget confirmation shared by both surfaces.
Future<void> confirmRemoveWidget(
  BuildContext context,
  AppState state,
  DashboardWidgetConfig config,
) async {
  final removed = await showAdaptiveConfirm(
    context,
    title: 'Remove "${config.label}"?',
    confirmLabel: 'Remove',
  );
  if (removed) await state.removeWidget(config.id);
}

/// Bottom sheet listing a surface's pages: rename (tap), reorder
/// (arrows), delete, add.
Future<void> showManagePagesSheet(
  BuildContext context,
  AppState state, {
  required bool panel,
}) {
  return showModalBottomSheet(
    context: context,
    backgroundColor: AppColors.surface,
    isScrollControlled: true,
    builder: (_) => _ManagePagesSheet(state: state, panel: panel),
  );
}

class _ManagePagesSheet extends StatelessWidget {
  const _ManagePagesSheet({required this.state, required this.panel});

  final AppState state;
  final bool panel;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final profile = state.active;
        if (profile == null) return const SizedBox.shrink();
        final names = profile.pageNamesOf(panel: panel);
        final multi = names.length > 1;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  panel ? 'Panel pages' : 'Dashboard pages',
                  style: AppText.heading,
                ),
                const SizedBox(height: 4),
                const Text(
                  'Pages split a big machine into places — "Filler", '
                  '"Capper", "Conveyors". Swipe or tap the chips to switch.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 8),
                if (multi)
                  for (var i = 0; i < names.length; i++)
                    _pageRow(context, profile, names, i),
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  onPressed: () => _addPage(context),
                  icon: Icon(AdaptiveIcons.of(context).add, size: 18),
                  label: Text(multi ? 'Add page' : 'Split into pages'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _pageRow(
    BuildContext context,
    EquipmentProfile profile,
    List<String> names,
    int index,
  ) {
    final count = profile.widgetsOnPage(index, panel: panel).length;
    final icons = AdaptiveIcons.of(context);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      onTap: () => _renamePage(context, names[index], index),
      title: Text(
        names[index],
        style: const TextStyle(
          color: AppColors.textPrimary,
          fontWeight: FontWeight.w600,
          fontSize: 15,
        ),
      ),
      subtitle: Text(
        count == 1
            ? '1 widget — tap to rename'
            : '$count widgets — tap to rename',
        style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Move left',
            visualDensity: VisualDensity.compact,
            onPressed: index == 0
                ? null
                : () => state.movePage(index, -1, panel: panel),
            icon: const Icon(Icons.arrow_back, size: 18),
          ),
          IconButton(
            tooltip: 'Move right',
            visualDensity: VisualDensity.compact,
            onPressed: index == names.length - 1
                ? null
                : () => state.movePage(index, 1, panel: panel),
            icon: const Icon(Icons.arrow_forward, size: 18),
          ),
          IconButton(
            tooltip: 'Delete page',
            visualDensity: VisualDensity.compact,
            onPressed: () => _deletePage(context, names[index], index),
            icon: Icon(icons.delete, size: 18, color: AppColors.red),
          ),
        ],
      ),
    );
  }

  Future<void> _addPage(BuildContext context) async {
    final name = await _promptPageName(context, title: 'New page');
    if (name == null) return;
    await state.addPage(name, panel: panel);
  }

  Future<void> _renamePage(
    BuildContext context,
    String current,
    int index,
  ) async {
    final name = await _promptPageName(
      context,
      title: 'Rename page',
      initial: current,
    );
    if (name == null) return;
    await state.renamePage(index, name, panel: panel);
  }

  Future<void> _deletePage(BuildContext context, String name, int index) async {
    final count = state.active?.widgetsOnPage(index, panel: panel).length ?? 0;
    // A non-empty page takes its widgets with it — say so before it does.
    final confirmed = count == 0
        ? true
        : await showAdaptiveConfirm(
            context,
            title: 'Delete "$name"?',
            message: count == 1
                ? 'The page and its 1 widget will be removed.'
                : 'The page and its $count widgets will be removed.',
            confirmLabel: 'Delete',
          );
    if (!confirmed) return;
    await state.deletePage(index, panel: panel);
  }
}

Future<String?> _promptPageName(
  BuildContext context, {
  required String title,
  String? initial,
}) async {
  final controller = TextEditingController(text: initial ?? '');
  final text = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: AppColors.surface,
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        onSubmitted: (value) => Navigator.pop(context, value),
        decoration: const InputDecoration(
          labelText: 'Page name',
          helperText: 'e.g. Filler, Capper, Conveyors',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, controller.text),
          child: const Text('Save'),
        ),
      ],
    ),
  );
  controller.dispose();
  final trimmed = text?.trim() ?? '';
  return trimmed.isEmpty ? null : trimmed;
}
