<div align="center">

# Weft

**Use every internet link your Mac has, at once.**

A macOS menu-bar app that spreads new connections across Ethernet, Wi-Fi and phone tethering.<br>
Local only: no servers, no account, no telemetry.

[![macOS 27+](https://img.shields.io/badge/macOS-27%2B-000000?logo=apple&logoColor=white)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](Package.swift)
[![No dependencies](https://img.shields.io/badge/dependencies-none-2ea44f)](Package.swift)
[![MIT License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

[How it works](#how-it-works) -
[Install](#install) -
[Using Weft](#using-weft) -
[Security](#security-and-privacy) -
[FAQ](#faq) -
[Architecture](docs/ARCHITECTURE.md)

</div>

---

## Why

A Mac often sits next to more bandwidth than it uses: wired Ethernet and Wi-Fi from a different provider,
or a phone with a fast cellular plan. macOS sends everything over one of them. Weft spreads the work
across all of them, so downloads, video, software updates, cloud sync and torrents get the combined
bandwidth.

Weft works on **connections**, not packets:

- every new connection goes out over one link and stays on it until it closes;
- many parallel connections add up to the sum of the links;
- **one connection never gets faster**, and a connection never moves between links.

That is what keeps it simple and server-free: no tunnel, no bonding server, no changes to how
websites see you beyond the fact that different connections may come from different IP addresses.

## Highlights

|   |   |
|---|---|
| **No servers** | Everything happens on your Mac. No account, no relay, no telemetry. |
| **Smart scheduling** | Fills the fastest link first, splits bulk downloads in proportion to link speed, keeps each site on one link so logins and sessions do not break. |
| **Steps aside** | A full-tunnel VPN, a single link or two links behind the same router: Weft removes its routes and lets macOS work as usual. |
| **Small root part** | A tiny helper with a fixed set of commands creates the adapter and the routes. Everything else runs as you. |
| **Nothing permanent** | No change to the default route, DNS, `pf` or other apps' routes. Quit or crash, and the adapter and its routes disappear with the process. |
| **Explains itself** | Every link shows why it is used or idle. "Why no gain?" names the reason when combining does not help. |

## How it works

```mermaid
flowchart LR
    apps["Apps"] --> kernel["macOS routing table"]
    kernel -- "public internet<br>(capture routes)" --> utun["utun adapter"]
    kernel -- "LAN, VPN subnets,<br>Tailscale" --> natural["Natural route,<br>untouched"]
    utun --> weft["Weft<br>(user process)"]
    weft -- "socket bound to en0" --> eth["Ethernet"]
    weft -- "socket bound to en1" --> wifi["Wi-Fi"]
    weft -- "socket bound to en7" --> phone["iPhone tethering"]
```

1. **Capture.** When at least two working links are available, the helper creates a virtual `utun`
   adapter and adds routes that cover the public internet: 118 IPv4 routes and 2 IPv6 routes. Private
   networks, `100.64.0.0/10` (Tailscale, CGNAT), link-local and multicast are never captured. Any more
   specific route, such as a VPN subnet or a split tunnel, still wins on its own.
2. **Decide.** For each new connection Weft first asks where it would go without Weft. If the answer is
   not the default route of a physical link, the connection passes through on that interface untouched.
   Otherwise a user rule, the site's link, or the scheduler picks a link.
3. **Connect.** Weft holds the app's TCP handshake, opens the real connection through a socket bound to
   the chosen link, and only then lets the app's handshake finish against a local listener. Both TCP
   endpoints are the macOS kernel's own; Weft only rewrites addresses and copies bytes. Errors look exactly
   like a direct connection: a refusal is a reset, an unreachable host is an ICMP error, and a failed link
   gets one retry over another link.
4. **Step aside.** If a VPN takes the default route or covers the capture routes, Weft removes its routes
   within a second and returns 5 seconds after the network settles. With one link it simply waits.

UDP is carried too: each app socket keeps one outgoing socket per link (so STUN, WebRTC and games see a
stable address), and torrent clients that talk to many peers get their new peers spread over the links.
`ping` works; other protocols get a normal "protocol unreachable".

### How a link is chosen

- **Site affinity.** Connections to one site share a link while any of them is alive and 15 minutes
  after, so a login, a CDN session or a video stream does not jump between IP addresses.
- **Fill in order.** Links are sorted by capacity. A new connection takes the first link under 80% load;
  *Overflow* links come last.
- **Bulk split.** Four or more parallel connections to one destination on a busy link, or any
  connection under a *Downloader* rule, are split in proportion to link capacity. For example, 16
  connections over 332 and 41 Mbit/s become 14 and 2.
- **Capacity.** Learned per link and direction from real traffic, a calibration run or your own numbers;
  raised at once when exceeded, lowered only after 30 seconds of evidence. Remembered per network.
- **Site names.** Optionally, Weft reads only the site name from the first TLS or HTTP message of a
  connection, so one site keeps one link even behind many IP addresses. Nothing else is read, nothing
  is changed, and TLS is never decrypted.

## Requirements

- macOS 27 or newer, Apple silicon.
- Command Line Tools: `xcode-select --install`. Xcode is not needed.
- Two or more internet links, for example Ethernet plus Wi-Fi, or Wi-Fi plus a tethered phone.

## Install

Weft is built from source. It takes about a minute.

```sh
git clone https://github.com/savvax/weft.git
cd weft
make install                  # builds Weft.app and copies it to ~/Applications
open ~/Applications/Weft.app
```

The icon appears in the menu bar and the welcome window explains what Weft does. Click
**Install Helper** and enter the administrator password once. Then turn Weft on.

<details>
<summary><b>Why the password, and why there is no download</b></summary>

<br>

Creating a network adapter and adding routes are root operations in macOS, so a small helper does them.
The password is asked only to install, approve or remove that helper.

Weft is signed ad hoc with the hardened runtime and is not notarized: that needs a paid Apple Developer
account. Gatekeeper blocks a downloaded build of such an app, so the supported way is to build it
yourself. The ad-hoc signature is also how the helper recognises your build: it trusts only the code hash
it recorded at installation.

</details>

<details>
<summary><b>After a rebuild</b></summary>

<br>

A new build has a new code hash, so the helper stops trusting it. Weft shows **Approve the new version**;
one password and it turns itself back on. The helper binary is replaced only when it actually changed,
otherwise it keeps running and only its record of your build is updated.

</details>

## Using Weft

### The menu

The menu-bar panel shows the state, one row per link (role, speed, share of traffic and the reason it is
used or idle), the total speed with a one-minute chart, and the on/off switch. Turning Weft off while
connections are open asks first, since connections that go through Weft end.

| State | Meaning |
|---|---|
| **Working** | Two or more links are combined. |
| **Waiting: one link** | Only one usable link; Weft does not touch traffic. |
| **Waiting: same router** | The links lead to the same router, so their speed would not add up. |
| **Pass-through: VPN** | A VPN directs all traffic; Weft stays out of the way. |
| **Helper not installed** / **Approve the new version** | One password is needed. |

### Settings

| Tab | What is there |
|---|---|
| **Links** | Role of each link (*Active*, *Overflow* for use only when active links are full, *Reserve*, *Off*), manual capacity, a daily or monthly data quota, and "use anyway" for two links on the same router. Cellular and hotspot links start as *Overflow*; a link in Low Data Mode starts as *Reserve*. |
| **Rules** | By address (CIDR and port) or by domain suffix: *Distribute*, *Only via a link*, *Always primary link*, or *Downloader*. *Strict* fails instead of falling back to another link. First match wins. |
| **General** | Site names, silent transfer to the site's link, UDP swarm mode, active link probe, launch at login. |
| **Helper** | Install, update, approve or remove the helper, and exactly what it does as root. |
| **Diagnostics** | Share of traffic through Weft, "Why no gain?", calibration with `networkQuality` (each link alone and all together), and a searchable decision log. |

### Console

The app binary is also the `weft` command. It talks to the running app over a local socket.

```sh
alias weft=~/Applications/Weft.app/Contents/MacOS/Weft

weft status             # state and one line per link
weft on                 # turn on
weft off                # turn off
weft doctor             # helper, capture routes, links and their health; prints no addresses
weft helper install     # asks for the administrator password
weft helper uninstall
```

Exit status 3 means Weft is not running.

## Security and privacy

Only one small program runs as root: `weft-helper`. It can do exactly three things:

1. create the `utun` adapter and hand it to the app;
2. add or remove the fixed set of capture routes, which is compiled into it;
3. remove those routes itself if the app's heartbeat stops for 3 seconds.

It accepts fixed-size messages with no addresses, paths or strings, talks only to your user's build
(checked by user id and code hash on every connection), makes no network connections, parses no packets
and starts no other programs. `launchd` starts it on demand, and it exits when Weft is off. Packet parsing
in the app is written in Swift with strict memory safety, so no unsafe pointer code touches packets.

Weft sends nothing anywhere. The optional link probe requests `captive.apple.com`, the same address
macOS itself uses to detect sign-in portals, and can be turned off.

## Compatibility

- **VPNs.** Full-tunnel VPNs and exit nodes switch Weft to pass-through, so no traffic leaks past the
  tunnel. Split-tunnel routes are more specific than Weft's and keep working.
- **Tailscale** and apps that bind their sockets to an interface bypass the adapter by design.
- **Firewalls.** Little Snitch, LuLu and similar firewalls see connections through Weft as Weft's, not
  the app's; per-app rules do not apply to them.
- **Per-app policies** such as per-app VPN or MDM rules do not apply to connections through Weft, and apps
  no longer see that a link is expensive. That is why tethered links default to *Overflow*.
- **Incoming connections** and the local network are not affected.

## FAQ

<details>
<summary><b>A speed test shows no gain</b></summary>

<br>

Most single-server speed tests measure a few connections to one site, and site affinity keeps them on
one link. Open **Settings > Diagnostics > Why no gain?** for the reason, or run **Calibrate**, which
measures each link alone and all together. A multi-connection download (`aria2c -x16`, a torrent, a
software update) shows the combined speed.

</details>

<details>
<summary><b>A site logs me out or asks for a captcha</b></summary>

<br>

Some sites tie a session to one IP address. Affinity usually prevents this; if a site still complains, add a
rule for its domain: **Always primary link**.

</details>

<details>
<summary><b>Weft says "Waiting: same router"</b></summary>

<br>

Both links reach the internet through the same router (same gateway), so their speeds would not add up.
If you know they really are independent, enable **Use anyway** for that link in **Links**.

</details>

<details>
<summary><b>What happens if Weft crashes?</b></summary>

<br>

The kernel destroys the adapter together with its routes, and macOS routes as before. Nothing is left
behind after a crash or a reboot. Connections that were going through Weft end; new ones go directly.

</details>

## Uninstall

In **Settings > Helper** click **Uninstall Helper** (or run `weft helper uninstall`), then delete
`Weft.app` and `~/Library/Application Support/Weft`.

<details>
<summary>By hand</summary>

```sh
sudo launchctl bootout system/org.weft.helper
sudo rm /Library/PrivilegedHelperTools/org.weft.helper /Library/LaunchDaemons/org.weft.helper.plist
sudo rm -r "/Library/Application Support/org.weft.helper"
rm -r ~/Applications/Weft.app ~/Library/Application\ Support/Weft
```

</details>

## Development

```sh
make check   # build, format check, architecture rules, tests: must pass before a commit
make app     # build/Weft.app, ad-hoc signed; VERSION=1.2.3 make app sets the version
make fmt     # format in place
```

Run tests with `make test`, not plain `swift test`: on Command Line Tools the plain command often fails
with "plugin for module 'TestingMacros' not found", and the Makefile passes the plugin path.

The code is split into layers with one-way dependencies. Every decision (packet parsing, NAT, routing,
scheduling, diagnosis) is a pure function, and everything macOS-specific sits behind small ports with fake
implementations, so almost all logic is tested without root or a network. See
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full picture.

## Status

Early preview. Weft runs on the author's Mac with real links: capture, pass-through on network changes and
Tailscale coexistence are verified. Sleep and wake, more VPN clients and long-term use are still being
tested. Issues and reports are welcome.

## License

[MIT](LICENSE)
