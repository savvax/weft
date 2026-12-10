import WeftCore
import WeftShared

/// One app socket, from its first datagram until it goes idle.
struct UdpSession {
  let id: FlowID
  /// The app's socket as the adapter shows it; also the key of the session.
  let source: Endpoint
  /// The link Weft chose; nil for a pass-through session.
  let link: LinkID?
  /// The interface of the session's decision. Destinations on the ordinary default route leave here, so
  /// the peer sees one address; a destination behind a more specific route uses its own.
  let interface: InterfaceID
  /// One outgoing socket per interface the session has sent through, opened with the first datagram on it.
  var sockets: [InterfaceID: any DatagramSocket] = [:]
  /// When the last datagram left or arrived.
  var lastActivity: Instant
  /// Something came back: such a session idles four times as long before it is closed.
  var answered = false
  /// The destinations seen and where each is pinned; consulted only while swarm mode is on.
  var swarm: UdpSwarm

  init(
    id: FlowID, source: Endpoint, link: LinkID?, interface: InterfaceID, lastActivity: Instant, tuning: Tuning
  ) {
    self.id = id
    self.source = source
    self.link = link
    self.interface = interface
    self.lastActivity = lastActivity
    swarm = UdpSwarm(tuning: tuning)
  }

  var family: AddressFamily { source.address.family }
}
