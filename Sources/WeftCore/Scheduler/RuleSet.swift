import WeftShared

/// User rules in order.
public struct RuleSet: Sendable, Hashable {
  public var rules: [Rule]

  public init(_ rules: [Rule] = []) { self.rules = rules }

  /// First rule matching the destination, or the site when known. Domain rules never match without a site.
  public func match(destination: Endpoint, site: String?) -> Rule? {
    rules.first { rule in
      switch rule.match {
      case .address(let cidr, let port):
        return cidr.contains(destination.address) && port.map { $0 == destination.port } ?? true
      case .domain(let suffix):
        guard let site else { return false }
        let (host, suffix) = (site.lowercased(), suffix.lowercased())
        return host == suffix || host.hasSuffix("." + suffix)
      }
    }
  }
}
