import Foundation
import WeftCore
import WeftEngine
import WeftShared
import WeftSystem
import WeftUI

/// `weft doctor`: what is installed and working, for the user and for a bug report. `collect`
/// reads the system once; everything else is pure. Sections of `Name: value` lines, warnings last: interface
/// names are printed, never an address, a MAC, a Wi-Fi name, a host name or a user name.
enum Doctor {
  // Reading the system.

  static func collect() -> DoctorFacts {
    let files = FileManager.default
    return DoctorFacts(
      helperPlist: files.fileExists(atPath: HelperProtocol.launchDaemonPlistPath),
      helperBinary: files.fileExists(atPath: HelperProtocol.installedHelperPath),
      helperSocket: files.fileExists(atPath: HelperProtocol.socketPath),
      loginItem: LaunchAtLogin().active,
      app: app(),
      routes: routingTable()
    )
  }

  /// Nobody listening is "not running"; anything else is reported as it is.
  private static func app() -> DoctorFacts.App {
    do {
      return .running(try ControlClient.request(nil))
    } catch ControlClient.Failure.notRunning {
      return .notRunning
    } catch {
      return .failed("\(error)")
    }
  }

  /// `RouteSocket` is `@EngineActor` and the console is synchronous: the table is read on the engine queue,
  /// entering isolation there as the socket's own Dispatch handlers do.
  private static func routingTable() -> RoutingTable {
    EngineActor.queue.sync { EngineActor.assumeIsolated { @EngineActor in RouteSocket().snapshot() } }
  }

  // The report.

  /// The text and the exit status: 0 when nothing is wrong, 1 when there is a warning.
  static func report(_ facts: DoctorFacts) -> (text: String, exitStatus: Int32) {
    var warnings: [String] = []
    if facts.helperPlist && !facts.helperSocket {
      warnings.append("helper plist present but the socket is missing (launchd did not load the helper)")
    }
    let app: String
    let running: Bool
    switch facts.app {
    case .running(let snapshot):
      running = true
      app = appSection(snapshot, warnings: &warnings)
    case .notRunning:
      running = false
      app = "App: not running"
    case .failed(let error):
      running = false
      app = "App: not answering: \(error)"
      warnings.append("the control socket did not answer: \(error)")
    }
    let routing = routingSection(facts.routes, appRunning: running)
    warnings += routing.warnings
    var sections = [installationSection(facts), app, routing.text]
    if !warnings.isEmpty { sections.append(warnings.map { "Warning: \($0)" }.joined(separator: "\n")) }
    return (sections.joined(separator: "\n\n"), warnings.isEmpty ? 0 : 1)
  }

  private static func installationSection(_ facts: DoctorFacts) -> String {
    [
      "Helper plist: \(present(facts.helperPlist))",
      "Helper binary: \(present(facts.helperBinary))",
      "Helper socket: \(present(facts.helperSocket))",
      "Login item: \(loginItem(facts.loginItem))",
    ].joined(separator: "\n")
  }

  private static func present(_ isPresent: Bool) -> String {
    isPresent ? "present" : "missing"
  }

  private static func loginItem(_ mechanism: LaunchAtLogin.Mechanism) -> String {
    switch mechanism {
    case .appService: "App Service"
    case .launchAgent: "LaunchAgent"
    case .off: "off"
    }
  }

  /// The running app: its state when the modes do not tell it, `snapshotReport`, then each link's reason.
  private static func appSection(_ snapshot: StatusSnapshot, warnings: inout [String]) -> String {
    var parts: [String] = []
    if snapshot.state == .off || snapshot.state == .starting { parts.append("State: \(text(snapshot.state))") }
    parts.append(snapshotReport(snapshot))
    if !snapshot.links.isEmpty {
      let reasons = snapshot.links.map { "  \($0.hardwarePort): \(text($0.reason, link: $0, among: snapshot.links))" }
      parts.append("Reasons: \(reasons.count)\n" + reasons.joined(separator: "\n"))
    }
    if case .helper(let problem) = snapshot.state {
      warnings.append("the app reports a helper problem: \(text(problem))")
    }
    return parts.joined(separator: "\n")
  }

