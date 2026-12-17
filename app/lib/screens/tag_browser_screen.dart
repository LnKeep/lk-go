import 'package:eip_client/core.dart';
import 'package:flutter/material.dart';

import '../model/io_naming.dart';
import '../model/models.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/format.dart';
import '../widgets/lkon_device_actions.dart';
import '../widgets/page_controls.dart';
import 'address_book.dart';

class TagBrowserScreen extends StatefulWidget {
  const TagBrowserScreen({super.key, this.plcId});

  /// Fixed controller: pushed from the Machine tab for one PLC — the
  /// screen gets its own Scaffold titled with the PLC's name and hides
  /// the PLC selector.
  final String? plcId;

  @override
  State<TagBrowserScreen> createState() => _TagBrowserScreenState();
}

class _TagBrowserScreenState extends State<TagBrowserScreen> {
  String _query = '';
  String? _plcId;

  bool get _standalone => widget.plcId != null;

  Widget _wrap(BuildContext context, AppState state, Widget body) {
    if (!_standalone) return body;
    final plc = state.plcById(widget.plcId!);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          plc == null ? 'Tags' : 'Tags — ${plc.name}',
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      body: body,
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final profile = state.active;
    final plcs = profile?.plcs ?? const <PlcConnection>[];

    // Keep the selection valid across reconnects and PLC edits.
    var selected = widget.plcId ?? _plcId;
    if (selected == null || !plcs.any((p) => p.id == selected)) {
      selected = plcs.isEmpty ? null : plcs.first.id;
    }
    final showSelector = !_standalone && plcs.length > 1;

    // Register/address PLCs have nothing to browse — the named address
    // book takes the screen instead.
    final selectedPlc = selected == null ? null : state.plcById(selected);
    if (selectedPlc?.isAddressBased ?? false) {
      return _wrap(
        context,
        state,
        Column(
          children: [
            if (showSelector) _plcSelector(plcs, selected!),
            Expanded(child: AddressBookList(plcId: selected!)),
          ],
        ),
      );
    }

    final query = _query.toLowerCase();
    bool matches(TagInfo t) =>
        t.name.toLowerCase().contains(query) ||
        t.typeName.toLowerCase().contains(query) ||
        (IoTagLabel.of(t)?.title.toLowerCase().contains(query) ?? false);

    final all =
        (selected == null
                ? const <TagInfo>[]
                : state.tagsByPlc[selected] ?? const <TagInfo>[])
            .where(matches);
    // I/O module connections get their own section with friendly names;
    // everything else stays the plain alphabetical tag list.
    final io = <(TagInfo, IoTagLabel)>[];
    final plain = <TagInfo>[];
    for (final tag in all) {
      final label = IoTagLabel.of(tag);
      label == null ? plain.add(tag) : io.add((tag, label));
    }
    io.sort((a, b) => a.$2.compareTo(b.$2));
    plain.sort((a, b) => a.name.compareTo(b.name));

    final rows = <Widget>[
      if (io.isNotEmpty) const _SectionHeader('I/O modules'),
      for (final (tag, label) in io)
        _TagRow(info: tag, plcId: selected!, ioLabel: label),
      if (io.isNotEmpty && plain.isNotEmpty)
        const _SectionHeader('Controller tags'),
      for (final tag in plain) _TagRow(info: tag, plcId: selected!),
    ];
    final tags = rows; // item count source below

    return _wrap(
      context,
      state,
      Column(
        children: [
          if (showSelector) _plcSelector(plcs, selected!),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TextField(
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                prefixIcon: Icon(
                  AdaptiveIcons.of(context).search,
                  color: AppColors.textSecondary,
                ),
                hintText: 'Search tags',
                hintStyle: const TextStyle(color: AppColors.textSecondary),
              ),
            ),
          ),
          if (selected != null && state.tagsFromCache(selected))
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
              child: Text(
                'Tag list saved ${_cacheDate(state.tagCacheTimes[selected])} — '
                'refreshes when the PLC reconnects.',
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 12,
                ),
              ),
            )
          else if (selected != null &&
              (state.plcLink[selected] ?? false) &&
              (state.tagsByPlc[selected] ?? const []).isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 2, 16, 4),
              child: Text(
                'Loading tag list…',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
              ),
            ),
          Expanded(
            child: tags.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        (selected == null ||
                                (state.tagsByPlc[selected] ?? const []).isEmpty)
                            ? (selected != null &&
                                      state.plcLink[selected] == false
                                  ? 'This PLC is not answering — its tag list '
                                        'will load when it comes back online.'
                                  : 'No tags found on the controller')
                            : 'Nothing matches "$_query"',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: AppColors.textSecondary),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.only(bottom: 24),
                    itemCount: tags.length,
                    separatorBuilder: (_, _) => const Divider(),
                    itemBuilder: (context, index) => tags[index],
                  ),
          ),
        ],
      ),
    );
  }

  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  String _cacheDate(DateTime? time) {
    if (time == null) return 'earlier';
    final local = time.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '${local.day} ${_months[local.month - 1]} $hh:$mm';
  }

  Widget _plcSelector(List<PlcConnection> plcs, String selected) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: SizedBox(
        width: double.infinity,
        child: SegmentedButton<String>(
          segments: [
            for (final plc in plcs)
              ButtonSegment(
                value: plc.id,
                label: Text(plc.name, overflow: TextOverflow.ellipsis),
              ),
          ],
          selected: {selected},
          onSelectionChanged: (s) => setState(() => _plcId = s.first),
        ),
      ),
    );
  }
}

