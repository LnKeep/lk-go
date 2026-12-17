import 'package:eip_client/core.dart';
import 'package:flutter/material.dart';

import '../theme.dart';
import '../widgets/adaptive.dart';

/// The built-in fault-code reference: pick a device family, type a code
/// ("F059", "0x22") or a word ("safety"), read the cause and what to
/// check — no PDF hunt at the machine. 248 codes across PowerFlex,
/// Kinetix, SLC/MicroLogix and Modbus, transcribed from the official
/// manuals.
class FaultLookupScreen extends StatefulWidget {
  const FaultLookupScreen({super.key, this.initialFamily});

  final String? initialFamily;

  @override
  State<FaultLookupScreen> createState() => _FaultLookupScreenState();
}

class _FaultLookupScreenState extends State<FaultLookupScreen> {
  late String _family =
      widget.initialFamily != null &&
          faultFamilies.containsKey(widget.initialFamily)
      ? widget.initialFamily!
      : 'pf52x';
  final TextEditingController _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final results = faultSearch(_family, _query.text);
    final meta = faultFamilies[_family]!;
    return Scaffold(
      appBar: AppBar(title: const Text('Fault codes')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final entry in faultFamilies.entries)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(_shortLabel(entry.key)),
                            selected: _family == entry.key,
                            onSelected: (_) =>
                                setState(() => _family = entry.key),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _query,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'Code or keyword',
                    helperText: '${meta.label} — e.g. F059, 0x22, or "safety"',
                    prefixIcon: Icon(AdaptiveIcons.of(context).search),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: results.isEmpty
                ? const Center(
                    child: Text(
                      'No matching codes in this family.',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    itemCount: results.length,
                    itemBuilder: (context, index) =>
                        _FaultCard(info: results[index], source: meta.source),
                  ),
          ),
        ],
      ),
    );
  }

  static String _shortLabel(String family) => switch (family) {
    'pf52x' => 'PF 520',
    'pf4' => 'PF 4-class',
    'pf75x' => 'PF 750',
    'kinetix5500' => 'Kinetix 5500',
    'slc_major' => 'SLC S:6',
    'modbus_exception' => 'Modbus',
    _ => family,
  };
}

class _FaultCard extends StatelessWidget {
  const _FaultCard({required this.info, required this.source});

  final FaultInfo info;
  final String source;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${info.label}  ${info.text}',
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontWeight: FontWeight.w700,
                fontFamily: AppFonts.mono,
                fontFeatures: tabularFigures,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              info.cause,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontSize: 12.5,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              'What to check: ${info.action}',
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 12.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
