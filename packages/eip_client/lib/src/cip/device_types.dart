/// Human labels for CIP device type codes (Identity Object attribute 2,
/// also carried in every ListIdentity reply). Codes are ODVA device
/// profiles; only the ones seen on plant floors are labeled — unknown
/// and generic codes return null so the UI falls back to the product
/// name alone.
String? cipDeviceCategory(int deviceType) => switch (deviceType) {
      0x02 => 'AC drive',
      0x03 => 'Motor overload relay',
      0x07 => 'Discrete I/O',
      0x0C => 'Comms adapter',
      0x0E => 'PLC',
      0x10 => 'Position controller',
      0x13 => 'DC drive',
      0x15 => 'Contactor',
      0x16 => 'Motor starter',
      0x17 => 'Soft starter',
      0x18 => 'HMI panel',
      0x22 => 'Encoder',
      0x23 || 0x2A => 'Safety I/O',
      0x25 || 0x2D || 0x31 => 'Motion drive',
      0x2C => 'Ethernet switch',
      _ => null,
    };

/// True for the variable-speed-drive profiles — the devices the drive
/// monitor card can target.
bool cipIsDrive(int deviceType) => deviceType == 0x02 || deviceType == 0x13;

/// Legacy Allen-Bradley family from a ListIdentity product name:
/// 'plc5' for 1785 processors, 'slc' for SLC-500/MicroLogix catalogs,
/// null for everything else. Legacy gear reports device type 0x0E like
/// any PLC, so the product name is the only discriminator. Same routing
/// regex as the LineKeeper gateway (ab_legacy.py).
String? abLegacyFamily(String productName) {
  if (RegExp(r'1785|PLC-?5', caseSensitive: false).hasMatch(productName)) {
    return 'plc5';
  }
  if (RegExp(r'1747|1761|1762|1763|1764|1766|MicroLogix|SLC',
          caseSensitive: false)
      .hasMatch(productName)) {
    return 'slc';
  }
  return null;
}
