import WeftShared

/// What each family should be doing right now, before the 5-second exit delay.
///
/// `routes` is the table without the adapter's routes. `links` lists every physical link with a default
/// route, whatever its role. Checks per family, first match wins:
/// 1. No ordinary default route of the family -> `.waiting(.noFamily)`.
/// 2. Ordinary default route on an interface that is not in `links` -> `.passThrough(.vpnOwnsDefault)`.
/// 3. `routes.routeCoveringCapture(family)` exists -> `.passThrough(.routeCoversCapture)`.
/// 4. IPv4: at least two usable links (`LinkState.isUsable`) with IPv4 -> `.capturing`.
///    IPv6: at least two usable links of any family and at least one usable link with IPv6 -> `.capturing`;
///    no usable link with IPv6 -> `.waiting(.noFamily)`.
/// 5. Otherwise `.waiting(.sameRouter)` when counting duplicates as usable would give two links, else
///    `.waiting(.oneLink)`.
/// Scoped routes never matter: idle `utun`s with interface-bound routes do not cause pass-through.
public func desiredMode(links: [LinkState], routes: RoutingTable) -> FamilyModes {
  FamilyModes(v4: desiredMode(.v4, links: links, routes: routes), v6: desiredMode(.v6, links: links, routes: routes))
}

private func desiredMode(_ family: AddressFamily, links: [LinkState], routes: RoutingTable) -> FamilyMode {
  guard let ordinary = routes.defaultRoute(family) else { return .waiting(.noFamily) }
  guard links.contains(where: { $0.id == ordinary.interface }) else { return .passThrough(.vpnOwnsDefault) }
  if routes.routeCoveringCapture(family) != nil { return .passThrough(.routeCoversCapture) }
  let usable = links.filter(\.isUsable)
  if family == .v6 && !usable.contains(where: \.hasIPv6) { return .waiting(.noFamily) }
  if hasTwoUsableLinks(family, usable) { return .capturing }
  // Only a duplicate separates "the same router" from "one link": count links usable but for that.
  return hasTwoUsableLinks(family, links.filter(usableButForDuplicate)) ? .waiting(.sameRouter) : .waiting(.oneLink)
}

/// IPv4: two usable links with IPv4. IPv6: two usable links of any family (one of them with IPv6, which the
/// caller checks first).
private func hasTwoUsableLinks(_ family: AddressFamily, _ links: [LinkState]) -> Bool {
  family == .v4 ? links.filter(\.hasIPv4).count >= 2 : links.count >= 2
}

private func usableButForDuplicate(_ link: LinkState) -> Bool {
  var copy = link
  copy.duplicateOf = nil
  return copy.isUsable
}