/// Thin caps dividing the I/O modules from the ordinary tags.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
    child: Text(title.toUpperCase(), style: AppText.labelSmall),
  );
}

class _TagRow extends StatefulWidget {
  const _TagRow({
    required this.info,
    required this.plcId,
    this.depth = 0,
    this.ioLabel,
  });
  final TagInfo info;
  final String plcId;

  /// Nesting level for structure members (indents the row).
  final int depth;

  /// Friendly I/O naming for module connection tags (top level only).
  final IoTagLabel? ioLabel;

  @override
  State<_TagRow> createState() => _TagRowState();
}

class _TagRowState extends State<_TagRow> {
  bool _expanded = false;

  TagInfo get info => widget.info;
  String get plcId => widget.plcId;

  bool get _expandable => info.members.isNotEmpty;

  void _toggle(AppState state) {
    setState(() => _expanded = !_expanded);
    if (_expanded) {
      // Non-structure members read directly (a word with bit children
      // still shows its own value); structures poll when they expand.
      state.watchTags(
        plcId,
        info.members.where((m) => !m.isStructure).map((m) => m.name),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final value = state.latest[AppState.valueKey(plcId, info.name)];
    final profile = state.active;
    bool bound(DashboardWidgetConfig w) =>
        w.tag == info.name && profile?.plcFor(w)?.id == plcId;
    final onDashboard = profile?.widgets.any(bound) ?? false;
    final onPanel = profile?.panel.any(bound) ?? false;
    final icons = AdaptiveIcons.of(context);
    final fault = _slcFaultLine(state, value);

    final row = ListTile(
      contentPadding: EdgeInsets.only(
        left: 16.0 + 20.0 * widget.depth,
        right: 16,
      ),
      // Plain tags open the add-widget sheet on tap even when they have
      // bit/element members — the chevron button expands those.
      onTap: info.isStructure
          ? (_expandable ? () => _toggle(state) : null)
          : () => _showAddWidgetSheet(context, state, info),
      // A tag read through an LK On device: what the device knows about it.
      onLongPress: info.isStructure || !isLkOnPlc(state, plcId)
          ? null
          : () => showAdaptiveActions(
              context,
              title: info.name,
              actions: lkOnDeviceActions(context, state, plcId, info.name),
            ),
      title: Text(
        widget.ioLabel?.title ??
            (widget.depth == 0 ? info.name : info.name.split('.').last),
        style: const TextStyle(
          color: AppColors.textPrimary,
          fontWeight: FontWeight.w600,
          fontSize: 15,
        ),
      ),
      subtitle: Text(
        fault ??
            (widget.ioLabel != null
                ? [
                    if (widget.ioLabel!.module.isNotEmpty)
                      widget.ioLabel!.module,
                    info.name,
                  ].join(' · ')
                : info.isStructure
                ? '${info.typeName} — structure'
                : info.typeName + (info.dimensions > 0 ? ' [array]' : '')),
        style: TextStyle(
          color: fault == null ? AppColors.textSecondary : AppColors.red,
          fontSize: 12,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onDashboard)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Icon(icons.onDashboard, size: 16, color: AppColors.accent),
            ),
          if (onPanel)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Icon(icons.onPanel, size: 16, color: AppColors.amber),
            ),
          if (!info.isStructure)
            Text(
              formatPlcValue(value),
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w700,
                fontFamily: AppFonts.mono,
                fontFeatures: tabularFigures,
              ),
            ),
          if (_expandable)
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: () => _toggle(state),
              icon: Icon(
                _expanded ? icons.collapse : icons.expand,
                color: AppColors.textSecondary,
              ),
            ),
        ],
      ),
    );

    if (!_expandable || !_expanded) return row;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        row,
        for (final member in info.members)
          _TagRow(info: member, plcId: plcId, depth: widget.depth + 1),
      ],
    );
  }

  /// The SLC status file's major fault word, decoded in place: a
  /// faulted processor explains itself right in the tag list.
  String? _slcFaultLine(AppState state, PlcValue? value) {
    if (info.name != 'S:6') return null;
    if (!(state.plcById(plcId)?.isAbLegacy ?? false)) return null;
    final code = value?.value;
    if (code is! int || code == 0) return null;
    final fault = faultLookup('slc_major', code);
    if (fault == null) {
      return 'Major fault 0x${code.toRadixString(16).toUpperCase()}';
    }
    return 'FAULT ${fault.label} ${fault.text} — ${fault.action}';
  }

  Future<void> _showAddWidgetSheet(
    BuildContext context,
    AppState state,
    TagInfo info,
  ) async {
    final next = await showModalBottomSheet<DeviceTagAction>(
      context: context,
      backgroundColor: AppColors.surface,
      isScrollControlled: true,
      builder: (_) => AddWidgetSheet(info: info, state: state, plcId: plcId),
    );
    // The sheet closed on a device action: open it from here, where the
    // context outlives the sheet.
    if (next == null || !context.mounted) return;
    switch (next) {
      case DeviceTagAction.whyIsItOff:
        await openWhyIsItOff(context, state, plcId, info.name);
      case DeviceTagAction.historyOnDevice:
        await openDeviceHistory(context, plcId, info.name);
    }
  }
}

