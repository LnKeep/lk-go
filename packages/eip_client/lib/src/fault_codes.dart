/// Built-in fault-code catalogs per device family: code -> text / likely
/// cause / recommended action, transcribed from the vendors' official
/// manuals (the source publication is named in [faultFamilies]). Used to
/// render drive/PLC fault codes as "F004 UnderVoltage" instead of "code 4".
///
/// Entries are kept terse — one line of cause, one of action; the manual
/// remains the authority for wiring-level detail.
library;

/// One decoded fault-catalog entry, as returned by [faultLookup] and
/// [faultSearch].
class FaultInfo {
  const FaultInfo({
    required this.code,
    required this.label,
    required this.text,
    required this.cause,
    required this.action,
  });

  /// The code as passed in — always the full value (e.g. 0x0352), even when
  /// a slot-coded lookup resolved through the low byte.
  final int code;

  /// Display label rendered per family, e.g. 'F004', '0x0352', 'FLT S07'.
  final String label;

  /// Short fault name, e.g. 'UnderVoltage' (gains ' (slot N)' for
  /// slot-coded hits).
  final String text;

  /// Likely cause, one line.
  final String cause;

  /// Recommended action, one line.
  final String action;
}

/// Catalog metadata for one fault-code family.
class FaultFamilyMeta {
  const FaultFamilyMeta({
    required this.label,
    required this.source,
    this.slotCoded = false,
  });

  /// Human-readable family name, e.g. 'PowerFlex 520-series (523/525)'.
  final String label;

  /// The vendor publication the table was transcribed from.
  final String source;

  /// True when I/O error codes carry the slot number in the high byte
  /// (xx52 = slot xx); [faultLookup] then falls back to the low byte and
  /// reports the slot. Only slc_major.
  final bool slotCoded;
}

/// A fault-table entry: short name, likely cause, recommended action.
typedef FaultEntry = ({String text, String cause, String action});

/// Family key -> catalog metadata.
///
/// Keys: pf52x, pf4, pf75x, kinetix5500, slc_major, modbus_exception.
const Map<String, FaultFamilyMeta> faultFamilies = {
  'pf52x': FaultFamilyMeta(
    label: 'PowerFlex 520-series (523/525)',
    source: 'Rockwell 520-UM001',
  ),
  'modbus_exception': FaultFamilyMeta(
    label: 'Modbus exception codes',
    source: 'Modbus Application Protocol v1.1b',
  ),
  'pf4': FaultFamilyMeta(
    label: 'PowerFlex 4-class (4/4M/40/40P/400)',
    source: 'Rockwell 22A/22B/22C/22D/22F-UM001',
  ),
  'pf75x': FaultFamilyMeta(
    label: 'PowerFlex 750-series (753/755)',
    source: 'Rockwell 750-PM001 table 10',
  ),
  'kinetix5500': FaultFamilyMeta(
    label: 'Kinetix 5500 (FLT Sxx codes)',
    source: 'Rockwell 2198-UM001 / 2198-RD005',
  ),
  'slc_major': FaultFamilyMeta(
    label: 'SLC-500 / MicroLogix major fault (S:6)',
    source: 'Rockwell 1747-RM001, 1766-RM001',
    slotCoded: true,
  ),
};

// PowerFlex 523/525 — 520-UM001, appendix "Fault codes".
const Map<int, FaultEntry> _pf52x = {
  2: (
    text: 'Auxiliary Input',
    cause: 'The digital input configured as auxiliary fault is open',
    action: 'Check the remote interlock wiring at the aux input terminal',
  ),
  3: (
    text: 'Power Loss',
    cause: 'Excessive DC bus ripple — input power loss or open phase',
    action: 'Check the incoming supply and all three input phases',
  ),
  4: (
    text: 'UnderVoltage',
    cause: 'DC bus fell below the minimum — low line voltage / brownout',
    action: 'Monitor the incoming line; check supply and fusing',
  ),
  5: (
    text: 'OverVoltage',
    cause: 'DC bus exceeded the maximum — high line or regenerative load',
    action: 'Extend decel time or add a dynamic brake resistor',
  ),
  6: (
    text: 'Motor Stalled',
    cause: 'The drive could not accelerate the motor',
    action: 'Increase accel time or reduce the load',
  ),
  7: (
    text: 'Motor Overload',
    cause: 'Electronic motor overload trip — sustained excess load',
    action: 'Reduce load; verify the motor OL current setting (P033)',
  ),
  8: (
    text: 'Heatsink OverTemp',
    cause: 'Heatsink temperature exceeded the limit',
    action: 'Check the fan, ambient temperature and heatsink for dirt',
  ),
  9: (
    text: 'Control Module OverTemp',
    cause: 'Control module temperature exceeded the limit',
    action: 'Check ambient temperature and enclosure ventilation',
  ),
  12: (
    text: 'HW OverCurrent',
    cause: 'Output current exceeded the hardware limit — usually a short',
    action: 'Check the motor cable and motor for shorts; check grounding',
  ),
  13: (
    text: 'Ground Fault',
    cause: 'A current path to earth ground was detected',
    action: 'Check the motor cable and motor insulation to ground',
  ),
  15: (
    text: 'Load Loss',
    cause: 'Output torque fell below the load-loss level',
    action: 'Check the coupling/belt — the load may have dropped off',
  ),
  21: (
    text: 'Output Phase Loss',
    cause: 'An output phase to the motor is open',
    action: 'Check the motor wiring and connections at the drive output',
  ),
  29: (
    text: 'Analog Input Loss',
    cause: 'An analog input dropped below its signal-loss level',
    action: 'Check the 4-20 mA / 0-10 V wiring and the source device',
  ),
  33: (
    text: 'Auto Rstrt Tries',
    cause: 'The drive exceeded its automatic restart attempts',
    action: 'Find and fix the recurring fault; then reset',
  ),
  38: (
    text: 'Phase U to Ground',
    cause: 'Phase-to-ground fault detected on phase U',
    action: 'Check the motor cable and motor insulation on phase U',
  ),
  39: (
    text: 'Phase V to Ground',
    cause: 'Phase-to-ground fault detected on phase V',
    action: 'Check the motor cable and motor insulation on phase V',
  ),
  40: (
    text: 'Phase W to Ground',
    cause: 'Phase-to-ground fault detected on phase W',
    action: 'Check the motor cable and motor insulation on phase W',
  ),
  41: (
    text: 'Phase UV Short',
    cause: 'Short circuit between output phases U and V',
    action: 'Check the motor cable and motor windings',
  ),
  42: (
    text: 'Phase UW Short',
    cause: 'Short circuit between output phases U and W',
    action: 'Check the motor cable and motor windings',
  ),
  43: (
    text: 'Phase VW Short',
    cause: 'Short circuit between output phases V and W',
    action: 'Check the motor cable and motor windings',
  ),
  48: (
    text: 'Params Defaulted',
    cause: 'Drive parameters were reset to factory defaults',
    action: 'Reprogram the drive (or restore a backup), then cycle power',
  ),
  59: (
    text: 'Safety Open',
    cause: 'The safety inputs are open',
    action: 'Check the safety circuit / jumper at terminals S1-S2',
  ),
  63: (
    text: 'SW OverCurrent',
    cause: 'Output current exceeded the software limit',
    action: 'Check for excess load or too-short accel time',
  ),
  64: (
    text: 'Drive Overload',
    cause: "The drive's own rating was exceeded",
    action: 'Reduce load or duty cycle; check drive sizing',
  ),
  70: (
    text: 'Power Unit Fail',
    cause: 'Internal power-section failure',
    action: 'Cycle power; if the fault persists, replace the drive',
  ),
  71: (
    text: 'DSI Net Loss',
    cause: 'Control over the DSI network was lost',
    action: 'Check the DSI cabling and the network master',
  ),
  72: (
    text: 'Opt Card Net Loss',
    cause: 'Control over the option-card network was lost',
    action: 'Check the option card, its cabling and the network master',
  ),
  73: (
    text: 'EN Net Loss',
    cause: 'Control over the embedded EtherNet/IP port was lost',
    action: 'Check the Ethernet cabling, switch and the controller',
  ),
  80: (
    text: 'Autotune Fail',
    cause: 'The autotune procedure was aborted or failed',
    action: 'Check motor data parameters and retry with the motor uncoupled',
  ),
  81: (
    text: 'DSI Comm Loss',
    cause: 'DSI communication was lost',
    action: 'Check the DSI cable and the connected peripheral',
  ),
  100: (
    text: 'Parameter Chksum',
    cause: 'Stored parameter data is corrupt',
    action: 'Reset to defaults and reprogram; replace if recurring',
  ),
  122: (
    text: 'I/O Board Fail',
    cause: 'Internal I/O board failure',
    action: 'Cycle power; if the fault persists, replace the control module',
  ),
};