  /// Helper, capture per family, links and their health. No addresses, no network names.
  static func snapshotReport(_ snapshot: StatusSnapshot) -> String {
    var lines = ["App: running", "Helper: \(helperLine(snapshot))"]
    if case .on(let v4, let v6) = snapshot.state {
      lines += ["IPv4: \(familyLine(v4))", "IPv6: \(familyLine(v6))"]
    }
    lines.append("Links: \(snapshot.links.count)")
    lines += snapshot.links.map { "  \($0.hardwarePort): \(text($0.role)), \(text($0.health))" }
    return lines.joined(separator: "\n")
  }

  private static func helperLine(_ snapshot: StatusSnapshot) -> String {
    if case .helper(let problem) = snapshot.state { return text(problem) }
    return snapshot.helperVersion.map { "installed, version \($0.major).\($0.minor)" } ?? "unknown"
  }

  private static func familyLine(_ mode: FamilyMode) -> String {
    switch mode {
    case .capturing: "capturing"
    case .waiting(.oneLink): "waiting: one link"
    case .waiting(.sameRouter): "waiting: same router"
    case .waiting(.noFamily): "waiting: no network"
    case .passThrough(.vpnOwnsDefault): "pass-through: VPN"
    case .passThrough(.routeCoversCapture): "pass-through: a foreign route covers a capture route"
    }
  }

  // Routing.

  /// How much of one family's capture set the table holds, and on which interfaces.
  struct CaptureRouteCounts: Equatable {
    /// Distinct capture routes present, of `total`.
    var present: Int
    var total: Int
    /// `utun*` interfaces carrying them, sorted.
    var adapters: [String]
    /// Any other interface carrying one (stale or foreign), sorted.
    var foreign: [String]
  }

  /// Ordinary routes only: the helper installs ordinary routes, a scoped copy captures nothing.
  static func captureRouteCounts(_ family: AddressFamily, in table: RoutingTable) -> CaptureRouteCounts {
    let wanted = Set(CaptureRoutes.routes(family))
    let hits = table.routes.filter { !$0.isScoped && wanted.contains($0.destination) }
    func names(utun: Bool) -> [String] {
      Array(Set(hits.map(\.interface.name).filter { $0.hasPrefix("utun") == utun })).sorted()
    }
    return CaptureRouteCounts(
      present: Set(hits.map(\.destination)).count, total: wanted.count, adapters: names(utun: true),
      foreign: names(utun: false))
  }

  private static func routingSection(_ table: RoutingTable, appRunning: Bool) -> (
    text: String, warnings: [String]
  ) {
    let v4 = captureRouteCounts(.v4, in: table)
    let v6 = captureRouteCounts(.v6, in: table)
    var warnings: [String] = []
    let foreign = Array(Set(v4.foreign + v6.foreign)).sorted()
    if !foreign.isEmpty {
      warnings.append("capture routes on \(foreign.joined(separator: ", ")): not a utun (stale or foreign)")
    }
    if !appRunning && v4.present + v6.present > 0 {
      warnings.append("capture routes present but the app is not running")
    }
    let lines = [
      captureLine("IPv4", v4), captureLine("IPv6", v6),
      "Default route IPv4: \(table.defaultRoute(.v4)?.interface.name ?? "none")",
      "Default route IPv6: \(table.defaultRoute(.v6)?.interface.name ?? "none")",
    ]
    return (lines.joined(separator: "\n"), warnings)
  }

  private static func captureLine(_ family: String, _ counts: CaptureRouteCounts) -> String {
    let interfaces = (counts.adapters + counts.foreign).sorted()
    return "\(family) capture routes: \(counts.present) of \(counts.total)"
      + (interfaces.isEmpty ? "" : " on " + interfaces.joined(separator: ", "))
  }
}
