import 'dart:typed_data';

import 'cip/cip_status.dart';
import 'cip/cip_types.dart';
import 'cip/message_router.dart';
import 'cip/tag_list.dart';
import 'cip/templates.dart';
import 'eip/session.dart';
import 'plc_driver.dart';

/// Allen-Bradley Logix (ControlLogix/CompactLogix) driver over
/// EtherNet/IP unconnected messaging.
class LogixDriver extends PlcDriver {
  LogixDriver(this.host, {this.slot = 0, this.port = 1, this.tcpPort = 44818});

  final String host;

  /// CPU slot in the chassis (0 for CompactLogix).
  final int slot;

  /// Backplane port for routing (1 on every Logix chassis).
  final int port;

  /// EtherNet/IP TCP port; overridable so tests can run a fake controller
  /// on an ephemeral port.
  final int tcpPort;

  late final EipSession _session = EipSession(host, port: tcpPort);

  @override
  bool get isConnected => _session.isConnected;

  @override
  Future<void> connect() => _session.connect();

  @override
  Future<void> disconnect() => _session.close();

  Future<CipResponse> _request(Uint8List embedded,
      {String? context,
      bool allowPartial = false,
      bool allowEmbeddedError = false}) async {
    final cip = CipRequest.unconnectedSend(embedded, port: port, slot: slot);
    final reply = await _session.sendRRData(cip);
    return CipResponse.parse(reply).checked(
        context: context,
        allowPartial: allowPartial,
        allowEmbeddedError: allowEmbeddedError);
  }

  /// "Tag.5": bit 5 of an integer tag. Logix has no symbolic path for
  /// single bits — reads mask the parent value, writes use
  /// Read-Modify-Write. (Members can't start with a digit, so a trailing
  /// ".<number>" is unambiguous.)
  static ({String parent, int bit})? splitBitAddress(String address) {
    final match = RegExp(r'^(.+)\.(\d{1,2})$').firstMatch(address);
    if (match == null) return null;
    return (parent: match.group(1)!, bit: int.parse(match.group(2)!));
  }

  /// Bit widths of the integer types that support bit addressing.
  static const Map<String, int> _integerBits = TagInfo.integerBitWidths;

  @override
  Future<PlcValue> read(String address) async {
    final bit = splitBitAddress(address);
    if (bit != null) {
      final parent = await read(bit.parent);
      return _bitValue(address, bit.bit, parent);
    }
    return _readDirect(address);
  }

  Future<PlcValue> _readDirect(String address) async {
    try {
      final response =
          await _request(CipRequest.readTag(address), context: address);
      return _toPlcValue(address, TagReadResult.parse(response.data));
    } on CipError catch (error) {
      // Reply too large for one packet — switch to fragmented reads.
      if (error.status != 0x06) rethrow;
      return _readFragmented(address);
    }
  }

  PlcValue _bitValue(String address, int bit, PlcValue parent) {
    final width = _integerBits[parent.typeName];
    final value = parent.value;
    if (width == null || value is! int || bit >= width) {
      throw CipError.client('$address: ${parent.typeName} has no bit $bit');
    }
    return PlcValue(
      address: address,
      typeName: 'BOOL',
      value: (value >> bit) & 1 == 1,
      raw: parent.raw,
    );
  }

  Future<PlcValue> _readFragmented(String address) async {
    final chunks = BytesBuilder();
    int? typeCode;
    int? structureHandle;
    while (true) {
      final response = await _request(
          CipRequest.readTagFragmented(address, offset: chunks.length),
          context: address,
          allowPartial: true);
      final part = TagReadResult.parse(response.data);
      typeCode = part.typeCode;
      structureHandle = part.structureHandle;
      chunks.add(part.raw);
      if (!response.isPartial) break;
      if (part.raw.isEmpty) {
        throw CipError.client('fragmented read of $address made no progress');
      }
    }
    return _toPlcValue(address,
        TagReadResult.assembled(typeCode, structureHandle, chunks.toBytes()));
  }

  PlcValue _toPlcValue(String address, TagReadResult result) {
    if (result.isStructure) {
      // Templates learned during browse() decode TIMER/COUNTER/UDT reads;
      // a STRING sniff covers strings read before any browse happened.
      final template = _templatesByHandle[result.structureHandle];
      if (template != null) {
        final decoded = template.decode(result.raw);
        final isString = template.isStringLike && decoded['DATA'] is String;
        return PlcValue(
          address: address,
          typeName: isString ? 'STRING' : template.name,
          value: isString ? decoded['DATA']! : decoded,
          raw: result.raw,
        );
      }
      final text = CipType.decodeLogixString(result.raw);
      return PlcValue(
        address: address,
        typeName: text != null
            ? 'STRING'
            : 'STRUCT:0x${result.structureHandle!.toRadixString(16)}',
        value: text ?? result.raw,
        raw: result.raw,
      );
    }
    return PlcValue(
      address: address,
      typeName: CipType.name(result.typeCode),
      value: CipType.decode(result.typeCode, result.raw),
      raw: result.raw,
    );
  }