// Modbus exception responses — protocol standard, all slaves.
const Map<int, FaultEntry> _modbusException = {
  1: (
    text: 'Illegal Function',
    cause: 'The slave does not support the requested function code',
    action: 'Use a function the device supports (check its Modbus map)',
  ),
  2: (
    text: 'Illegal Data Address',
    cause: 'The requested register/coil address does not exist',
    action: 'Fix the address in the tag map (off-by-one is common)',
  ),
  3: (
    text: 'Illegal Data Value',
    cause: 'The value or item count is not allowed for this register',
    action: 'Check the written value range and request length',
  ),
  4: (
    text: 'Slave Device Failure',
    cause: 'The device failed internally while processing the request',
    action: "Check the device's own diagnostics; power-cycle if needed",
  ),
  5: (
    text: 'Acknowledge',
    cause: 'The device accepted the request but needs more time',
    action: 'Increase the timeout / poll the device for completion',
  ),
  6: (
    text: 'Slave Device Busy',
    cause: 'The device is busy with a long-running command',
    action: 'Retry later; reduce the polling rate',
  ),
  8: (
    text: 'Memory Parity Error',
    cause: 'The device detected a parity error in its file memory',
    action: 'Retry; if persistent the device memory is failing',
  ),
  10: (
    text: 'Gateway Path Unavailable',
    cause: 'The Modbus gateway could not route to the target device',
    action: 'Check the gateway configuration and the downstream network',
  ),
  11: (
    text: 'Gateway Target Timeout',
    cause: 'The device behind the gateway did not respond',
    action: 'Check the downstream device address, wiring and power',
  ),
};

