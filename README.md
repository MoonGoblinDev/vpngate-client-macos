<p align="center">
  <img src="Resources/AppIcon.png" width="128" alt="VPN Gate Client icon">
</p>

<h1 align="center">VPN Gate Client</h1>

<p align="center">
  A native macOS client for the free <a href="https://www.vpngate.net/">VPN Gate</a> public relay servers.<br>
  Pick a server from the live list, click Connect, done.
</p>

<p align="center">
  <a href="https://github.com/MoonGoblinDev/vpngate-client-macos/releases/latest"><b>Download the latest release</b></a>
</p>

![Server list](docs/screenshot.png)

## Features

- **Live server list.** Around 100 volunteer relays, refreshed on launch. Sort by country, ping,
  line speed, sessions, uptime or VPN Gate's score; filter by country or TCP only; search by host,
  IP, country or operator.
- **One-click connect** through OpenVPN, with live status, tunnel IP, traffic counters, a
  connection timer and the OpenVPN log.
- **No DNS leaks to your router.** While connected, macOS uses the DNS server the VPN pushes, and
  your settings are restored when you disconnect.
- **Latency check.** Measures TCP connect time from your Mac to each listed server.
- **Menu bar icon** showing the connection state, with quick connect and disconnect.
- **Export** any server's `.ovpn` file, or copy its IP.
- **Automatic updates** via [Sparkle](https://sparkle-project.org), with signed updates.
- Universal app (Apple silicon and Intel), signed and notarized.

## Install

1. Install OpenVPN, which the app uses to make the connection:
   ```sh
   brew install openvpn
   ```
2. Download `VPN-Gate-Client-<version>.dmg` from
   [Releases](https://github.com/MoonGoblinDev/vpngate-client-macos/releases/latest), open it and
   drag the app to Applications.

Requires macOS 14 Sonoma or later.

## Using it

- Double-click a server, or select it and press **Connect** (⌘↩).
- macOS asks for your administrator password each time you connect, because OpenVPN needs root
  to create the network tunnel.
- **⌘.** disconnects and **⌘R** refreshes the list.
- Right-click a server to copy its IP or save its OpenVPN config.
- Closing the window keeps the app in the menu bar. Quitting disconnects.

Tip: servers on **TCP 443** get through most hotel, school and office firewalls.

## How it works

- **Server list.** Downloaded from `https://www.vpngate.net/api/iphone/`, a CSV that includes each
  server's OpenVPN config. A copy is cached so the app opens offline.
- **Connection.** The app writes the chosen config to
  `~/Library/Application Support/VPNGateClient/` and starts `openvpn` as root through the
  standard macOS administrator prompt. It adds:
  - cipher options so OpenVPN 2.6+ accepts VPN Gate's AES-128-CBC servers
  - limited retries, so a dead server fails in seconds instead of retrying forever
  - a password-protected management interface on `127.0.0.1` (random port), which the app uses
    for state, logs, traffic counters and disconnecting without a second password prompt
  - an up/down script that sets the pushed DNS server on your primary network service and
    restores it afterwards. It only changes volatile `State:` keys, so a crash is undone by the
    next network change or reboot.
- **Relaunch.** If the app is quit while OpenVPN keeps running, it reattaches to the running
  connection on next launch.

## Privacy and limitations

- VPN Gate is an **academic experiment** run by the University of Tsukuba, Japan. Relays are run by
  volunteers and **may log connections**. It's useful for getting past censorship or geo-blocks,
  but it is not an anonymity service.
- **IPv6 is not tunneled.** VPN Gate only provides IPv4, so on an IPv6 network, IPv6 traffic goes
  out directly.
- There is **no kill switch**. If the tunnel drops, traffic goes over your normal connection.
- OpenVPN installed by Homebrew lives in a folder your user account can write to and runs as root.
  That's the same trust model as running `sudo openvpn` yourself.

## Building from source

Requires Xcode 16 or later (or its Command Line Tools) on macOS 14 or later.

```sh
git clone https://github.com/MoonGoblinDev/vpngate-client-macos.git
cd vpngate-client-macos
./scripts/build-app.sh              # ad-hoc signed app in build/
open "build/VPN Gate Client.app"
```

`swift run` also works for quick development; the updater is turned off outside a packaged app.

| Path | What it is |
| --- | --- |
| `Sources/VPNGateClient/` | The app (SwiftUI) |
| `OpenVPNController.swift` | Starting OpenVPN, the management protocol, connection state |
| `ServerStore.swift`, `VPNServer.swift` | Server list download, parsing, latency checks |
| `DNSScript.swift` | The DNS up/down script |
| `Updater.swift` | Sparkle integration |
| `scripts/build-app.sh` | Builds and signs the `.app` |
| `scripts/release.sh` | Signs, notarizes and publishes a GitHub release with its appcast |
| `scripts/make-icon.swift` | Draws the app icon |

### Releasing

1. Bump `VERSION`, add `release-notes/<version>.md` and commit.
2. Run:
   ```sh
   NOTARY_PROFILE=<notarytool profile> ./scripts/release.sh release-notes/<version>.md
   ```

This builds a universal app signed with your Developer ID and wraps it in a disk image, which it
notarizes and staples. It also makes a signed Sparkle update archive and an `appcast.xml`, tags the
version and uploads everything to a GitHub release. Installed apps check
`releases/latest/download/appcast.xml` once a day.

## Acknowledgements

- [VPN Gate](https://www.vpngate.net/): the relay network and server list (University of Tsukuba)
- [OpenVPN](https://openvpn.net/): the VPN client this app drives
- [Sparkle](https://sparkle-project.org): software updates

This project is not affiliated with VPN Gate, the University of Tsukuba or OpenVPN Inc.

## License

[MIT](LICENSE)