  /// Batches reads into Multiple Service Packets (0x0A). Bit addresses
  /// are folded into one read of their parent tag first.
  @override
  Future<List<PlcBatchEntry>> readMany(List<String> addresses) async {
    final bits = <String, ({String parent, int bit})>{};
    final targets = <String>[];
    final seen = <String>{};
    for (final address in addresses) {
      final bit = splitBitAddress(address);
      if (bit != null) bits[address] = bit;
      final target = bit?.parent ?? address;
      if (seen.add(target)) targets.add(target);
    }
    final byTarget = {
      for (final entry in await _readManyDirect(targets)) entry.address: entry,
    };
    return [
      for (final address in addresses)
        bits[address] == null
            ? byTarget[address]!
            : _bitEntry(
                address, bits[address]!, byTarget[bits[address]!.parent]!),
    ];
  }

  PlcBatchEntry _bitEntry(
      String address, ({String parent, int bit}) bit, PlcBatchEntry parent) {
    final value = parent.value;
    if (value == null) return PlcBatchEntry.failed(address, parent.error!);
    try {
      return PlcBatchEntry.ok(_bitValue(address, bit.bit, value));
    } catch (error) {
      return PlcBatchEntry.failed(address, error);
    }
  }

  /// Tags whose reply does not fit (partial transfer) fall back to a
  /// fragmented read.
  Future<List<PlcBatchEntry>> _readManyDirect(List<String> addresses) async {
    final entries = <PlcBatchEntry>[];
    for (final batch in _chunkRequests(addresses)) {
      if (batch.addresses.length == 1) {
        // Not worth the wrapper — and oversized single requests must not
        // go through the multiple service packet at all.
        entries.add(await _readToEntry(batch.addresses.single));
        continue;
      }
      final outer = await _request(MultipleServicePacket.build(batch.requests),
          context: 'multiple service packet', allowEmbeddedError: true);
      final replies = MultipleServicePacket.parseReplies(outer.data);
      if (replies.length != batch.addresses.length) {
        throw CipError.client(
            'multiple service reply count ${replies.length} != '
            'request count ${batch.addresses.length}');
      }
      for (var i = 0; i < replies.length; i++) {
        final address = batch.addresses[i];
        final reply = replies[i];
        if (reply.isSuccess) {
          try {
            entries.add(PlcBatchEntry.ok(
                _toPlcValue(address, TagReadResult.parse(reply.data))));
          } catch (error) {
            entries.add(PlcBatchEntry.failed(address, error));
          }
        } else if (reply.isPartial) {
          entries.add(await _readToEntry(address));
        } else {
          entries.add(PlcBatchEntry.failed(
              address, CipError(reply.status, reply.extendedStatus, address)));
        }
      }
    }
    return entries;
  }

  Future<PlcBatchEntry> _readToEntry(String address) async {
    try {
      return PlcBatchEntry.ok(await read(address));
    } catch (error) {
      return PlcBatchEntry.failed(address, error);
    }
  }

  /// Keeps each multiple service packet under the ~500-byte UCMM limit.
  static const int _maxBatchBytes = 440;

  List<({List<String> addresses, List<Uint8List> requests})> _chunkRequests(
      List<String> addresses) {
    final batches = <({List<String> addresses, List<Uint8List> requests})>[];
    var currentAddresses = <String>[];
    var currentRequests = <Uint8List>[];
    var currentBytes = 0;
    for (final address in addresses) {
      final request = CipRequest.readTag(address);
      final cost = request.length + 2; // plus its offset-table slot
      if (currentRequests.isNotEmpty && currentBytes + cost > _maxBatchBytes) {
        batches.add((addresses: currentAddresses, requests: currentRequests));
        currentAddresses = <String>[];
        currentRequests = <Uint8List>[];
        currentBytes = 0;
      }
      currentAddresses.add(address);
      currentRequests.add(request);
      currentBytes += cost;
    }
    if (currentRequests.isNotEmpty) {
      batches.add((addresses: currentAddresses, requests: currentRequests));
    }
    return batches;
  }