// PowerFlex 4/4M/40/40P/400 — 22A/22B/22C/22D/22F-UM001 "Troubleshooting".
// Common core is identical across the class; model-only codes say so.
const Map<int, FaultEntry> _pf4 = {
  2: (
    text: 'Auxiliary Input',
    cause: 'The auxiliary input interlock is open',
    action: 'Check the remote wiring; verify comms programming',
  ),
  3: (
    text: 'Power Loss',
    cause: 'DC bus dropped or excessive ripple — input power problem',
    action: 'Monitor the incoming line for low voltage; check input fuses',
  ),
  4: (
    text: 'UnderVoltage',
    cause: 'DC bus voltage fell below the minimum',
    action: 'Monitor the incoming AC line for low voltage or interruption',
  ),
  5: (
    text: 'OverVoltage',
    cause: 'DC bus exceeded the maximum — line transient or motor regen',
    action: 'Monitor the AC line; extend decel time or add a brake resistor',
  ),
  6: (
    text: 'Motor Stalled',
    cause: 'The drive could not accelerate the motor',
    action: 'Increase accel time or reduce load below the current limit',
  ),
  7: (
    text: 'Motor Overload',
    cause: 'Internal electronic overload trip',
    action: 'Reduce load below P033 Motor OL Current; verify boost',
  ),
  8: (
    text: 'Heatsink OvrTmp',
    cause: 'Heatsink temperature exceeded the limit',
    action: 'Clean the heatsink, verify ambient temperature and the fan',
  ),
  12: (
    text: 'HW OverCurrent',
    cause: 'Output current exceeded the hardware limit',
    action: 'Check for excess load, improper boost or DC brake volts',
  ),
  13: (
    text: 'Ground Fault',
    cause: 'A current path to earth ground was detected',
    action: 'Check the motor and output wiring for a grounded condition',
  ),
  15: (
    text: 'Load Loss',
    cause: 'Output current dropped below the load-loss level (PF400)',
    action: 'Check the mechanical coupling — e.g. a broken belt',
  ),
  17: (
    text: 'Input Phase Loss',
    cause: 'Excessive DC bus ripple — a missing input phase (PF400)',
    action: 'Check for a missing phase or a blown input fuse',
  ),
  29: (
    text: 'Analog Input Loss',
    cause: 'An analog input configured to fault lost its signal (PF40/40P/400)',
    action: 'Check the analog wiring and the signal-loss setting (A122)',
  ),
  32: (
    text: 'Fan Fdbck Loss',
    cause: 'Cooling-fan feedback was lost (PF400 frames E/F)',
    action: 'Check the fan and its feedback wiring',
  ),
  33: (
    text: 'Auto Rstrt Tries',
    cause: 'Auto-restart attempts were exhausted without a successful reset',
    action: 'Correct the underlying fault and clear manually',
  ),
  38: (
    text: 'Phase U to Gnd',
    cause: 'Phase-to-ground fault detected on phase U',
    action: 'Check drive-motor wiring and the motor; replace drive if persists',
  ),
  39: (
    text: 'Phase V to Gnd',
    cause: 'Phase-to-ground fault detected on phase V',
    action: 'Check drive-motor wiring and the motor; replace drive if persists',
  ),
  40: (
    text: 'Phase W to Gnd',
    cause: 'Phase-to-ground fault detected on phase W',
    action: 'Check drive-motor wiring and the motor; replace drive if persists',
  ),
  41: (
    text: 'Phase UV Short',
    cause: 'Excessive current between output phases U and V',
    action: 'Check the motor and output wiring for a short',
  ),
  42: (
    text: 'Phase UW Short',
    cause: 'Excessive current between output phases U and W',
    action: 'Check the motor and output wiring for a short',
  ),
  43: (
    text: 'Phase VW Short',
    cause: 'Excessive current between output phases V and W',
    action: 'Check the motor and output wiring for a short',
  ),
  48: (
    text: 'Params Defaulted',
    cause: 'The drive was commanded to write default parameter values',
    action: 'Clear the fault or cycle power, then reprogram',
  ),
  63: (
    text: 'SW OverCurrent',
    cause: 'The programmed software current trip level was exceeded',
    action: 'Check the load and the SW Current Trip setting (A098)',
  ),
  64: (
    text: 'Drive Overload',
    cause: 'Drive rating exceeded (150%/1 min or 200%/3 s)',
    action: 'Reduce the load or extend accel time',
  ),
  70: (
    text: 'Power Unit',
    cause: 'Failure detected in the drive power section',
    action: 'Cycle power; replace the drive if the fault persists',
  ),
  71: (
    text: 'Net Loss',
    cause: 'The communication network has faulted',
    action: 'Check comms cabling, adapter settings and network status',
  ),
  80: (
    text: 'SVC Autotune',
    cause: 'The autotune procedure was canceled or failed (PF40/40P)',
    action: 'Restart the procedure; check motor data',
  ),
  81: (
    text: 'Comm Loss',
    cause: 'The RS-485 (DSI) port stopped communicating',
    action: 'Check port wiring; adjust Comm Loss Action/Time',
  ),
  91: (
    text: 'Encoder Loss',
    cause: 'A differential encoder channel signal is missing (PF40P)',
    action: 'Check encoder wiring; swap channels; replace the encoder',
  ),
  94: (
    text: 'Function Loss',
    cause: 'The freeze-fire input (terminal 01) opened (PF400)',
    action: 'Check the input wiring and the Start Source setting',
  ),
  100: (
    text: 'Parameter Checksum',
    cause: 'EEPROM checksum mismatch — stored parameters corrupt',
    action: 'Reset to defaults (P041), then reprogram',
  ),
  111: (
    text: 'Enable Hardware',
    cause: 'Safe-Off board installed with the ENBL jumper in place (PF40P)',
    action: 'Remove the ENBL jumper, or check the Safe-Off board',
  ),
  122: (
    text: 'I/O Board Fail',
    cause: 'Failure in the drive control and I/O section',
    action: 'Cycle power; replace the drive if the fault persists',
  ),
};

