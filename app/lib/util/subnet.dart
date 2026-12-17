/// Pure IPv4 helpers for the subnet hint under the IP field. Web-safe:
/// no dart:io.
library;

/// True when [a] and [b] are dotted IPv4 addresses inside the same /22
/// block — the widest range the network scan sweeps (net_scan widens
/// from /24 to /22 when nothing answers), so anything inside it counts
/// as reachable from here.
bool sameSweepWindow(String a, String b) {
  final valueA = _ipv4Value(a);
  final valueB = _ipv4Value(b);
  if (valueA == null || valueB == null) return false;
  // 32 - 22 = 10 host bits.
  return (valueA >> 10) == (valueB >> 10);
}

int? _ipv4Value(String address) {
  final parts = address.split('.');
  if (parts.length != 4) return null;
  var value = 0;
  for (final part in parts) {
    final octet = int.tryParse(part);
    if (octet == null || octet < 0 || octet > 255) return null;
    value = (value << 8) | octet;
  }
  return value;
}
