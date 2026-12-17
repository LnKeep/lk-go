/// Platform-neutral core: the Modbus address grammar, frame codecs and
/// error type. Safe to import on web builds — no dart:io. The real
/// transport (ModbusDriver) lives in `modbus_client.dart`.
library;

export 'src/address.dart'
    show ModbusAddress, ModbusArea, ModbusType;
export 'src/frame.dart'
    show
        ModbusError,
        ModbusFunction,
        ModbusLimits,
        ModbusRequest,
        ModbusResponse;
