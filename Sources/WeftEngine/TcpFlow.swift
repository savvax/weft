import WeftCore
import WeftShared

/// One TCP connection from its held SYN to the end of its relay.
struct TcpFlow {
  /// Where the connection is.
  enum Phase {
    /// The SYN is held while `tcp.dial` through `interface` is pending. `retry` is the link of
    /// the one repeated attempt after a link failure; nil on that second attempt.
    case dialing(syn: [UInt8], interface: InterfaceID, retry: LinkID?, attempt: Int)
    /// The outgoing stream exists and the SYN went out; the listener's accept is pending since `since`.
    case connected(outgoing: any StreamPort, since: Instant)
    /// The listener accepted; the relay copies bytes.
    case relaying(Relay)
  }

  let id: FlowID
  let request: FlowRequest
  /// The link the bytes go through; nil for a pass-through flow. Follows the link of a repeated attempt,
  /// and of a silent transfer once it succeeded.
  var link: LinkID?
  var phase: Phase
  /// The link a silent transfer is being dialed through, with this flow's own id; nil while
  /// none is. The flow stays on `link` until the dial succeeds.
  var transfer: LinkID?

  /// The app's socket pair, as `NatTable` knows it and a repeated SYN repeats it.
  var key: FlowKey { FlowKey(source: request.source, destination: request.destination) }
}
