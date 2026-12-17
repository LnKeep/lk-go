# Security policy

LineKeeper Go reads and writes industrial controllers on plant networks, so we
take security reports seriously.

## Reporting a vulnerability

Please do not open a public issue. Report it privately through GitHub:
open the **Security** tab of this repository and choose
**Report a vulnerability**. Include what you found, how to reproduce it, the
app version (shown in the App Store or Google Play), the platform and the
controller involved.

We will confirm receipt within 5 business days and keep you informed while we
work on a fix. Please give us a reasonable time to release the fix before you
disclose the issue publicly. We are glad to credit you in the release notes.

## Supported versions

Security fixes go into the latest release in the App Store and Google Play.
Update to the newest version before reporting, if you can.

## Scope

In scope: the app, the protocol packages in `packages/`, the write guards, the
handling of LineKeeper device sign-ins and import links.

Out of scope: the controllers' own protocols (EtherNet/IP, S7comm and Modbus
TCP have no authentication by design; protect them with network segmentation),
and problems that need an attacker who already controls the phone.
