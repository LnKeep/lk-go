/// Legacy Allen-Bradley driver: SLC-500 / MicroLogix / PLC-5 over
/// EtherNet/IP Execute PCCC (service 0x4B on class 0x67, unconnected).
///
/// The SLC family reads data files with protected typed logical commands
/// and discovers the file directory, so the tag tree fills itself. The
/// PLC-5 family (experimental — no hardware verification yet) uses
/// word-range commands with logical ASCII addresses and no discovery;
/// points come from the per-connection address book instead.
///
/// Plain word elements of N/F/B/L/S files are grouped into range reads —
/// one PCCC round trip instead of twenty; when a processor rejects a
/// range, the driver falls back to per-element reads for that range only.
/// Old processors accept very few concurrent connections: everything
/// shares the one EipSession, which serializes requests by design.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../cip/epath.dart';
import '../cip/message_router.dart';
import '../eip/session.dart';
import '../plc_driver.dart';
import 'file_directory.dart';
import 'pccc_frames.dart';
import 'plc5_codec.dart';
import 'range_planner.dart';
import 'slc_address.dart';
import 'slc_codec.dart';

/// Which legacy family the connection speaks.
enum AbLegacyFamily { slc, plc5 }

/// Executes PCCC commands through an [EipSession], one TNS per request.
class PcccClient {
  PcccClient(this._session);

  final EipSession _session;
  final PcccTransactions _transactions = PcccTransactions();

  /// Builds the PCCC frame with a fresh TNS, wraps it in Execute PCCC,
  /// sends it unconnected, and returns the parsed PCCC payload.
  Future<Uint8List> execute(Uint8List Function(int tns) build) async {
    final tns = _transactions.next();
    final cip = CipRequest.build(
        CipService.executePccc, encodeLogicalPath(0x67, 0x01), build(tns));
    final reply = await _session.sendRRData(cip);
    final response = CipResponse.parse(reply).checked(context: 'Execute PCCC');
    return parsePcccReply(response.data, expectTns: tns);
  }
}

class AbLegacyDriver extends PlcDriver {
  AbLegacyDriver(
    this.host, {
    this.family = AbLegacyFamily.slc,
    this.tcpPort = 44818,
    int maxRangeWords = 60,
  }) : maxRangeWords =
            maxRangeWords < 4 ? 4 : (maxRangeWords > 118 ? 118 : maxRangeWords);

  final String host;
  final int tcpPort;
  final AbLegacyFamily family;

  /// Cap on one range read, in 16-bit words (PCCC ceiling ~118).
  final int maxRangeWords;

  static const int _maxGapElements = 4;
  static const int _maxTags = 2000;

  EipSession? _session;
  PcccClient? _pccc;

  @override
  bool get isConnected => _session?.isConnected ?? false;

  @override
  Future<void> connect() async {
    if (isConnected) return;
    final session = EipSession(host, port: tcpPort);
    await session.connect();
    _session = session;
    _pccc = PcccClient(session);
  }

  @override
  Future<void> disconnect() async {
    final session = _session;
    _session = null;
    _pccc = null;
    await session?.close();
  }

  PcccClient get _client {
    final pccc = _pccc;
    if (pccc == null) throw PcccError('not connected');
    return pccc;
  }

  // ── read ────────────────────────────────────────────────────────────

  @override
  Future<PlcValue> read(String address) async {
    final entry = (await readMany([address])).first;
    final value = entry.value;
    if (value == null) throw entry.error!;
    return value;
  }