  @override
  Future<void> write(String address, Object value) async {
    final bit = splitBitAddress(address);
    if (bit != null) return _writeBit(bit.parent, bit.bit, value, address);
    // Read first to learn the tag's type; simple and safe for the MVP.
    final current =
        await _request(CipRequest.readTag(address), context: address);
    final result = TagReadResult.parse(current.data);
    if (result.isStructure) {
      throw CipError.client('writing structures is not supported yet');
    }
    await _request(CipRequest.writeTag(address, result.typeCode, value),
        context: address);
  }

  /// Sets or clears one bit atomically with Read-Modify-Write, so the
  /// PLC's own writes to the other bits are never clobbered.
  Future<void> _writeBit(
      String parent, int bit, Object value, String address) async {
    final on = value == true || value == 1;
    if (value is! bool && value != 0 && value != 1) {
      throw CipError.client('$address takes true/false');
    }
    final current = await read(parent);
    final width = _integerBits[current.typeName];
    if (width == null || bit >= width) {
      throw CipError.client('$address: ${current.typeName} has no bit $bit');
    }
    // Masks are serialized bytewise, so -1 covers any width.
    final orMask = on ? 1 << bit : 0;
    final andMask = on ? -1 : ~(1 << bit);
    await _request(
        CipRequest.readModifyWrite(parent, width ~/ 8, orMask, andMask),
        context: address);
  }

  /// The controller's project name (what the .ACD is saved as) — read
  /// from the Rockwell "Program Name" object (class 0x64). Returns null
  /// when the target does not implement it (Micro800, non-Logix gear).
  Future<String?> controllerName() async {
    try {
      final reply = await _request(CipRequest.getAttributesAll(0x64, 0x01),
          context: 'controller name');
      return parseControllerName(reply.data);
    } on Object {
      return null;
    }
  }

  /// Reply layout: UINT16 character count, then ASCII characters.
  /// Anything implausible (empty, over 64 chars, non-printable bytes)
  /// returns null rather than a garbage title.
  static String? parseControllerName(Uint8List data) {
    if (data.length < 2) return null;
    final length = ByteData.sublistView(data).getUint16(0, Endian.little);
    if (length == 0 || length > 64 || data.length < 2 + length) return null;
    final chars = data.sublist(2, 2 + length);
    if (chars.any((c) => c < 0x20 || c > 0x7E)) return null;
    return String.fromCharCodes(chars);
  }

  @override
  Future<List<TagInfo>> browse() async {
    final controllerTags = await _browseScope(null);
    final tags = <TagInfo>[];
    for (final entry in controllerTags) {
      if (entry.isSystem) continue;
      if (entry.isProgram) {
        for (final sub in await _browseScope(entry.name)) {
          if (sub.isSystem || sub.isProgram) continue;
          tags.add(await _toTagInfo(sub, scope: entry.name));
        }
      } else {
        tags.add(await _toTagInfo(entry));
      }
    }
    return tags;
  }

  /// Templates fetched this session, by template instance and by the
  /// structure handle (CRC) that Read Tag replies carry.
  final Map<int, CipTemplate> _templates = {};
  final Map<int, CipTemplate> _templatesByHandle = {};

  /// Template instances that failed to load; not retried this session.
  final Set<int> _templateFailures = {};

  /// Keeps each Read Template chunk inside the UCMM reply limit.
  static const int _templateChunkBytes = 388;

  Future<CipTemplate?> _template(int instanceId,
      {Set<int> resolving = const {}}) async {
    final cached = _templates[instanceId];
    if (cached != null) return cached;
    if (_templateFailures.contains(instanceId) ||
        resolving.contains(instanceId)) {
      return null;
    }
    try {
      final reply = await _request(TemplateRequest.attributes(instanceId),
          context: 'template $instanceId attributes');
      final attributes = TemplateAttributes.parse(reply.data);
      final definition = BytesBuilder();
      while (definition.length < attributes.definitionBytes) {
        final remaining = attributes.definitionBytes - definition.length;
        final chunk =
            remaining < _templateChunkBytes ? remaining : _templateChunkBytes;
        final part = await _request(
            TemplateRequest.read(instanceId, definition.length, chunk),
            context: 'template $instanceId definition',
            allowPartial: true);
        if (part.data.isEmpty) {
          throw CipError.client('template $instanceId read made no progress');
        }
        definition.add(part.data);
      }
      final template =
          CipTemplate.parse(instanceId, attributes, definition.toBytes());
      // Resolve nested structure members (a UDT holding a TIMER, ...).
      final guard = {...resolving, instanceId};
      for (final member in template.unresolvedStructMembers) {
        member.structTemplate =
            await _template(member.baseType, resolving: guard);
      }
      _templates[instanceId] = template;
      _templatesByHandle[template.handle] = template;
      return template;
    } on Object {
      _templateFailures.add(instanceId);
      return null;
    }
  }

