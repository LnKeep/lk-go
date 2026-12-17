import 'package:shared_preferences/shared_preferences.dart';

/// Last-chance error journal: uncaught errors land in preferences and
/// surface as a banner on the next launch, so field crashes come back
/// with a stack trace instead of "the app just died".
class CrashLog {
  static const _key = 'crash.last';
  static final _preferences = SharedPreferencesAsync();

  /// Only the first error of a run is kept — an error loop must not
  /// hammer the preference store.
  static bool _recordedThisRun = false;

  static void record(Object error, StackTrace? stack) {
    if (_recordedThisRun) return;
    _recordedThisRun = true;
    final report = [
      DateTime.now().toIso8601String(),
      error.toString(),
      if (stack != null) stack.toString(),
    ].join('\n');
    // Fire and forget: if this write dies too, there is nothing left to do.
    _preferences.setString(
      _key,
      report.length > 6000 ? report.substring(0, 6000) : report,
    );
  }

  static Future<String?> take() async {
    final report = await _preferences.getString(_key);
    if (report != null) await _preferences.remove(_key);
    return report;
  }
}