// PowerFlex 753/755 — 750-PM001 ch.6 table 10. Poll P951 [Last Fault Code]
// (the 750-series has no Fault 1..10 Code parameters — the full queue is
// only reachable via HIM/DPI). Port-family codes are generated in
// [_buildPf75x].
const Map<int, FaultEntry> _pf75xLiteral = {
  2: (
    text: 'Auxiliary Input',
    cause: 'The digital input assigned as auxiliary fault (P157) opened',
    action: 'Check the external interlock and DI wiring',
  ),
  3: (
    text: 'Power Loss',
    cause: 'DC bus stayed below the power-loss level too long',
    action: 'Check the incoming AC line; review P449 Power Loss Actn',
  ),
  4: (
    text: 'UnderVoltage',
    cause: 'DC bus fell below the undervoltage level (P461)',
    action: 'Check input line voltage; review P460/P461',
  ),
  5: (
    text: 'OverVoltage',
    cause: 'DC bus voltage exceeded the maximum',
    action: 'Monitor P11 DC Bus Volts; check line and regen (decel)',
  ),
  7: (
    text: 'Motor Overload',
    cause: 'Internal electronic motor overload trip',
    action: 'Check the load; see P413 Mtr OL Factor / P414 Mtr OL Hertz',
  ),
  8: (
    text: 'Heatsink OvrTemp',
    cause: 'Heatsink exceeded 100% of the drive temperature limit',
    action: 'Check cooling, fans and ambient; see P943/P944',
  ),
  9: (
    text: 'Trnsistr OvrTemp',
    cause: 'Output IGBTs exceeded their maximum temperature',
    action: 'Check cooling and load; see P941/P942',
  ),
  10: (
    text: 'DynBrake OvrTemp',
    cause: 'The dynamic-brake resistor exceeded its temperature limit',
    action: 'Check P382-P385 DB resistor settings and regen duty',
  ),
  12: (
    text: 'HW OverCurrent',
    cause: 'Output current exceeded the hardware limit',
    action: 'Insulation-test the motor wiring; check for shorts',
  ),
  13: (
    text: 'Ground Fault',
    cause: 'Ground current above 25% of the drive rating',
    action: 'Check motor and wiring insulation to ground',
  ),
  14: (
    text: 'Ground Warning',
    cause: 'Ground current exceeded the warning level (P467)',
    action: 'Check wiring; review P466/P467',
  ),
  15: (
    text: 'Load Loss',
    cause: 'Torque current below the load-loss level (P442) too long',
    action: 'Check the load and coupling — e.g. a broken belt',
  ),
  17: (
    text: 'Input Phase Loss',
    cause: 'DC bus ripple exceeded the preset level',
    action: 'Check input phase balance and fuses; review P463',
  ),
  18: (
    text: 'Motor PTC Trip',
    cause: 'The motor PTC reports overtemperature',
    action: 'Check motor temperature and PTC wiring (P250)',
  ),
  20: (
    text: 'TorqPrv Spd Band',
    cause: 'Speed deviation exceeded the torque-prove band',
    action: 'Check load, brake and feedback; review P1105/P1106',
  ),
  21: (
    text: 'Output PhaseLoss',
    cause: 'A motor phase current was lost or below threshold',
    action: 'Check motor cabling and output contactor; adjust P445',
  ),
  24: (
    text: 'Decel Inhibit',
    cause: 'The drive cannot follow the commanded decel (bus limiting)',
    action: 'Extend decel or add braking; V/Hz-SVC: consider P621=0',
  ),
  25: (
    text: 'OverSpeed Limit',
    cause: 'Motor speed exceeded max speed plus the overspeed limit',
    action: 'Check reference and feedback; review P520/P521/P524',
  ),
  29: (
    text: 'Analog In Loss',
    cause: 'An analog input signal was lost',
    action: 'Check analog wiring; review P263 Anlg In0 LssActn',
  ),
  33: (
    text: 'AuRsts Exhausted',
    cause: 'Auto-restart attempts were used up without success',
    action: 'Fix the root-cause fault; see P348 Auto Rstrt Tries',
  ),
  34: (
    text: 'AutClrFltExhaust',
    cause: 'Auto-clear-fault retries exceeded the limit (P338)',
    action: 'Fix the root-cause fault; review P338/P347',
  ),
  35: (
    text: 'IPM OverCurrent',
    cause: 'Current exceeded the IPM maximum current trip level',
    action: 'Review P1640 IPM Max Cur',
  ),
  36: (
    text: 'SW OverCurrent',
    cause: 'Output current exceeded the 1 ms software rating',
    action: 'Reduce load or accel rate; check motor and wiring',
  ),
  38: (
    text: 'Phase U to Grnd',
    cause: 'Phase-to-ground fault between drive and motor (phase U)',
    action: 'Rotate U/V/W leads: follows wire = wiring, else drive',
  ),
  39: (
    text: 'Phase V to Grnd',
    cause: 'Phase-to-ground fault, phase V',
    action: 'Rotate leads to isolate wiring vs drive',
  ),
  40: (
    text: 'Phase W to Grnd',
    cause: 'Phase-to-ground fault, phase W',
    action: 'Rotate leads to isolate wiring vs drive',
  ),
  41: (
    text: 'Phase UV Short',
    cause: 'Excessive current between output terminals U and V',
    action: 'Rotate leads to isolate wiring vs drive',
  ),
  42: (
    text: 'Phase VW Short',
    cause: 'Excessive current between output terminals V and W',
    action: 'Rotate leads to isolate wiring vs drive',
  ),
  43: (
    text: 'Phase WU Short',
    cause: 'Excessive current between output terminals W and U',
    action: 'Rotate leads to isolate wiring vs drive',
  ),
  48: (
    text: 'System Defaulted',
    cause: 'The drive was commanded to write default values',
    action: 'Reload and verify parameters; reset',
  ),
  49: (
    text: 'Drive Powerup',
    cause: 'Power-up marker in the fault queue',
    action: 'Informational — no action',
  ),
  51: (
    text: 'Clr Fault Queue',
    cause: 'Marker: the fault queue was cleared',
    action: 'Informational — no action',
  ),
  55: (
    text: 'Ctrl Bd Overtemp',
    cause: 'The main control board reports excessive temperature',
    action: 'Check ambient and cabinet cooling',
  ),
  58: (
    text: 'Module Defaulted',
    cause: 'An option module was commanded to write defaults',
    action: 'Reconfigure the module; reset',
  ),
  59: (
    text: 'Invalid Code',
    cause: 'Internal error',
    action: 'Reset the drive',
  ),
  61: (
    text: 'Shear Pin 1',
    cause: 'Torque exceeded the Shear Pin 1 level (P436)',
    action: 'Check for a mechanical jam or overload; review P435-P437',
  ),
  62: (
    text: 'Shear Pin 2',
    cause: 'Torque exceeded the Shear Pin 2 level (P439)',
    action: 'Check mechanics; review P438-P440',
  ),
  64: (
    text: 'Drive OverLoad',
    cause: 'The drive overload counter (P940) exceeded 100%',
    action: 'Reduce the mechanical load on the drive',
  ),
  79: (
    text: 'Excessive Load',
    cause: 'The motor failed to reach speed during autotune',
    action: 'Uncouple or reduce the load; retry autotune',
  ),
  80: (
    text: 'AutoTune Aborted',
    cause: 'Autotune was canceled or a fault occurred',
    action: 'Clear the cause; re-run autotune',
  ),
  91: (
    text: 'Pri VelFdbk Loss',
    cause: 'Primary velocity feedback was lost',
    action: 'Check the feedback module, encoder wiring and comms',
  ),
  93: (
    text: 'Hw Enable Check',
    cause: 'The hardware enable reads not-enabled',
    action: 'Check the ENABLE jumper and circuit',
  ),
  94: (
    text: 'Alt VelFdbk Loss',
    cause: 'Alternate velocity feedback was lost',
    action: 'Check the feedback device and module (P128)',
  ),
  95: (
    text: 'Aux VelFdbk Loss',
    cause: 'Auxiliary velocity feedback was lost',
    action: 'Check the feedback device and module (P132)',
  ),
  96: (
    text: 'PositionFdbkLoss',
    cause: 'Position feedback was lost',
    action: 'Check the feedback module and its comms',
  ),
  97: (
    text: 'Auto Tach Switch',
    cause: 'Tach switch occurred and the alternate feedback failed too',
    action: 'Repair the primary/alternate feedback devices',
  ),
  100: (
    text: 'Parameter Chksum',
    cause: 'Stored parameter checksum mismatch — defaults loaded',
    action: 'Reload and verify parameters',
  ),
  101: (
    text: 'PwrDn NVS Blank',
    cause: 'Internal data error (often after a firmware flash)',
    action: 'Reset defaults, reload parameters; replace MCB if persists',
  ),
  104: (
    text: 'Pwr Brd Checksum',
    cause: 'Power-board NV checksum mismatch — defaults loaded',
    action: 'Non-resettable — service the drive',
  ),
  106: (
    text: 'Incompat MCB-PB',
    cause: 'The control board did not recognize the power structure',
    action: 'Flash a newer application firmware revision',
  ),
  107: (
    text: 'Replaced MCB-PB',
    cause: 'Control board moved to another power structure',
    action: 'Reload parameters',
  ),
  110: (
    text: 'Ivld Pwr Bd Data',
    cause: 'Power structure data is invalid',
    action: 'Check the MCB-to-power-interface ribbon cable',
  ),
  111: (
    text: 'PwrBd Invalid ID',
    cause: 'The power structure ID is invalid',
    action: 'Check the ribbon cable; replace the interface board',
  ),
  137: (
    text: 'Ext Prechrg Err',
    cause: 'The external precharge seal contact opened while running',
    action: 'Check the precharge contactor and seal wiring',
  ),
  138: (
    text: 'Precharge Open',
    cause: 'Internal precharge commanded open while PWM active',
    action: 'Check P321/P189/P190 precharge configuration',
  ),
  152: (
    text: 'No Stop Source',
    cause: 'The last configured stop source has been removed',
    action: 'Restore a configured stop source (DI config)',
  ),
  168: (
    text: 'HeatSinkUnderTmp',
    cause: 'Heatsink sensor below -18.7 C or the sensor circuit is open',
    action: 'Check ambient temperature and the sensor',
  ),
  169: (
    text: 'PWM Freq Reduced',
    cause: 'PWM frequency folded back due to IGBT temperature',
    action: 'Check cooling and load; see P420 Drive OL Mode',
  ),
  170: (
    text: 'CurLimit Reduced',
    cause: 'Current limit folded back (IGBT temps or overload count)',
    action: 'Check cooling and load; see P420',
  ),
  181: (
    text: 'Fwd End Limit',
    cause: 'The forward end-limit input opened',
    action: 'Check the NC limit-switch wiring; move off the limit',
  ),
  182: (
    text: 'Rev End Limit',
    cause: 'The reverse end-limit input opened',
    action: 'Check the NC limit-switch wiring; move off the limit',
  ),
  203: (
    text: 'Port 13 Adapter',
    cause: 'The embedded EtherNet/IP adapter reports a fault',
    action: 'See the EtherNet/IP event queue',
  ),
  210: (
    text: 'HW Enbl Jmpr Out',
    cause: 'Safety module present but the ENABLE jumper is removed',
    action: 'Install the jumper',
  ),
  211: (
    text: 'Safety Brd Fault',
    cause: 'The safety option module faulted (24V, noise, sensor)',
    action: 'Check the jumper and 24V supply; power cycle; see manual',
  ),
  212: (
    text: 'Safety Jmpr Out',
    cause: 'The SAFETY jumper is missing and no safety module installed',
    action: 'Install the jumper',
  ),
  213: (
    text: 'Safety Jumper In',
    cause: 'The SAFETY jumper is installed alongside a safety module',
    action: 'Remove the jumper',
  ),
  281: (
    text: 'Enet Checksum',
    cause: 'Embedded EtherNet/IP storage checksum failed — defaults loaded',
    action: 'Reconfigure the embedded EtherNet/IP settings',
  ),
  282: (
    text: 'DLX Checksum',
    cause: 'DeviceLogix storage checksum failed — defaults loaded',
    action: 'Reload the DeviceLogix program',
  ),
};

