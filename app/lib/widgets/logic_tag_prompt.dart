import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../share/gateway_devices.dart';
import '../share/gateway_logic.dart';
import '../share/gateway_sync.dart';
import '../theme.dart';

/// The last tags asked about, per device — the prompt offers them again.
class LogicTagStore {
  static const _key = 'lk.logic.tags.v1';
  static const maxTags = 5;

  Future<Map<String, List<String>>> _all() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final e in decoded.entries)
          if (e.value is List)
            '${e.key}': [
              for (final t in e.value as List)
                if (t is String) t,
            ],
      };
    } catch (_) {
      return {};
    }
  }

  /// Newest first.
  Future<List<String>> recent(String serviceKey) async =>
      (await _all())[serviceKey] ?? const [];

  Future<void> remember(String serviceKey, String tag) async {
    final all = await _all();
    final list = [tag, ...?all[serviceKey]?.where((t) => t != tag)];
    all[serviceKey] = list.take(maxTags).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(all));
  }
}

/// Up to [limit] of [names] that match what is typed: names that start
/// with it first, then names that contain it, ignoring case.
List<String> matchLogicTags(List<String> names, String query, {int limit = 6}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  final starts = <String>[];
  final contains = <String>[];
  for (final name in names) {
    final lower = name.toLowerCase();
    if (lower == q) continue;
    if (lower.startsWith(q)) {
      starts.add(name);
    } else if (lower.contains(q)) {
      contains.add(name);
    }
    if (starts.length >= limit) break;
  }
  return [...starts, ...contains].take(limit).toList();
}

/// Loads the tag names the suggestions come from; tests replace it.
typedef LogicTagLoader =
    Future<List<String>> Function(String host, int port, String token);

/// Asks which tag to explain. Returns the tag, or null when dismissed.
/// The tag is remembered for this device. Suggestions come from the
/// device's own tag list (`/api/tags/list`, cached on the device, no PLC
/// reads); when it has none yet, only the recent tags are offered and any
/// name can still be typed.
Future<String?> showLogicTagPrompt(
  BuildContext context,
  GatewayTarget target,
  GatewaySession session, {
  LogicTagLoader loadTags = fetchGatewayTagNames,
  LogicTagStore? store,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surface,
    builder: (_) => LogicTagSheet(
      target: target,
      session: session,
      loadTags: loadTags,
      store: store ?? LogicTagStore(),
    ),
  );
}

class LogicTagSheet extends StatefulWidget {
  const LogicTagSheet({
    super.key,
    required this.target,
    required this.session,
    required this.loadTags,
    required this.store,
  });

  final GatewayTarget target;
  final GatewaySession session;
  final LogicTagLoader loadTags;
  final LogicTagStore store;

  @override
  State<LogicTagSheet> createState() => _LogicTagSheetState();
}

class _LogicTagSheetState extends State<LogicTagSheet> {
  final TextEditingController _tag = TextEditingController();
  List<String> _recent = const [];
  List<String> _names = const [];
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadRecent());
    unawaited(_loadNames());
  }

  @override
  void dispose() {
    _tag.dispose();
    super.dispose();
  }

  Future<void> _loadRecent() async {
    try {
      final recent = await widget.store.recent(widget.target.serviceKey);
      if (mounted) setState(() => _recent = recent);
    } catch (_) {
      // No storage: the prompt works without the history.
    }
  }

  Future<void> _loadNames() async {
    try {
      final names = await widget.loadTags(
        widget.target.host,
        widget.target.port,
        widget.session.token,
      );
      if (mounted) setState(() => _names = names);
    } catch (_) {
      // Suggestions are a convenience; typing a name always works.
    }
  }

  Future<void> _submit(String raw) async {
    final tag = raw.trim();
    if (tag.isEmpty) {
      setState(() => _error = 'Enter the name of a tag.');
      return;
    }
    try {
      await widget.store.remember(widget.target.serviceKey, tag);
    } catch (_) {
      // Not remembering is not a reason to stop.
    }
    if (mounted) Navigator.pop(context, tag);
  }

  @override
  Widget build(BuildContext context) {
    final typed = _tag.text.trim();
    final suggestions = typed.isEmpty
        ? const <String>[]
        : matchLogicTags(
            _names.isNotEmpty
                ? _names
                : _recent, // no device list: at least the recent ones
            typed,
          );
    final showRecent = typed.isEmpty && _recent.isNotEmpty;
    return SingleChildScrollView(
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
            'Why is it off?',
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Name a signal: an output, a command, a status bit. The device '
            'reads its ladder program and lists the conditions in front of it.',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _tag,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.none,
            textInputAction: TextInputAction.go,
            style: AppText.mono.copyWith(color: AppColors.textPrimary),
            decoration: const InputDecoration(
              labelText: 'Tag',
              hintText: 'Conveyor_Running',
            ),
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: _submit,
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              _error!,
              style: const TextStyle(color: AppColors.red, fontSize: 13),
            ),
          ],
          if (suggestions.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final name in suggestions)
              InkWell(
                key: ValueKey('suggest:$name'),
                onTap: () => _submit(name),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  child: Text(name, style: AppText.mono),
                ),
              ),
          ],
          if (showRecent) ...[
            const SizedBox(height: 14),
            const Text('RECENT', style: AppText.label),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final name in _recent)
                  ActionChip(
                    key: ValueKey('recent:$name'),
                    label: Text(name, style: AppText.mono),
                    onPressed: () => _submit(name),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => _submit(_tag.text),
            child: const Text('Explain'),
          ),
        ],
      ),
    );
  }
}
