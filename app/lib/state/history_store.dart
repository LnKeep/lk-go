/// Machine history on disk: a per-PLC change log of dashboard/panel tag
/// values (append-only JSONL) and a one-time parameter snapshot (gzipped
/// JSON), both under the app-support directory, namespaced by profile id
/// — imported profiles keep their original PLC ids, so a flat per-PLC
/// layout could collide across imports.
library;

export 'history_store_stub.dart' if (dart.library.io) 'history_store_io.dart';
