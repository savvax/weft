import WeftShared

/// Engine-assigned identifier of a TCP connection or UDP session, unique for the process lifetime.
public typealias FlowID = UInt64

public enum Transport: Sendable, Hashable, Codable {
  case tcp
  case udp
}

/// A new flow (or a new destination of a UDP session) asking for a route.
public struct FlowRequest: Sendable, Hashable, Codable {
  public var id: FlowID
  public var transport: Transport
  /// The app's socket as seen in the adapter.
  public var source: Endpoint
  public var destination: Endpoint
  /// Site name, when already known for this flow (silent transfer). Normally nil at SYN time:
  /// `FlowPolicy` then looks the address up in the names it has learned.
  public var site: String?

  public init(id: FlowID, transport: Transport, source: Endpoint, destination: Endpoint, site: String? = nil) {
    self.id = id
    self.transport = transport
    self.source = source
    self.destination = destination
    self.site = site
  }

  public var family: AddressFamily { destination.address.family }
}

/// Why a flow cannot be carried at all.
public enum Rejection: Sendable, Hashable, Codable {
  /// 16 000 TCP flows or 8 000 UDP sessions already live.
  case flowLimit
  /// A "strict" rule pins a link that is unavailable.
  case strictRuleUnavailable
  /// No natural route for the destination: answer as the kernel would, with "network unreachable".
  case noRoute
}

/// The answer of `FlowPolicy.decide`.
public enum Decision: Sendable, Hashable, Codable {
  /// Weft chose `link`; `retry` is the other link to try once if the first attempt hits a link failure.
  case managed(link: LinkID, retry: LinkID?, reason: Reason)
  /// Send through the interface of the natural route. The default on any doubt.
  case passThrough(interface: InterfaceID, reason: Reason)
  case reject(Rejection, reason: Reason)

  public var reason: Reason {
    switch self {
    case .managed(_, _, let r), .passThrough(_, let r), .reject(_, let r): r
    }
  }
}
