/// Protocol-agnostic driver interface.
///
/// Every protocol package (EtherNet/IP now; Modbus, S7, OPC UA later)
/// implements this, so the UI layer never depends on a concrete protocol.
abstract class PlcDriver {
  Future<void> connect();
  Future<void> disconnect();
  bool get isConnected;

  /// True for drivers that never write (drive monitors, generic CIP
  /// devices). The UI greys write affordances out and [write] refuses.
  bool get isReadOnly => false;

  /// Reads a single value. [address] is protocol-specific
  /// (a tag path for Logix, a register address for Modbus, ...).
  Future<PlcValue> read(String address);

  /// Writes a single value. Kept in the interface from day one so the
  /// Write Unlock milestone does not change the driver contract.
  Future<void> write(String address, Object value);

  /// Lists addressable points, when the protocol supports discovery
  /// (tag browsing on Logix). Protocols without discovery return [].
  Future<List<TagInfo>> browse();

  /// Reads several values in one call. Protocols with request batching
  /// override this; the default is a sequential per-address read.
  /// Per-address failures land in the entry, they do not abort the batch.
  Future<List<PlcBatchEntry>> readMany(List<String> addresses) async {
    final entries = <PlcBatchEntry>[];
    for (final address in addresses) {
      try {
        entries.add(PlcBatchEntry.ok(await read(address)));
      } catch (error) {
        entries.add(PlcBatchEntry.failed(address, error));
      }
    }
    return entries;
  }
}

/// One outcome of a [PlcDriver.readMany] batch.
class PlcBatchEntry {
  PlcBatchEntry.ok(PlcValue this.value)
      : address = value.address,
        error = null;

  PlcBatchEntry.failed(this.address, Object this.error) : value = null;

  final String address;
  final PlcValue? value;
  final Object? error;

  bool get isOk => value != null;

  @override
  String toString() => isOk ? value.toString() : '$address ! $error';
}

/// A value read from a controller.
class PlcValue {
  const PlcValue({
    required this.address,
    required this.typeName,
    required this.value,
    required this.raw,
  });

  final String address;

  /// Human-readable type ("DINT", "REAL", "STRING", "STRUCT:0x0FAB", ...).
  final String typeName;

  /// Decoded value: bool, int, double, String, or a List for arrays.
  /// Undecoded structures carry their raw bytes here as well.
  final Object value;

  /// Raw CIP payload bytes (after the type code).
  final List<int> raw;

  @override
  String toString() => '$address = $value ($typeName)';
}

/// One entry of a tag/point listing.
class TagInfo {
  const TagInfo({
    required this.name,
    required this.typeName,
    this.dimensions = 0,
    this.isStructure = false,
    this.members = const [],
  });

  /// Fully scoped name ("Speed", "Program:Main.Counter", ...).
  final String name;

  final String typeName;

  /// 0 for scalars, 1..3 for arrays.
  final int dimensions;

  final bool isStructure;

  /// Structure members as addressable tags ("Mix_Timer.PRE", ...), when
  /// the driver could resolve the structure's layout. Empty otherwise.
  final List<TagInfo> members;

  /// Bit widths of the integer types that support bit addressing.
  static const Map<String, int> integerBitWidths = {
    'SINT': 8,
    'USINT': 8,
    'INT': 16,
    'UINT': 16,
    'DINT': 32,
    'UDINT': 32,
    'DWORD': 32,
    'LINT': 64,
    'ULINT': 64,
  };

  /// Individual bits of an integer tag, addressable as "Tag.5" — the
  /// browse-time expansion; [fromJson] also rebuilds cached trees with
  /// it. Empty for non-integer types.
  static List<TagInfo> bitChildren(String name, String typeName) {
    final width = integerBitWidths[typeName];
    if (width == null) return const [];
    return [
      for (var bit = 0; bit < width; bit++)
        TagInfo(name: '$name.$bit', typeName: 'BOOL'),
    ];
  }

  /// True when this node's members are exactly [bitChildren] — the only
  /// members a scalar integer ever gets from a browse. Those are
  /// stripped on encode and regenerated on decode, cutting a cached
  /// tree 10-30x.
  bool get _membersAreRegenerable =>
      !isStructure && dimensions == 0 && integerBitWidths.containsKey(typeName);

  /// Additive JSON with short keys; defaults omitted, regenerable bit
  /// children omitted.
  Map<String, Object?> toJson() => {
        'n': name,
        't': typeName,
        if (dimensions != 0) 'd': dimensions,
        if (isStructure) 's': true,
        if (members.isNotEmpty && !_membersAreRegenerable)
          'm': [for (final member in members) member.toJson()],
      };

  /// Inverse of [toJson]; unknown keys are ignored. Regenerates bit
  /// children the way LogixDriver.browse() creates them — trees from
  /// other sources (e.g. the simulator, which has no bit rows) gain
  /// them on a round trip, which is fine for every current caller: the
  /// cache only ever stores real browses.
  static TagInfo fromJson(Map<String, Object?> json) {
    final name = json['n'] as String? ?? '';
    final typeName = json['t'] as String? ?? '';
    final dimensions = json['d'] as int? ?? 0;
    final isStructure = json['s'] as bool? ?? false;
    final rawMembers = json['m'];
    final members = rawMembers is List
        ? [
            for (final member in rawMembers)
              if (member is Map<String, Object?>) TagInfo.fromJson(member),
          ]
        : (!isStructure && dimensions == 0
            ? bitChildren(name, typeName)
            : const <TagInfo>[]);
    return TagInfo(
      name: name,
      typeName: typeName,
      dimensions: dimensions,
      isStructure: isStructure,
      members: members,
    );
  }

  @override
  String toString() =>
      '$name : $typeName${dimensions > 0 ? '[${'[]' * (dimensions - 1)}...]' : ''}';
}