/// PF750 port-family codes (verified in 750-PM001 table 10), generated:
/// 71-76 port adapter faults, 81-86 DPI comm loss, 224-234 port comm loss.
Map<int, FaultEntry> _buildPf75x() {
  final table = Map<int, FaultEntry>.of(_pf75xLiteral);
  for (var n = 1; n < 7; n++) {
    table[70 + n] = (
      text: 'Port $n Adapter',
      cause: 'The option module in port $n reports a fault',
      action: "See that module's own event queue",
    );
    table[80 + n] = (
      text: 'Port $n DPI Loss',
      cause: 'DPI port $n stopped communicating',
      action: 'Check module seating, connections and drive grounding',
    );
  }
  for (var n = 4; n < 15; n++) {
    table[220 + n] = (
      text: 'Port $n Comm Loss',
      cause:
          'The option module in port $n stopped talking to the control board',
      action: 'Verify the module is present, seated and screwed down',
    );
  }
  return table;
}

// Kinetix 5500 standard runtime axis exceptions (FLT Sxx) — 2198-UM001
// ch.7 + 2198-RD005. Keyed by the Sxx number; manufacturer (Mxx), NODE and
// INIT codes are outside this table.
const Map<int, FaultEntry> _kinetix5500 = {
  2: (
    text: 'MTR COMMUTATION',
    cause: 'Illegal state transition of the hall-commutation feedback',
    action: 'Check motor feedback wiring and shielding',
  ),
  3: (
    text: 'MTR OVERSPEED FL',
    cause: 'Motor speed exceeded 125% of maximum',
    action: 'Check the motion profile and tuning; look for overshoot',
  ),
  4: (
    text: 'MTR OVERSPEED UL',
    cause: 'Motor speed exceeded the user overspeed limit',
    action: 'Check the profile, or raise the user limit if appropriate',
  ),
  5: (
    text: 'MTR OVERTEMP FL',
    cause: 'The motor thermistor reports the factory temperature limit',
    action: 'Let the motor cool; check load, duty cycle and ventilation',
  ),
  7: (
    text: 'MTR OVERLOAD FL',
    cause: 'Motor thermal model exceeded the factory capacity limit',
    action: 'Reduce load or duty cycle; check motor sizing',
  ),
  8: (
    text: 'MTR OVERLOAD UL',
    cause: 'Motor thermal model exceeded the user overload limit',
    action: 'Reduce load, or revisit the user limit',
  ),
  9: (
    text: 'MTR PHASE LOSS',
    cause: 'Torque-prove found motor current below the prove limit',
    action: 'Check motor power wiring and connections',
  ),
  10: (
    text: 'INV OVERCURRENT',
    cause: 'Inverter current exceeded the instantaneous hardware limit',
    action: 'Check for shorts in the motor cable and motor',
  ),
  11: (
    text: 'INV OVERTEMP FL',
    cause: 'Inverter temperature exceeded the factory limit',
    action: 'Check cabinet cooling, ambient temperature and fans',
  ),
  13: (
    text: 'INV OVERLOAD FL',
    cause: 'Inverter thermal capacity exceeded the factory limit',
    action: 'Reduce load or duty cycle; check drive sizing',
  ),
  14: (
    text: 'INV OVERLOAD UL',
    cause: 'Inverter thermal capacity exceeded the user limit',
    action: 'Reduce load, or revisit the user limit',
  ),
  15: (
    text: 'CONV OVERCURRENT',
    cause: 'Converter current exceeded the factory limit',
    action: 'Check the input supply and total bus loading',
  ),
  16: (
    text: 'GROUND CURRENT',
    cause: 'The power stage detected excessive ground current',
    action: 'Check motor cable and motor insulation to ground',
  ),
  18: (
    text: 'CONV OVERTEMP FL',
    cause: 'Converter temperature exceeded the factory limit',
    action: 'Check cabinet cooling and ambient temperature',
  ),
  20: (
    text: 'CONV OVERLOAD FL',
    cause: 'Converter thermal model exceeded the factory limit (110%)',
    action: 'Reduce total load on the converter',
  ),
  21: (
    text: 'CONV OVERLOAD UL',
    cause: 'Converter thermal model exceeded the user limit',
    action: 'Reduce load, or revisit the user limit',
  ),
  23: (
    text: 'AC PHASE LOSS',
    cause: 'A single AC input phase was lost while enabled',
    action: 'Check the input phases, fusing and terminals',
  ),
  25: (
    text: 'PRECHARGE FAILURE',
    cause: 'The DC bus failed to reach charge voltage in time',
    action: 'Check input voltage and shared-bus configuration',
  ),
  29: (
    text: 'BUS REG OVERLOAD FL',
    cause: 'Shunt (bus regulator) thermal model exceeded the factory limit',
    action: 'Reduce regen duty; consider an external shunt resistor',
  ),
  30: (
    text: 'BUS REG OVERLOAD UL',
    cause: 'Shunt thermal model exceeded the user limit',
    action: 'Reduce regen duty, or revisit the user limit',
  ),
  31: (
    text: 'BUS REG FAILURE',
    cause: 'The shunt resistor is detected shorted',
    action: 'Check the shunt wiring; replace the shunt',
  ),
  33: (
    text: 'BUS UNDERVOLT FL',
    cause: 'DC bus below the factory limit for the configured input',
    action: 'Check input voltage and the voltage configuration',
  ),
  34: (
    text: 'BUS UNDERVOLT UL',
    cause: 'DC bus below the user limit',
    action: 'Check input voltage, or revisit the user limit',
  ),
  35: (
    text: 'BUS OVERVOLT FL',
    cause: 'DC bus above the factory limit',
    action: 'Check regen load and the shunt; check input voltage',
  ),
  39: (
    text: 'BUS POWER LEAKAGE',
    cause:
        'Converter power exceeded estimated inverter output beyond the limit',
    action: 'Check for leakage paths; check bus sharing',
  ),
  45: (
    text: 'FDBK COMM FL',
    cause: 'Motor feedback serial data loss exceeded the factory limit',
    action: 'Check feedback cable, connectors and shielding',
  ),
  47: (
    text: 'FDBK DEVICE FAILURE',
    cause: 'The feedback device reports an internal error',
    action: 'Check the encoder and its cable; replace if persistent',
  ),
  49: (
    text: 'BRAKE SLIP FLT',
    cause:
        'Motor displacement exceeded brake-slip tolerance with brake engaged',
    action: 'Inspect the motor brake — it may be worn or failing',
  ),
  50: (
    text: 'POS HW OTRAVEL',
    cause: 'Hardware overtravel in the positive direction',
    action: 'Move off the limit switch; check the overtravel wiring',
  ),
  51: (
    text: 'NEG HW OTRAVEL',
    cause: 'Hardware overtravel in the negative direction',
    action: 'Move off the limit switch; check the overtravel wiring',
  ),
  54: (
    text: 'POSN ERROR',
    cause: 'Position error exceeded tolerance for the tolerance time',
    action: 'Check tuning, mechanics and for a jammed axis',
  ),
  55: (
    text: 'VEL ERROR',
    cause: 'Velocity error exceeded tolerance for the tolerance time',
    action: 'Check tuning and the load; look for mechanical binding',
  ),
  56: (
    text: 'OVERTORQUE LIMIT',
    cause: 'Motor torque above the user maximum for the set time',
    action: 'Check for a jam or overload; revisit the torque limit',
  ),
  57: (
    text: 'UNDERTORQUE LIMIT',
    cause: 'Motor torque below the user minimum for the set time',
    action: 'Check the coupling — the load may have been lost',
  ),
};

