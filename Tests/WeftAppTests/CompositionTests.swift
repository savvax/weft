import Foundation
import Testing
import WeftCore
import WeftEngine

@testable import Weft

/// The real client's answer on a machine without the helper, on demand: a port never calls its handler
/// from inside a command. The other silent ports are `EngineBackendTests`'; `WeftFakes` is not linked
/// into this target.
@EngineActor final class RefusingHelper: HelperPort {
  var onEvent: (@EngineActor (HelperEvent) -> Void)?
  func open() {}
  func setCapture(v4: Bool, v6: Bool) {}
  func beat() {}
  func close() {}
  func refuse() { onEvent?(.refused(.notInstalled)) }
}

/// One stored state, as read from disk; saves are dropped.
@EngineActor final class OneStore: StorePort {
  let state: PersistentState
  init(_ state: PersistentState) { self.state = state }
  func load() -> PersistentState { state }
  func save(_ state: PersistentState) {}
}

struct CompositionTests {
  /// Short: a Unix socket path is limited to 104 bytes, and the temporary directory is already long.
  private func makeDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("weft-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  /// The construction the app uses, with silent ports: the engine starts inside (the stored state is in
  /// the first snapshot, the helper port is wired), a console request is served and counted, and `stop()`
  /// ends the session without touching the stored "enabled".
  @Test @EngineActor func buildsStartsServesAndStops() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let helper = RefusingHelper()
    var stored = PersistentState()
    stored.onboardingDone = true
    let composition = Composition(
      ports: EnginePorts(
        helper: helper, routes: SilentRoutes(), links: SilentLinks(), tcp: SilentTcp(),
        datagrams: SilentDatagrams(), probe: SilentProbe(), store: OneStore(stored)))
    let engine = composition.engine
    let first = engine.snapshot
    #expect(first.onboardingDone, "the first snapshot comes after start()")
    #expect(first.state == .off)

    engine.handle(.setEnabled(true))
    #expect(engine.snapshot.state == .starting)
    helper.refuse()
    #expect(engine.snapshot.state == .helper(.notInstalled))

    let path = ControlProtocol.socketURL(in: directory).path
    composition.start(controlPath: path)
    // Off this actor: the request blocks its thread until the server answers, and the server hops here.
    let answer = try await Task.detached { try ControlClient.request(nil, path: path) }.value
    #expect(answer.state == .helper(.notInstalled))
    #expect(!composition.listening, "the request was a listener only while it ran")

    composition.stop()
    #expect(engine.snapshot.state == .off)
  }
}
