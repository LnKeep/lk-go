// The LK On source in the data model: additive JSON, no token anywhere in
// a profile, and every other protocol still builds its own driver.
import 'dart:convert';
import 'dart:io';

import 'package:eip_client/eip_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modbus_client/modbus_client.dart';
import 'package:plc_dashboard/driver/driver_factory_io.dart';
import 'package:plc_dashboard/driver/gateway_driver.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';
import 'package:plc_dashboard/share/link_codec.dart';
import 'package:s7_client/s7_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('PlcConnection JSON', () {
    // Golden strings: what PlcConnection.toJson wrote on main 942a846,
    // before the gatewayKey field existed.
    const oldEip =
        '{"id":"plc1","name":"Line PLC","host":"192.168.8.100","slot":0}';
    const oldModbus =
        '{"id":"plc2","name":"Meter","host":"10.0.0.20","slot":0,'
        '"protocol":"modbus","port":1502,"unitId":5,"swapWords":true,'
        '"addresses":[{"name":"Speed","address":"hr100","scale":0.1}]}';
    const oldS7 =
        '{"id":"plc3","name":"Siemens","host":"10.0.0.30","slot":1,'
        '"protocol":"s7"}';
    const oldSlc =
        '{"id":"plc4","name":"SLC","host":"10.0.0.40","slot":0,'
        '"protocol":"ab_slc","port":44818}';

    test('direct-PLC connections serialize exactly as before', () {
      final plcs = [
        PlcConnection(id: 'plc1', name: 'Line PLC', host: '192.168.8.100'),
        PlcConnection(
          id: 'plc2',
          name: 'Meter',
          host: '10.0.0.20',
          protocol: 'modbus',
          port: 1502,
          unitId: 5,
          swapWords: true,
          addressBook: [
            NamedAddress(name: 'Speed', address: 'hr100', scale: 0.1),
          ],
        ),
        PlcConnection(
          id: 'plc3',
          name: 'Siemens',
          host: '10.0.0.30',
          slot: 1,
          protocol: 's7',
        ),
        PlcConnection(
          id: 'plc4',
          name: 'SLC',
          host: '10.0.0.40',
          protocol: 'ab_slc',
          port: 44818,
        ),
      ];
      expect(
        [for (final p in plcs) jsonEncode(p.toJson())],
        [oldEip, oldModbus, oldS7, oldSlc],
      );
      for (final p in plcs) {
        expect(p.toJson().containsKey('gatewayKey'), false);
      }
    });

    test('old profile JSON loads unchanged and re-saves unchanged', () {
      for (final old in [oldEip, oldModbus, oldS7, oldSlc]) {
        final plc = PlcConnection.fromJson(
          (jsonDecode(old) as Map).cast<String, Object?>(),
        );
        expect(plc.gatewayKey, isNull);
        expect(plc.isLkOn, false);
        expect(jsonEncode(plc.toJson()), old);
      }
    });

    test('a profile file from before loads as a direct PLC', () {
      // A real converter document (test/fixtures), written long before
      // the LK On source existed.
      final text = File(
        'test/fixtures/hmi_import_ftview.plcdash.json',
      ).readAsStringSync();
      final plc = profileFromShareJson(text).plcs.single;
      expect(plc.protocol, 'eip');
      expect(plc.isLkOn, false);
      expect(plc.gatewayKey, isNull);
      expect(plc.toJson().containsKey('gatewayKey'), false);
      expect(plc.toJson().containsKey('protocol'), false);
    });

    test('an LK On connection keeps its key and defaults the port', () {
      final plc = PlcConnection(
        id: 'plc9',
        name: 'Via LK On',
        host: '192.168.1.38',
        protocol: 'lkon',
        gatewayKey: 'device:6f1c2a9e-4b7d-4c1e-9a53-2d8e0f7b1c44',
      );
      expect(plc.isLkOn, true);
      expect(plc.isAddressBased, false, reason: 'it has a tag browser');
      expect(plc.lkOnPort, 5000);
      expect(
        jsonEncode(plc.toJson()),
        '{"id":"plc9","name":"Via LK On","host":"192.168.1.38","slot":0,'
        '"protocol":"lkon",'
        '"gatewayKey":"device:6f1c2a9e-4b7d-4c1e-9a53-2d8e0f7b1c44"}',
      );

      final back = PlcConnection.fromJson(
        (jsonDecode(jsonEncode(plc.toJson())) as Map).cast<String, Object?>(),
      );
      expect(back.protocol, 'lkon');
      expect(back.gatewayKey, plc.gatewayKey);
      expect(back.lkOnPort, 5000);
      expect(
        PlcConnection(id: 'p', name: 'n', host: 'h', port: 5055).lkOnPort,
        5055,
      );
    });

    test(
      'no token reaches a profile, an export file or a share link',
      () async {
        const secret = 'tok-SECRET-viewer-session-token';
        const key = 'device:6f1c2a9e-4b7d-4c1e-9a53-2d8e0f7b1c44';
        // The session lives in the per-device store, as the app keeps it.
        await GatewaySessionStore().writeAll([
          key,
          'manual:192.168.1.38:5000',
        ], GatewaySession(token: secret, role: 'viewer'));

        final profile = EquipmentProfile(
          id: 'x',
          name: 'Packaging',
          plcs: [
            PlcConnection(
              id: 'plc1',
              name: 'Via LK On',
              host: '192.168.1.38',
              protocol: 'lkon',
              gatewayKey: key,
            ),
          ],
        );

        final exported = profileToShareJson(profile);
        expect(exported, isNot(contains(secret)));
        expect(exported.toLowerCase(), isNot(contains('token')));
        expect(exported.toLowerCase(), isNot(contains('password')));
        expect(exported, contains(key), reason: 'the key names the device');

        final reimported = profileFromShareJson(exported);
        expect(reimported.plcs.single.gatewayKey, key);
        expect(reimported.plcs.single.protocol, 'lkon');

        final link = linkFragmentForProfileJson(exported);
        final decoded = profileJsonFromLink('https://linekeeper.net/i#$link')!;
        expect(decoded, isNot(contains(secret)));
        expect(jsonDecode(decoded), jsonDecode(exported));

        // The profile list the app persists is the same JSON.
        expect(jsonEncode(profile.toJson()), isNot(contains(secret)));
      },
    );
  });

  group('driver factory', () {
    test('direct-PLC connections still build their own drivers', () {
      expect(
        createPlcDriver(PlcConnection(id: 'a', name: 'A', host: '10.0.0.1')),
        isA<LogixDriver>(),
      );
      expect(
        createPlcDriver(
          PlcConnection(
            id: 'b',
            name: 'B',
            host: '10.0.0.2',
            protocol: 'modbus',
          ),
        ),
        isA<ModbusDriver>(),
      );
      expect(
        createPlcDriver(
          PlcConnection(id: 'c', name: 'C', host: '10.0.0.3', protocol: 's7'),
        ),
        isA<S7Driver>(),
      );
      expect(
        createPlcDriver(
          PlcConnection(
            id: 'd',
            name: 'D',
            host: '10.0.0.4',
            protocol: 'ab_slc',
          ),
        ),
        isA<AbLegacyDriver>(),
      );
      expect(
        createPlcDriver(
          PlcConnection(
            id: 'e',
            name: 'E',
            host: '10.0.0.5',
            protocol: 'ab_plc5',
          ),
        ),
        isA<AbLegacyDriver>(),
      );
      // None of them is the read-only LK On driver.
      expect(
        createPlcDriver(PlcConnection(id: 'a', name: 'A', host: '10.0.0.1'))
            is GatewayDriver,
        false,
      );
    });

    test('an lkon connection builds the read-only GatewayDriver', () {
      final driver = createPlcDriver(
        PlcConnection(
          id: 'g',
          name: 'G',
          host: '192.168.1.38',
          protocol: 'lkon',
          port: 5055,
          gatewayKey: 'device:abc',
        ),
      );
      expect(driver, isA<GatewayDriver>());
      expect(driver.isReadOnly, true);
      final gateway = driver as GatewayDriver;
      expect(gateway.host, '192.168.1.38');
      expect(gateway.port, 5055);
      expect(gateway.gatewayKey, 'device:abc');
      expect(
        (createPlcDriver(
                  PlcConnection(
                    id: 'g2',
                    name: 'G',
                    host: 'h',
                    protocol: 'lkon',
                  ),
                )
                as GatewayDriver)
            .port,
        5000,
      );
    });
  });
}