/// What the add-widget sheet of an LK On tag can hand back instead of
/// adding a widget.
enum DeviceTagAction { whyIsItOff, historyOnDevice }

/// Where a new widget goes.
enum _Destination { dashboard, panel }

/// Configure-and-add sheet for a tag: destination, widget kind, label,
/// limits. Used from the tag browser.
/// Pops with `true` after the widget was added.
class AddWidgetSheet extends StatefulWidget {
  const AddWidgetSheet({
    super.key,
    required this.info,
    required this.state,
    required this.plcId,
    this.initialToPanel = false,
    this.initialScale = 1,
    this.initialLabel,
  });
  final TagInfo info;
  final AppState state;
  final String plcId;

  /// Preselects the operator panel as destination.
  final bool initialToPanel;

  /// Display scale (shown = raw × scale); the
  /// created widget shows and accepts values the way the machine's own
  /// screen does.
  final double initialScale;

  /// Prefilled label — the register map's name for address-based PLCs,
  /// where the address itself ("hr100") says nothing to an operator.
  final String? initialLabel;

  @override
  State<AddWidgetSheet> createState() => _AddWidgetSheetState();
}

class _AddWidgetSheetState extends State<AddWidgetSheet> {
  late var _destination = widget.initialToPanel
      ? _Destination.panel
      : _Destination.dashboard;

