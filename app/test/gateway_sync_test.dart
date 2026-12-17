import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plc_dashboard/model/models.dart';
import 'package:plc_dashboard/share/gateway_sync.dart';

/// A minimal in-process LineKeeper gateway: enough of the HTTP API for
/// the pull/push flows, recording what the app sends.
class _FakeGateway {
  _FakeGateway(this.server) {
    server.listen(_handle);
  }

  final HttpServer server;
  int get port => server.port;

  List<Map<String, Object?>> dashboards = [];
  String? panelBlob;
  String plcIp = '';

  Map<String, Object?>? lastMergeBody;
  String? lastPostedPanelBlob;

  static Future<_FakeGateway> start() async =>
      _FakeGateway(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    Object? response;
    if (req.method == 'GET' && path == '/api/dashboard') {
      response = dashboards;
    } else if (req.method == 'GET' && path == '/api/health') {
      response = {
        'status': 'ok',
        'plc': {
          'status': plcIp.isEmpty ? 'disconnected' : 'connected',
          'ip': plcIp,
        },
      };
    } else if (req.method == 'GET' && path == '/api/settings') {
      response = {'hmi_ctrl_widgets': panelBlob};
    } else if (req.method == 'POST' && path == '/api/dashboard/merge') {
      lastMergeBody = (jsonDecode(await utf8.decodeStream(req)) as Map)
          .cast<String, Object?>();
      response = {'ok': true};
    } else if (req.method == 'POST' && path == '/api/settings') {
      final body = (jsonDecode(await utf8.decodeStream(req)) as Map);
      lastPostedPanelBlob = body['hmi_ctrl_widgets'] as String?;
      panelBlob = lastPostedPanelBlob;
      response = {'ok': true};
    } else {
      req.response.statusCode = 404;
      await req.response.close();
      return;
    }
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode(response));
    await req.response.close();
  }

  Future<void> close() => server.close(force: true);
}

final _session = GatewaySession(token: 't', role: 'engineer');