// SLC-500 / MicroLogix major error codes in S:6 — 1747-RM001 ch.16 and
// 1766-RM001 app.C. Where the two lines diverge, both meanings are given.
// I/O errors (0x50+) are stored by low byte; the slot is in the high byte.
const Map<int, FaultEntry> _slcMajor = {
  0x0001: (
    text: 'NVRAM Error',
    cause:
        'Program memory lost — power loss during download or battery/backup failure',
    action: 'Reload the program; check the battery and grounding',
  ),
  0x0002: (
    text: 'Unexpected Reset / Watchdog',
    cause: 'Hardware watchdog reset — electrical noise or internal failure',
    action: 'Check grounding and surge suppression; reload and run',
  ),
  0x0003: (
    text: 'Memory Module Corrupt',
    cause: "The memory module's user program failed its check",
    action: 'Reprogram the memory module; replace it if this persists',
  ),
  0x0004: (
    text: 'Memory Integrity Error',
    cause: 'Memory error while in Run mode',
    action: 'Fix noise/grounding, reload the program and run',
  ),
  0x0007: (
    text: 'Memory Module Transfer Error',
    cause: 'Failure during a memory-module transfer',
    action: 'Retry the transfer; replace the module if it persists',
  ),
  0x0008: (
    text: 'Internal Software Error',
    cause: 'Fatal internal software error',
    action: 'Cycle power and reload; contact support if it recurs',
  ),
  0x0009: (
    text: 'Internal Hardware Error',
    cause: 'Fatal internal hardware error',
    action: 'Cycle power and reload; replace the controller if it recurs',
  ),
  0x000A: (
    text: 'OS Missing Or Corrupt',
    cause: 'The controller operating system failed to load (MicroLogix)',
    action: 'Reflash the OS with ControlFLASH',
  ),
  0x0011: (
    text: 'Executable File 2 Missing',
    cause: 'The compiled program file is absent',
    action: 'Recompile and reload the program',
  ),
  0x0012: (
    text: 'Ladder Program Memory Error',
    cause: 'The ladder program failed its memory check',
    action: 'Reload the program; fix noise/power problems',
  ),
  0x0015: (
    text: 'Configuration File Error',
    cause: 'The I/O configuration file is invalid',
    action: 'Recompile, reload and return to Run',
  ),
  0x0016: (
    text: 'Startup Protection Fault',
    cause: 'Power was lost while running and startup protection (S:1/9) is set',
    action: 'Reset S:1/9, or clear S:1/13 in the fault routine',
  ),
  0x0017: (
    text: 'NVRAM/Memory Module Mismatch',
    cause: 'The stored program differs from the memory module (S:2/9)',
    action: 'Transfer the memory-module program to the controller, then Run',
  ),
  0x0018: (
    text: 'Program/OS Incompatible',
    cause: 'The user program is incompatible with the controller OS',
    action: 'Upgrade the OS or the processor',
  ),
  0x0020: (
    text: 'Minor Error At End Of Scan',
    cause:
        'A minor error bit was set at end of scan — see S:5 (math overflow is the classic)',
    action: 'Check S:5 low byte, fix the instruction logic, clear and run',
  ),
  0x0022: (
    text: 'Watchdog Timeout',
    cause: 'Program scan exceeded the watchdog (S:3 high byte)',
    action: 'Find the long loop, or raise the watchdog timeout',
  ),
  0x0023: (
    text: 'STI Error',
    cause: 'Invalid or non-existent STI interrupt file/configuration',
    action: 'Fix the STI file number, or disable STI',
  ),
  0x0024: (
    text: 'Invalid STI Interval',
    cause: 'The STI interrupt interval is out of range',
    action: 'Fix the STI setpoint (S:30)',
  ),
  0x0028: (
    text: 'Invalid Fault Routine File',
    cause: 'S:29 names a missing or invalid user fault routine',
    action: 'Clear S:29, or create the fault routine file (3-255)',
  ),
  0x0029: (
    text: 'Indirect Address Out Of Range',
    cause: 'An indexed/indirect reference points outside data file space',
    action: 'Fix the indirect/indexed references in the program',
  ),
  0x002B: (
    text: 'Invalid Indirect File Number',
    cause: 'An indirect address names a non-existent file',
    action: 'Create the file or fix the reference',
  ),
  0x002C: (
    text: 'Indirect Element Out Of Range',
    cause: "An indirect element reference is outside the file's limits",
    action: 'Create the referenced element or fix the reference',
  ),
  0x0030: (
    text: 'Subroutine Nesting Exceeded',
    cause: 'Too many nested JSR calls (possible recursion)',
    action: 'Reduce subroutine nesting; check for recursive JSR',
  ),
  0x0031: (
    text: 'Unsupported Instruction',
    cause: 'The program contains an instruction this processor lacks',
    action: 'Remove the instruction or upgrade the processor',
  ),
  0x0032: (
    text: 'Sequencer Out Of Range',
    cause: 'A sequencer length/position points past the end of its data file',
    action: 'Fix the length/position or allocate more data space',
  ),
  0x0033: (
    text: 'Shift/FIFO Out Of Range',
    cause: 'A BSL/BSR/FFU/FFL/LFU/LFL length crosses the data file end',
    action: 'Fix the length parameter or allocate more data space',
  ),
  0x0034: (
    text: 'Negative Timer Value',
    cause: 'A timer preset or accumulator went negative',
    action: 'Ensure moved values cannot be negative',
  ),
  0x0035: (
    text: 'Illegal Instruction In Interrupt',
    cause: 'TND, SVC or REF used inside an interrupt or fault routine',
    action: 'Remove the instruction from the interrupt/fault routine',
  ),
  0x0036: (
    text: 'Invalid PID Parameter',
    cause: 'A PID instruction parameter is out of range',
    action: 'Fix the PID parameter (see the PID chapter)',
  ),
  0x0037: (
    text: 'HSC Error',
    cause: 'High-speed counter configuration error (MicroLogix)',
    action: 'See the error code in the HSC function file',
  ),
  0x0038: (
    text: 'RET Outside Subroutine',
    cause: 'A RET instruction sits in a non-subroutine file',
    action: 'Remove RET from the main program file',
  ),
  0x003C: (
    text: 'STI Watchdog / PWMX Error',
    cause: 'SLC: STI routine exceeded its watchdog; ML1400: PWMX config error',
    action: 'Raise the STI setpoint (SLC) or check the PWMX function file',
  ),
  // I/O errors — stored by low byte; high byte = slot number (xx52)
  0x50: (
    text: 'Chassis Data Error',
    cause: 'Data error talking to the I/O chassis',
    action: 'Fix noise/grounding, clear the fault and re-enter Run',
  ),
  0x51: (
    text: 'I/O Module Stuck',
    cause: 'A runtime error latched on an I/O module',
    action: 'Cycle power; replace the module if it persists',
  ),
  0x52: (
    text: 'I/O Module Missing',
    cause: 'A module required by the program is missing or was removed',
    action: 'Insert the module, or disable the slot in the I/O config',
  ),
  0x53: (
    text: 'Unexpected I/O Module',
    cause: 'A module is present in a slot declared unused (or it reset itself)',
    action: 'Add it to the I/O configuration or remove it; clear the fault',
  ),
  0x54: (
    text: 'Wrong I/O Module Type',
    cause: 'The module does not match the configured slot type',
    action: 'Replace the module or fix the I/O configuration',
  ),
  0x55: (
    text: 'Wrong I/O Count',
    cause: 'A discrete module has a different I/O count than configured',
    action: 'Match the module and the I/O configuration',
  ),
  0x56: (
    text: 'Chassis Config Incorrect',
    cause: 'The chassis configuration in the program is wrong',
    action: 'Correct the chassis configuration and reload',
  ),
  0x57: (
    text: 'Specialty Module No Response',
    cause: 'A specialty module did not answer in time',
    action: 'Cycle chassis power; the module may need replacement',
  ),
  0x58: (
    text: 'Specialty Module Fault',
    cause: 'A specialty I/O module reports an internal fault',
    action: 'Cycle power; see the module manual',
  ),
  0x59: (
    text: 'Module Command Timeout',
    cause: 'A specialty module command did not complete in time',
    action: 'See the module manual; the module may need replacement',
  ),
  0x5E: (
    text: 'I/O Driver Error',
    cause: 'Processor I/O driver (software) error',
    action: 'Reload the program',
  ),
  0x71: (
    text: 'Expansion I/O Hardware Error',
    cause: 'The controller cannot communicate with an expansion module',
    action: 'Check connections and noise; replace the module; cycle power',
  ),
  0x79: (
    text: 'Expansion Module Error',
    cause: 'An expansion I/O module reported a non-recoverable error',
    action: 'See the I/O status file and the module manual',
  ),
  0x87: (
    text: 'I/O Configuration Mismatch',
    cause: 'The configured expansion I/O does not match what is installed',
    action: 'Correct the program I/O config or the physical setup (power off)',
  ),
  0x89: (
    text: 'Expansion Module Error',
    cause: 'An expansion module generated an error',
    action: 'See the I/O status file and the module manual',
  ),
  0x0083: (
    text: 'Max I/O Cables Exceeded',
    cause: 'Too many expansion I/O cables for this controller',
    action: 'Reconfigure the expansion system; cycle power',
  ),
  0x0085: (
    text: 'Max I/O Modules Exceeded',
    cause: 'Too many expansion modules for this controller',
    action: 'Reduce the module count; cycle power',
  ),
  0x00A0: (
    text: 'Comm Channel Hardware Fault',
    cause: 'SLC 5/04 / 5/05 communication channel hardware fault',
    action: 'Clear via the status file; comms stay down until a power cycle',
  ),
};

