import WeftCore
import WeftShared

// Ports: how the engine reaches macOS. A command goes down as a plain, non-blocking call;
// its result comes back up as an event, delivered on the engine queue through the port's handler closure.
// Every port has two implementations: WeftSystem (real) and WeftFakes (tests). Handlers are set by the
// engine once, before the first command; a port never calls a handler synchronously from inside a command.

/// Adapter packets. Packets are raw IPv4/IPv6; the implementation adds and strips the utun header.
@EngineActor public protocol TunPort: AnyObject {
  var onReadable: (@EngineActor () -> Void)? { get set }
  /// The device ended on its own (end of stream or an error), after the `onReadable` that found it; it
  /// reads nothing any more.
  var onEnded: (@EngineActor () -> Void)? { get set }
  /// Reads one packet into `buffer` (which is at least 65 536 bytes); nil when nothing is left to read.
  func read(into buffer: inout [UInt8]) -> Int?
  /// Writes `buffer[0..<length]` as one packet. Drops silently when the device is full.
  func write(_ buffer: [UInt8], length: Int)
  func close()
}

public enum HelperRefusal: Sendable, Hashable {
  /// The helper socket does not exist: not installed.
  case notInstalled
  /// Installed but disabled in System Settings -> Login Items.
  case disabledInSettings
  case versionMismatch(major: UInt8, minor: UInt8)
  /// This app's code hash or user is not the one recorded at install.
  case clientRejected
  /// Another session is active.
  case busy
  case failed
}

public enum HelperEvent {
  /// `open` succeeded: the adapter exists and its descriptor is wrapped in `tun`.
  case opened(TunInfo, version: HelperVersion, tun: any TunPort)
  /// `setCapture` done; the flags say what is installed now.
  case captureSet(v4: Bool, v6: Bool)
  case refused(HelperRefusal)
  /// The connection to the helper closed. The adapter and its routes are gone.
  case lost
}

/// Commands to the root helper. One session at a time.
@EngineActor public protocol HelperPort: AnyObject {
  var onEvent: (@EngineActor (HelperEvent) -> Void)? { get set }
  func open()
  func setCapture(v4: Bool, v6: Bool)
  /// Heartbeat; sent once per tick from the engine queue so a hung queue stops it.
  func beat()
  func close()
}

/// The system routing table. Rereads the whole table on every change.
@EngineActor public protocol RoutesPort: AnyObject {
  var onChange: (@EngineActor () -> Void)? { get set }
  func snapshot() -> RoutingTable
}

/// Physical interfaces and their byte counters.
@EngineActor public protocol LinksPort: AnyObject {
  var onChange: (@EngineActor () -> Void)? { get set }
  /// Physical candidate interfaces (`en*`, `feth*`), whether or not they have a default route.
  func current() -> [LinkFacts]
  /// Cumulative 64-bit interface counters, keyed by interface name.
  func counters() -> [String: ByteCounts]
}

public enum DialFailure: Sendable, Hashable {
  /// ECONNREFUSED: the destination answered RST. No retry.
  case refused
  /// EHOSTUNREACH / ENETUNREACH reported by the network. No retry.
  case unreachable(Unreachable)
  /// The bound link itself failed (ENETDOWN, EADDRNOTAVAIL, no route on the interface). Retry once.
  case linkDown
  /// No answer within the attempt timeout. Retry once; after the retry, silence.
  case timeout
}

public struct DialOptions: Sendable, Hashable {
  public var timeout: Duration
  /// TCP keep-alive idle time; TCP_NODELAY and SO_NOSIGPIPE are always set.
  public var keepAlive: Duration

  public init(timeout: Duration, keepAlive: Duration) {
    self.timeout = timeout
    self.keepAlive = keepAlive
  }
}

public enum TcpEvent {
  /// The local listener accepted a connection from `peer` (a NAT pool endpoint).
  case accepted(any StreamPort, peer: Endpoint)
  case connected(FlowID, any StreamPort)
  case failed(FlowID, DialFailure)
}

public enum SocketError: Error, Sendable, Hashable {
  case system(errno: Int32)
}

