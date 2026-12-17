/// Pure-Dart S7comm (Siemens S7) client behind the app's PlcDriver
/// seam. Uses dart:io sockets — import `core.dart` on web builds for
/// the address grammar alone.
library;

export 'core.dart';
export 'src/s7_driver.dart' show S7Driver, S7Identity;