  /// Destination page picked by the user; null = the page currently
  /// open on that surface.
  int? _page;
  WidgetKind? _kind;
  WidgetAccent _accent = WidgetAccent.blue;
  late final TextEditingController _label;
  final _unit = TextEditingController();
  final _min = TextEditingController();
  final _max = TextEditingController();
  final _bits = TextEditingController();

  bool get _isBool => widget.info.typeName == 'BOOL';

  @override
  void initState() {
    super.initState();
    // "Motor_Flags.5" keeps both segments — a bare bit number says nothing.
    final parts = widget.info.name.split('.');
    final label = parts.length > 1 && int.tryParse(parts.last) != null
        ? parts.sublist(parts.length - 2).join('.')
        : parts.last;
    _label = TextEditingController(
      text: (widget.initialLabel?.trim().isNotEmpty ?? false)
          ? widget.initialLabel!.trim()
          : label,
    );
  }

  @override
  void dispose() {
    _label.dispose();
    _unit.dispose();
    _min.dispose();
    _max.dispose();
    _bits.dispose();
    super.dispose();
  }

  static const _integerTypes = {
    'SINT',
    'USINT',
    'INT',
    'UINT',
    'DINT',
    'UDINT',
    'DWORD',
    'LINT',
    'ULINT',
  };

  /// Integer tags and 1-D integer arrays can render as a bit strip —
  /// the shift-register view of product moving along stations.
  bool get _bitsCapable =>
      _integerTypes.contains(widget.info.typeName) &&
      widget.info.dimensions <= 1;

  /// Scalar integers can act as status codes (value -> text).
  bool get _statusCapable =>
      _integerTypes.contains(widget.info.typeName) &&
      widget.info.dimensions == 0;

  /// "Word.5"-style bit addresses can be filed into an alarm dictionary
  /// of the parent word instead of becoming their own widget.
  RegExpMatch? get _bitAddress => _isBool
      ? RegExp(r'^(.+)\.(\d{1,3})$').firstMatch(widget.info.name)
      : null;

