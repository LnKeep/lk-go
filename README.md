# LineKeeper Go

A free phone and tablet app that turns a phone into a PLC dashboard and
operator panel. It talks straight to the controller on the local network: no
PLC program changes, no gateway, no cloud, no account.

- **Allen-Bradley Logix** (CompactLogix, ControlLogix) over EtherNet/IP, with
  the controller's own tag list. **SLC-500 and MicroLogix** on Ethernet, with
  their data files listed. **Siemens S7** and **Modbus TCP** with named
  addresses. **PowerFlex** drives, read only.
- **Network scan**, tag browser, dashboards, operator panel and alarms.
- **Pro** (one-time in-app purchase): guarded writes and machine history on
  real controllers. The demo line has every Pro feature for free.

Part of [LineKeeper](https://lnkeep.tech). LK Go works on its own. With an
[LK On](https://lnkeep.tech/on) device on the network (the touchscreen unit
beside the machine, closed source) it can also read the device and copy
dashboards and operator panels, the HMI preset of a machine, to and from it.

| | |
|---|---|
| Product page | [lnkeep.tech/go](https://lnkeep.tech/go) |
| iPhone and iPad | [App Store](https://apps.apple.com/us/app/linekeeper/id6791371574) |
| Android | [Google Play](https://play.google.com/store/apps/details?id=net.linekeeper.plc_dashboard) |
| User documentation | [LineKeeper docs: LK Go](https://github.com/LnKeep/linekeeper-docs/blob/main/docs/lk-go.md) |
| LK On, the device | [lnkeep.tech/on](https://lnkeep.tech/on), docs: [LineKeeper docs: LK On](https://github.com/LnKeep/linekeeper-docs/blob/main/docs/lk-on.md) |
| Release news | [lnkeep.tech/updates](https://lnkeep.tech/updates?utm_source=github&utm_medium=readme&utm_campaign=lk-go): new LK On, LK Up and LK Go releases, at most one email a month |
| Sister project | [LK Up](https://github.com/LnKeep/lk-up), a free maintenance system (CMMS) for plants; shares no code with LK Go |

LineKeeper already has customers. What came out lately and what comes next:
[status and roadmap](https://github.com/LnKeep/linekeeper-docs/blob/main/docs/roadmap.md).

## Repository layout

```
app/                    Flutter app (iOS, Android, web build for screenshots)
packages/eip_client     pure-Dart EtherNet/IP (CIP) client for Logix, PCCC for
                        SLC-500/MicroLogix (PLC-5 experimental)
packages/s7_client      pure-Dart Siemens S7comm client
packages/modbus_client  pure-Dart Modbus TCP client
packages/net_scan       subnet sweep and device fingerprinting
store/tools             store screenshots from the web build (headless Chrome)
docs/PROFILE_FORMAT.md  the machine profile (.plcdash.json) and import links
```

Every protocol driver implements `PlcDriver`
(`packages/eip_client/lib/src/plc_driver.dart`); the UI does not know which
protocol it talks to. No FFI and no native code of the app's own.

## Build from source

Requires Flutter 3.44 (Dart 3.12). Xcode for iOS, the Android SDK for Android.

```sh
# protocol packages: golden-byte tests, no hardware needed
cd packages/eip_client && dart pub get && dart test

# the app
cd app
flutter pub get
flutter analyze
flutter test
flutter run
```

Against a live Logix PLC (browses the tag list when no tags are given):

```sh
cd packages/eip_client
dart run example/read_tag.dart 192.168.1.10 [--slot 0] [MyTag Program:Main.Counter]
```

Release builds for the stores are signed with LineKeeper's own keys, which are
not in this repository. Without `app/android/key.properties` an Android release
build signs with the debug key.

## Machine profiles ("HMI presets")

A machine's PLCs, named points, dashboard and operator panel are one JSON file,
`.plcdash.json`, which can also travel inside a link. LK Go exchanges it with
an [LK On](https://lnkeep.tech/on) device over the local network: it pulls the
device's dashboards and control panel into a profile and pushes a profile back
(`app/lib/share/gateway_sync.dart`). The format is in
[docs/PROFILE_FORMAT.md](docs/PROFILE_FORMAT.md).

## LineKeeper device (LK On)

The files `app/lib/share/gateway_*.dart` are the client of a LineKeeper
device's local API. The device software is closed source and not part of this
repository; tests use the fakes in `app/test/support/`. Code comments refer to
device contracts (`LKGO_SOURCE_CONTRACT.md`, `REMOTE_CONTROL_CONTRACT.md`) and
feature notes that are internal design documents, not included here.

## Safety

LK Go is a maintenance and commissioning tool, not a safety system. A phone is
not an emergency stop. Writes into a running machine are your responsibility;
the app checks types and limits, asks for confirmation on setpoints and
switches (panel buttons act on the press) and releases hold-to-run buttons when
it loses focus, but it cannot know your machine.

## Contributing and security

See [CONTRIBUTING.md](CONTRIBUTING.md). To report a vulnerability, follow
[SECURITY.md](SECURITY.md) and do not open a public issue.

## License

Copyright 2026 LineKeeper LLC. Originally written by Oleksandr Makarov.

Licensed under the [Apache License 2.0](LICENSE). When you redistribute the
code, keep the [NOTICE](NOTICE) file and the copyright notices. "LineKeeper",
"LineKeeper Go" and "LK Go" are trademarks of LineKeeper LLC; a modified
version you distribute must use its own name and icons.
