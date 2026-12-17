/// Merges sorted (offset, size) items into read ranges.
///
/// Items closer than [maxGap] units are read in one request; a range never
/// exceeds [maxLen] units. Input must be sorted by offset. Mirrors the
/// LineKeeper gateway's `tagmap.plan_ranges` so both ends group identically.
library;

/// One planned range: read [count] units starting at [start].
typedef ReadRange = ({int start, int count});

List<ReadRange> planRanges(
    List<({int offset, int size})> items, int maxGap, int maxLen) {
  final ranges = <ReadRange>[];
  for (final item in items) {
    final end = item.offset + item.size;
    if (ranges.isNotEmpty) {
      final last = ranges.last;
      if (item.offset - (last.start + last.count) <= maxGap &&
          end - last.start <= maxLen) {
        ranges[ranges.length - 1] = (
          start: last.start,
          count: end - last.start > last.count ? end - last.start : last.count,
        );
        continue;
      }
    }
    ranges.add((start: item.offset, count: item.size));
  }
  return ranges;
}
