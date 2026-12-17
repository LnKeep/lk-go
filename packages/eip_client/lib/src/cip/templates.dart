import 'dart:convert';
import 'dart:typed_data';

import 'cip_status.dart';
import 'cip_types.dart';
import 'epath.dart';
import 'message_router.dart';

/// Structure template support: TIMER, COUNTER, CONTROL, STRING and user
/// UDTs. Templates live in the Template Object (class 0x6C); reading one
/// takes a Get Attribute List for the sizes plus a Read Template (0x4C)
/// for the member table and names.
class TemplateRequest {
  static const int templateClass = 0x6C;
  static const int getAttributeList = 0x03;
  static const int readTemplate = 0x4C;

  /// Attributes: 1 structure handle, 2 member count,
  /// 4 definition size (32-bit words), 5 structure size (bytes).
  static Uint8List attributes(int instanceId) {
    final data = ByteData(10)
      ..setUint16(0, 4, Endian.little)
      ..setUint16(2, 1, Endian.little)
      ..setUint16(4, 2, Endian.little)
      ..setUint16(6, 4, Endian.little)
      ..setUint16(8, 5, Endian.little);
    return CipRequest.build(
        getAttributeList,
        encodeLogicalPath(templateClass, instanceId),
        data.buffer.asUint8List());
  }

  static Uint8List read(int instanceId, int offset, int bytes) {
    final data = ByteData(6)
      ..setUint32(0, offset, Endian.little)
      ..setUint16(4, bytes, Endian.little);
    return CipRequest.build(
        readTemplate,
        encodeLogicalPath(templateClass, instanceId),
        data.buffer.asUint8List());
  }
}

/// The sizes and handle of one template, from Get Attribute List.
class TemplateAttributes {
  TemplateAttributes({
    required this.handle,
    required this.memberCount,
    required this.definitionWords,
    required this.structureSize,
  });

  /// The 16-bit CRC that Read Tag replies carry as the structure handle.
  final int handle;

  final int memberCount;

  /// Object definition size in 32-bit words; the definition bytes to
  /// read are `definitionWords * 4 - 23`.
  final int definitionWords;

  /// Size of one structure instance on the wire, in bytes.
  final int structureSize;

  int get definitionBytes => definitionWords * 4 - 23;

  static TemplateAttributes parse(Uint8List data) {
    final bd = ByteData.sublistView(data);
    if (data.length < 2) {
      throw CipError.client('template attribute reply shorter than a count');
    }
    final count = bd.getUint16(0, Endian.little);
    var offset = 2;
    int? handle, members, words, size;
    for (var i = 0; i < count; i++) {
      if (offset + 4 > data.length) {
        throw CipError.client('template attribute reply truncated');
      }
      final id = bd.getUint16(offset, Endian.little);
      final status = bd.getUint16(offset + 2, Endian.little);
      offset += 4;
      final wide = id == 4 || id == 5;
      if (status != 0) {
        throw CipError.client('template attribute $id failed, status $status');
      }
      if (offset + (wide ? 4 : 2) > data.length) {
        throw CipError.client('template attribute $id truncated');
      }
      final value = wide
          ? bd.getUint32(offset, Endian.little)
          : bd.getUint16(offset, Endian.little);
      offset += wide ? 4 : 2;
      switch (id) {
        case 1:
          handle = value;
        case 2:
          members = value;
        case 4:
          words = value;
        case 5:
          size = value;
      }
    }
    if (handle == null || members == null || words == null || size == null) {
      throw CipError.client('template attribute reply is missing attributes');
    }
    return TemplateAttributes(
        handle: handle,
        memberCount: members,
        definitionWords: words,
        structureSize: size);
  }
}

/// One member of a structure template.
class TemplateMember {
  TemplateMember({
    required this.name,
    required this.info,
    required this.rawType,
    required this.offset,
    this.structTemplate,
  });

  final String name;

  /// Array element count for array members, bit number for BOOL members
  /// hosted inside a word, 0/1 otherwise.
  final int info;

  final int rawType;

  /// Byte offset of the member inside the structure.
  final int offset;

  /// Resolved template for structure members; the driver fills this in.
  CipTemplate? structTemplate;

  bool get isStructure => rawType & 0x8000 != 0;
  bool get isArray => rawType & 0x2000 != 0;
  int get baseType => rawType & 0x0FFF;

  /// BOOL members packed into a host word: [info] is the bit number.
  bool get isBitBool =>
      !isArray && !isStructure && baseType == CipType.boolType;

  /// Host words and padding the controller adds; not part of the UDT as
  /// the user sees it.
  bool get isHidden =>
      name.isEmpty || name.startsWith('__') || name.startsWith('ZZZZZZZZZZ');

