/// Per-PLC tag list cache: the browse tree saved to disk so dashboards
/// and panels can be built (and opened) without a live connection.
/// One gzipped JSON file per PLC under the app-support directory,
/// namespaced by profile id — imported profiles keep their original PLC
/// ids, so a flat per-PLC layout could collide across imports.
library;

export 'tag_cache_stub.dart' if (dart.library.io) 'tag_cache_io.dart';
