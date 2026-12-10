import Darwin
import Foundation
import Testing
import WeftCore
import WeftEngine
import WeftShared
import os

@testable import WeftSystem

/// `HelperClient` against `FakeHelper` over a real Unix socket in a temporary directory: no root, no
/// launchd, no Login Items (the `SMAppService` branch has no test).
@Suite @EngineActor struct HelperClientTests {
  private let info = TunInfo(unit: 3, plan: 0, mtu: 9000)
  private let version = HelperVersion(major: HelperProtocol.major, minor: HelperProtocol.minor)
  private let v4: [UInt8] = [0x45, 0, 0, 40, 1, 2, 3, 4]

  private func recording(_ fake: FakeHelper) -> RecordingHelper {
    RecordingHelper(HelperClient(socketPath: fake.path, plistPath: fake.plistPath))
  }

  private func openedFake() throws -> FakeHelper {
    let info = info
    return try FakeHelper { command in
      switch command {
      case .open: .answer(HelperResponse(status: .ok, tun: info))
      case .capture(let v4, let v6): .answer(HelperResponse(status: .ok, capturedV4: v4, capturedV6: v6))
      case .beat, .close: .answer(HelperResponse(status: .ok))
      }
    }
  }

  @Test func openCaptureBeatClose() async throws {
    let fake = try openedFake()
    let helper = recording(fake)
    // No session yet: ignored, nothing reaches the helper.
    helper.port.setCapture(v4: true, v6: true)
    helper.port.beat()
    helper.port.open()
    try await waitUntil("opened") { helper.opened != nil }
    let (opened, openedVersion, tun) = try #require(helper.opened)
    #expect(opened == info && openedVersion == version)
    // The adapter works: the kernel side writes a packet with the utun header.
    let kernel = try #require(fake.tunPeer)
    let packet = [0, 0, 0, 2] + v4
    try #require(packet.withUnsafeBufferPointer { send(kernel, $0.baseAddress, $0.count, 0) } == packet.count)
    var buffer = [UInt8](repeating: 0, count: 1500)
    let length = tun.read(into: &buffer)
    #expect(length == v4.count && buffer[0..<v4.count].elementsEqual(v4))
    tun.close()

    helper.port.setCapture(v4: true, v6: false)
    try await waitUntil("captureSet") { !helper.captures.isEmpty }
    let capture = try #require(helper.captures.first)
    #expect(capture.v4 && !capture.v6 && helper.captures.count == 1)
    helper.port.beat()
    helper.port.close()
    try await waitUntil("the close request") { fake.requests.last == .close }
    try await Task.sleep(for: .milliseconds(200))
    // A beat has no event, nothing follows a deliberate close, and the calls before `open` never left.
    #expect(helper.events.count == 2 && helper.lost == 0)
    #expect(fake.requests == [.open, .capture(v4: true, v6: false), .beat, .close])
  }

  /// The helper echoes its flags in every beat. When its watchdog took the routes
  /// without a reply (a stalled app, a sleep), the next beat's flags differ from the last `.captureSet` and
  /// the client reports them, so the engine asks the routes back; a beat that confirms them is no news.
  @Test func beatWithMovedFlagsIsACaptureSet() async throws {
    let info = info
    // What the fake holds in the kernel; the test flips it as the watchdog would.
    let installed = OSAllocatedUnfairLock(initialState: (v4: false, v6: false))
    let fake = try FakeHelper { command in
      switch command {
      case .open:
        return .answer(HelperResponse(status: .ok, tun: info))
      case .capture(let v4, let v6):
        installed.withLock { $0 = (v4, v6) }
        return .answer(HelperResponse(status: .ok, capturedV4: v4, capturedV6: v6))
      case .beat:
        let (v4, v6) = installed.withLock { $0 }
        return .answer(HelperResponse(status: .ok, capturedV4: v4, capturedV6: v6))
      case .close:
        return .answer(HelperResponse(status: .ok))
      }
    }
    let helper = recording(fake)
    helper.port.open()
    try await waitUntil("opened") { helper.opened != nil }
    // Nothing is installed and nothing was asked for: the beat's empty flags are no news.
    helper.port.beat()
    try await waitUntil("the beat is read") { fake.requests.last == .beat }
    try await Task.sleep(for: .milliseconds(100))
    #expect(helper.captures.isEmpty)
    helper.port.setCapture(v4: true, v6: true)
    try await waitUntil("captureSet") { helper.captures.count == 1 }
    // Still installed: the beat is silent.
    helper.port.beat()
    try await waitUntil("the beat is read") { fake.requests.last == .beat }
    try await Task.sleep(for: .milliseconds(100))
    #expect(helper.captures.count == 1 && helper.captures[0].v4 && helper.captures[0].v6)
    // The watchdog took the routes: one report, not one per beat.
    installed.withLock { $0 = (false, false) }
    helper.port.beat()
    try await waitUntil("the loss is reported") { helper.captures.count == 2 }
    #expect(!helper.captures[1].v4 && !helper.captures[1].v6)
    helper.port.beat()
    try await Task.sleep(for: .milliseconds(100))
    #expect(helper.captures.count == 2)
    // The engine asks again; the answer is what the next beat is compared with.
    installed.withLock { $0 = (true, true) }
    helper.port.setCapture(v4: true, v6: true)
    try await waitUntil("captureSet") { helper.captures.count == 3 }
    helper.port.beat()
    try await Task.sleep(for: .milliseconds(100))
    #expect(helper.captures.count == 3 && helper.events.count == 4)
  }

