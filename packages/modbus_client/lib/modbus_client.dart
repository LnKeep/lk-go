/// Pure-Dart Modbus TCP client behind the app's [PlcDriver] seam.
/// Uses dart:io sockets — import `core.dart` on web builds for the
/// address grammar alone.
library;

export 'core.dart';
export 'src/modbus_driver.dart' show ModbusDeviceIdentity, ModbusDriver;
