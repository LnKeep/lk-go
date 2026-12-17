// The device's own alarms: tolerant parsing of /api/alarms/events and
// /api/alarms/summary (UTC timestamps without a zone), and the requests
// through GatewayDriver.authorizedRequest against the fake device.
// Examples: test/fixtures/lkgo_source_examples.json (alarm_events_latest,
// alarm_summary). Contract: lk-on/docs/LKGO_SOURCE_CONTRACT.md §7.
import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/driver/gateway_driver.dart';
import 'package:plc_dashboard/share/gateway_alarms.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';

import 'support/fake_lkon_device.dart';
import 'support/lkon_device_routes.dart';

void main() {
  group('parseDeviceTime', () {
    test('a time without a zone is UTC, as the device writes it', () {
      final t = parseDeviceTime('2026-10-04T06:37:06.536814')!;
      expect(t.isUtc, true);
      expect(t, DateTime.utc(2026, 10, 4, 6, 37, 6, 536, 814));
      // Shown in local time: the same instant, not the same clock face.
      expect(t.toLocal().isUtc, false);
      expect(t.toLocal().isAtSameMomentAs(t), true);
    });

    test('a time with a zone keeps it (history carries +00:00)', () {
      expect(
        parseDeviceTime('2026-10-04T06:37:34.016024+00:00'),
        DateTime.utc(2026, 10, 4, 6, 37, 34, 16, 24),
      );
      expect(
        parseDeviceTime('2026-10-04T08:00:00+02:00'),
        DateTime.utc(2026, 10, 4, 6),
      );
      expect(
        parseDeviceTime('2026-10-04T06:00:00Z'),
        DateTime.utc(2026, 10, 4, 6),
      );
    });

    test('anything else is null, never an exception', () {
      expect(parseDeviceTime(null), isNull);
      expect(parseDeviceTime(''), isNull);
      expect(parseDeviceTime('yesterday'), isNull);
      expect(parseDeviceTime(1759559826), isNull);
    });
  });

  group('events', () {
    final examples = loadLkgoExamples();
    Object? body(String name) => (examples[name] as Map)['body'];

    test('alarm_events_latest: one active, one cleared, in UTC', () {
      final list = DeviceAlarmList.fromJson(body('alarm_events_latest'));
      expect(list.events.map((e) => e.id), [2, 1]);
      expect(list.next, 2);

      final speed = list.events[0];
      expect(speed.active, true);
      expect(speed.ruleName, 'Line speed low');
      expect(speed.tagName, 'Line_Speed');
      expect(speed.severity, DeviceAlarmSeverity.warning);
      expect(speed.message, isNull);
      expect(speed.title, 'Line speed low');
      expect(speed.detail, isNull);
      expect(speed.tsOn, DateTime.utc(2026, 10, 4, 6, 37, 6, 536, 814));
      expect(speed.tsOn!.isUtc, true);
      expect(speed.tsOff, isNull);
      expect(speed.valueOn, '0.0');
      expect(speed.ackedBy, isNull);

      final drive = list.events[1];
      expect(drive.active, false);
      expect(drive.severity, DeviceAlarmSeverity.critical);
      expect(drive.message, 'Drive faulted');
      expect(drive.title, 'Drive fault');
      expect(drive.detail, 'Drive faulted');
      expect(drive.tsOff, DateTime.utc(2026, 10, 4, 6, 33, 36, 536, 814));
      expect(drive.ackedBy, 'operator');
      expect(drive.ackedAt, isNotNull);

      expect(list.active.map((e) => e.id), [2]);
      expect(list.cleared.map((e) => e.id), [1]);
    });

    test('cleared ones come most recently cleared first', () {
      final list = DeviceAlarmList.fromJson({
        'events': [
          for (final (id, off) in [
            (1, '2026-10-04T06:00:00'),
            (3, '2026-10-04T08:00:00'),
            (2, '2026-10-04T07:00:00'),
          ])
            {
              'id': id,
              'rule_name': 'r$id',
              'ts_on': '2026-10-04T05:00:00',
              'ts_off': off,
              'active': false,
            },
        ],
      });
      expect(list.cleared.map((e) => e.id), [3, 2, 1]);
    });

    test('tolerant: unknown keys, bad items, missing parts', () {
      final list = DeviceAlarmList.fromJson({
        'events': [
          'not an item',
          null,
          {
            'id': 7,
            'tag_name': 'Motor_Overload',
            'severity': 'catastrophic', // a newer device: not nothing
            'ts_on': 'garbage',
            'value_on': 1, // a number instead of the string
            'a_new_key': {'x': 1},
          },
          {'id': 8, 'rule_name': 'No flag', 'ts_off': '2026-10-04T06:00:00'},
          {'id': 9, 'rule_name': 'No flag, no off'},
        ],
        'something_new': true,
      });
      expect(list.events.map((e) => e.id), [7, 8, 9]);
      expect(list.next, isNull);
      final first = list.events.first;
      expect(first.severity, DeviceAlarmSeverity.warning);
      expect(first.tsOn, isNull);
      expect(first.valueOn, '1');
      expect(first.title, 'Motor_Overload'); // no rule name, no message
      // Without `active` the cleared time decides.
      expect(list.events[1].active, false);
      expect(list.events[2].active, true);
    });

    test('a body that is not an object is a FormatException', () {
      expect(
        () => DeviceAlarmList.fromJson(['x']),
        throwsA(isA<FormatException>()),
      );
      expect(DeviceAlarmList.fromJson({}).events, isEmpty);
      expect(DeviceAlarmList.fromJson({'events': 'oops'}).events, isEmpty);
    });
  });

  group('summary', () {
    test('alarm_summary: counts and the latest alarm', () {
      final summary = DeviceAlarmSummary.fromJson(
        (loadLkgoExamples()['alarm_summary'] as Map)['body'],
      );
      expect(summary.active, 1);
      expect(summary.unacked, 1);
      expect(summary.bySeverity, {'info': 0, 'warning': 1, 'critical': 0});
      expect(summary.latest.map((e) => e.ruleName), ['Line speed low']);
      expect(summary.latest.single.tsOn!.isUtc, true);
    });

    test('tolerant, and sameAs sees a count or newest-alarm change', () {
      final empty = DeviceAlarmSummary.fromJson({});
      expect(empty.active, 0);
      expect(empty.latest, isEmpty);
      expect(
        () => DeviceAlarmSummary.fromJson('x'),
        throwsA(isA<FormatException>()),
      );
      Map<String, Object?> raw(int active, int newest) => {
        'active': active,
        'latest': [
          {'id': newest, 'rule_name': 'a'},
        ],
      };
      final one = DeviceAlarmSummary.fromJson(raw(1, 5));
      expect(one.sameAs(DeviceAlarmSummary.fromJson(raw(1, 5))), true);
      expect(one.sameAs(DeviceAlarmSummary.fromJson(raw(2, 5))), false);
      expect(one.sameAs(DeviceAlarmSummary.fromJson(raw(1, 6))), false);
      expect(one.sameAs(empty), false);
    });
  });

  group('through the driver', () {
    late FakeLkOnDevice dev;

    setUp(() async {
      dev = await FakeLkOnDevice.start();
      installAlarmAndHistoryRoutes(dev);
    });
    tearDown(() => dev.close());

    GatewayDriver driver({GatewaySession? session}) => GatewayDriver(
      '127.0.0.1',
      port: dev.port,
      gatewayKey: 'device:${dev.deviceId}',
      sessionLookup: (k) async => session ?? viewerSession(dev),
    );

    test('events and summary are read with the viewer token', () async {
      final d = driver();
      await d.connect();

      final list = await fetchDeviceAlarms(d.authorizedRequest);
      expect(list.active.single.tagName, 'Line_Speed');
      final summary = await fetchDeviceAlarmSummary(d.authorizedRequest);
      expect(summary.active, 1);

      final events = dev.requests.firstWhere(
        (r) => r.path == '/api/alarms/events',
      );
      expect(events.method, 'GET');
      expect(events.token, dev.validToken);
      expect(
        dev.requests.where((r) => r.path == '/api/alarms/summary').single.token,
        dev.validToken,
      );
    });

    test('a refused token drops the connection and says so', () async {
      final d = driver(
        session: GatewaySession(token: 'stale', role: 'viewer'),
      );
      // The stale token fails at connect, like any other request.
      await expectLater(
        d.authorizedRequest('GET', '/api/alarms/summary'),
        throwsA(isA<GatewayAuthException>()),
      );
      expect(d.isConnected, false);
    });

    test('a connection dropped earlier is made again from the store', () async {
      final d = driver();
      await d.connect();
      await d.disconnect();
      expect(d.isConnected, false);
      final summary = await fetchDeviceAlarmSummary(d.authorizedRequest);
      expect(summary.active, 1);
      expect(d.isConnected, true);
    });

    test('an unreadable answer is a GatewayException, not a crash', () async {
      dev.routes['GET /api/alarms/summary'] = dev.authed(
        (_) => FakeReply(200, ['not', 'an', 'object']),
      );
      final d = driver();
      await d.connect();
      await expectLater(
        fetchDeviceAlarmSummary(d.authorizedRequest),
        throwsA(
          isA<GatewayException>().having(
            (e) => e.message,
            'message',
            'The device sent a reply the app cannot read.',
          ),
        ),
      );
    });

    test('the device\'s own error text is kept', () async {
      dev.routes['GET /api/alarms/events'] = dev.authed(
        (_) => FakeReply(500, {'detail': 'Database is locked'}),
      );
      final d = driver();
      await d.connect();
      await expectLater(
        fetchDeviceAlarms(d.authorizedRequest),
        throwsA(
          isA<GatewayException>().having(
            (e) => deviceErrorText(e),
            'text',
            'Database is locked',
          ),
        ),
      );
    });
  });
}
