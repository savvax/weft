import WeftCore
import WeftShared

extension Engine {
  /// Facts as of now: what every decision of the policy is made from.
  var world: World {
    World(
      links: registry.links, routes: oracle.table, rules: RuleSet(persistent.rules), modes: mode.applied, now: now())
  }

  /// The first chunk of flow `id`, read by its relay. The site name is learned for
  /// the address whatever follows; the link to re-dial the flow through comes back only with
  /// silent transfer on. Both settings are read as they are now: the user may change them any time.
  func transferLink(_ id: FlowID, _ chunk: ArraySlice<UInt8>) -> LinkID? {
    guard persistent.settings.readSiteNames, let name = SiteName.extract(chunk) else { return nil }
    let link = policy.siteNamed(id, site: name, in: world)
    return persistent.settings.silentTransfer ? link : nil
  }

  /// The transfer succeeded: the policy's accounting follows the flow, and the log says where it went.
  /// The reason is `.affinity`: whether a domain rule or the site's affinity named the link is not told
  /// by `siteNamed`.
  func moved(_ flow: FlowRequest, to link: LinkID) {
    policy.moved(flow.id, to: link, in: world)
    decisionLog.append(
      DecisionRecord(
        at: now(), flow: flow, site: policy.site(for: flow.destination.address),
        decision: .managed(link: link, retry: nil, reason: .affinity)))
  }
}
