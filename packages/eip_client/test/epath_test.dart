import 'package:eip_client/src/cip/cip_status.dart';
import 'package:eip_client/src/cip/epath.dart';
import 'package:test/test.dart';

void main() {
  test('simple tag pads the symbol segment to even length', () {
    expect(encodeSymbolicPath('MyTag'), [
      0x91, 0x05, 0x4D, 0x79, 0x54, 0x61, 0x67, 0x00, // "MyTag" + pad
    ]);
  });

  test('even-length name gets no pad', () {
    expect(encodeSymbolicPath('Tag2'), [
      0x91,
      0x04,
      0x54,
      0x61,
      0x67,
      0x32,
    ]);
  });

  test('program scope, member and array index', () {
    expect(encodeSymbolicPath('Program:Main.Counter[3]'), [
      0x91, 0x0C, // "Program:Main", 12 chars, even
      0x50, 0x72, 0x6F, 0x67, 0x72, 0x61, 0x6D, 0x3A, 0x4D, 0x61, 0x69, 0x6E,
      0x91, 0x07, // "Counter" + pad
      0x43, 0x6F, 0x75, 0x6E, 0x74, 0x65, 0x72, 0x00,
      0x28, 0x03, // element 3, 8-bit segment
    ]);
  });

  test('large array indices use 16- and 32-bit element segments', () {
    expect(encodeSymbolicPath('A[300]').sublist(4), [0x29, 0x00, 0x2C, 0x01]);
    expect(encodeSymbolicPath('A[70000]').sublist(4),
        [0x2A, 0x00, 0x70, 0x11, 0x01, 0x00]);
  });

  test('multi-dimension index encodes one segment per dimension', () {
    expect(encodeSymbolicPath('M[1,2]').sublist(4), [0x28, 0x01, 0x28, 0x02]);
  });

  test('rejects malformed paths', () {
    expect(() => encodeSymbolicPath(''), throwsA(isA<CipError>()));
    expect(() => encodeSymbolicPath('Bad[x]'), throwsA(isA<CipError>()));
    expect(() => encodeSymbolicPath('Bad['), throwsA(isA<CipError>()));
  });

  test('logical path to Symbol Object class 0x6B', () {
    expect(encodeLogicalPath(0x6B, 0x00), [0x20, 0x6B, 0x24, 0x00]);
    expect(
        encodeLogicalPath(0x6B, 0x1234), [0x20, 0x6B, 0x25, 0x00, 0x34, 0x12]);
  });
}
