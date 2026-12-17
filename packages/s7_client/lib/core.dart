/// Platform-neutral core: the S7 address grammar, frame codecs, errors
/// and the built-in troubleshooting hints. Safe to import on web builds
/// — no dart:io. The real transport (S7Driver) lives in `s7_client.dart`.
library;

export 'src/address.dart'
    show S7Address, S7Area, S7Width;
export 'src/frame.dart' show S7Error, S7Hint, S7ItemCode, S7ModuleRecord;
