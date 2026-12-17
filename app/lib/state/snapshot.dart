import 'package:eip_client/core.dart';

/// A snapshot reads at most this many addresses — enough for any real
/// machine's parameters, bounded for the sweep and the saved file.
const int snapshotAddressCap = 2000;

/// Flattens a browse tree into the addresses a parameter snapshot
/// reads: scalars (STRING included), array element rows (already capped
/// upstream), and scalar members of structures — one level, the
/// addressable names like `Mix_Timer.PRE`. Bit children of integers are
/// skipped (derivable from the parent value), as are nested structures.
({List<String> addresses, bool truncated}) snapshotAddresses(
  List<TagInfo> tags, {
  int cap = snapshotAddressCap,
}) {
  final addresses = <String>[];
  var truncated = false;
  bool add(String address) {
    if (addresses.length >= cap) {
      truncated = true;
      return false;
    }
    addresses.add(address);
    return true;
  }

  outer:
  for (final tag in tags) {
    if (tag.dimensions > 0) {
      // Array: element rows; struct elements are skipped like any
      // nested structure.
      for (final element in tag.members) {
        if (element.isStructure) continue;
        if (!add(element.name)) break outer;
      }
    } else if (tag.isStructure) {
      for (final member in tag.members) {
        if (member.isStructure || member.dimensions > 0) continue;
        if (!add(member.name)) break outer;
      }
    } else {
      if (!add(tag.name)) break outer;
    }
  }
  return (addresses: addresses, truncated: truncated);
}
