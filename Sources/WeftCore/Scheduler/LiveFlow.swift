import WeftShared

/// What the policy keeps per live flow: from its first `decide` (anything but a rejection) to `flowClosed`.
struct LiveFlow: Sendable {
  var transport: Transport
  var key: DestinationKey
  /// Destination of the flow's latest `decide` (a UDP session asks once per destination): the address a
  /// site name is learned for, and the endpoint a domain rule is matched against.
  var destination: Endpoint
  /// Link of a managed flow; nil while the flow passes through.
  var link: LinkID?
  /// An ordinary flow follows its key's affinity and binds the key to its link; bulk and pinned flows do not.
  var affinity: Bool

  var family: AddressFamily { destination.address.family }
}
