import Foundation
import Testing
import WeftCore

@testable import Weft

/// The wire format of the control socket, and that nothing the client sends can crash or stall the app.
struct ControlProtocolTests {
  @Test func requestIsExactlyTheDocumentedJSON() throws {
    func json(_ command: UserCommand?) throws -> String {
      String(decoding: try ControlProtocol.encode(ControlRequest(command: command)), as: UTF8.self)
    }
    #expect(try json(nil) == #"{"command":null}"#)
    #expect(try json(.setEnabled(true)) == #"{"command":{"setEnabled":{"_0":true}}}"#)
    // Payload-less enum cases encode as `{"case":{}}`, unlabeled payloads as `_1` (Swift's synthesized Codable).
    let role = try json(.setRole(linkName: "en0", .reserve))
    #expect(role == #"{"command":{"setRole":{"_1":{"reserve":{}},"linkName":"en0"}}}"#)
  }

  @Test func everyCommandSurvivesTheRoundTrip() throws {
    let commands: [UserCommand?] = [
      nil, .setEnabled(false), .setRole(linkName: "en0", .reserve), .setRole(linkName: "en0", nil),
      .setManualCapacity(linkName: "en1", Rate.mbps(10, 2)), .setQuota(linkName: "en1", nil),
      .allowDuplicate(linkName: "en0", true), .removeRule(id: 7), .updateSettings(Settings()),
      .calibrate, .fetchDecisionLog, .installHelper, .uninstallHelper, .completeOnboarding,
    ]
    for command in commands {
      let line = try ControlProtocol.encode(ControlRequest(command: command))
      #expect(try ControlProtocol.decode(ControlRequest.self, from: line) == ControlRequest(command: command))
    }
  }

  @Test func aMissingCommandKeyMeansSnapshotOnly() throws {
    #expect(try ControlProtocol.decode(ControlRequest.self, from: Data("{}".utf8)) == ControlRequest(command: nil))
    let withNewline = Data(#"{"command":null}"#.utf8) + [0x0A]
    #expect(try ControlProtocol.decode(ControlRequest.self, from: withNewline) == ControlRequest(command: nil))
  }

  @Test func responseRoundTrip() throws {
    let snapshot = StatusSnapshot(
      state: .helper(.needsUpdate),
      links: [
        LinkStatus(
          name: "en0", hardwarePort: "Ethernet", kind: .ethernet, role: .active, health: .working,
          rate: .mbps(38, 2), share: 1, reason: .working)
      ], history: [1, 2.5], throughWeft: 0.5, helperVersion: HelperVersion(major: 1, minor: 0),
      onboardingDone: true)
    let line = try ControlProtocol.encode(ControlResponse(snapshot: snapshot))
    #expect(String(decoding: line, as: UTF8.self).hasPrefix(#"{"snapshot":{""#))
    #expect(line.firstIndex(of: 0x0A) == nil)  // one line
    #expect(try ControlProtocol.decode(ControlResponse.self, from: line) == ControlResponse(snapshot: snapshot))
    let error = Data(#"{"error":"boom"}"#.utf8)
    #expect(try ControlProtocol.encode(ControlResponse(error: "boom")) == error)
    #expect(try ControlProtocol.decode(ControlResponse.self, from: error) == ControlResponse(error: "boom"))
  }

  @Test func malformedAndOversizedRequestsBecomeErrorResponses() async {
    let handler: ControlSocket.Handler = { _ in .off }
    for garbage in [
      Data("not json".utf8), Data(#"{"command":"setEnabled"}"#.utf8), Data(#"{"command":7}"#.utf8), Data(),
    ] {
      let response = await ControlSocket.respond(to: garbage, handler: handler)
      #expect(response.snapshot == nil && response.error != nil)
    }
    let oversized = await ControlSocket.respond(
      to: Data(repeating: 0x20, count: ControlProtocol.maxRequestSize + 1), handler: handler)
    #expect(oversized == ControlResponse(error: "request too large"))
    // Exactly at the limit is still read and decoded (and fails here, being all spaces).
    let atLimit = await ControlSocket.respond(
      to: Data(repeating: 0x20, count: ControlProtocol.maxRequestSize), handler: handler)
    #expect(atLimit.error != nil && atLimit.error != "request too large")
  }

  @Test func aGoodRequestRunsTheHandlerWithTheDecodedCommand() async throws {
    let working = StatusSnapshot(state: .on(v4: .capturing, v6: .waiting(.noFamily)))
    let handler: ControlSocket.Handler = { $0 == .setEnabled(true) ? working : .off }
    let on = try ControlProtocol.encode(ControlRequest(command: .setEnabled(true)))
    #expect(await ControlSocket.respond(to: on + [0x0A], handler: handler) == ControlResponse(snapshot: working))
    let none = try ControlProtocol.encode(ControlRequest(command: nil))
    #expect(await ControlSocket.respond(to: none, handler: handler) == ControlResponse(snapshot: .off))
  }
}
