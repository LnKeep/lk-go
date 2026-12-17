// Routes of the fake LK On device for the device alarms, history and
// "Why is it off?" tests. Kept beside (not inside) fake_lkon_device.dart so
// the base fake stays as the source-contract tests know it. Everything
// answers from test/fixtures/lkgo_source_examples.json unless a test
// replaces the route.
import 'package:plc_dashboard/share/gateway_sync.dart';

import 'fake_lkon_device.dart';

/// The routes of the alarm and history endpoints, each needing the viewer
/// token like the real device does.
void installAlarmAndHistoryRoutes(FakeLkOnDevice dev) {
  dev.routes['GET /api/alarms/events'] = dev.authed(
    (_) => dev.example('alarm_events_latest'),
  );
  dev.routes['GET /api/alarms/summary'] = dev.authed(
    (_) => dev.example('alarm_summary'),
  );
  dev.routes['POST /api/data/batch'] = dev.authed(
    (_) => dev.example('history_batch'),
  );
}

/// An answer to `POST /api/data/batch` with these per-item results.
FakeReply historyReply(List<Object?> results) =>
    FakeReply(200, {'results': results});

/// The viewer session the add flow would have left in the session store.
GatewaySession viewerSession(FakeLkOnDevice dev) =>
    GatewaySession(token: dev.validToken, role: 'viewer');

/// The captured explain answers of the examples file, by the tag each one
/// was captured for (see `explain_*` in lkgo_source_examples.json).
const Map<String, String> capturedExplain = {
  'Conveyor_Running': 'explain_tree',
  'Machine_Start_PB': 'explain_external_input',
  'Nope_Tag': 'explain_unknown_tag',
};

/// `GET /api/diagnose/explain`, needing the viewer token, answering with
/// the captured example of the asked tag ([byTag]: tag -> example key) or
/// else with [otherwise]. For a device with no program on it:
/// `byTag: {}, otherwise: 'explain_no_program'`. The captured bodies are
/// served as they are, whatever depth the app asked for.
void installExplainRoutes(
  FakeLkOnDevice dev, {
  Map<String, String> byTag = capturedExplain,
  String otherwise = 'explain_unknown_tag',
}) {
  dev.routes['GET /api/diagnose/explain'] = dev.authed(
    (req) => dev.example(byTag[req.query['tag']] ?? otherwise),
  );
}
