# Contributing to LineKeeper Go

Thanks for your interest. Bug reports, protocol fixes and support for more
controllers are welcome. For a larger change, open an issue first so we can
agree on the approach before you spend time on it.

## Toolchain

Flutter 3.44 (Dart 3.12). Xcode for iOS, the Android SDK for Android.

```sh
cd packages/eip_client && dart pub get && dart format . && dart analyze && dart test
cd app && flutter pub get && dart format . && flutter analyze && flutter test
```

Run the same for every package you touched (`packages/s7_client`,
`packages/modbus_client`, `packages/net_scan`).

## Rules

- **Tests are part of the change.** Every protocol message gets golden-byte
  unit tests for both encoding and parsing. Protocol code is never merged on
  "works against my PLC" alone; attach a Wireshark capture to the pull request
  if you can.
- **`dart format` and `analyze` clean** before every pull request.
- **No servers, no accounts, no telemetry.** The app talks only to PLCs and
  LineKeeper devices on the local network.
- **English** in code, comments, commit messages, UI text and docs.
- **No secrets in git.** Signing keys, `key.properties`, keystores and device
  passwords never enter the repository.
- **Versioning.** SemVer, tags `vX.Y.Z`; the build number lives in
  `app/pubspec.yaml` (`+N`). Releases are cut by the maintainers.

## Sign your commits (DCO)

By contributing you certify the
[Developer Certificate of Origin](https://developercertificate.org/): you
wrote the change or have the right to submit it under the project's license.
Add a `Signed-off-by` line to each commit with `git commit -s`.

Contributions are accepted under the Apache License 2.0, the license of this
repository (see [LICENSE](LICENSE)).
