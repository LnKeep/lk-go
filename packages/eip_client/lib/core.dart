/// Platform-neutral core: driver interface, polling, the demo simulator.
/// Safe to import on web builds — no dart:io. Real transports
/// (LogixDriver, discovery) live in `eip_client.dart`.
library;

export 'src/cip/cip_status.dart' show CipError;
export 'src/cip/cip_types.dart' show CipType;
export 'src/cip/device_types.dart'
    show abLegacyFamily, cipDeviceCategory, cipIsDrive;
export 'src/devices/device_params.dart'
    show CipDeviceMonitor, CipParamSpec, cipParamTypes, decodeCipParam;
export 'src/fault_codes.dart'
    show
        FaultEntry,
        FaultFamilyMeta,
        FaultInfo,
        faultCodeLabel,
        faultFamilies,
        faultLookup,
        faultSearch,
        faultTables;
export 'src/drives/drive_profile.dart'
    show
        DriveChip,
        DriveMonitor,
        DriveParamAccess,
        DriveProfile,
        DriveReading,
        DriveRow,
        PowerFlex4Profile,
        PowerFlex7Profile,
        PowerFlex750Profile,
        PowerFlex520Profile,
        powerFlex520FaultText;
export 'src/pccc/pccc_frames.dart' show PcccError;
export 'src/pccc/slc_address.dart' show SlcAddress;
export 'src/plc_driver.dart' show PlcBatchEntry, PlcDriver, PlcValue, TagInfo;
export 'src/polling.dart' show PollSample, TagPoller;
export 'src/simulator_driver.dart' show SimulatorDriver, SimulatorVariant;