  @Test(
    arguments: zip(
      [HelperStatus.busy, .clientRejected, .failed, .badRequest, .ok],
      [HelperRefusal.busy, .clientRejected, .failed, .failed, .failed]))
  func refusalToOpen(_ status: HelperStatus, _ expected: HelperRefusal) async throws {
    let info = info
    // `.ok` without a descriptor is as unusable as a failure (the last column).
    let fake = try FakeHelper { _ in
      .answer(HelperResponse(status: status, tun: status == .ok ? info : nil), descriptor: false)
    }
    let helper = recording(fake)
    helper.port.open()
    try await waitUntil("the refusal") { !helper.refusals.isEmpty }
    try await Task.sleep(for: .milliseconds(100))
    #expect(helper.refusals == [expected] && helper.events.count == 1)
  }

  @Test func versionMismatchReleasesTheAdapter() async throws {
    let info = info
    let fake = try FakeHelper { _ in .answer(HelperResponse(status: .ok, major: 2, minor: 3, tun: info)) }
    let helper = recording(fake)
    helper.port.open()
    try await waitUntil("the refusal") { !helper.refusals.isEmpty }
    #expect(helper.refusals == [.versionMismatch(major: 2, minor: 3)])
    // The adapter a mismatched helper sent is closed by the client, not leaked: once the helper drops its
    // own copy too, the kernel end is the only one left and reports a closed peer.
    let kernel = try #require(fake.tunPeer)
    fake.releaseAdapter()
    try await waitUntil("the adapter is released") { peerClosed(kernel) }
    try await Task.sleep(for: .milliseconds(200))
    // The client closed the connection itself: no `.lost` follows.
    #expect(helper.events.count == 1)
  }

  @Test func hangUpIsLostOnceThenANewSessionStarts() async throws {
    let info = info
    let fake = try FakeHelper { command in
      switch command {
      case .open: .answer(HelperResponse(status: .ok, tun: info))
      case .beat: .hangUp
      default: .answer(HelperResponse(status: .ok))
      }
    }
    let helper = recording(fake)
    helper.port.open()
    try await waitUntil("opened") { helper.opened != nil }
    let (_, _, first) = try #require(helper.opened)
    helper.port.beat()
    try await waitUntil("lost") { helper.lost > 0 }
    try await Task.sleep(for: .milliseconds(300))
    #expect(helper.lost == 1 && helper.events.count == 2)
    // After `.lost` the adapter is the engine's to close; here the test plays engine.
    first.close()
    helper.port.open()
    try await waitUntil("opened again") { helper.events.count == 3 }
    let (_, _, second) = try #require(helper.opened)
    #expect(second !== first)
    helper.port.close()
    try await waitUntil("the close request") { fake.requests.last == .close }
    second.close()
  }

  @Test func closeOnAFailingSocketIsSilent() async throws {
    let info = info
    let fake = try FakeHelper { command in
      command == .close ? .hangUp : .answer(HelperResponse(status: .ok, tun: info))
    }
    let helper = recording(fake)
    helper.port.open()
    try await waitUntil("opened") { helper.opened != nil }
    helper.port.close()
    try await waitUntil("the close request") { fake.requests.last == .close }
    try await Task.sleep(for: .milliseconds(200))
    // The helper hung up instead of answering: still no `.lost` after a deliberate close.
    #expect(helper.events.count == 1 && helper.lost == 0)
  }

  @Test func garbageIsLost() async throws {
    let fake = try FakeHelper { _ in .garbage }
    let helper = recording(fake)
    helper.port.open()
    try await waitUntil("lost") { helper.lost > 0 }
    try await Task.sleep(for: .milliseconds(200))
    #expect(helper.lost == 1 && helper.events.count == 1)
  }

  @Test func missingSocketAndPlistIsNotInstalled() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "weft-h-\(UUID().uuidString.prefix(8))", isDirectory: true)
    let helper = RecordingHelper(
      HelperClient(
        socketPath: directory.appendingPathComponent("none.sock").path,
        plistPath: directory.appendingPathComponent("none.plist").path))
    helper.port.open()
    try await waitUntil("the refusal") { !helper.refusals.isEmpty }
    #expect(helper.refusals == [.notInstalled])
  }

  @Test func forbiddenSocketIsClientRejected() async throws {
    let fake = try FakeHelper { _ in .hangUp }
    try #require(chmod(fake.path, 0o000) == 0)
    let helper = recording(fake)
    helper.port.open()
    try await waitUntil("the refusal") { !helper.refusals.isEmpty }
    #expect(helper.refusals == [.clientRejected])
  }
}

/// A `HelperClient` that records every event it reports.
@EngineActor private final class RecordingHelper {
  let port: HelperClient
  var events: [HelperEvent] = []

  init(_ port: HelperClient) {
    self.port = port
    port.onEvent = { [unowned self] in self.events.append($0) }
  }

  /// The latest `.opened`.
  var opened: (TunInfo, HelperVersion, any TunPort)? {
    var found: (TunInfo, HelperVersion, any TunPort)?
    for case .opened(let info, let version, let tun) in events { found = (info, version, tun) }
    return found
  }

  var captures: [(v4: Bool, v6: Bool)] {
    var found: [(v4: Bool, v6: Bool)] = []
    for case .captureSet(let v4, let v6) in events { found.append((v4, v6)) }
    return found
  }

  var refusals: [HelperRefusal] {
    events.compactMap { if case .refused(let refusal) = $0 { refusal } else { nil } }
  }

  var lost: Int {
    events.filter {
      if case .lost = $0 { true } else { false }
    }.count
  }
}
