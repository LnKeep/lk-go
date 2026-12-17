# modbus_client

Pure-Dart Modbus TCP client implementing the app's protocol-agnostic
`PlcDriver` seam (`packages/eip_client/lib/src/plc_driver.dart`). No FFI,
no dependencies beyond the seam package.

## Address grammar

Modbus has no tag names — a point is an area plus a number. The grammar
below is the one true spelling across the app (and, later, the Pi
gateway); it is parsed by `ModbusAddress` in this package, never in UI
code. Case-insensitive; canonical form is lowercase with the default
type omitted.

| Address      | Meaning                                                |
| ------------ | ------------------------------------------------------ |
| `co34`       | coil 34 — read/write bit (FC1 / FC5)                   |
| `di12`       | discrete input 12 — read-only bit (FC2)                |
| `hr100`      | holding register 100 — read/write word (FC3 / FC6)     |
| `ir5`        | input register 5 — read-only word (FC4)                |
| `%MW100`     | Schneider notation, alias for `hr100`                  |
| `hr100:i16`  | signed 16-bit                                          |
| `hr100:u16`  | unsigned 16-bit (default — canonical form omits it)    |
| `hr100:i32`  | signed 32-bit, two registers                           |
| `hr100:u32`  | unsigned 32-bit, two registers                         |
| `hr100:f32`  | IEEE-754 float, two registers                          |
| `hr100.3`    | bit 3 of holding register 100 (write = read-modify-write via FC3+FC6) |

Offsets are zero-based protocol addresses (`hr0` is the first holding
register — what some vendor docs call 40001).

## 32-bit word order

`hr100:i32`/`:u32`/`:f32` span registers 100 and 101. By default the
first register carries the **high** word; set `swapWords: true` (or the
per-connection toggle in the app) for low-word-first devices. Bytes
inside a register are always big-endian per the Modbus spec.

## Function codes

FC 1, 2, 3, 4 (reads), 5, 6, 15, 16 (writes). `readMany` coalesces
contiguous addresses into block reads — up to 125 registers per FC3/FC4
request, 2000 bits per FC1/FC2 — so a 500-register read
costs a handful of round-trips. If a device rejects part of a block
(ILLEGAL DATA ADDRESS), the block splits in half recursively; addresses
the device does not have are remembered until the next `connect()` and
skipped afterwards.

## Testing

`dart test` — golden-byte tests for every function code (encode and
parse), plus driver round-trips against an in-process fake Modbus TCP
server (`FakeModbusServer`, exported by `package:modbus_client/testing.dart`
from `lib/src/fake_server.dart`), including block-read coalescing and
the split-on-missing-registers path.
