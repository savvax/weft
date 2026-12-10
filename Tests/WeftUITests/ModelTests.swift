import Testing
import WeftCore

@testable import WeftUI

@MainActor final class SpyBackend: Backend {
  var sent: [UserCommand] = []
  var listening: [Bool] = []
  func send(_ command: UserCommand) { sent.append(command) }
  func setListening(_ on: Bool) { listening.append(on) }
}

@Suite @MainActor struct ModelTests {
  @Test func toggleFollowsState() {
    let b = SpyBackend()
    let m = AppModel(backend: b)
    m.toggle()
    m.apply(StatusSnapshot(state: .on(v4: .capturing, v6: .waiting(.noFamily))))
    m.toggle()
    m.apply(StatusSnapshot(state: .helper(.notInstalled)))
    m.toggle()
    #expect(b.sent == [.setEnabled(true), .setEnabled(false), .setEnabled(false)])
  }

  /// Turning off under load asks first; nothing is sent until the dialog is answered.
  @Test func turningOffUnderLoadAsksFirst() {
    let b = SpyBackend()
    let m = AppModel(backend: b)
    var busy = StatusSnapshot(state: .on(v4: .capturing, v6: .waiting(.noFamily)))
    busy.counters.tcpFlows = 2
    busy.counters.udpSessions = 1
    m.apply(busy)
    m.toggle()
    #expect(b.sent.isEmpty)
    #expect(m.interrupting == 3)
    m.toggle()  // the dialog is still up: nothing is sent, nothing is asked twice
    #expect(b.sent.isEmpty)
    m.cancelOff()
    #expect(b.sent.isEmpty && m.interrupting == nil)
    m.toggle()
    m.confirmOff()
    #expect(b.sent == [.setEnabled(false)] && m.interrupting == nil)
    // No managed flows, or already off: the switch acts at once.
    m.apply(StatusSnapshot(state: .on(v4: .capturing, v6: .waiting(.noFamily))))
    m.toggle()
    m.apply(StatusSnapshot.off)
    m.toggle()
    #expect(b.sent == [.setEnabled(false), .setEnabled(false), .setEnabled(true)])
  }

  /// A review finding: the log comes in one snapshot only, and the next second's snapshot wiped the table.
  /// The model keeps the last log until another one comes.
  @Test func decisionLogOutlivesTheNextSnapshot() {
    let m = AppModel(backend: SpyBackend())
    var answer = StatusSnapshot(state: .off)
    answer.decisionLog = []
    m.apply(answer)
    m.apply(StatusSnapshot(state: .off))
    #expect(m.decisionLog == [])
  }

  @Test func offMessageCarriesTheCount() {
    #expect(MenuPanel.offMessage(3).contains("3"))
    #expect(!MenuPanel.offMessage(3).contains("%"))
  }

  @Test func windowVisibilitySwitchesListening() {
    let b = SpyBackend()
    let m = AppModel(backend: b)
    m.windowShown()
    m.windowHidden()
    #expect(b.listening == [true, false])
    #expect(b.sent.isEmpty)
  }

  @Test func eachIntentSendsExactlyItsCommand() {
    let b = SpyBackend()
    let m = AppModel(backend: b)
    m.installHelper()
    #expect(b.sent == [.installHelper])
    b.sent = []
    m.uninstallHelper()
    #expect(b.sent == [.uninstallHelper])
    b.sent = []
    m.setRole(linkName: "en0", .reserve)
    #expect(b.sent == [.setRole(linkName: "en0", .reserve)])
    b.sent = []
    m.setRole(linkName: "en0", nil)
    #expect(b.sent == [.setRole(linkName: "en0", nil)])
    #expect(b.listening.isEmpty)
  }

  @Test func previewBackendRecordsEverything() {
    let b = PreviewBackend()
    let m = AppModel(backend: b)
    m.apply(PreviewBackend.working)
    m.windowShown()
    m.toggle()
    #expect(b.sent == [.setEnabled(false)])
    #expect(b.listening == [true])
    #expect(m.snapshot.links.count == 2)
    #expect(m.snapshot.history.count == Tuning.standard.chartSeconds)
  }
}

