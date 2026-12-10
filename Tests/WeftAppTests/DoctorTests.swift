import Testing
import WeftCore
import WeftShared
import WeftUI

@testable import Weft

/// `weft doctor` is a pure function of `DoctorFacts`: sections of `Name: value` lines, warnings
/// last, and exit status 1 as soon as there is one.
struct DoctorTests {
  private let ethernet = LinkStatus(
    name: "en0", hardwarePort: "Ethernet", kind: .ethernet, role: .active, health: .working,
    rate: .mbps(38, 2), share: 0.9, reason: .working)
  private let wifi = LinkStatus(
    name: "en1", hardwarePort: "Wi-Fi", kind: .wifi, role: .reserve, health: .noInternet,
    rate: .zero, share: 0, reason: .reserve)
  private var capturing: StatusSnapshot {
    StatusSnapshot(
      state: .on(v4: .capturing, v6: .capturing), links: [ethernet, wifi], total: .mbps(38, 2),
      helperVersion: HelperVersion(major: 1, minor: 2), onboardingDone: true)
  }

  /// Every capture route on `utun7`; the default routes on the two links.
  private var complete: RoutingTable {
    RoutingTable(
      (CaptureRoutes.routes(.v4) + CaptureRoutes.routes(.v6)).map { route($0, "utun7") }
        + [route(CIDR(.v4(0), prefix: 0), "en0"), route(CIDR(.v6(0), prefix: 0), "en1")])
  }

  /// `complete` without the IPv6 default route and one IPv6 capture route, with a foreign copy of the
  /// first IPv4 capture route on `en0` and a scoped one on `utun9` (which must not count).
  private var partial: RoutingTable {
    let v6 = CaptureRoutes.routes(.v6)
    return RoutingTable(
      CaptureRoutes.routes(.v4).map { route($0, "utun7") } + [route(CaptureRoutes.routes(.v4)[0], "en0")]
        + v6.dropLast().map { route($0, "utun7") }
        + [Route(destination: v6[1], gateway: nil, interface: InterfaceID("utun9", index: 9), isScoped: true)]
        + [route(CIDR(.v4(0), prefix: 0), "en0")])
  }

  private var nothing: DoctorFacts {
    DoctorFacts(
      helperPlist: false, helperBinary: false, helperSocket: false, loginItem: .off, app: .notRunning,
      routes: RoutingTable([]))
  }

  private func installed(app: DoctorFacts.App, routes: RoutingTable, socket: Bool = true) -> DoctorFacts {
    DoctorFacts(
      helperPlist: true, helperBinary: true, helperSocket: socket, loginItem: .appService, app: app, routes: routes)
  }

  private func route(_ cidr: CIDR, _ interface: String) -> Route {
    Route(destination: cidr, gateway: nil, interface: InterfaceID(interface, index: 1))
  }

  /// Without the empty lines between sections.
  private func lines(_ report: (text: String, exitStatus: Int32)) -> [String] {
    report.text.split(separator: "\n").map(String.init)
  }