  /// Builds the member sub-tags of a structure tag, recursively for
  /// nested structures. Integer members expand to bits and array members
  /// to elements — that is where I/O points live (Local:1:I.Data.3).
  /// [depth] caps runaway nesting.
  List<TagInfo> _memberInfos(String parent, CipTemplate template,
      {int depth = 0}) {
    if (depth >= 3 || template.isStringLike) return const [];
    final infos = <TagInfo>[];
    for (final member in template.visibleMembers) {
      final path = '$parent.${member.name}';
      if (member.isStructure) {
        final nested = member.structTemplate;
        final stringLike = nested?.isStringLike ?? false;
        infos.add(TagInfo(
          name: path,
          typeName: stringLike ? 'STRING' : member.typeName,
          isStructure: !stringLike,
          members: nested == null || stringLike
              ? const []
              : _memberInfos(path, nested, depth: depth + 1),
        ));
        continue;
      }
      final typeName = member.typeName;
      if (member.isArray && member.info > 1) {
        final count =
            member.info > _maxArrayElements ? _maxArrayElements : member.info;
        infos.add(TagInfo(
          name: path,
          typeName: typeName,
          dimensions: 1,
          members: [
            for (var i = 0; i < count; i++)
              TagInfo(
                name: '$path[$i]',
                typeName: typeName,
                members: _bitInfos('$path[$i]', typeName),
              ),
          ],
        ));
        continue;
      }
      infos.add(TagInfo(
        name: path,
        typeName: typeName,
        members: _bitInfos(path, typeName),
      ));
    }
    return infos;
  }

  Future<List<SymbolEntry>> _browseScope(String? program) async {
    final entries = <SymbolEntry>[];
    var instance = 0;
    while (true) {
      final response = await _request(
          TagListRequest.build(instance, program: program),
          context: program ?? 'controller scope',
          allowPartial: true);
      final batch = parseTagListData(response.data);
      entries.addAll(batch);
      if (!response.isPartial || batch.isEmpty) return entries;
      instance = batch.last.instanceId + 1;
    }
  }

  /// Array tags expand to at most this many element rows.
  static const int _maxArrayElements = 32;

  /// Individual bits of an integer tag, addressable as "Tag.5".
  List<TagInfo> _bitInfos(String name, String typeName) =>
      TagInfo.bitChildren(name, typeName);

  Future<TagInfo> _toTagInfo(SymbolEntry entry, {String? scope}) async {
    final name = scope == null ? entry.name : '$scope.${entry.name}';
    final count = entry.elementCount > _maxArrayElements
        ? _maxArrayElements
        : entry.elementCount;
    if (!entry.isStructure) {
      final typeName = CipType.name(entry.typeCode);
      return TagInfo(
        name: name,
        typeName: typeName,
        dimensions: entry.dimensions,
        members: entry.dimensions == 0
            ? _bitInfos(name, typeName)
            : [
                for (var i = 0; i < count; i++)
                  TagInfo(
                    name: '$name[$i]',
                    typeName: typeName,
                    members: _bitInfos('$name[$i]', typeName),
                  ),
              ],
      );
    }
    final template = await _template(entry.typeCode);
    if (template == null) {
      return TagInfo(
        name: name,
        typeName: 'STRUCT:0x${entry.typeCode.toRadixString(16)}',
        dimensions: entry.dimensions,
        isStructure: true,
      );
    }
    if (template.isStringLike) {
      return TagInfo(
        name: name,
        typeName: 'STRING',
        dimensions: entry.dimensions,
        members: [
          for (var i = 0; i < count; i++)
            TagInfo(name: '$name[$i]', typeName: 'STRING'),
        ],
      );
    }
    return TagInfo(
      name: name,
      typeName: template.name,
      dimensions: entry.dimensions,
      isStructure: true,
      members: entry.dimensions == 0
          ? _memberInfos(name, template)
          : [
              for (var i = 0; i < count; i++)
                TagInfo(
                  name: '$name[$i]',
                  typeName: template.name,
                  isStructure: true,
                  members: _memberInfos('$name[$i]', template),
                ),
            ],
    );
  }
}
