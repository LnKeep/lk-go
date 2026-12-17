# s7_client

Pure-Dart S7comm (Siemens S7) client implementing the app's
protocol-agnostic `PlcDriver` seam. No FFI. TPKT (RFC 1006) + COTP +
S7comm on TCP 102.

**Scope:** S7-300/400 out of the box; S7-1200/1500 via non-optimized
DBs with PUT/GET enabled. Out of scope: S7comm-plus (S7-1200/1500
"secure" protocol), LOGO!, S7-200 SMART.

## Address grammar

The absolute addressing every Siemens programmer knows, parsed by
`S7Address` in this package — never in UI code. Case-insensitive;
canonical form is uppercase.

| Address        | Meaning                                       |
| -------------- | --------------------------------------------- |
| `DB1.DBX0.3`   | bit 3 of byte 0 in DB1 (BOOL)                 |
| `DB1.DBB4`     | byte (USINT)                                  |
| `DB1.DBW2`     | word — signed big-endian INT (`:u16` for unsigned) |
| `DB1.DBD4`     | double word — DINT (`:u32` unsigned, `:f32` REAL) |
| `M0.0` `MB2` `MW4` `MD8` | flag (Merker) area, same width rules |
| `I0.0` `IB1` `IW2` | inputs, read-only (`E…` German alias)     |
| `Q0.0` `QB1` `QW2` | outputs (`A…` German alias)               |

Discovery's XOR bit expansion produces spellings like `MB4.3`; the
parser canonicalizes them to the proper `M4.3`.

## Rack/slot

COTP TSAP selects the CPU: rack 0 slot 1 for S7-1200/1500, rack 0
slot 2 for S7-300 (slot per hardware config for S7-400).

## Built-in troubleshooting

Refusals carry `S7Hint` + TIA Portal steps (`S7Error.guideFor`):

- **PUT/GET disabled** (header error 0x8104, item code 0x03): the
  S7-1200/1500 factory default. Guide: CPU Properties → Protection &
  Security → Connection mechanisms → permit PUT/GET.
- **Missing/optimized DB** (item code 0x0A): guide: DB Properties →
  un-check "Optimized block access", recompile, download.

## Batching

`readMany` groups addresses by area/DB, coalesces contiguous bytes into
block items, and packs multiple items per Read Var request up to the
negotiated PDU size. Spans past an area's end split in half so the part
the CPU does have keeps reading; dead addresses are cached until the
next `connect()`.

## Identification

`S7Driver.identify()` reads SZL 0x0011 → order number, firmware version
and a family guess ("S7-1500") — used by the network scan cards.

## Testing

`dart test` — golden-byte frame tests plus driver round-trips against
an in-process fake CPU (`package:s7_client/testing.dart`), including
PDU-bound packing, split-on-short-area and the PUT/GET refusal path.
Console smoke test against a real CPU:

    dart run example/read_s7.dart <ip> [--rack 0] [--slot 1] DB1.DBW0 M0.0
