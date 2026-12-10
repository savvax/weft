import Darwin
import Foundation
import Testing
import WeftCore

@testable import Weft

actor CommandLog {
  var commands: [UserCommand?] = []
  func append(_ command: UserCommand?) { commands.append(command) }
}

/// The app's server and the console's client against each other, in a temporary directory.
struct ControlSocketTests {
  private static let working = StatusSnapshot(
    state: .on(v4: .capturing, v6: .waiting(.noFamily)),
    links: [
      LinkStatus(
        name: "en0", hardwarePort: "Ethernet", kind: .ethernet, role: .active, health: .working,
        rate: .mbps(38, 2), share: 0.9, reason: .working)
    ],
    total: .mbps(38, 2), history: [1, 2, 3], throughWeft: 0.9, helperVersion: HelperVersion(major: 1, minor: 0),
    onboardingDone: true)

  /// Short: a Unix socket path is limited to 104 bytes, and the temporary directory is already long.
  private func makeDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "weft-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func permissions(of path: String) throws -> Int {
    try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int ?? 0
  }

  @Test func consoleReceivesSnapshotsAndItsCommandsArrive() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = ControlProtocol.socketURL(in: directory).path
    // Whatever a crashed app left behind is replaced.
    try Data("stale".utf8).write(to: URL(fileURLWithPath: path))
    let log = CommandLog()
    let socket = ControlSocket(path: path) { command in
      await log.append(command)
      return command == .setEnabled(true) ? Self.working : .off
    }
    try socket.start()
    defer { socket.stop() }

    #expect(try ControlClient.request(nil, path: path) == .off)
    // One request per connection: the second one opens a new connection.
    #expect(try ControlClient.request(.setEnabled(true), path: path) == Self.working)
    #expect(try ControlClient.request(.setEnabled(false), path: path) == .off)
    #expect(await log.commands == [nil, .setEnabled(true), .setEnabled(false)])
    #expect(try permissions(of: path) == 0o600)
  }

  /// A review finding: a second app unlinked the first one's live socket and took the console. A live
  /// socket is now left to its owner; a stale file is still replaced (see above).
  @Test func aLiveSocketIsNotTaken() throws {
    // The probe connects and closes at once; the server's answer can then meet a socket that refused
    // SO_NOSIGPIPE. The app ignores SIGPIPE from its first line (main.swift); this process must too.
    signal(SIGPIPE, SIG_IGN)
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = ControlProtocol.socketURL(in: directory).path
    let first = ControlSocket(path: path) { _ in .off }
    try first.start()
    #expect(ControlSocket.isLive(path))
    #expect(throws: ControlSocket.Failure.self) { try ControlSocket(path: path) { _ in .off }.start() }
    #expect(try ControlClient.request(nil, path: path) == .off)
    first.stop()
    #expect(!ControlSocket.isLive(path))
  }

  @Test func notRunningThenDirectoryIsCreatedPrivate() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let nested = directory.appendingPathComponent("a/b", isDirectory: true)
    let path = ControlProtocol.socketURL(in: nested).path
    #expect(throws: ControlClient.Failure.notRunning) { try ControlClient.request(nil, path: path) }

    let socket = ControlSocket(path: path) { _ in .off }
    try socket.start()
    defer { socket.stop() }
    #expect(try permissions(of: nested.path) == 0o700)
    #expect(try ControlClient.request(nil, path: path) == .off)
  }
}