  @override
  Future<List<PlcBatchEntry>> readMany(List<String> addresses) async {
    if (addresses.isEmpty) return const [];
    final pccc = _client;

    final resolved = <SlcAddress?>[];
    final resolveErrors = <String?>[];
    for (final name in addresses) {
      try {
        resolved.add(SlcAddress.parse(name));
        resolveErrors.add(null);
      } on FormatException catch (error) {
        resolved.add(null);
        resolveErrors.add(error.message);
      }
    }

    // Plain word elements of N/F/B/L/S files -> grouped range reads.
    final grouped = <String, ({SlcAddress sample, Set<int> elements})>{};
    for (final parsed in resolved) {
      if (parsed != null && parsed.groupable) {
        grouped
            .putIfAbsent(
                parsed.prefix, () => (sample: parsed, elements: <int>{}))
            .elements
            .add(parsed.element);
      }
    }

    final data = <(String, int), ({Object value, Uint8List raw})>{};
    final errors = <(String, int), String>{};
    for (final group in grouped.entries) {
      if (family == AbLegacyFamily.plc5) {
        await _readPlc5Ranges(pccc, group.value.sample,
            group.value.elements.toList()..sort(), data, errors);
      } else {
        await _readSlcRanges(pccc, group.value.sample,
            group.value.elements.toList()..sort(), data, errors);
      }
    }

    // Everything else reads individually, deduplicated per wire request.
    final singles =
        <String, ({Object? value, Uint8List? raw, String? error})>{};
    for (final parsed in resolved) {
      if (parsed == null || parsed.groupable) continue;
      if (family == AbLegacyFamily.slc &&
          (parsed.letter == 'T' || parsed.letter == 'C') &&
          parsed.member == null &&
          parsed.bit == null) {
        continue; // refused at assembly; skip the wasted element read
      }
      final key = _singleKey(parsed);
      if (singles.containsKey(key)) continue;
      try {
        final result = family == AbLegacyFamily.plc5
            ? await _readPlc5Single(pccc, parsed)
            : await _readSlcElement(pccc, parsed);
        singles[key] = (value: result.value, raw: result.raw, error: null);
      } on Exception catch (error) {
        singles[key] = (value: null, raw: null, error: error.toString());
      }
    }

    final out = <PlcBatchEntry>[];
    for (var i = 0; i < addresses.length; i++) {
      final name = addresses[i];
      final parsed = resolved[i];
      if (parsed == null) {
        out.add(PlcBatchEntry.failed(name, PcccError(resolveErrors[i]!)));
        continue;
      }
      if (parsed.groupable) {
        final key = (parsed.prefix, parsed.element);
        final hit = data[key];
        if (hit != null) {
          out.add(PlcBatchEntry.ok(PlcValue(
              address: name,
              typeName: parsed.defaultType,
              value: hit.value,
              raw: hit.raw)));
        } else {
          out.add(PlcBatchEntry.failed(
              name, PcccError(errors[key] ?? 'no response')));
        }
        continue;
      }
      if (family == AbLegacyFamily.slc &&
          (parsed.letter == 'T' || parsed.letter == 'C') &&
          parsed.member == null &&
          parsed.bit == null) {
        out.add(PlcBatchEntry.failed(
            name,
            PcccError('${parsed.canonical}: read a member instead '
                '(.PRE, .ACC, .DN, ...)')));
        continue;
      }
      final single = singles[_singleKey(parsed)]!;
      final raw = single.raw;
      if (single.error != null || raw == null) {
        out.add(PlcBatchEntry.failed(
            name, PcccError(single.error ?? 'no response')));
        continue;
      }
      try {
        // The cached element bytes serve every member/bit of the element.
        final value = family == AbLegacyFamily.plc5
            ? single.value!
            : extractSlcValue(parsed, raw);
        out.add(PlcBatchEntry.ok(PlcValue(
            address: name,
            typeName: parsed.defaultType,
            value: value,
            raw: raw)));
      } on Exception catch (error) {
        out.add(PlcBatchEntry.failed(name, error));
      }
    }
    return out;
  }

  /// Wire-request key: SLC member/bit reads share one element read; the
  /// PLC-5 path addresses members in ASCII, so each canonical is its own.
  String _singleKey(SlcAddress parsed) {
    if (family == AbLegacyFamily.plc5) return parsed.canonical;
    final word = parsed.word;
    return '${parsed.prefix}:${parsed.element}${word == null ? '' : '.$word'}';
  }

