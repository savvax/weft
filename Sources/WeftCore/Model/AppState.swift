import WeftShared

/// Top-level state, one per app. The state texts are one `switch` over this in WeftUI.
public enum AppState: Sendable, Hashable, Codable {
  case off
  /// Enabled; waiting for the helper session and adapter.
  case starting
  case helper(HelperProblem)
  case on(v4: FamilyMode, v6: FamilyMode)
}

public enum HelperProblem: Sendable, Hashable, Codable {
  /// "Helper not installed".
  case notInstalled
  /// Helper major version differs.
  case needsUpdate
  /// The app's code hash changed: "Approve the new version".
  case needsApproval
  /// Disabled in System Settings -> Login Items.
  case disabledInSettings
  /// Another session is active, the helper failed or the connection was lost.
  case unavailable
}

/// What Weft does for one address family.
public enum FamilyMode: Sendable, Hashable, Codable {
  case capturing
  case waiting(WaitReason)
  case passThrough(PassReason)
}

public enum WaitReason: Sendable, Hashable, Codable {
  /// Fewer than two usable links.
  case oneLink
  /// The second link is "the same router".
  case sameRouter
  /// No usable link has this family (IPv6).
  case noFamily
}

public enum PassReason: Sendable, Hashable, Codable {
  /// The ordinary default route belongs to a non-physical interface.
  case vpnOwnsDefault
  /// A foreign ordinary non-default route covers a capture route.
  case routeCoversCapture
}

public struct FamilyModes: Sendable, Hashable, Codable {
  public var v4: FamilyMode
  public var v6: FamilyMode

  public init(v4: FamilyMode, v6: FamilyMode) {
    self.v4 = v4
    self.v6 = v6
  }

  public subscript(family: AddressFamily) -> FamilyMode {
    get { family == .v4 ? v4 : v6 }
    set { if family == .v4 { v4 = newValue } else { v6 = newValue } }
  }
}
