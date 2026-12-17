import 'dart:convert';

import 'package:eip_client/eip_client.dart';
import 'package:test/test.dart';

/// TagInfo JSON codec: what the per-PLC tag cache stores. Bit children
/// (Tag.0..Tag.31) are the bulk of a browse tree and are regenerable,
/// so the codec strips them on encode and rebuilds them on decode.
void main() {
  TagInfo intScalar(String name, String type) => TagInfo(
      name: name, typeName: type, members: TagInfo.bitChildren(name, type));

  test('round-trips a Logix-shaped tree deeply', () {
    final tree = [
      intScalar('Part_Count', 'DINT'),
      const TagInfo(name: 'Oil_Temperature', typeName: 'REAL'),
      const TagInfo(name: 'Push_Button', typeName: 'BOOL'),
      TagInfo(
        name: 'Zone_Temps',
        typeName: 'REAL',
        dimensions: 1,
        members: [
          for (var i = 0; i < 3; i++)
            TagInfo(name: 'Zone_Temps[$i]', typeName: 'REAL'),
        ],
      ),
      TagInfo(
        name: 'Shift_Regs',
        typeName: 'DINT',
        dimensions: 1,
        members: [
          for (var i = 0; i < 2; i++) intScalar('Shift_Regs[$i]', 'DINT'),
        ],
      ),
      const TagInfo(name: 'Status_Message', typeName: 'STRING'),
      TagInfo(
        name: 'Mix_Timer',
        typeName: 'TIMER',
        isStructure: true,
        members: [
          intScalar('Mix_Timer.PRE', 'DINT'),
          intScalar('Mix_Timer.ACC', 'DINT'),
          const TagInfo(name: 'Mix_Timer.DN', typeName: 'BOOL'),
        ],
      ),
      const TagInfo(
        name: 'Recipe_Blob',
        typeName: 'STRUCT:0xfab',
        isStructure: true,
      ),
    ];

    final encoded = jsonDecode(
      jsonEncode([for (final tag in tree) tag.toJson()]),
    ) as List;
    final decoded = [
      for (final json in encoded)
        TagInfo.fromJson(json as Map<String, Object?>),
    ];

    void expectSame(TagInfo a, TagInfo b) {
      expect(b.name, a.name);
      expect(b.typeName, a.typeName);
      expect(b.dimensions, a.dimensions);
      expect(b.isStructure, a.isStructure);
      expect(b.members.length, a.members.length,
          reason: 'members of ${a.name}');
      for (var i = 0; i < a.members.length; i++) {
        expectSame(a.members[i], b.members[i]);
      }
    }

    expect(decoded.length, tree.length);
    for (var i = 0; i < tree.length; i++) {
      expectSame(tree[i], decoded[i]);
    }
  });

  test('an integer scalar encodes without members', () {
    final json = intScalar('Part_Count', 'DINT').toJson();
    expect(json.containsKey('m'), isFalse);
    // ...and the 32 bit rows come back on decode.
    expect(TagInfo.fromJson(json).members, hasLength(32));
  });

  test('BOOL and REAL leaves stay leaves', () {
    expect(
      TagInfo.fromJson(const TagInfo(name: 'B', typeName: 'BOOL').toJson())
          .members,
      isEmpty,
    );
    expect(
      TagInfo.fromJson(const TagInfo(name: 'R', typeName: 'REAL').toJson())
          .members,
      isEmpty,
    );
  });

  test('unknown keys are ignored — additive format', () {
    final decoded = TagInfo.fromJson({
      'n': 'Speed',
      't': 'INT',
      'future_field': {'x': 1},
    });
    expect(decoded.name, 'Speed');
    expect(decoded.members, hasLength(16)); // bit rows regenerated
  });

  test('a real browse survives the round trip', () async {
    final driver = SimulatorDriver(variant: SimulatorVariant.line);
    await driver.connect();
    final tree = await driver.browse();
    final decoded = [
      for (final json in jsonDecode(
        jsonEncode([for (final tag in tree) tag.toJson()]),
      ) as List)
        TagInfo.fromJson(json as Map<String, Object?>),
    ];
    // The simulator tree has no bit rows, so the round trip may only
    // ADD regenerated ones — every original node must still be there.
    expect(decoded.map((t) => t.name), tree.map((t) => t.name));
    await driver.disconnect();
  });
}
