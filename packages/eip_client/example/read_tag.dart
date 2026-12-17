// Console smoke test against a live Logix PLC.
//
// Usage:
//   dart run example/read_tag.dart --discover
//   dart run example/read_tag.dart <plc-ip> [--slot N] [tag ...]
//
// --discover: broadcasts ListIdentity and prints every EIP device found.
// With tags: reads and prints each one.
// Without tags: browses and prints the controller's tag list.
import 'dart:io';

import 'package:eip_client/eip_client.dart';

Future<void> main(List<String> args) async {
  if (args.contains('--discover')) {
    print('broadcasting ListIdentity on UDP 44818...');
    final devices = await discoverDevices();
    if (devices.isEmpty) {
      print('no EtherNet/IP devices answered');
    }
    for (final device in devices) {
      print('  $device');
    }
    return;
  }

  final tags = <String>[];
  String? host;
  var slot = 0;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--slot') {
      slot = int.parse(args[++i]);
    } else if (host == null) {
      host = args[i];
    } else {
      tags.add(args[i]);
    }
  }
  if (host == null) {
    stderr.writeln('usage: dart run example/read_tag.dart '
        '(--discover | <plc-ip> [--slot N] [tag ...])');
    exit(2);
  }

  final plc = LogixDriver(host, slot: slot);
  final watch = Stopwatch()..start();
  await plc.connect();
  print('connected to $host (slot $slot) in ${watch.elapsedMilliseconds} ms');

  try {
    if (tags.isEmpty) {
      watch.reset();
      final list = await plc.browse();
      print('${list.length} tags in ${watch.elapsedMilliseconds} ms:');
      for (final tag in list) {
        print('  $tag');
      }
    } else {
      for (final tag in tags) {
        watch.reset();
        final value = await plc.read(tag);
        print('$value  [${watch.elapsedMilliseconds} ms]');
      }
    }
  } finally {
    await plc.disconnect();
  }
}