  @Test func nothingInstalledAppNotRunning() {
    let report = Doctor.report(nothing)
    #expect(report.exitStatus == 0)
    #expect(
      report.text == """
        Helper plist: missing
        Helper binary: missing
        Helper socket: missing
        Login item: off

        App: not running

        IPv4 capture routes: 0 of 118
        IPv6 capture routes: 0 of 2
        Default route IPv4: none
        Default route IPv6: none
        """
    )
  }

  @Test func installedRunningCapturingOnBothFamilies() {
    let report = Doctor.report(installed(app: .running(capturing), routes: complete))
    #expect(report.exitStatus == 0)
    let lines = lines(report)
    #expect(
      Array(lines.prefix(6)) == [
        "Helper plist: present", "Helper binary: present", "Helper socket: present", "Login item: App Service",
        "App: running", "Helper: installed, version 1.2",
      ])
    #expect(lines.contains("IPv4: capturing") && lines.contains("IPv6: capturing") && lines.contains("Links: 2"))
    #expect(lines.contains("  Ethernet: \(text(LinkRole.active)), working"))
    #expect(lines.contains("  Wi-Fi: \(text(LinkRole.reserve)), no internet"))
    // The reason carries the rate and the share, as in the window.
    let reason = text(LinkReason.working, link: ethernet, among: [ethernet, wifi])
    #expect(reason.contains("Mbit/s") && reason.contains("% of traffic"))
    #expect(
      lines.contains("Reasons: 2") && lines.contains("  Ethernet: \(reason)") && lines.contains("  Wi-Fi: reserve"))
    #expect(lines.contains("IPv4 capture routes: 118 of 118 on utun7"))
    #expect(lines.contains("IPv6 capture routes: 2 of 2 on utun7"))
    #expect(lines.contains("Default route IPv4: en0") && lines.contains("Default route IPv6: en1"))
    #expect(lines.last == "Default route IPv6: en1")
  }

  @Test func captureRoutesWithoutTheAppAreAWarning() {
    let report = Doctor.report(installed(app: .notRunning, routes: complete))
    #expect(report.exitStatus == 1)
    let lines = lines(report)
    #expect(lines.contains("App: not running") && lines.contains("IPv4 capture routes: 118 of 118 on utun7"))
    #expect(lines.last == "Warning: capture routes present but the app is not running")
    #expect(!lines.contains { $0.hasPrefix("Helper: ") })
  }

  @Test func staleRoutesMissingSocketAndHelperProblemAreWarnings() {
    let stale = Doctor.report(installed(app: .notRunning, routes: partial))
    #expect(stale.exitStatus == 1)
    let staleLines = lines(stale)
    #expect(
      Array(staleLines.suffix(2)) == [
        "Warning: capture routes on en0: not a utun (stale or foreign)",
        "Warning: capture routes present but the app is not running",
      ])
    #expect(
      staleLines.contains("IPv4 capture routes: 118 of 118 on en0, utun7")
        && staleLines.contains("IPv6 capture routes: 1 of 2 on utun7")
        && staleLines.contains("Default route IPv6: none"))

    let noSocket = Doctor.report(installed(app: .notRunning, routes: RoutingTable([]), socket: false))
    #expect(noSocket.exitStatus == 1)
    #expect(
      lines(noSocket).last
        == "Warning: helper plist present but the socket is missing (launchd did not load the helper)"
    )

    let problem = Doctor.report(
      installed(app: .running(StatusSnapshot(state: .helper(.needsUpdate))), routes: RoutingTable([])))
    #expect(problem.exitStatus == 1)
    let problemLines = lines(problem)
    #expect(problemLines.contains("Helper: \(text(HelperProblem.needsUpdate))"))
    #expect(problemLines.last == "Warning: the app reports a helper problem: \(text(HelperProblem.needsUpdate))")
  }

  @Test func appOffSaysSoAndASilentSocketIsAWarning() {
    let off = Doctor.report(installed(app: .running(.off), routes: RoutingTable([])))
    #expect(off.exitStatus == 0)
    let offLines = lines(off)
    #expect(offLines.contains("State: \(text(AppState.off))") && offLines.contains("Links: 0"))
    #expect(!offLines.contains { $0.hasPrefix("IPv4: ") || $0.hasPrefix("Reasons: ") })

    let silent = Doctor.report(installed(app: .failed("bad response"), routes: RoutingTable([])))
    #expect(silent.exitStatus == 1)
    let silentLines = lines(silent)
    #expect(silentLines.contains("App: not answering: bad response"))
    #expect(silentLines.last == "Warning: the control socket did not answer: bad response")
  }

  @Test func noAddressLikeTextInAnyCase() {
    let cases = [
      nothing,
      installed(app: .running(capturing), routes: complete),
      installed(app: .notRunning, routes: partial),
      installed(app: .running(StatusSnapshot(state: .helper(.notInstalled))), routes: RoutingTable([])),
      installed(app: .running(capturing), routes: complete, socket: false),
    ]
    for facts in cases {
      let report = Doctor.report(facts)
      #expect(report.text.firstRange(of: /\d+\.\d+\.\d+\.\d+/) == nil)
      #expect(!report.text.contains("192.168") && !report.text.contains("fd77"))
      // Interface names are fine; a link's name (`en0`, `en1`) never labels a line.
      #expect(!report.text.contains("  en0") && !report.text.contains("  en1"))
    }
  }

  @Test func captureRouteCountsOnASyntheticTable() {
    #expect(
      Doctor.captureRouteCounts(.v4, in: partial)
        == Doctor.CaptureRouteCounts(present: 118, total: 118, adapters: ["utun7"], foreign: ["en0"]))
    #expect(
      Doctor.captureRouteCounts(.v6, in: partial)
        == Doctor.CaptureRouteCounts(present: 1, total: 2, adapters: ["utun7"], foreign: []))
    #expect(
      Doctor.captureRouteCounts(.v6, in: complete)
        == Doctor.CaptureRouteCounts(present: 2, total: 2, adapters: ["utun7"], foreign: []))
    #expect(
      Doctor.captureRouteCounts(.v4, in: RoutingTable([]))
        == Doctor.CaptureRouteCounts(present: 0, total: 118, adapters: [], foreign: []))
  }
}
