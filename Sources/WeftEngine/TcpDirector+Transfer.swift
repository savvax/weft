import WeftCore
import WeftShared

/// The silent transfer. The relay of a managed flow shows its first app chunk to
/// `transfer`; when that names a site bound to another link, the flow is dialed through that link under its
/// own id while the relay holds the chunk. The re-dial answers through `TcpDirector.connected` / `failed`.
extension TcpDirector {
  /// The first app chunk of the relay of `id`: true when the chunk is held for a transfer.
  func firstChunk(_ id: FlowID, _ chunk: ArraySlice<UInt8>) -> Bool {
    guard let flow = flows[id], case .relaying = flow.phase, let link = transfer(id, chunk) else { return false }
    flows[id]?.transfer = link
    tcp.dial(id, to: flow.request.destination, via: link, options: options(through: link))
    return true
  }

  /// The re-dial succeeded: the relay's outgoing becomes `stream` (the old one gets RST), the flow's link
  /// is the site's from now on, and the policy and the decision log follow. Not held any more - a server
  /// byte reached the app meanwhile, or the relay ended - the new connection is dropped and nothing changes.
  func transferred(_ id: FlowID, _ flow: TcpFlow, link: LinkID, stream: any StreamPort) {
    flows[id]?.transfer = nil
    guard case .relaying(let relay) = flow.phase, relay.isHolding else {
      stream.abort()
      return
    }
    relay.replaceOutgoing(stream)
    flows[id]?.link = link
    moved(flow.request, link)
  }

  /// On failure the original connection stays; the held chunk goes out on it. A link failure
  /// counts like any dial failure through the link.
  func transferFailed(_ id: FlowID, _ flow: TcpFlow, _ failure: DialFailure) {
    flows[id]?.transfer = nil
    if failure == .linkDown || failure == .timeout, let link = flow.transfer { linkFailed(link, now()) }
    if case .relaying(let relay) = flow.phase { relay.resume() }
  }
}
