# Machine profile format (`.plcdash.json`)

A machine profile is the "HMI preset" of LK Go: the PLCs of one machine, their
named points, the dashboard and the operator panel. It is plain JSON, so it can
be saved as a file, sent by AirDrop, cable or SD card, or carried inside a link.

The reference implementation is `app/lib/model/models.dart`
(`profileToShareJson`, `profileFromShareJson`).

## Who reads and writes it

| Product | What it does with a profile |
|---|---|
| **LK Go** (this repository) | Exports and imports `.plcdash.json` files and import links. |
| **HMI project converter** ([lnkeep.tech/hmi-converter.html](https://lnkeep.tech/hmi-converter.html)) | Turns a vendor HMI export into a profile in the browser; the file never reaches a server. |
| **[LK On](https://lnkeep.tech/on)** (LineKeeper device, closed source; [docs](https://github.com/LnKeep/linekeeper-docs/blob/main/docs/lk-on.md)) | Imports a vendor HMI export into its own control panel. LK Go turns the device's dashboards and control panel into a profile, and pushes a profile back as one named dashboard plus its panel pages (`app/lib/share/gateway_sync.dart`). |

## File

```json
{
  "type": "plc-dashboard-profile",
  "version": 2,
  "profile": { ... }
}
```

- `type` must be exactly `plc-dashboard-profile`; anything else is refused.
- `version` 2 is current. Version 1 had a single controller with `host` and
  `slot` at the top of `profile` instead of a `plcs` list; LK Go still reads it.
- Every newer field is additive: an older app ignores what it does not know, and
  an unknown widget `kind` degrades to a number tile.

## `profile`

| Field | Type | Meaning |
|---|---|---|
| `id` | string | Profile id. |
| `name` | string | Machine name. |
| `isDemo` | bool | The built-in demo line. |
| `plcs` | array of PLC | Controllers of the machine (may be empty for device-only equipment). |
| `widgets` | array of widget | Dashboard tiles. |
| `panel` | array of widget | Operator panel controls. |
| `dashboardPages`, `panelPages` | array of string | Page names; omitted when a surface has one page. |
| `devices` | array of device | Read-only EtherNet/IP devices (drives, adapters); omitted when empty. |

### PLC

| Field | Default | Meaning |
|---|---|---|
| `id`, `name`, `host` | | `host` may be empty in a converted profile: the address is filled in on the phone. |
| `slot` | `0` | Logix backplane slot. |
| `protocol` | `eip` | `eip` (EtherNet/IP Logix), `modbus`, `s7`, `ab_slc`, `ab_plc5`, `lkon` (an LK On device as a read-only source). |
| `port` | `0` | `0` = the protocol's default. |
| `unitId` | `1` | Modbus unit id. |
| `rack` | `0` | S7 rack. |
| `swapWords` | `false` | 32-bit word order for Modbus. |
| `gatewayKey` | | `lkon` sources: names the device's sign-in on the phone (`device:<id>`); not a credential. |
| `addresses` | | Named points of address-based protocols: `{name, address, scale}`, for example `{"name": "Speed", "address": "hr10:f32"}`. |

Defaults are left out when the file is written.

### Widget

| Field | Meaning |
|---|---|
| `id`, `tag` | `tag` is a Logix tag name or a driver address (`DB1.DBD4`, `hr100`). |
| `kind` | `number`, `gauge`, `led`, `trend`, `toggle`, `input`, `button` (hold to run), `pulse`, `latch`, `bits`, `alarms`, `status`. |
| `plcId` | The PLC it reads and writes; empty = the first PLC. |
| `label`, `unit`, `min`, `max` | Display. `min`/`max` are gauge bounds. |
| `bits` | Bit tiles: how many bits to show; `0` = the full width. |
| `scale` | Shown value = raw × scale; omitted when `1`. |
| `page` | Page index; omitted when `0`. |
| `accent` | Panel button color: `blue`, `green`, `red`. |
| `messages` | For `alarms` (key = bit number) and `status` (key = value): operator texts. |

Writing kinds (`toggle`, `input`, `button`, `pulse`, `latch`) only write on a
real controller with Pro; the file itself carries no permission.

### Device

`{id, name, host, kind, driveFamily, productName, category, serial, revision}`;
`kind` is `cip` (default) or `drive`.

## Import link

The same document can travel inside a URL fragment, so it never reaches a
server:

```
https://linekeeper.net/i#1.<payload>
linekeeper://i#1.<payload>
```

`1` is the encoding version; `<payload>` is base64url of the gzip-compressed
profile JSON. See `app/lib/share/link_codec_io.dart`.

## What a profile never contains

Passwords and device tokens. An LK On sign-in is stored per device on the phone
and never written into a profile, an export file or a link.
