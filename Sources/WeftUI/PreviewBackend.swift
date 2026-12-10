import Foundation
import WeftCore

/// `Backend` for previews and tests: records what the UI sent; the caller applies snapshots themselves.
@MainActor public final class PreviewBackend: Backend {
  public private(set) var sent: [UserCommand] = []
  public private(set) var listening: [Bool] = []

  public init() {}

  public func send(_ command: UserCommand) { sent.append(command) }

  public func setListening(_ on: Bool) { listening.append(on) }

  /// Snapshots for previews, one per screen. Constants, so anyone may read them.
  public nonisolated static let off = StatusSnapshot.off
  public nonisolated static let helperNotInstalled = StatusSnapshot(state: .helper(.notInstalled))
  public nonisolated static let working = StatusSnapshot(
    state: .on(v4: .capturing, v6: .waiting(.noFamily)),
    links: [ethernet, wifi],
    total: Rate(down: 373e6, up: 12e6),
    history: (0..<Tuning.standard.chartSeconds).map { second in
      let t = Double(second)
      return (330 + 40 * sin(t / 5) + 6 * sin(t * 1.7)) * 1e6
    },
    throughWeft: 0.89,
    helperVersion: HelperVersion(major: 1, minor: 0),
    onboardingDone: true
  )
  public nonisolated static let passThroughVPN = StatusSnapshot(
    state: .on(v4: .passThrough(.vpnOwnsDefault), v6: .waiting(.noFamily)),
    links: [ethernet, wifi],
    total: Rate(down: 20e6, up: 1e6),
    history: (0..<Tuning.standard.chartSeconds).map { _ in 20e6 }
  )

  nonisolated static let ethernet = LinkStatus(
    name: "en0", hardwarePort: "Ethernet", kind: .ethernet, role: .active, health: .working,
    rate: .mbps(332, 11), share: 0.89, reason: .working
  )
  nonisolated static let wifi = LinkStatus(
    name: "en1", hardwarePort: "Wi-Fi", kind: .wifi, role: .overflow, health: .working,
    rate: .mbps(41, 1), share: 0.11, reason: .working
  )
}
