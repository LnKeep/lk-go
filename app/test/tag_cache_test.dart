import 'dart:io';

import 'package:eip_client/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/state/tag_cache.dart';

void main() {
  late Directory temp;
  late TagCacheStore store;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tag_cache_test');
    store = TagCacheStore(rootPathProvider: () async => temp.path);
  });

  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  List<TagInfo> tree() => [
    TagInfo(
      name: 'Part_Count',
      typeName: 'DINT',
      members: TagInfo.bitChildren('Part_Count', 'DINT'),
    ),
    const TagInfo(name: 'Push_Button', typeName: 'BOOL'),
  ];

  test('write/read round trip', () async {
    await store.write('prof', 'plc1', tree());
    expect(await store.exists('prof', 'plc1'), isTrue);

    final cached = await store.read('prof', 'plc1');
    expect(cached, isNotNull);
    expect(cached!.tags.map((t) => t.name), ['Part_Count', 'Push_Button']);
    expect(cached.tags.first.members, hasLength(32)); // bits regenerated
    expect(DateTime.now().difference(cached.savedAt).inMinutes, lessThan(5));
  });

  test('missing file reads as null', () async {
    expect(await store.read('prof', 'nope'), isNull);
    expect(await store.exists('prof', 'nope'), isFalse);
  });

  test('garbage bytes self-heal: null and the file is removed', () async {
    await store.write('prof', 'plc1', tree());
    final file = File('${temp.path}/tag_cache/prof/plc1.json.gz');
    file.writeAsBytesSync([1, 2, 3, 4, 5]);

    expect(await store.read('prof', 'plc1'), isNull);
    expect(file.existsSync(), isFalse);
  });

  test('a newer version reads as null but keeps the file', () async {
    await store.write('prof', 'plc1', tree());
    final file = File('${temp.path}/tag_cache/prof/plc1.json.gz');
    final bytes = file.readAsBytesSync();
    final json = String.fromCharCodes(
      gzip.decode(bytes),
    ).replaceFirst('"version":1', '"version":99');
    file.writeAsBytesSync(gzip.encode(json.codeUnits));

    expect(await store.read('prof', 'plc1'), isNull);
    expect(file.existsSync(), isTrue);
  });

  test('protocol mismatch reads as null', () async {
    await store.write('prof', 'plc1', tree());
    expect(await store.read('prof', 'plc1', protocol: 'modbus'), isNull);
    expect(await store.read('prof', 'plc1'), isNotNull);
  });

  test('delete and deleteProfile remove files', () async {
    await store.write('prof', 'plc1', tree());
    await store.write('prof', 'plc2', tree());
    await store.delete('prof', 'plc1');
    expect(await store.exists('prof', 'plc1'), isFalse);
    expect(await store.exists('prof', 'plc2'), isTrue);

    await store.deleteProfile('prof');
    expect(await store.exists('prof', 'plc2'), isFalse);
  });

  test('hostile ids cannot escape the cache directory', () async {
    await store.write('../../evil', '../up', tree());
    expect(await store.read('../../evil', '../up'), isNotNull);
    // Everything stays under the store root.
    expect(Directory('${temp.path}/tag_cache/.._.._evil').existsSync(), isTrue);
  });
}