  String get typeName => isStructure
      ? (structTemplate?.name ??
          'STRUCT:0x${baseType.toRadixString(16).padLeft(4, '0')}')
      : CipType.name(baseType);
}

/// A parsed structure template: name plus decoded member table.
class CipTemplate {
  CipTemplate({
    required this.instanceId,
    required this.handle,
    required this.name,
    required this.structureSize,
    required this.members,
  });

  final int instanceId;
  final int handle;
  final String name;
  final int structureSize;
  final List<TemplateMember> members;

  List<TemplateMember> get visibleMembers => [
        for (final m in members)
          if (!m.isHidden) m
      ];

  /// The LEN + DATA shape shared by STRING and user STRINGxx types.
  bool get isStringLike {
    final visible = visibleMembers;
    if (visible.length != 2) return false;
    final len = visible[0];
    final data = visible[1];
    return len.name == 'LEN' &&
        len.baseType == CipType.dint &&
        data.name == 'DATA' &&
        data.baseType == CipType.sint;
  }

  /// Parses the Read Template definition bytes: [memberCount] entries of
  /// (info u16, type u16, offset u32), then the template name (up to the
  /// first ';') and the member names, all null-terminated.
  static CipTemplate parse(
      int instanceId, TemplateAttributes attributes, Uint8List definition) {
    final tableBytes = attributes.memberCount * 8;
    if (definition.length < tableBytes) {
      throw CipError.client('template definition shorter than member table');
    }
    final bd = ByteData.sublistView(definition);
    final entries = <({int info, int type, int offset})>[];
    for (var i = 0; i < attributes.memberCount; i++) {
      entries.add((
        info: bd.getUint16(i * 8, Endian.little),
        type: bd.getUint16(i * 8 + 2, Endian.little),
        offset: bd.getUint32(i * 8 + 4, Endian.little),
      ));
    }

    final names = <String>[];
    var start = tableBytes;
    for (var i = tableBytes; i <= definition.length; i++) {
      if (i == definition.length || definition[i] == 0) {
        names.add(
            ascii.decode(definition.sublist(start, i), allowInvalid: true));
        start = i + 1;
      }
    }
    // First string is "Name" or "Name;extra"; the rest are member names.
    final templateName =
        names.isEmpty ? '' : names.first.split(';').first.trim();
    final members = <TemplateMember>[
      for (var i = 0; i < entries.length; i++)
        TemplateMember(
          name: 1 + i < names.length ? names[1 + i] : '',
          info: entries[i].info,
          rawType: entries[i].type,
          offset: entries[i].offset,
        ),
    ];
    return CipTemplate(
      instanceId: instanceId,
      handle: attributes.handle,
      name: templateName.isEmpty ? 'STRUCT:$instanceId' : templateName,
      structureSize: attributes.structureSize,
      members: members,
    );
  }

  /// Nested template instances this template references and has not
  /// resolved yet; the driver fetches them and fills [TemplateMember
  /// .structTemplate].
  Iterable<TemplateMember> get unresolvedStructMembers =>
      members.where((m) => m.isStructure && m.structTemplate == null);

  /// Decodes one structure instance into member name -> value. Members
  /// that cannot be decoded (unknown type, truncated payload) are left
  /// out rather than failing the whole read.
  Map<String, Object> decode(Uint8List raw) {
    if (isStringLike) {
      final text = CipType.decodeLogixString(raw);
      if (text != null) return {'LEN': text.length, 'DATA': text};
    }
    final out = <String, Object>{};
    for (final member in visibleMembers) {
      final value = _decodeMember(member, raw);
      if (value != null) out[member.name] = value;
    }
    return out;
  }

  Object? _decodeMember(TemplateMember member, Uint8List raw) {
    if (member.isBitBool) {
      final byte = member.offset + member.info ~/ 8;
      if (byte >= raw.length) return null;
      return raw[byte] & (1 << (member.info % 8)) != 0;
    }
    if (member.isStructure) {
      final nested = member.structTemplate;
      if (nested == null) return null;
      final end = member.offset + nested.structureSize;
      if (end > raw.length) return null;
      final map = nested.decode(Uint8List.sublistView(raw, member.offset, end));
      if (nested.isStringLike && map['DATA'] is String) return map['DATA'];
      return map;
    }
    final size = CipType.sizes[member.baseType];
    if (size == null) return null;
    final count = member.isArray && member.info > 0 ? member.info : 1;
    final end = member.offset + size * count;
    if (end > raw.length) return null;
    try {
      return CipType.decode(
          member.baseType, Uint8List.sublistView(raw, member.offset, end));
    } on CipError {
      return null;
    }
  }
}
