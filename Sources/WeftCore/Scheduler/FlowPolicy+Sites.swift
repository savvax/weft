import WeftShared

/// Site names and the silent transfer. The state lives in
/// `FlowPolicy.swift`; it is not `private` only so that this file can read and move it.
extension FlowPolicy {
  /// Remember that `address` serves `site`. Stores the full host name, lowercased, so
  /// that a domain rule for a subdomain (`drive.example.com`) matches it; the registrable domain
  /// is cut where grouping needs it (`DestinationKey`). Keeps the most recent `Tuning.siteLimit` addresses.
  public mutating func learnSite(_ site: String, for address: IPAddress) {
    if sites[address] == nil {
      if siteOrder.count >= tuning.siteLimit { sites[siteOrder.removeFirst()] = nil }
      siteOrder.append(address)
    }
    sites[address] = site.lowercased()
  }

  public func site(for address: IPAddress) -> String? {
    sites[address]
  }

  /// The first segment of the live managed flow `id` named `site`.
  /// Learns the site for the destination address, moves the flow's destination key from the address prefix
  /// to the site (affinity accounting follows), and returns the link the flow should be re-dialled through
  /// ("silent transfer"), nil to stay: for a flow a rule matches, the rule's `.only(name)` link when usable
  /// with the family; else, for an ordinary flow (placed by affinity or fill order), a live affinity of the
  /// site key to another usable link with the family. Never a link the flow is already on; never for
  /// pass-through or unknown flows.
  public mutating func siteNamed(_ id: FlowID, site: String, in world: World) -> LinkID? {
    guard var flow = flows[id] else { return nil }
    learnSite(site, for: flow.destination.address)
    guard let current = flow.link else { return nil }
    let key = DestinationKey(site: site, address: flow.destination.address)
    if key != flow.key {
      affinities.release(flow.key, from: current, now: world.now)
      // An ordinary flow binds the site key to its link unless the site already follows another link.
      let binds = flow.affinity && affinities.link(of: key, now: world.now) == nil
      affinities.assign(key, to: current, affinity: binds, now: world.now)
      flow.key = key
      flows[id] = flow
    }
    func transferable(_ candidate: LinkID) -> LinkID? {
      guard candidate != current, let state = world.links.first(where: { $0.id == candidate }),
        state.isUsable, state.has(flow.family)
      else { return nil }
      return candidate
    }
    // A matching rule decides alone: `.only` pins the site, the other actions never move a flow.
    if let rule = world.rules.match(destination: flow.destination, site: site) {
      guard case .only(let name) = rule.action, let pinned = world.links.first(where: { $0.id.name == name })
      else { return nil }
      return transferable(pinned.id)
    }
    // Only an ordinary flow follows the site's link: one the scheduler spread on purpose (proportional,
    // explore, equalize, downloader) stays where it was put.
    guard flow.affinity, let bound = affinities.link(of: key, now: world.now) else { return nil }
    return transferable(bound)
  }

  /// The engine re-dialled the flow through `link` (silent transfer succeeded): its accounting moves there
  /// as if `decide` had been asked again. Unknown and pass-through flows have nothing to move.
  public mutating func moved(_ id: FlowID, to link: LinkID, in world: World) {
    guard var flow = flows[id], flow.link != nil else { return }
    flow.link = link
    place(id, flow, now: world.now)
  }
}
