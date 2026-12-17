/// Console smoke test against a real S7 CPU:
///
///     dart run example/read_s7.dart <host> [options] [address ...]
///
/// Options:
///   --rack N       rack (default 0)
///   --slot N       slot (default 1; use 2 for S7-300)
///   --port N       TCP port (default 102)
///   --write A=V    write V to address A (repeatable), e.g. M0.0=1
///
/// Addresses use the package grammar: DB1.DBW0, DB1.DBD4:f32, M0.0,
/// IW2, QB1. With no addresses, reads MB0..MB9 and the identity.
library;

import 'dart:io';

import 'package:s7_client/s7_client.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('usage: read_s7.dart <host> [options] [address ...]');
    exitCode = 64;
    return;
  }
  final host = args.first;
  var rack = 0;
  var slot = 1;
  var port = 102;
  final reads = <String>[];
  final writes = <(String, String)>[];

  for (var i = 1; i < args.length; i++) {
    switch (args[i]) {
      case '--rack':
        rack = int.parse(args[++i]);
      case '--slot':
        slot = int.parse(args[++i]);
      case '--port':
        port = int.parse(args[++i]);
      case '--write':
        final parts = args[++i].split('=');
        writes.add((parts[0], parts[1]));
      default:
        reads.add(args[i]);
    }
  }

  final driver = S7Driver(host, port: port, rack: rack, slot: slot);
  try {
    await driver.connect();
  } on S7Error catch (error) {
    stderr.writeln(error.message);
    if (error.hint != S7Hint.none) {
      stderr.writeln('\n${S7Error.guideFor(error.hint)}');
    }
    exitCode = 1;
    return;
  }
  stdout.writeln('connected, PDU size ${driver.pduSize}');
  try {
    try {
      stdout.writeln(await driver.identify());
    } on S7Error {
      stdout.writeln('(no SZL identification)');
    }
    for (final (address, text) in writes) {
      final parsed = S7Address.parse(address);
      final Object value = parsed.isBit
          ? (text != '0' && text.toLowerCase() != 'off')
          : num.parse(text);
      await driver.write(address, value);
      stdout.writeln('wrote $address = $value');
    }
    final targets = reads.isEmpty && writes.isEmpty
        ? [for (var i = 0; i < 10; i++) 'MB$i']
        : reads;
    if (targets.isNotEmpty) {
      for (final entry in await driver.readMany(targets)) {
        stdout.writeln(entry.toString());
        final error = entry.error;
        if (error is S7Error && error.hint != S7Hint.none) {
          stdout.writeln('  → ${S7Error.guideFor(error.hint)}');
        }
      }
    }
  } finally {
    await driver.disconnect();
  }
}
