import WeftCore

/// What `weft doctor` found on this Mac, as one value: the report is a pure function of it,
/// so tests need no system. The routing table is read for interface names only.
struct DoctorFacts: Sendable, Equatable {
  /// Whether the app answers on the control socket.
  enum App: Sendable, Equatable {
    case running(StatusSnapshot)
    case notRunning
    /// The socket is there but no snapshot came back: why.
    case failed(String)
  }

  var helperPlist: Bool
  var helperBinary: Bool
  var helperSocket: Bool
  var loginItem: LaunchAtLogin.Mechanism
  var app: App
  var routes: RoutingTable
}
