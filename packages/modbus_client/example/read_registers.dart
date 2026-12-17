/// Console smoke test against a real Modbus TCP device:
///
///     dart run example/read_registers.dart <host> [options] [address ...]
///
/// Options:
///   --port N       TCP port (default 502)
///   --unit N       unit/slave ID (default 1)
///   --swap         32-bit low-word-first order
///   --write A=V    write V to address A (repeatable), e.g. co5=1 hr10=620
///
/// Addresses use the package grammar: hr100, hr100:f32, ir5, co34, di12,
/// %MW100, hr100.3. With no addresses, reads hr0..hr9.
library;

import 'dart:io';

import 'package:modbus_client/modbus_client.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('usage: read_registers.dart <host> [options] [address ...]');
    exitCode = 64;
    return;
  }
  final host = args.first;
  var port = 502;
  var unitId = 1;
  var swap = false;
  final reads = <String>[];
  final writes = <(String, String)>[];

  for (var i = 1; i < args.length; i++) {
    switch (args[i]) {
      case '--port':
        port = int.parse(args[++i]);
      case '--unit':
        unitId = int.parse(args[++i]);
      case '--swap':
        swap = true;
      case '--write':
        final parts = args[++i].split('=');
        writes.add((parts[0], parts[1]));
      default:
        reads.add(args[i]);
    }
  }
  if (reads.isEmpty && writes.isEmpty) {
    reads.addAll([for (var i = 0; i < 10; i++) 'hr$i']);
  }

  final driver = ModbusDriver(
    host,
    port: port,
    unitId: unitId,
    swapWords: swap,
  );
  await driver.connect();
  try {
    for (final (address, text) in writes) {
      final parsed = ModbusAddress.parse(address);
      final Object value = parsed.isBit
          ? (text != '0' && text.toLowerCase() != 'off')
          : num.parse(text);
      await driver.write(address, value);
      stdout.writeln('wrote $address = $value');
    }
    if (reads.isNotEmpty) {
      final entries = await driver.readMany(reads);
      for (final entry in entries) {
        stdout.writeln(entry.toString());
      }
    }
  } finally {
    await driver.disconnect();
  }
}
