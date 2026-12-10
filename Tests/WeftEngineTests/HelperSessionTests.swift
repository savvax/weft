import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftShared

/// The session's edge cases through the engine.
@Suite @EngineActor struct HelperSessionTests {
  let version = HelperVersion(major: 1, minor: 0)

  @Test func listenerFailureClosesTheSession() {
    let h = Harness()
    h.tcp.listenError = .system(errno: 48)
    h.open()
    #expect(h.engine.snapshot.state == .helper(.unavailable))
    #expect(h.helper.calls.last == .close && h.tcp.listening.isEmpty && h.tun.closed)
    h.tick(2)
    #expect(h.helper.beats == 0)
  }

  /// Seen on a real Mac: the adapter's IPv6 address is not accepted (EADDRNOTAVAIL). IPv4 works on; IPv6
  /// is not captured.
  @Test func ipv6ListenerFailureLeavesIPv4Working() {
    let h = Harness()
    h.tcp.listenErrorFor = (.v6, .system(errno: 49))
    h.open()
    #expect(h.helper.calls.last != .close && !h.tun.closed)
    #expect(h.tcp.listening.keys.allSatisfy { $0.family == .v4 } && h.tcp.listening.count == 1)
    h.tick(1)
    guard case .on(let v4, let v6) = h.engine.snapshot.state else {
      Issue.record("state \(h.engine.snapshot.state)")
      return
    }
    #expect(v4 == .capturing && v6 == .waiting(.noFamily))
  }

  @Test func unknownAddressPlanIsARefusal() {
    let h = Harness()
    h.engine.handle(.setEnabled(true))
    h.helper.emit(.opened(TunInfo(unit: 7, plan: 99, mtu: 1500), version: version, tun: h.tun))
    #expect(h.engine.snapshot.state == .helper(.unavailable))
    #expect(h.helper.calls.last == .close && h.tun.closed && h.tcp.listening.isEmpty)
  }

  @Test func enablingTwiceOpensOnce() {
    let h = Harness()
    h.engine.handle(.setEnabled(true))
    h.engine.handle(.setEnabled(true))
    #expect(h.helper.calls == [.open] && h.engine.snapshot.state == .starting)
  }

  @Test func disablingWhileStartingIgnoresTheLateAnswer() {
    let h = Harness()
    h.engine.handle(.setEnabled(true))
    h.engine.handle(.setEnabled(false))
    #expect(h.helper.calls == [.open, .close] && h.engine.snapshot.state == .off)
    h.helper.emit(.opened(TunInfo(unit: 7, plan: 0, mtu: 1500), version: version, tun: h.tun))
    #expect(h.helper.calls.last == .close && h.tun.closed && h.tcp.listening.isEmpty)
    #expect(h.engine.snapshot.state == .off)
    h.tick(2)
    #expect(h.helper.beats == 0)
  }

  @Test func lostAfterDisableChangesNothing() {
    let h = Harness()
    h.engine.handle(.setEnabled(true))
    h.engine.handle(.setEnabled(false))
    h.helper.emit(.lost)
    #expect(h.engine.snapshot.state == .off)
  }

  @Test func enablingAgainAfterAProblemOpensAgain() {
    let h = Harness()
    h.engine.handle(.setEnabled(true))
    h.helper.emit(.refused(.busy))
    h.engine.handle(.setEnabled(true))
    #expect(h.helper.calls == [.open, .open] && h.engine.snapshot.state == .starting)
    h.open()
    #expect(h.engine.snapshot.state == .on(v4: .capturing, v6: .waiting(.noFamily)))
  }

  /// Until the packet loop exists, what the adapter delivers is read and dropped.
  @Test func adapterPacketsAreDrainedForNow() {
    let h = Harness()
    h.open()
    h.tun.inject([1, 2, 3], [4])
    #expect(h.tun.inbox.isEmpty && h.tun.written.isEmpty)
  }

  /// Seen on a real Mac: the adapter's stream ended. The session closes as if lost, and the helper is told.
  @Test func endedAdapterClosesTheSession() {
    let h = Harness()
    h.capture()
    h.tun.end()
    #expect(h.tun.closed && h.tcp.listening.isEmpty && h.helper.calls.last == .close)
    #expect(h.engine.snapshot.state == .helper(.unavailable))
  }

  /// A review finding: a refusal with the session open (a failed `capture`) only forgot the session; the
  /// adapter stayed open with its read handler. Now it closes as on an ended adapter.
  @Test func refusalOfAnOpenSessionClosesTheAdapter() {
    let h = Harness()
    h.capture()
    h.helper.emit(.refused(.failed))
    #expect(h.tun.closed && h.tcp.listening.isEmpty && h.helper.calls.last == .close)
    #expect(h.engine.snapshot.state == .helper(.unavailable))
  }

  /// One signal reads a bounded batch, so a flood of packets cannot hold the engine queue.
  @Test func oneSignalReadsABoundedBatch() {
    let h = Harness()
    h.open()
    h.tun.inbox = Array(repeating: [0x45], count: 300)
    h.tun.onReadable?()
    #expect(h.tun.inbox.count == 300 - 256)
  }

  /// The app owns the adapter's descriptor alone, so a lost session
  /// closes the adapter together with the listeners.
  @Test func lostSessionClosesTheAdapter() {
    let h = Harness()
    h.capture()
    h.helper.emit(.lost)
    #expect(h.tun.closed && h.tun.onReadable == nil && h.tcp.listening.isEmpty)
    #expect(h.engine.snapshot.state == .helper(.unavailable))
  }
}