  List<WidgetKind> _kindsFor(_Destination destination) {
    const numericTypes = {
      'SINT',
      'INT',
      'DINT',
      'LINT',
      'USINT',
      'UINT',
      'UDINT',
      'REAL',
    };
    final info = widget.info;
    final writable =
        widget.state.canWriteTag(info.name, plcId: widget.plcId) &&
        info.dimensions == 0;
    // A tag read through an LK On device is controlled only the way the
    // device lists it (hold, pulse or setpoint).
    bool can(WidgetKind kind) =>
        writable &&
        widget.state.remoteKindAllowed(widget.plcId, info.name, kind);
    if (destination == _Destination.dashboard) {
      return [
        if (_isBool) ...[
          WidgetKind.led,
          WidgetKind.number,
          if (can(WidgetKind.toggle)) WidgetKind.toggle,
          if (_bitAddress != null) WidgetKind.alarms,
        ] else ...[
          WidgetKind.number,
          WidgetKind.gauge,
          WidgetKind.trend,
          if (can(WidgetKind.input) && numericTypes.contains(info.typeName))
            WidgetKind.input,
          if (_bitsCapable) WidgetKind.bits,
          if (_bitsCapable) WidgetKind.alarms,
          if (_statusCapable) WidgetKind.status,
        ],
      ];
    }
    // Panel: operator controls first, indication second. The plain
    // switch tile stays a dashboard kind — on the panel its role is
    // covered by the latch button.
    return [
      if (_isBool) ...[
        if (can(WidgetKind.pulse)) WidgetKind.pulse,
        if (can(WidgetKind.button)) WidgetKind.button,
        if (can(WidgetKind.latch)) WidgetKind.latch,
        WidgetKind.led,
        if (_bitAddress != null) WidgetKind.alarms,
      ] else ...[
        if (can(WidgetKind.input) && numericTypes.contains(info.typeName))
          WidgetKind.input,
        WidgetKind.number,
        WidgetKind.gauge,
        if (_bitsCapable) WidgetKind.bits,
        if (_bitsCapable) WidgetKind.alarms,
        if (_statusCapable) WidgetKind.status,
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.of(context).viewInsets.bottom;
    final kinds = _kindsFor(_destination);
    final kind = _kind != null && kinds.contains(_kind) ? _kind! : kinds.first;

    // Destination page: the page currently open on the target surface,
    // unless the user picks another one below.
    final toPanel = _destination == _Destination.panel;
    final profile = widget.state.active;
    final pageCount = profile?.pageCountOf(panel: toPanel) ?? 1;
    final page = (_page != null && _page! < pageCount)
        ? _page!
        : widget.state.currentPage(panel: toPanel).clamp(0, pageCount - 1);

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + insets),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Add widget', style: AppText.heading),
          const SizedBox(height: 4),
          Text(
            widget.info.name,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 13,
            ),
          ),
          // A tag read through an LK On device: what the device knows
          // about it, one tap away.
          if (isLkOnPlc(widget.state, widget.plcId)) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.help_outline, size: 18),
                  label: const Text('Why is it off?'),
                  onPressed: () =>
                      Navigator.pop(context, DeviceTagAction.whyIsItOff),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.show_chart, size: 18),
                  label: const Text('History on device'),
                  onPressed: () =>
                      Navigator.pop(context, DeviceTagAction.historyOnDevice),
                ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          SegmentedButton<_Destination>(
            segments: const [
              ButtonSegment(
                value: _Destination.dashboard,
                label: Text('Dashboard'),
              ),
              ButtonSegment(value: _Destination.panel, label: Text('Panel')),
            ],
            selected: {_destination},
            onSelectionChanged: (s) => setState(() {
              _destination = s.first;
              // Each surface has its own pages — restart from its open one.
              _page = null;
            }),
          ),
          if (pageCount > 1 && profile != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('PAGE', style: AppText.labelSmall),
                for (var i = 0; i < pageCount; i++)
                  ChoiceChip(
                    label: Text(
                      resolvedPageNames(profile, panel: toPanel)[i],
                      style: const TextStyle(fontSize: 12.5),
                    ),
                    visualDensity: VisualDensity.compact,
                    selected: i == page,
                    onSelected: (_) => setState(() => _page = i),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          // Scrolls horizontally: integer tags now offer up to seven kinds.
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SegmentedButton<WidgetKind>(
              segments: [
                for (final k in kinds)
                  ButtonSegment(
                    value: k,
                    // Four segments don't fit icons + labels on a phone.
                    icon: kinds.length > 3
                        ? null
                        : Icon(_kindIcon(k), size: 18),
                    label: Text(_kindName(k)),
                  ),
              ],
              selected: {kind},
              onSelectionChanged: (s) => setState(() => _kind = s.first),
            ),
          ),
          // Why no switch, button or input is offered for this tag.
          if (widget.state.remoteWriteHint(widget.plcId, widget.info.name) !=
              null) ...[
            const SizedBox(height: 8),
            Text(
              widget.state.remoteWriteHint(widget.plcId, widget.info.name)!,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 12.5,
              ),
            ),
          ],
          if (kind == WidgetKind.button) ...[
            const SizedBox(height: 8),
            const Text(
              'Hold-to-run: writes 1 while pressed, 0 on release.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
            ),
          ],
          if (kind == WidgetKind.pulse) ...[
            const SizedBox(height: 8),
            const Text(
              'Command pulse: one tap writes 1, then 0 half a second later.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
            ),
          ],
          if (kind == WidgetKind.latch) ...[
            const SizedBox(height: 8),
            const Text(
              'Maintained: one tap writes the opposite value and it stays. '
              'The button lights up while the tag is ON.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
            ),
          ],
          if (kind == WidgetKind.alarms && _bitAddress != null) ...[
            const SizedBox(height: 8),
            const Text(
              'Files this bit into the alarm list of its word: the label '
              'below becomes the alarm text.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
            ),
          ],
          if (kind == WidgetKind.alarms && _bitAddress == null) ...[
            const SizedBox(height: 8),
            const Text(
              'Alarm words: every bit is one alarm. Texts are named when '
              'they first fire, or via the Alarms screen.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
            ),
          ],
          if (kind == WidgetKind.status) ...[
            const SizedBox(height: 8),
            const Text(
              'Status code: the tile shows a text per value '
              '(0 = STOPPED, 2 = CHANGEOVER…), named as they appear.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
            ),
          ],
          if (widget.initialScale != 1 && !_isBool && !kind.isAction) ...[
            const SizedBox(height: 8),
            Text(
              'The register stores the on-screen value '
              '×${_fmtScaleDivisor(widget.initialScale)} — the widget will '
              'show and accept values the way the machine screen does.',
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 12.5,
              ),
            ),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _label,
            decoration: const InputDecoration(labelText: 'Label'),
          ),
          if (kind.isAction) ...[
            const SizedBox(height: 12),
            SegmentedButton<WidgetAccent>(
              segments: const [
                ButtonSegment(value: WidgetAccent.blue, label: Text('White')),
                ButtonSegment(value: WidgetAccent.green, label: Text('Green')),
                ButtonSegment(value: WidgetAccent.red, label: Text('Red')),
              ],
              selected: {_accent},
              onSelectionChanged: (s) => setState(() => _accent = s.first),
            ),
          ],
          if (kind != WidgetKind.led &&
              !kind.isAction &&
              kind != WidgetKind.alarms &&
              kind != WidgetKind.status) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _unit,
              decoration: const InputDecoration(
                labelText: 'Unit',
                helperText: 'e.g. m/min, °C, A',
              ),
            ),
          ],
          if (kind == WidgetKind.gauge || kind == WidgetKind.input) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _min,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: InputDecoration(
                      labelText: kind == WidgetKind.gauge
                          ? 'Scale min'
                          : 'Min limit',
                      hintText: kind == WidgetKind.gauge ? '0' : null,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _max,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: InputDecoration(
                      labelText: kind == WidgetKind.gauge
                          ? 'Scale max'
                          : 'Max limit',
                      hintText: kind == WidgetKind.gauge ? '100' : null,
                    ),
                  ),
                ),
              ],
            ),
            if (kind == WidgetKind.input)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'Writes outside the limits are rejected. '
                  'Leave empty for no limit.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
          ],
          if (kind == WidgetKind.bits ||
              (kind == WidgetKind.alarms && _bitAddress == null)) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _bits,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: kind == WidgetKind.bits
                    ? 'Bits shown'
                    : 'Alarm bits',
                helperText: kind == WidgetKind.bits
                    ? 'Number of stations to display, from bit 0. '
                          'Empty shows the whole tag.'
                    : 'How many bits carry alarms, from bit 0. '
                          'Empty covers the whole array.',
              ),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: () async {
              final navigator = Navigator.of(context);
              if (kind == WidgetKind.alarms && _bitAddress != null) {
                await _submitAlarmBit(page);
                navigator.pop(true);
                return;
              }
              double? parseLimit(String text) =>
                  double.tryParse(text.trim().replaceAll(',', '.'));
              final minValue = parseLimit(_min.text);
              final maxValue = parseLimit(_max.text);
              // Input tiles with an incomplete range write without limits
              // (min == max disables the check); gauges always need a
              // scale, so they fall back to 0–100.
              final unlimited =
                  kind == WidgetKind.input &&
                  (minValue == null || maxValue == null);
              await widget.state.addWidget(
                DashboardWidgetConfig(
                  id: DateTime.now().microsecondsSinceEpoch.toString(),
                  plcId: widget.plcId,
                  tag: widget.info.name,
                  kind: kind,
                  label: _label.text.trim().isEmpty
                      ? widget.info.name
                      : _label.text.trim(),
                  unit: _unit.text.trim(),
                  min: unlimited ? 0 : minValue ?? 0,
                  max: unlimited ? 0 : maxValue ?? 100,
                  bits: (int.tryParse(_bits.text.trim()) ?? 0).clamp(
                    0,
                    kind == WidgetKind.alarms
                        ? AppState.maxAlarmBits
                        : AppState.maxBitCells,
                  ),
                  scale: _isBool || kind.isAction ? 1 : widget.initialScale,
                  page: page,
                  accent: _accent,
                ),
                toPanel: _destination == _Destination.panel,
              );
              navigator.pop(true);
            },
            child: Text(
              kind == WidgetKind.alarms && _bitAddress != null
                  ? 'Add alarm message'
                  : _destination == _Destination.panel
                  ? 'Add to panel'
                  : 'Add to dashboard',
            ),
          ),
        ],
      ),
    );
  }

  /// "Word.5" as an alarm: files the bit into the alarm dictionary of
  /// its parent word — creating the alarms widget on first use.
  Future<void> _submitAlarmBit(int page) async {
    final match = _bitAddress!;
    final parent = match.group(1)!;
    final bit = int.parse(match.group(2)!);
    final state = widget.state;
    final profile = state.active;
    if (profile == null) return;
    DashboardWidgetConfig? target;
    for (final config in profile.widgets.followedBy(profile.panel)) {
      if (config.kind == WidgetKind.alarms &&
          config.tag == parent &&
          profile.plcFor(config)?.id == widget.plcId) {
        target = config;
        break;
      }
    }
    if (target == null) {
      target = DashboardWidgetConfig(
        id: DateTime.now().microsecondsSinceEpoch.toString(),
        plcId: widget.plcId,
        tag: parent,
        kind: WidgetKind.alarms,
        label: '${parent.split('.').last} alarms',
        page: page,
      );
      await state.addWidget(
        target,
        toPanel: _destination == _Destination.panel,
      );
    }
    final text = _label.text.trim();
    await state.setMessage(target, '$bit', text.isEmpty ? parent : text);
  }

  /// "×10" for a ÷10 display register (scale 0.1), "×0.1" for the rare
  /// opposite — how much bigger the register is than the screen value.
  static String _fmtScaleDivisor(double scale) {
    final divisor = 1 / scale;
    return divisor == divisor.roundToDouble()
        ? divisor.toInt().toString()
        : divisor.toString();
  }

  static IconData _kindIcon(WidgetKind kind) => switch (kind) {
    WidgetKind.number => Icons.pin_outlined,
    WidgetKind.gauge => Icons.speed,
    WidgetKind.led => Icons.circle_outlined,
    WidgetKind.trend => Icons.show_chart,
    WidgetKind.toggle => Icons.toggle_on_outlined,
    WidgetKind.input => Icons.edit_outlined,
    WidgetKind.button => Icons.pan_tool_alt_outlined,
    WidgetKind.pulse => Icons.bolt_outlined,
    WidgetKind.latch => Icons.power_settings_new,
    WidgetKind.bits => Icons.grid_on,
    WidgetKind.alarms => Icons.notification_important_outlined,
    WidgetKind.status => Icons.short_text,
  };

  static String _kindName(WidgetKind kind) => switch (kind) {
    WidgetKind.number => 'Number',
    WidgetKind.gauge => 'Gauge',
    WidgetKind.led => 'LED',
    WidgetKind.trend => 'Trend',
    WidgetKind.toggle => 'Switch',
    WidgetKind.input => 'Input',
    WidgetKind.button => 'Hold',
    WidgetKind.pulse => 'Button',
    WidgetKind.latch => 'Latch',
    WidgetKind.bits => 'Bits',
    WidgetKind.alarms => 'Alarms',
    WidgetKind.status => 'Status',
  };
}
