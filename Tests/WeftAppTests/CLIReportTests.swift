import Testing
import WeftCore
import WeftUI

@testable import Weft

/// `weft status` and `weft doctor` are functions of the snapshot and reuse the window's texts.
struct CLIReportTests {
  private let ethernet = LinkStatus(
    name: "en0", hardwarePort: "Ethernet", kind: .ethernet, role: .active, health: .working,
    rate: .mbps(38, 2), share: 0.9, reason: .working)
  private let wifi = LinkStatus(
    name: "en1", hardwarePort: "Wi-Fi", kind: .wifi, role: .reserve, health: .noInternet,
    rate: .zero, share: 0, reason: .reserve)
  private var snapshot: StatusSnapshot {
    StatusSnapshot(
      state: .on(v4: .capturing, v6: .waiting(.oneLink)), links: [ethernet, wifi], total: .mbps(38, 2),
      helperVersion: HelperVersion(major: 1, minor: 2), onboardingDone: true)
  }

  @Test func statusIsTheStateLineThenOneLinePerLink() {
    let lines = CLI.statusReport(snapshot).split(separator: "\n").map(String.init)
    #expect(
      lines == [
        text(snapshot.state),
        text(ethernet, among: [ethernet, wifi]),
        text(wifi, among: [ethernet, wifi]),
      ])
    #expect(lines[1].hasPrefix("Ethernet, \(text(LinkRole.active)), \(rate(38e6)), "))
  }

  @Test func statusWithoutLinksIsJustTheState() {
    #expect(CLI.statusReport(.off) == text(AppState.off))
  }

  @Test func doctorShowsHelperFamiliesAndLinkHealth() {
    let lines = Doctor.snapshotReport(snapshot).split(separator: "\n").map(String.init)
    #expect(
      lines == [
        "App: running",
        "Helper: installed, version 1.2",
        "IPv4: capturing",
        "IPv6: waiting: one link",
        "Links: 2",
        "  Ethernet: \(text(LinkRole.active)), working",
        "  Wi-Fi: \(text(LinkRole.reserve)), no internet",
      ])
  }

  @Test func doctorShowsHelperProblemsAndPassThrough() {
    let vpn = StatusSnapshot(state: .on(v4: .passThrough(.vpnOwnsDefault), v6: .passThrough(.routeCoversCapture)))
    #expect(
      Doctor.snapshotReport(vpn).split(separator: "\n").map(String.init) == [
        "App: running", "Helper: unknown", "IPv4: pass-through: VPN",
        "IPv6: pass-through: a foreign route covers a capture route", "Links: 0",
      ])
    let missing = StatusSnapshot(state: .helper(.notInstalled))
    #expect(
      Doctor.snapshotReport(missing).split(separator: "\n").contains("Helper: \(text(HelperProblem.notInstalled))"))
  }

  @Test func doctorNeverShowsAddressesOrNetworkNames() {
    // Link rows carry the hardware port and two words only; interface names (`en0`) stay out too.
    let report = Doctor.snapshotReport(snapshot)
    #expect(!report.contains("en0") && !report.contains("en1"))
    #expect(!report.contains("192.168") && !report.contains("fd77"))
  }
}
