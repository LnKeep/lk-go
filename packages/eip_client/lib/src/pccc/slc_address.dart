/// SLC / MicroLogix / PLC-5 data-file addressing.
///
/// Full address form: `FILE[num]:element[.sub][/bit]` — sub is a word
/// number for I/O image addresses (I:1.0) or a member name for T/C/R
/// structures (T4:0.ACC). Grammar and error texts mirror the LineKeeper
/// gateway so both ends accept and reject identically.
library;

/// File letter -> UI data type of a plain element.
const Map<String, String> slcFileTypes = {
  'N': 'INT',
  'F': 'REAL',
  'B': 'INT',
  'L': 'DINT',
  'S': 'INT',
  'T': 'TIMER',
  'C': 'COUNTER',
  'ST': 'STRING',
};

/// Boolean sub-element members of TIMER/COUNTER/CONTROL structures.
const Set<String> slcBoolMembers = {
  'EN', 'TT', 'DN', 'CU', 'CD', 'OV', 'UN', 'UA', //
  'EU', 'EM', 'ER', 'UL', 'IN', 'FD',
};

/// Word-sized members of T/C/R structures.
const Set<String> slcWordMembers = {'PRE', 'ACC', 'LEN', 'POS'};

const List<String> _memberFiles = ['T', 'C', 'R'];
const List<String> _ioFiles = ['I', 'O'];

/// Files whose plain elements are grouped into range reads.
const List<String> slcRangeFiles = ['N', 'F', 'B', 'L', 'S'];

/// Elements of these files occupy two 16-bit words.
const List<String> slcTwoWordFiles = ['F', 'L'];

final RegExp _addressRe = RegExp(
    r'^(ST|[NFBLTCSIOADR])(\d*):(\d+)(?:\.(\d+|[A-Z]{1,4}))?(?:/(\d+))?$');

/// A parsed SLC-style address.
class SlcAddress {
  const SlcAddress({
    required this.letter,
    required this.fileNumber,
    required this.element,
    this.word,
    this.member,
    this.bit,
  });

  /// N F B L S T C I O ST A D R.
  final String letter;

  /// Null for bare S / I / O forms.
  final int? fileNumber;

  final int element;

  /// I/O sub-word (I:1.0 -> element 1, word 0).
  final int? word;

  /// T4:0.ACC -> "ACC".
  final String? member;

  /// B3:0/5 -> 5.
  final int? bit;

  /// The status file is addressed bare (S:n) regardless of file number.
  String get prefix =>
      letter == 'S' ? 'S' : '$letter${fileNumber?.toString() ?? ''}';

  String get canonical {
    final buf = StringBuffer('$prefix:$element');
    if (word != null) buf.write('.$word');
    if (member != null) buf.write('.$member');
    if (bit != null) buf.write('/$bit');
    return buf.toString();
  }

  /// Plain word elements of N/F/B/L/S files can join range reads.
  bool get groupable =>
      slcRangeFiles.contains(letter) &&
      bit == null &&
      member == null &&
      word == null;

  String get defaultType {
    if (bit != null) return 'BOOL';
    final m = member;
    if (m != null) return slcBoolMembers.contains(m) ? 'BOOL' : 'INT';
    return slcFileTypes[letter] ?? 'INT';
  }

  /// Whether the app may write this point. Input image and status files
  /// are read-only; T/C/R boolean members are runtime state the processor
  /// owns; ST/A string writes are out of scope.
  bool get writable {
    if (letter == 'I' || letter == 'S') return false;
    if (letter == 'ST' || letter == 'A') return false;
    final m = member;
    if (m != null && slcBoolMembers.contains(m)) return false;
    return true;
  }

  /// The wire file number: bare S defaults to 2, I to 1, O to 0.
  int get wireFileNumber {
    final n = fileNumber;
    if (n != null) return n;
    if (letter == 'S') return 2;
    if (letter == 'I') return 1;
    return 0; // O
  }

  /// 'N7:3' / 'B3:0/5' / 'T4:0.ACC' / 'I:1.0/4' -> parsed address.
  /// Throws [FormatException] with a human-readable reason.
  static SlcAddress parse(String address) {
    final a = address.trim().toUpperCase().replaceAll(' ', '');
    final m = _addressRe.firstMatch(a);
    if (m == null) {
      throw FormatException('Invalid SLC address "$address" '
          '(expected forms: N7:0, B3:0/5, T4:0.ACC, I:1.0)');
    }
    final letter = m.group(1)!;
    final num = m.group(2)!;
    final element = int.parse(m.group(3)!);
    final sub = m.group(4);
    final bitText = m.group(5);
    int? word;
    String? member;
    int? dotBit;
    if (sub != null) {
      final subNumber = int.tryParse(sub);
      if (subNumber != null) {
        if (_ioFiles.contains(letter)) {
          word = subNumber;
        } else if (const ['N', 'B', 'S'].contains(letter) && subNumber <= 15) {
          // The app's bit rows address bits as "N7:0.5"; canonicalize to
          // the native "/5" form (the gateway accepts only the slash).
          dotBit = subNumber;
        } else {
          throw FormatException(
              'Invalid SLC address "$address": ".$sub" word form is only '
              'valid for I/O image files (I:1.0, O:0.0)');
        }
      } else {
        if (!_memberFiles.contains(letter)) {
          throw FormatException(
              'Invalid SLC address "$address": ".$sub" member form is only '
              'valid for T/C/R files (T4:0.ACC)');
        }
        if (!slcBoolMembers.contains(sub) && !slcWordMembers.contains(sub)) {
          throw FormatException(
              'Invalid SLC address "$address": unknown member ".$sub"');
        }
        member = sub;
      }
    }
    int? bit = dotBit;
    if (bitText != null) {
      if (dotBit != null) {
        throw FormatException('Invalid SLC address "$address": '
            'cannot combine ".$dotBit" and "/$bitText" bit forms');
      }
      bit = int.parse(bitText);
      if (bit > 15) {
        throw FormatException(
            'Invalid SLC address "$address": bit /$bit out of range 0-15');
      }
      if (member != null) {
        throw FormatException('Invalid SLC address "$address": '
            'cannot combine a member and a bit');
      }
      if (letter == 'ST') {
        throw FormatException(
            'Invalid SLC address "$address": string files have no bits');
      }
    }
    final fileNumber = num.isEmpty ? null : int.parse(num);
    if (fileNumber == null && letter != 'S' && !_ioFiles.contains(letter)) {
      throw FormatException('Invalid SLC address "$address": '
          'file number required for $letter files (e.g. ${letter}7:0)');
    }
    return SlcAddress(
      letter: letter,
      fileNumber: fileNumber,
      element: element,
      word: word,
      member: member,
      bit: bit,
    );
  }

  /// [parse] that returns null instead of throwing — the write-gating
  /// idiom shared with ModbusAddress / S7Address.
  static SlcAddress? tryParse(String address) {
    try {
      return parse(address);
    } on FormatException {
      return null;
    }
  }

  @override
  String toString() => canonical;
}