/// Local listener and outgoing connections bound to an interface.
@EngineActor public protocol TcpPort: AnyObject {
  var onEvent: (@EngineActor (TcpEvent) -> Void)? { get set }
  /// Listens on `address` (the adapter's local address) and returns the bound port.
  func listen(on address: IPAddress) throws(SocketError) -> UInt16
  /// Starts a non-blocking connect bound to `interface`; the outcome arrives as `.connected` or `.failed`,
  /// at the latest after `options.timeout`.
  func dial(_ id: FlowID, to destination: Endpoint, via interface: InterfaceID, options: DialOptions)
  /// Abandons a dial; no event follows.
  func cancel(_ id: FlowID)
  /// Closes the listeners.
  func stopListening()
}

public enum StreamRead: Sendable, Hashable {
  case data(Int)
  case wouldBlock
  /// Orderly end of the peer's sending direction.
  case end
  /// The peer reset the connection.
  case reset
}

public enum StreamWrite: Sendable, Hashable {
  /// `n` bytes were written; may be fewer than offered.
  case wrote(Int)
  case wouldBlock
  case reset
}

public enum StreamEvent: Sendable, Hashable {
  case readable
  case writable
}

/// One TCP connection.
@EngineActor public protocol StreamPort: AnyObject {
  var onEvent: (@EngineActor (StreamEvent) -> Void)? { get set }
  func read(into buffer: inout [UInt8]) -> StreamRead
  func write(_ bytes: ArraySlice<UInt8>) -> StreamWrite
  /// Half-close: send FIN, keep reading.
  func shutdownWrite()
  /// Close with RST (SO_LINGER 0).
  func abort()
  /// Close normally.
  func close()
  /// Which events to deliver. Both start disabled.
  func watch(readable: Bool, writable: Bool)
}

public enum DatagramKind: Sendable, Hashable {
  case udp
  /// Unprivileged ICMP / ICMPv6 echo socket. `send` takes and `receive` returns a whole ICMP message
  /// (type, code, checksum, identifier, sequence, data) without an IP header.
  case icmpEcho
}

/// A UDP or ICMP socket bound to an interface.
@EngineActor public protocol DatagramSocket: AnyObject {
  var onReadable: (@EngineActor () -> Void)? { get set }
  func send(_ payload: ArraySlice<UInt8>, to destination: Endpoint) -> Bool
  /// Reads one datagram; nil when nothing is left.
  func receive(into buffer: inout [UInt8]) -> (length: Int, from: Endpoint)?
  func close()
}

@EngineActor public protocol DatagramsPort: AnyObject {
  func open(_ kind: DatagramKind, family: AddressFamily, via interface: InterfaceID) throws(SocketError)
    -> any DatagramSocket
}

/// Active link probe to captive.apple.com.
@EngineActor public protocol ProbePort: AnyObject {
  var onResult: (@EngineActor (LinkID, ProbeOutcome) -> Void)? { get set }
  func probe(_ link: LinkID)
}

/// Settings, rules, profiles, capacity cache.
@EngineActor public protocol StorePort: AnyObject {
  /// Called once at start. Unknown schema or unreadable file -> defaults (the old file is kept aside).
  func load() -> PersistentState
  /// Atomic write off the engine queue, coalesced to at most one write per two seconds.
  func save(_ state: PersistentState)
}

/// All ports the engine needs, assembled in `Composition.swift`.
@EngineActor public struct EnginePorts {
  public var helper: any HelperPort
  public var routes: any RoutesPort
  public var links: any LinksPort
  public var tcp: any TcpPort
  public var datagrams: any DatagramsPort
  public var probe: any ProbePort
  public var store: any StorePort

  public init(
    helper: any HelperPort, routes: any RoutesPort, links: any LinksPort, tcp: any TcpPort,
    datagrams: any DatagramsPort, probe: any ProbePort, store: any StorePort
  ) {
    self.helper = helper
    self.routes = routes
    self.links = links
    self.tcp = tcp
    self.datagrams = datagrams
    self.probe = probe
    self.store = store
  }
}
