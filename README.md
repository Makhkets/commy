<div align="center">

# Commy

**An open-source proxy client for your own servers.**

[Download the Android alpha](https://github.com/Makhkets/commy/releases) · [Roadmap](docs/07-roadmap.md) · [Changelog](CHANGELOG.md)

[![RU README](https://img.shields.io/badge/README-RU-blue.svg)](readme_ru.md)

[![CI](https://github.com/Makhkets/commy/actions/workflows/ci.yml/badge.svg)](https://github.com/Makhkets/commy/actions/workflows/ci.yml)
[![Core](https://github.com/Makhkets/commy/actions/workflows/core.yml/badge.svg)](https://github.com/Makhkets/commy/actions/workflows/core.yml)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
[![Status](https://img.shields.io/badge/status-alpha-orange.svg)](docs/07-roadmap.md)
[![sing-box](https://img.shields.io/badge/sing--box-v1.13.21-2FD98A.svg)](https://github.com/SagerNet/sing-box)
[![Flutter](https://img.shields.io/badge/Flutter-3.44.8-0468D7.svg)](https://flutter.dev)

</div>

<div align="center">

<table>
<tr>
<td align="center" width="33%">
<img src="docs/screenshots/home-connected-slate.png" width="250" alt="Default slate theme">
</td>
<td align="center" width="33%">
<img src="docs/screenshots/home-connected-dark.png" width="250" alt="Black theme">
</td>
<td align="center" width="33%">
<img src="docs/screenshots/home-connected-light.png" width="250" alt="Light theme">
</td>
</tr>
<tr>
<td align="center"><sub><b>Slate.</b> The default palette unifies the canvas, dial and subscription.</sub></td>
<td align="center"><sub><b>Black.</b> The same layout on a true-black canvas.</sub></td>
<td align="center"><sub><b>Light.</b> Light surfaces with contrasting text and protocol labels.</sub></td>
</tr>
<tr>
<td align="center" width="33%">
<img src="docs/screenshots/diagnosis-dark.png" width="250" alt="Connection diagnosis: the layers of the check as stops on the same line, with a cross where it broke">
</td>
<td align="center" width="33%">
<img src="docs/screenshots/routing-light.png" width="250" alt="Routing: the mode as segments and the rules as a grouped list">
</td>
<td align="center" width="33%">
<img src="docs/screenshots/settings-dark.png" width="250" alt="Settings as grouped lists">
</td>
</tr>
<tr>
<td align="center"><sub><b>Diagnosis.</b> The same line through name, port, TLS and a request — the cross marks the layer that failed.</sub></td>
<td align="center"><sub><b>Routing.</b> Choose a mode and set the order of your rules.</sub></td>
<td align="center"><sub><b>Settings.</b> Review network destinations and control optional requests.</sub></td>
</tr>
</table>

<sub>Rendered from the shipping widgets by <code>apps/commy/test/screenshots/capture_screenshots.dart</code>; the phone around them is a drawing. The interface is localized — Russian is shown, English is included. Designed after Apple’s interface principles: <a href="docs/04-design-system.md">docs/04-design-system.md</a>.</sub>

</div>

---

## Get connected

1. Install the [Android alpha](https://github.com/Makhkets/commy/releases).
2. Tap **+** and add a subscription URL, paste a server link, scan a QR code or open a file.
3. Pick a server or choose **Auto**. Tap the power button and approve the Android VPN prompt.
4. Check the result below the server name. Connecting establishes the tunnel. A
   separate request checks whether the server can reach the test destination.

Commy connects to servers you own or have permission to use. It ships with an
empty server list. The project provides no servers, access plans or user accounts.

## Status

The Android app is in **alpha**. The screenshots and feature list describe
`main`. Check the [changelog](CHANGELOG.md) for what is in each published build.

| Platform | Availability |
|---|---|
| Android 7.0 and later | APKs for ARM64 and ARMv7 on [GitHub Releases](https://github.com/Makhkets/commy/releases). The development build also supports x86-64 emulators. |
| iOS | [Milestone M4](docs/07-roadmap.md). The native tunnel and device validation are pending. |
| Windows | Planned for 1.1 |
| macOS and Linux | Planned for 1.2 |

Releases since `v0.1.0-alpha.9` use the project signing key. Run
`apksigner verify --print-certs commy-<version>.apk` to check the signing
certificate. Its SHA-256 digest is
`49f1018be3c298a94cdba9a4a92737300680562b7be095ddd4fe3e2e42d3882e`.

## What you can do

- **Find a server.** Search across subscriptions, mark favorites and sort by
  latency or name. Open a subscription to check quota, expiry and refresh status.
- **Decide what goes through it.** Choose global, rule-based or direct routing.
  Configure DNS, per-app routing and rule sets.
- **Share with a trusted network.** Choose a local HTTP and SOCKS5 port
  and confirm access. Other devices can use the proxy **without a password**.
  Sharing stays enabled when you change networks. Stop it on the home screen.
- **See what happened.** Inspect open connections, end a single transfer,
  search the redacted configuration or save a filtered log to a local file.
  Review the current session and seven days of traffic totals.
- **Move to a new phone.** Export a password-protected backup. Review its
  contents before replacing the library on the receiving device.

## Privacy and limitations

- **Settings → Silence on the wire** lists optional
  network features and their destinations. The connectivity test in **Ping**
  and the IP check have separate targets. Only a manual check can request your IP.
- The Android QR scanner runs offline. The current source excludes the
  DataTransport components that scheduled ML Kit metrics. Events queued by
  earlier builds can remain locally after an upgrade. See the
  [offline scanner test](docs/09-security-privacy.md#qr-сканер-android).
- Subscription requests can include `x-hwid`, a random value created for this
  installation. Some panels require it. Disable or reset it under
  **Settings → Device identifier**.
- Server credentials and subscription URLs use secure storage. The SQLite
  metadata file is unencrypted. See [ADR-0007](docs/adr/0007-database-encryption.md).
- With Android's **Block connections without VPN** enabled, the home screen
  shows a lock when Commy holds a blocking interface. If the process dies,
  DNS queries can leave over the regular network until the service returns.
  Reopen Commy and check the status. See the [Android test results](docs/09-security-privacy.md)
  and [ADR-0016](docs/adr/0016-blocking-tun-under-lockdown.md).

## Protocols

VLESS (including Reality) · VMess · Trojan · Shadowsocks · Hysteria2 · TUIC ·
WireGuard · ShadowTLS · SOCKS · HTTP

Transports for VLESS, VMess and Trojan: TCP · WebSocket · gRPC · HTTP/2 ·
HTTPUpgrade · QUIC · **XHTTP** (`packet-up`, `stream-up`, `stream-one`; over
HTTP/1.1, HTTP/2 and HTTP/3, with Reality). sing-box itself has no XHTTP — the
client is ours, in [`core/xhttp`](core/xhttp), and the build adds it to the
pinned core without forking it
([how and why](docs/adr/0010-xhttp-transport.md)).

Imported from a share link, a subscription URL, a QR code, a file, a deep link or the
clipboard. Subscription responses are read as a plain list, base64, Clash YAML or
sing-box JSON, and `subscription-userinfo` headers become the quota and expiry shown
on the card.

The interface is built with [Flutter](https://flutter.dev) and the network
core uses [sing-box](https://github.com/SagerNet/sing-box). The app includes
English and Russian, with slate, black, light and system appearance options.

## Documentation

| | |
|---|---|
| [Vision](docs/00-vision.md) | Product, audience, explicit non-goals |
| [Stack](docs/01-stack.md) | Every dependency and why |
| [Architecture](docs/02-architecture.md) | Layers, data flow, `CoreClient` |
| [Platform tunnels](docs/03-platform-tunnel.md) | How the tunnel works on each OS |
| [Roadmap](docs/07-roadmap.md) | Milestones with acceptance criteria |
| [Security & privacy](docs/09-security-privacy.md) | Threat model, leak checklist |
| [Decisions](docs/adr/) | Architecture Decision Records |

Specification documents are written in Russian; code, identifiers and commit messages
are in English.

## Building

**Requirements**

| | |
|---|---|
| Flutter | 3.44.8 (ships Dart 3.12.2) |
| Go | 1.26.8, as pinned in [core/go.mod](core/go.mod) |
| JDK | 17 (used in CI) |
| Android SDK | platform 36, build-tools 36.0.0 |
| Android NDK | **28.0.13004108** — the version sing-box builds with |

**Build**

```bash
# Use the Flutter and Dart SDKs pinned in .fvmrc
fvm install

# 1. the sing-box core -> apps/commy/android/app/libs/libbox.aar
#    gomobile recompiles the whole core once per ABI, so start with one
COMMY_ANDROID_ABIS=android/arm64 scripts/build_core.sh android

# 2. the Dart side. melos must be on PATH, not merely a dev_dependency: its
#    scripts shell out to `melos exec`, and `dart run melos run <script>` cannot
#    resolve that from inside itself. Activate the version pubspec.yaml pins.
fvm dart pub get
fvm dart pub global activate melos 6.3.3   # then add ~/.pub-cache/bin to PATH
melos bootstrap
melos run gen --no-select              # drift + slang codegen

# 3. run it
cd apps/commy && fvm flutter run -d <device>
```

`--no-select` is only needed in a non-interactive shell: any `melos run` whose
script has package filters otherwise stops to prompt. On Windows run melos from
PowerShell rather than Git Bash, where it dies decoding a child process's output
on a non-UTF-8 locale.

The APK will not link without step 1: the core is a native library, not a pub
package. `scripts/build_core.sh` installs `gomobile` itself and fails with an
actionable message if the NDK is missing.

**If the core build fails**, check [docs/13-libbox-reference.md](docs/13-libbox-reference.md)
first. It documents the four traps that account for nearly every failure here —
among them that upstream `golang.org/x/mobile` is the *wrong* gomobile (sing-box
needs SagerNet's fork), and that `go mod tidy` silently ignores `-tags`, which
produces a `go.sum` that only breaks later, at compile time.

**Checks**

```bash
melos run analyze --no-select          # static analysis; warnings are errors
melos run test --no-select             # unit and widget tests
melos run test:golden --no-select      # visual checks on Linux
python3 scripts/check_wire_contract.py # Dart and Kotlin channel contract
python3 scripts/test_emulator_stand.py # loopback-only test server
```

For a device test without a subscription, use the
[isolated emulator setup](docs/18-emulator-testing.md). For an x86-64 emulator
build the core with `COMMY_ANDROID_ABIS=android/amd64`.

## Contributing

Contributions are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md). There is no CLA:
contributions are accepted under GPL-3.0-or-later, the same licence as the project,
which means it can never be quietly relicensed or closed.

Found a security issue? Please read [SECURITY.md](SECURITY.md) first — do not open a
public issue.

## Licence

[GPL-3.0-or-later](LICENSE). Inherited from sing-box, and a good fit: a client that
carries all your traffic should stay open, including in forks.

Third-party components and licence compatibility: [docs/11-licensing.md](docs/11-licensing.md).

## Acknowledgements

[sing-box](https://github.com/SagerNet/sing-box) by SagerNet, without which this
project would be a multi-year effort rather than a client. [Hiddify](https://github.com/hiddify/hiddify-app)
and [Karing](https://github.com/KaringX/karing) proved the Flutter + sing-box path
across all five platforms.