  Future<void> _readSlcRanges(
    PcccClient pccc,
    SlcAddress sample,
    List<int> elements,
    Map<(String, int), ({Object value, Uint8List raw})> data,
    Map<(String, int), String> errors,
  ) async {
    final letter = sample.letter;
    final prefix = sample.prefix;
    final size = slcElementSizes[letter] ?? 2;
    final maxLen = math.max(1, (maxRangeWords * 2) ~/ size);
    final ranges = planRanges([for (final e in elements) (offset: e, size: 1)],
        _maxGapElements, maxLen);
    for (final range in ranges) {
      final wanted = [
        for (final e in elements)
          if (e >= range.start && e < range.start + range.count) e
      ];
      final base = SlcAddress(
          letter: letter, fileNumber: sample.fileNumber, element: range.start);
      try {
        final payload = await pccc.execute(
            (tns) => buildSlcTypedRead(tns, base, elementCount: range.count));
        if (payload.length < range.count * size) {
          throw PcccError('$prefix:${range.start}: expected '
              '${range.count * size} bytes, got ${payload.length}');
        }
        for (final e in wanted) {
          final off = (e - range.start) * size;
          final raw = Uint8List.sublistView(payload, off, off + size);
          data[(prefix, e)] = (value: decodeSlcElement(letter, raw), raw: raw);
        }
      } on Exception catch (rangeError) {
        if (range.count == 1) {
          for (final e in wanted) {
            errors[(prefix, e)] = rangeError.toString();
          }
          continue;
        }
        // Range rejected (old firmware) — per-element fallback, only for
        // the elements actually requested.
        for (final e in wanted) {
          final one = SlcAddress(
              letter: letter, fileNumber: sample.fileNumber, element: e);
          try {
            final payload =
                await pccc.execute((tns) => buildSlcTypedRead(tns, one));
            final raw = Uint8List.sublistView(payload, 0, size);
            data[(prefix, e)] =
                (value: decodeSlcElement(letter, raw), raw: raw);
          } on Exception catch (error) {
            errors[(prefix, e)] = error.toString();
          }
        }
      }
    }
  }

  /// One element read; members and bits get extracted from these bytes.
  Future<({Object value, Uint8List raw})> _readSlcElement(
      PcccClient pccc, SlcAddress parsed) async {
    final payload = await pccc.execute((tns) => buildSlcTypedRead(tns, parsed));
    final size = slcReadByteSize(parsed);
    if (payload.length < size) {
      throw PcccError('${parsed.canonical}: short reply');
    }
    final raw = Uint8List.sublistView(payload, 0, size);
    return (value: extractSlcValue(parsed, raw), raw: raw);
  }

  // ── PLC-5 word-range path ───────────────────────────────────────────

  Future<List<int>> _plc5ReadWords(
      PcccClient pccc, String address, int words) async {
    final payload = await pccc
        .execute((tns) => buildPlc5WordRangeRead(tns, address, words));
    final got = plc5WordsFromBytes(payload);
    if (got.length < words) {
      throw PcccError('$address: expected $words words, got ${got.length}');
    }
    return got.sublist(0, words);
  }

  Future<void> _readPlc5Ranges(
    PcccClient pccc,
    SlcAddress sample,
    List<int> elements,
    Map<(String, int), ({Object value, Uint8List raw})> data,
    Map<(String, int), String> errors,
  ) async {
    final letter = sample.letter;
    final prefix = sample.prefix;
    final wordsPerElement = plc5WordsPerElement[letter] ?? 1;
    final maxElements = math.max(
        1, math.min(maxRangeWords, plc5MaxWordsPerRead) ~/ wordsPerElement);
    final ranges = planRanges([for (final e in elements) (offset: e, size: 1)],
        _maxGapElements, maxElements);
    for (final range in ranges) {
      final wanted = [
        for (final e in elements)
          if (e >= range.start && e < range.start + range.count) e
      ];
      try {
        final words = await _plc5ReadWords(
            pccc, '$prefix:${range.start}', range.count * wordsPerElement);
        for (final e in wanted) {
          final off = (e - range.start) * wordsPerElement;
          final slice = words.sublist(off, off + wordsPerElement);
          data[(prefix, e)] = (
            value: plc5WordsToValue(slice, letter),
            raw: Uint8List.fromList([
              for (final w in slice) ...[w & 0xFF, (w >> 8) & 0xFF]
            ]),
          );
        }
      } on Exception catch (error) {
        for (final e in wanted) {
          errors[(prefix, e)] = error.toString();
        }
      }
    }
  }

  /// One non-groupable address (bit / member / I-O word) -> value.
  Future<({Object value, Uint8List raw})> _readPlc5Single(
      PcccClient pccc, SlcAddress parsed) async {
    if (parsed.letter == 'ST') {
      throw PcccError('ST files are not supported on the PLC-5 path yet');
    }
    final wordsPerElement = plc5WordsPerElement[parsed.letter] ?? 1;
    List<int> words;
    Object value;
    if (parsed.member != null || parsed.word != null) {
      final base = parsed.canonical.split('/').first;
      words = await _plc5ReadWords(pccc, base, 1);
      value = words[0];
    } else {
      words = await _plc5ReadWords(
          pccc, '${parsed.prefix}:${parsed.element}', wordsPerElement);
      value = plc5WordsToValue(words, parsed.letter);
    }
    final bit = parsed.bit;
    if (bit != null) {
      value = (words[0] >> bit) & 1 == 1;
    } else if (slcBoolMembers.contains(parsed.member)) {
      value = value != 0;
    }
    final raw = Uint8List.fromList([
      for (final w in words) ...[w & 0xFF, (w >> 8) & 0xFF]
    ]);
    return (value: value, raw: raw);
  }