void main() {
  late _FakeGateway gw;

  setUp(() async {
    gw = await _FakeGateway.start();
  });

  tearDown(() => gw.close());

  group('gatewayPull', () {
    test('maps panels to panel pages and counts panel skips', () async {
      gw.dashboards = [
        {
          'name': 'Line',
          'widgets': [
            {'tag_name': 'Speed', 'widget_type': 'stat', 'title': 'Speed'},
            {'tag_name': 'T1', 'widget_type': 'table', 'title': 'T'},
          ],
        },
      ];
      gw.panelBlob = jsonEncode({
        'panels': [
          {
            'id': 'p1',
            'name': 'Filler',
            'widgets': [
              {
                'id': 'a',
                'type': 'momentary_button',
                'tag': 'Jog',
                'label': 'Jog',
              },
              {'id': 'b', 'type': 'maintained_button', 'tag': 'Run'},
              {'id': 'c', 'type': 'indicator', 'tag': 'Fault'},
              {'id': 'd', 'type': 'numeric_input', 'tag': 'SP'},
              {'id': 'e', 'type': 'section', 'label': 'Zone'},
              {'id': 'f', 'type': 'string_display', 'tag': 'Msg'},
            ],
          },
          {
            'id': 'p2',
            'name': 'Capper',
            'widgets': [
              {'id': 'g', 'type': 'numeric_display', 'tag': 'Count'},
            ],
          },
        ],
      });

      final (profile, report) = await gatewayPull(
        '127.0.0.1',
        gw.port,
        _session,
        deviceLabel: 'LineKeeper Box',
      );

      expect(profile.panelPages, ['Filler', 'Capper']);
      expect(profile.panel.map((w) => w.kind).toList(), [
        WidgetKind.button,
        WidgetKind.latch,
        WidgetKind.led,
        WidgetKind.input,
        WidgetKind.number,
      ]);
      expect(profile.panel.last.page, 1);
      expect(report.transferred, 1 + 5);
      expect(report.skipped, {
        'table': 1,
        'panel section': 1,
        'panel string_display': 1,
      });
      expect(report.detail, '1 dashboards, 2 panels');
    });

    test('warns when the device has no PLC address', () async {
      gw.plcIp = '';
      gw.dashboards = [
        {
          'name': 'Line',
          'widgets': [
            {'tag_name': 'Speed', 'widget_type': 'stat'},
          ],
        },
      ];
      final (profile, report) = await gatewayPull(
        '127.0.0.1',
        gw.port,
        _session,
        deviceLabel: 'LineKeeper Box',
      );
      expect(profile.plcs.first.host, isEmpty);
      expect(report.warnings, hasLength(1));
      expect(report.warnings.first, contains('no active PLC'));
    });

    test('does not warn when the PLC address is set', () async {
      gw.plcIp = '192.168.8.100';
      gw.dashboards = [];
      gw.panelBlob = jsonEncode({
        'panels': [
          {
            'id': 'p1',
            'name': 'Panel 1',
            'widgets': [
              {'id': 'a', 'type': 'indicator', 'tag': 'Run'},
            ],
          },
        ],
      });
      final (profile, report) = await gatewayPull(
        '127.0.0.1',
        gw.port,
        _session,
        deviceLabel: 'LineKeeper Box',
      );
      expect(profile.plcs.first.host, '192.168.8.100');
      expect(report.warnings, isEmpty);
    });

    test('reads the legacy flat widget array as one panel', () async {
      gw.dashboards = [];
      gw.panelBlob = jsonEncode([
        {'id': 'a', 'type': 'maintained_button', 'tag': 'Run'},
      ]);
      final (profile, _) = await gatewayPull(
        '127.0.0.1',
        gw.port,
        _session,
        deviceLabel: 'LineKeeper Box',
      );
      expect(profile.panelPages, ['Panel 1']);
      expect(profile.panel.single.kind, WidgetKind.latch);
    });
  });

  group('gatewayPush', () {
    EquipmentProfile profileWith(List<DashboardWidgetConfig> panel) =>
        EquipmentProfile(
          id: 'x',
          name: 'Bagger 3',
          plcs: [PlcConnection(id: 'plc1', name: 'PLC', host: '10.0.0.2')],
          widgets: [
            DashboardWidgetConfig(
              id: 'd1',
              tag: 'Speed',
              kind: WidgetKind.number,
            ),
          ],
          panel: panel,
        );

    test('pushes panel controls and preserves foreign panels', () async {
      gw.panelBlob = jsonEncode({
        'panels': [
          {
            'id': 'keep',
            'name': 'Other machine',
            'widgets': [
              {'id': 'z', 'type': 'indicator', 'tag': 'X'},
            ],
          },
        ],
      });

      final report = await gatewayPush(
        '127.0.0.1',
        gw.port,
        _session,
        profileWith([
          DashboardWidgetConfig(
            id: 'p1',
            tag: 'Start',
            kind: WidgetKind.pulse,
            accent: WidgetAccent.green,
          ),
          DashboardWidgetConfig(id: 'p2', tag: 'Trend', kind: WidgetKind.trend),
        ]),
      );

      expect(gw.lastMergeBody!['name'], 'Bagger 3');
      final posted =
          (jsonDecode(gw.lastPostedPanelBlob!) as Map)['panels'] as List;
      expect(posted, hasLength(2));
      expect((posted[0] as Map)['name'], 'Other machine');
      final pushed = (posted[1] as Map).cast<String, Object?>();
      expect(pushed['name'], 'Panel 1');
      final control = ((pushed['widgets'] as List).single as Map)
          .cast<String, Object?>();
      expect(control['type'], 'momentary_button');
      expect(control['appKind'], 'pulse');
      expect(control['accent'], 'green');
      expect(report.transferred, 2); // 1 dashboard widget + 1 control
      expect(report.skipped, {'panel trend': 1});
    });

    test('replaces a same-named panel in place', () async {
      gw.panelBlob = jsonEncode({
        'panels': [
          {
            'id': 'p1',
            'name': 'Panel 1',
            'widgets': [
              {'id': 'old', 'type': 'indicator', 'tag': 'Old'},
            ],
          },
        ],
      });

      await gatewayPush(
        '127.0.0.1',
        gw.port,
        _session,
        profileWith([
          DashboardWidgetConfig(id: 'n', tag: 'New', kind: WidgetKind.latch),
        ]),
      );

      final posted =
          (jsonDecode(gw.lastPostedPanelBlob!) as Map)['panels'] as List;
      expect(posted, hasLength(1));
      final widgets = ((posted.single as Map)['widgets'] as List);
      expect((widgets.single as Map)['tag'], 'New');
    });

    test('never replaces a panel with an empty one', () async {
      gw.panelBlob = jsonEncode({
        'panels': [
          {
            'id': 'p1',
            'name': 'Panel 1',
            'widgets': [
              {'id': 'old', 'type': 'indicator', 'tag': 'Old'},
            ],
          },
        ],
      });

      final report = await gatewayPush(
        '127.0.0.1',
        gw.port,
        _session,
        profileWith([
          // Nothing on this page maps to a web control.
          DashboardWidgetConfig(id: 'g', tag: 'Gauge', kind: WidgetKind.gauge),
        ]),
      );

      expect(gw.lastPostedPanelBlob, isNull);
      expect(report.skipped, {'panel gauge': 1});
    });

    test('round-trips the exact panel kinds through the gateway', () async {
      final kinds = [
        WidgetKind.toggle,
        WidgetKind.latch,
        WidgetKind.button,
        WidgetKind.pulse,
        WidgetKind.input,
        WidgetKind.led,
        WidgetKind.number,
      ];
      await gatewayPush(
        '127.0.0.1',
        gw.port,
        _session,
        profileWith([
          for (var i = 0; i < kinds.length; i++)
            DashboardWidgetConfig(id: 'w$i', tag: 'Tag$i', kind: kinds[i]),
        ]),
      );

      final (pulled, _) = await gatewayPull(
        '127.0.0.1',
        gw.port,
        _session,
        deviceLabel: 'LineKeeper Box',
      );
      expect(pulled.panel.map((w) => w.kind).toList(), kinds);
    });
  });
}