/// Every state has its own text.
struct TextTests {
  @Test func everyStateHasDistinctText() {
    let states: [AppState] = [
      .off, .starting, .helper(.notInstalled), .helper(.needsUpdate), .helper(.needsApproval),
      .helper(.disabledInSettings), .helper(.unavailable),
      .on(v4: .capturing, v6: .waiting(.noFamily)), .on(v4: .waiting(.oneLink), v6: .waiting(.noFamily)),
      .on(v4: .waiting(.sameRouter), v6: .waiting(.noFamily)),
      .on(v4: .passThrough(.vpnOwnsDefault), v6: .waiting(.noFamily)),
    ]
    let texts = states.map(text)
    #expect(texts.allSatisfy { !$0.isEmpty })
    #expect(Set(texts).count == texts.count)
    // A missing key would come back as the key itself and still be distinct: prove the bundle loaded.
    #expect(text(AppState.off) == "Off")
  }

  @Test func onStateFollowsTheTable() {
    // Capturing anywhere wins, then pass-through, then the v4 waiting reason.
    let working = text(.on(v4: .capturing, v6: .waiting(.noFamily)))
    #expect(text(.on(v4: .waiting(.oneLink), v6: .capturing)) == working)
    let vpn = text(.on(v4: .passThrough(.vpnOwnsDefault), v6: .waiting(.noFamily)))
    #expect(text(.on(v4: .waiting(.oneLink), v6: .passThrough(.routeCoversCapture))) == vpn)
    let oneLink = text(.on(v4: .waiting(.oneLink), v6: .waiting(.noFamily)))
    #expect(text(.on(v4: .waiting(.oneLink), v6: .waiting(.sameRouter))) == oneLink)
  }

  @Test func everyLinkReasonHasDistinctText() {
    let reasons: [LinkReason] = [
      .working, .idleFastNotSaturated, .sameRouter(as: "Ethernet"), .pausedVPN, .reserve, .quotaExhausted, .off,
      .checking, .noInternet, .captivePortal, .noRoute, .notAggregating,
    ]
    let lines = reasons.map { text($0, link: PreviewBackend.wifi, among: PreviewBackend.working.links) }
    #expect(lines.allSatisfy { !$0.isEmpty })
    #expect(Set(lines).count == lines.count)
  }

  @Test func workingLineCarriesRateAndShare() {
    let wifi = PreviewBackend.wifi
    let line = text(.working, link: wifi, among: [wifi])
    #expect(line.contains(rate(wifi.rate.down)))
    #expect(line.contains("11%"))
    #expect(text(.sameRouter(as: "Ethernet"), link: wifi, among: [wifi]).contains("Ethernet"))
  }

  @Test func rowLabelCombinesNameRoleRateReason() {
    let wifi = PreviewBackend.wifi
    let label = text(wifi, among: [wifi])
    #expect(label.hasPrefix("Wi-Fi, \(text(LinkRole.overflow)), \(rate(wifi.rate.down)), "))
    #expect(label.hasSuffix(text(.working, link: wifi, among: [wifi])))
  }

  @Test func rolesAndKindsHaveDistinctText() {
    let roles = LinkRole.allCases.map(text)
    #expect(roles.allSatisfy { !$0.isEmpty })
    #expect(Set(roles).count == roles.count)
    let kinds: [LinkKind] = [.ethernet, .wifi, .tether, .other]
    let kindTexts = kinds.map(text)
    #expect(kindTexts.allSatisfy { !$0.isEmpty })
    #expect(Set(kindTexts).count == kindTexts.count)
  }
}

/// Rates and shares. The test run's decimal mark is unknown: a comma is read as a point.
struct FormatTests {
  private func expectRate(_ bits: Double, _ number: String, _ unit: String) {
    let actual = rate(bits).replacingOccurrences(of: ",", with: ".")
    #expect(actual == "\(number) \(unit)", "got \(actual)")
  }

  @Test func rates() {
    expectRate(0, "0", "kbit/s")
    expectRate(950_000, "950", "kbit/s")
    expectRate(4_200_000, "4.2", "Mbit/s")
    expectRate(38_000_000, "38", "Mbit/s")
    expectRate(332_400_000, "332", "Mbit/s")
    expectRate(1_500_000_000, "1.5", "Gbit/s")
  }

  @Test func shares() {
    #expect(share(0) == "0%")
    #expect(share(0.11) == "11%")
    #expect(share(1) == "100%")
    #expect(share(0.115) == "12%")
  }
}