  // ── write ───────────────────────────────────────────────────────────

  @override
  Future<void> write(String address, Object value) async {
    final pccc = _client;
    final parsed = SlcAddress.parse(address);
    if (!parsed.writable) {
      throw PcccError(_readOnlyReason(parsed));
    }
    if (const ['T', 'C', 'R'].contains(parsed.letter) &&
        parsed.member == null &&
        parsed.bit == null) {
      throw PcccError('${parsed.canonical}: write a member instead '
          '(${parsed.letter}${parsed.fileNumber ?? ''}:'
          '${parsed.element}.PRE)');
    }
    final coerced = _coerce(value, parsed);
    if (family == AbLegacyFamily.plc5) {
      await _writePlc5(pccc, parsed, coerced);
      return;
    }
    final bit = parsed.bit;
    if (bit != null) {
      await pccc.execute(
          (tns) => buildSlcMaskedBitWrite(tns, parsed, bit, _asBool(coerced)));
      return;
    }
    if (parsed.member != null) {
      final bytes = encodeSlcValue('N', coerced); // members are 16-bit words
      await pccc.execute((tns) => buildSlcTypedWrite(tns, parsed, bytes));
      return;
    }
    final bytes = encodeSlcValue(parsed.letter, coerced);
    await pccc.execute((tns) => buildSlcTypedWrite(tns, parsed, bytes));
  }

  Future<void> _writePlc5(
      PcccClient pccc, SlcAddress parsed, Object value) async {
    final base = parsed.canonical.split('/').first;
    final bit = parsed.bit;
    if (bit != null) {
      // Read-modify-write: PCCC word-range has no atomic bit write.
      final words = await _plc5ReadWords(pccc, base, 1);
      var word = words[0];
      word = _asBool(value) ? (word | (1 << bit)) : (word & ~(1 << bit));
      await pccc.execute((tns) => buildPlc5WordRangeWrite(tns, base, [word]));
      return;
    }
    if (parsed.member != null) {
      final word = (value as num).toInt() & 0xFFFF;
      await pccc.execute((tns) => buildPlc5WordRangeWrite(tns, base, [word]));
      return;
    }
    await pccc.execute((tns) => buildPlc5WordRangeWrite(
        tns, base, plc5ValueToWords(value, parsed.letter)));
  }

  String _readOnlyReason(SlcAddress parsed) {
    if (parsed.letter == 'I') {
      return 'the input image file (I) is read-only';
    }
    if (parsed.letter == 'S') {
      return 'the status file (S) is read-only in this app';
    }
    if (parsed.letter == 'ST' || parsed.letter == 'A') {
      return 'string file writes are not supported yet';
    }
    return '.${parsed.member} is processor-owned state and cannot be written';
  }

  static bool _asBool(Object value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    return const ['1', 'true', 'on'].contains('$value'.trim().toLowerCase());
  }

  static Object _coerce(Object value, SlcAddress parsed) {
    if (value is! String) return value;
    final text = value.trim();
    switch (parsed.defaultType) {
      case 'BOOL':
        return const ['1', 'true', 'on'].contains(text.toLowerCase()) ? 1 : 0;
      case 'REAL':
        return double.tryParse(text) ?? value;
      case 'INT':
      case 'DINT':
        final parsedNumber = double.tryParse(text);
        return parsedNumber == null ? value : parsedNumber.toInt();
    }
    return value;
  }

  // ── discovery ───────────────────────────────────────────────────────

  @override
  Future<List<TagInfo>> browse() async {
    if (family == AbLegacyFamily.plc5) return const [];
    final pccc = _client;
    Map<String, int> files;
    try {
      files = await _readFileDirectory(pccc);
    } on Exception {
      // Directory layouts vary by catalog family; probing the standard
      // files keeps the tree useful when the layout is unknown.
      files = await _probeFiles(pccc);
    }
    if (files.isEmpty) {
      throw PcccError('no data files found in the processor '
          '(is this an SLC-500/MicroLogix?)');
    }
    return _fileTags(files);
  }