/// Family key -> {code -> entry}. Entries hold text/cause/action.
final Map<String, Map<int, FaultEntry>> faultTables = {
  'pf52x': _pf52x,
  'modbus_exception': _modbusException,
  'pf4': _pf4,
  'pf75x': _buildPf75x(),
  'kinetix5500': _kinetix5500,
  'slc_major': _slcMajor,
};

/// Renders the display label for [code]: 'pf52x', 4 -> 'F004' (or the bare
/// number for unknown families).
String faultCodeLabel(String family, int code) {
  switch (family) {
    case 'pf52x':
      return 'F${code.toString().padLeft(3, '0')}';
    case 'pf4':
    case 'pf75x':
      return 'F$code';
    case 'kinetix5500':
      return 'FLT S${code.toString().padLeft(2, '0')}';
    case 'slc_major':
      return '0x${code.toRadixString(16).toUpperCase().padLeft(4, '0')}';
    case 'modbus_exception':
      return '0x${code.toRadixString(16).toUpperCase().padLeft(2, '0')}';
    default:
      return '$code';
  }
}

/// Full entry for one code, or null when the family or code is unknown.
///
/// For slot-coded families (see [FaultFamilyMeta.slotCoded]) a miss on a
/// code above 0xFF retries with the low byte and reports the high byte as
/// the slot number in [FaultInfo.text]; [FaultInfo.label] always renders
/// the original full code.
FaultInfo? faultLookup(String family, int code) {
  final table = faultTables[family];
  if (table == null) {
    return null;
  }
  var entry = table[code];
  int? slot;
  if (entry == null &&
      (faultFamilies[family]?.slotCoded ?? false) &&
      code > 0xFF) {
    // Slot-coded error (xx52): the high byte is the slot number
    entry = table[code & 0xFF];
    slot = code >> 8;
  }
  if (entry == null) {
    return null;
  }
  return FaultInfo(
    code: code,
    label: faultCodeLabel(family, code),
    text: slot == null ? entry.text : '${entry.text} (slot $slot)',
    cause: entry.cause,
    action: entry.action,
  );
}

