# Weft architecture

This document explains how the code is organised and why. For what Weft does and how to use it, see the
[README](../README.md).

## Design in eight lines

1. **Three layers, dependencies point inward.** Decisions (`WeftCore`) <- order of actions (`WeftEngine`)
   <- macOS calls (`WeftSystem`). The UI (`WeftUI`) sees only `WeftCore`.
2. **Every decision is a pure function.** `WeftCore` gets facts and returns a decision. It reads no clock,
   opens no socket, writes no log. Same inputs, same outputs.
3. **Nine ports to macOS.** Each port has exactly two implementations: the real one and a fake for tests.
4. **One queue, no locks.** All network state belongs to one serial queue; the UI lives on the main actor.
   Only immutable values cross between them, and the compiler checks it.
5. **The root helper shares one small module** with the app: `WeftShared` (addresses, the capture route
   set, the helper wire protocol).
6. **Screens without logic.** The window and the console send the same commands and read the same snapshot.
7. **Nothing speculative.** No dependency container, event bus, reactive library or plugin point.
8. **Machines check the rules:** the compiler, the tests and `scripts/check-arch.sh`.

**Why.** The adapter and the helper cannot run without an administrator password, neither on a developer's
Mac nor on CI. So everything risky (holding a SYN, mirroring errors, retrying on another link,
pass-through, UDP swarms, half-close) lives where it is tested without root and without a network.

## Modules

```mermaid
flowchart TD
    weft["Weft<br>app, console, composition"] --> ui["WeftUI<br>screens, AppModel, texts"]
    weft --> system["WeftSystem<br>macOS implementations of the ports"]
    system --> engine["WeftEngine<br>ports, order of actions"]
    ui --> core["WeftCore<br>every decision, pure"]
    engine --> core
    core --> shared["WeftShared<br>addresses, capture routes, helper protocol"]
    helper["weft-helper<br>root"] --> shared
```

| Module | Contains | May import |
|---|---|---|
| `WeftShared` | Addresses and CIDR, the capture route set, the helper wire protocol | Swift standard library only |
| `WeftCore` | Packet parsing and rewriting, NAT, routing oracle, modes, scheduler, rules, health, diagnosis | `WeftShared` |
| `WeftEngine` | Ports and the order of actions: packet loop, TCP director, relay, UDP, ICMP, helper session, links | `WeftCore`, `WeftShared`; `Dispatch` only in `EngineActor.swift` |
| `WeftSystem` | macOS implementations of the ports | the above, `Darwin`, `Dispatch`, `Network`, `SystemConfiguration`, `Foundation`, `OSLog`, `ServiceManagement` |
| `WeftUI` | SwiftUI screens, `AppModel`, texts | `WeftCore`, `WeftShared`, `SwiftUI`, `Charts`, `Observation`, `Foundation` |
| `Weft` | Entry point, `Composition.swift`, console, control socket, helper installer | everything above |
| `weft-helper` | The root helper | `WeftShared`, `Darwin`, `Security` |
| `WeftFakes` (tests) | Fake ports and test packet builders | `WeftEngine` and below |

`WeftShared`, `WeftCore`, `WeftEngine` and `WeftUI` build with strict memory safety: any unsafe construct is
a compile error there. Packets from any local program are parsed by memory-safe code; raw pointers exist
only in `WeftSystem`, in the helper and in two lines of `EngineActor.swift`.

## WeftCore: decisions

The engine gathers facts and calls a function:

```swift
public struct World {                  // facts at the moment of a decision
  var links: [LinkState]               // role, health, capacity, load, address families
  var routes: RoutingTable             // the system table without Weft's capture routes
  var rules: RuleSet
  var now: Instant
}

public enum Decision {
  case managed(link: LinkID, retry: LinkID?, reason: Reason)   // Weft chose a link
  case passThrough(interface: InterfaceID, reason: Reason)     // the natural route's interface
  case reject(Rejection, reason: Reason)                       // a limit or a strict rule
}
```

| Type | Decides |
|---|---|
| `FlowPolicy` | The order of checks: natural route, then rule, then affinity, then scheduler |
| `Scheduler`, `CapacityEstimator`, `AffinityTable` | The link for a managed flow |
| `RuleSet` | The action of a user rule |
| `RoutingTable` | A destination's natural route; whether a foreign route covers a capture route |
| `desiredMode`, `ModeMachine` | Capture, waiting or pass-through per address family, with enter and leave delays |
| `PacketCodec`, `NatTable` | Parsing, address rewriting, building RST, ICMP and UDP replies |
| `SiteName` | The site name from a flow's first segment (TLS SNI or HTTP `Host`) |
| `SwarmDetector` | UDP swarm mode |
| `HealthPolicy`, `LinkRules` | Link health and the next probe time; default roles; two links on one router |
| `Diagnosis`, `DecisionLog` | Per-link reasons, "Why no gain?", the decision log |
| `Tuning` | Every number, written once and passed in explicitly |

Rules of this layer: no sockets, files, clocks, logging or randomness; time is an argument (`Instant`);
only structs and enums.

## WeftEngine: order of actions

| Type | Responsibility |
|---|---|
| `Engine` | Facade: start, stop, commands, snapshots |
| `ModeController` | Runs `ModeMachine`: asks the helper to add or remove routes, closes managed flows on pass-through |
| `HelperSession` | Connection to the helper, protocol version, heartbeat |
| `LinkRegistry` | Builds `LinkState` from interface facts, profiles, health and counters |
| `RouteOracle` | Keeps a fresh `RoutingTable` |
| `PacketLoop` | Reads the adapter, calls `PacketCodec`, carries out the `PacketAction` |
| `TcpDirector` | Holds the SYN, dials, mirrors the outcome, retries, joins accepted and outgoing sockets |
| `Relay` | Copies bytes between two sockets with half-close and reset |
| `UdpMux`, `UdpSwarm` | UDP sessions, sockets per link, swarm destinations |
| `IcmpEcho` | Echo requests |
| `Meters`, `QuotaMeter` | Byte counters per flow and link; quotas |

