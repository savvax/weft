/// Default role by link kind: expensive (cellular, tethering) -> overflow; Low Data Mode ->
/// reserve; otherwise active.
public func defaultRole(for facts: LinkFacts) -> LinkRole {
  if facts.isConstrained { return .reserve }
  if facts.isExpensive || facts.kind == .tether { return .overflow }
  return .active
}

/// "Same router": links whose subnet, gateway IP and gateway MAC are all known and equal.
/// The first of each group in order (ethernet, wifi, tether, other; then name) is kept; the others map to
/// it unless their name is in `allowed`. Returns duplicate name -> name of the link it duplicates.
public func findDuplicates(_ links: [LinkFacts], allowed: Set<String>) -> [String: String] {
  var groups: [[LinkFacts]] = []
  for link in links where knowsRouter(link) {
    if let group = groups.firstIndex(where: { sameRouter($0[0], link) }) {
      groups[group].append(link)
    } else {
      groups.append([link])
    }
  }
  var duplicates: [String: String] = [:]
  for group in groups {
    let ordered = group.sorted { (rank($0.kind), $0.id.name) < (rank($1.kind), $1.id.name) }
    for link in ordered.dropFirst() where !allowed.contains(link.id.name) {
      duplicates[link.id.name] = ordered[0].id.name
    }
  }
  return duplicates
}

/// A link behind a router we cannot identify is never a duplicate.
private func knowsRouter(_ link: LinkFacts) -> Bool {
  link.subnet4 != nil && link.gateway4 != nil && link.gatewayMAC != nil
}

private func sameRouter(_ a: LinkFacts, _ b: LinkFacts) -> Bool {
  knowsRouter(a) && knowsRouter(b) && a.subnet4 == b.subnet4 && a.gateway4 == b.gateway4
    && a.gatewayMAC == b.gatewayMAC
}

/// The kept link of a group: wired beats Wi-Fi beats tethering.
private func rank(_ kind: LinkKind) -> Int {
  switch kind {
  case .ethernet: 0
  case .wifi: 1
  case .tether: 2
  case .other: 3
  }
}
