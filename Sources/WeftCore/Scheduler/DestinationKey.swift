import WeftShared

/// Destination key: the registrable domain of the known site, else the address prefix - /24 for
/// IPv4, /48 for IPv6. Live managed flows with one key form a group.
enum DestinationKey: Hashable, Sendable {
  case site(String)
  case prefix(CIDR)

  init(site: String?, address: IPAddress) {
    if let site {
      self = .site(SiteName.registrableDomain(site).lowercased())
    } else {
      self = .prefix(CIDR(address, prefix: address.family == .v4 ? 24 : 48))
    }
  }
}