The engine never awaits and never reads a clock. Everything runs on `@EngineActor`, one serial queue.
Commands go down to the ports as plain calls; results come back as events on the same queue.

### Ports

| Port | Purpose | Real implementation |
|---|---|---|
| `TunPort` | Adapter packets | `UtunDevice` |
| `HelperPort` | Commands to the helper | `HelperClient` |
| `RoutesPort` | Routing table snapshots and changes | `RouteSocket` |
| `LinksPort` | Interfaces and their counters | `LinkMonitor` |
| `TcpPort` | Listener and outgoing connections | `TcpSockets` |
| `StreamPort` | One TCP connection | `StreamSocket` |
| `DatagramsPort` | UDP and ICMP sockets bound to a link | `DatagramSockets` |
| `ProbePort` | Active link probe | `Prober` |
| `StorePort` | Settings and capacity cache | `JSONStore` |

### A TCP connection, step by step

```
PacketLoop    PacketCodec returns .tcpOpen(key)        the SYN stays held in TcpDirector
TcpDirector   FlowPolicy.decide(flow, world)           -> managed(link) | passThrough(iface) | reject
TcpDirector   TcpPort.dial(id, destination, interface, timeout)
  connected     NatTable.insert -> the rewritten SYN is written back to the adapter
                -> the kernel completes the handshake with Weft's listener -> accepted
                -> Relay(accepted socket, outgoing socket)
  refused       PacketCodec builds a RST, PacketLoop writes it to the adapter
  unreachable   ICMP unreachable to the app
  link failed   one more dial through the retry link from the Decision
  timeout       nothing: the app times out as it would without Weft
```

Packets of an established flow take the fast path: read from the adapter, one lookup in `NatTable`,
addresses rewritten in place, write back. No allocation, no logging, no clock per packet.

## Threads

| Domain | What lives there | How it is entered |
|---|---|---|
| `@EngineActor` (serial queue `weft.engine`) | All of `WeftEngine` and `WeftSystem` | Event sources run on this queue and enter with `assumeIsolated`; the UI hops in with a task |
| `@MainActor` | `WeftUI` | Snapshots |
| Background tasks | Saving settings, `networkQuality`, the password dialog, update check | Results come back as events |

One timer ticks once a second: heartbeat, rates, UDP and affinity timeouts, pass-through exit delay,
probe schedule. The heartbeat is sent from the engine queue itself, so if that queue hangs the helper
removes the routes.

## The helper

- Parts: the `launchd` socket and one client, the client check (audit token, user id, code hash), adapter
  creation and descriptor passing (`SCM_RIGHTS`), routes from `CaptureRoutes`, the watchdog, install.
- Requests are fixed-size: a command code and family flags, no lengths, strings, addresses or paths.
  Parsing is one `switch`, covered by a fuzz test.
- After the descriptor is passed, only the app holds the adapter. When the app exits in any way, the
  kernel destroys the adapter and its routes.

## Errors

| What happened | What the app sees | What Weft does |
|---|---|---|
| Malformed packet | Nothing | Drops it and counts it |
| Packet with no NAT entry, not a SYN | RST | - |
| Destination refused | RST | No retry |
| Host or network unreachable | ICMP unreachable | No retry |
| Link failed while dialling | A short delay | One retry through another link |
| Flow limit reached | RST | Counted in diagnostics |
| Helper lost, adapter closed | Flows through the adapter end; new ones go direct | State shown in the menu |
| Not enough data to decide | A normal connection | Pass-through |

Errors are types, not strings. `fatalError`, `try!` and `as!` are not allowed in `Sources/`.

## Tests

| What | How | Root |
|---|---|---|
| `WeftShared` | The capture route set; fuzzing the helper protocol | No |
| `WeftCore` | Unit tests; a deterministic scheduler simulator with invariants; fuzzing `PacketCodec` | No |
| `WeftEngine` | Scenarios over fake ports: refusal -> RST, link failure -> retry, VPN route -> pass-through within a second, partial write -> reading paused, UDP swarm | No |
| `WeftSystem` | Real sockets over loopback | No |
| `WeftUI` | `AppModel` with a preview backend | No |
| Helper and adapter | Installation, capture, watchdog | Yes, by hand |

## Code rules

Checked by `make arch` and the compiler:

- Imports per module as in the table above.
- No `fatalError`, `try!`, `as!` in `Sources/`; `unsafe` only where allowed.
- One type per file, at most 300 lines per file.
- No global mutable state and no singletons: everything is passed through initializers.
- `WeftEngine` never awaits; `WeftCore` has no classes, no clocks and no randomness.
- Classes are `final` and only own a resource; structs by default.
- The helper stays small: its own code is capped by the script.

By convention:

- Numbers live in `Tuning`, not in code.
- On any doubt, error or missing data a flow is pass-through.
- `internal` by default; `public` only what another module uses.
- Comments explain why, not what.
- `Dictionary` and `Set` order never decides anything: sort first.
- Only Command Line Tools: SwiftUI's `@State` and `#Preview` macros do not compile without Xcode, so screen
  state lives in `@Observable` models passed with `@Bindable`, and previews use `PreviewProvider`.
- Glossary: `Link` is an internet link, `Flow` a TCP connection or UDP session, `Capture` the routes into
  the adapter, `PassThrough` a flow whose link Weft does not choose, `NaturalRoute` the route the system
  would use without Weft.