  Future<Map<String, int>> _readFileDirectory(PcccClient pccc) async {
    final typePayload =
        await pccc.execute((tns) => buildProcessorTypeRequest(tns));
    final processor = parseProcessorType(typePayload);
    final layout = sys0LayoutFor(processor);
    final sizePayload =
        await pccc.execute((tns) => buildDirectorySizeRequest(tns, layout));
    final size = parseDirectorySize(sizePayload, layout);
    if (size <= 0 || size > 0xFFFE) {
      throw PcccError('implausible file 0 size $size');
    }
    final assembled = BytesBuilder();
    var offsetWords = 0;
    while (assembled.length < size) {
      final remaining = size - assembled.length;
      final chunk = remaining > 0x50 ? 0x50 : remaining;
      final payload = await pccc.execute(
          (tns) => buildDirectoryChunkRequest(tns, layout, offsetWords, chunk));
      if (payload.isEmpty) throw PcccError('empty file 0 chunk');
      offsetWords += payload.length ~/ 2;
      assembled.add(payload);
    }
    final files = parseFile0(layout, assembled.toBytes());
    if (files.isEmpty) throw PcccError('no data files in the directory');
    return files;
  }

  /// Fallback discovery: probe the RSLogix default files and find each
  /// one's element count by doubling + binary search (worst case ~16
  /// reads per file — only ever runs when the directory read failed).
  Future<Map<String, int>> _probeFiles(PcccClient pccc) async {
    const candidates = ['S', 'B3', 'T4', 'C5', 'N7', 'F8', 'L9', 'ST10'];
    final files = <String, int>{};
    for (final name in candidates) {
      final letter = name == 'S' ? 'S' : name.replaceAll(RegExp(r'\d'), '');
      final fileNumber =
          name == 'S' ? null : int.parse(name.replaceAll(RegExp(r'\D'), ''));
      Future<bool> readable(int element) async {
        try {
          await pccc.execute((tns) => buildSlcTypedRead(
              tns,
              SlcAddress(
                  letter: letter, fileNumber: fileNumber, element: element)));
          return true;
        } on Exception {
          return false;
        }
      }

      if (!await readable(0)) continue;
      var known = 0;
      var probe = 1;
      while (probe < 256 && await readable(probe)) {
        known = probe;
        probe *= 2;
      }
      var low = known; // highest readable
      var high = math.min(probe, 256); // lowest unreadable (or cap)
      while (high - low > 1) {
        final mid = (low + high) ~/ 2;
        if (await readable(mid)) {
          low = mid;
        } else {
          high = mid;
        }
      }
      files[name] = low + 1;
    }
    return files;
  }

  List<TagInfo> _fileTags(Map<String, int> files) {
    final fileRe = RegExp(r'^([A-Z]{1,2})(\d*)$');
    final out = <TagInfo>[];
    var total = 0;
    for (final name in files.keys.toList()..sort()) {
      final match = fileRe.firstMatch(name.toUpperCase());
      if (match == null) continue;
      final letter = match.group(1)!;
      final type = slcFileTypes[letter];
      if (type == null) continue;
      final elements = files[name] ?? 0;
      if (elements <= 0) continue;
      final members = <TagInfo>[];
      for (var i = 0; i < elements && total < _maxTags; i++, total++) {
        final address = '$name:$i';
        switch (letter) {
          case 'T':
          case 'C':
            members.add(TagInfo(
              name: address,
              typeName: type,
              isStructure: true,
              members: [
                TagInfo(name: '$address.PRE', typeName: 'INT'),
                TagInfo(name: '$address.ACC', typeName: 'INT'),
                for (final flag in letter == 'T'
                    ? const ['EN', 'TT', 'DN']
                    : const ['CU', 'CD', 'DN', 'OV', 'UN', 'UA'])
                  TagInfo(name: '$address.$flag', typeName: 'BOOL'),
              ],
            ));
          case 'ST':
            members.add(TagInfo(name: address, typeName: 'STRING'));
          case 'F':
          case 'L':
            members.add(TagInfo(name: address, typeName: type));
          default:
            members.add(TagInfo(
                name: address,
                typeName: type,
                members: TagInfo.bitChildren(address, type)));
        }
      }
      out.add(TagInfo(
        name: name,
        typeName: '$type file',
        isStructure: true,
        members: members,
      ));
      if (total >= _maxTags) break;
    }
    return out;
  }
}