/// Substring search over label/text/cause/action; a numeric query
/// ('59', 'F059', '0x22') also matches the code value exactly.
///
/// An empty (or whitespace-only) query returns the whole family, sorted by
/// code ascending. An unknown family returns an empty list.
List<FaultInfo> faultSearch(String family, String query) {
  final table = faultTables[family];
  if (table == null) {
    return [];
  }
  final q = query.trim().toLowerCase();
  // Mirror Python int(q.lstrip('f'), 16 if q.startswith('0x') else 10):
  // the base is chosen from the un-stripped query, the leading 'f's are
  // stripped from the parsed value.
  final stripped = q.replaceFirst(RegExp('^f+'), '');
  final qCode = q.startsWith('0x')
      ? int.tryParse(stripped.substring(2), radix: 16)
      : int.tryParse(stripped, radix: 10);
  final out = <FaultInfo>[];
  for (final code in table.keys.toList()..sort()) {
    final entry = faultLookup(family, code)!;
    if (q.isEmpty ||
        code == qCode ||
        entry.label.toLowerCase().contains(q) ||
        entry.text.toLowerCase().contains(q) ||
        entry.cause.toLowerCase().contains(q) ||
        entry.action.toLowerCase().contains(q)) {
      out.add(entry);
    }
  }
  return out;
}
