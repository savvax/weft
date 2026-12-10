import Darwin
import Testing
import WeftCore
import WeftEngine
import WeftShared
import WeftUI

@testable import Weft

// Silent ports: `WeftFakes` is not a dependency of this target, and the engine does nothing with them yet.
@EngineActor final class SilentHelper: HelperPort {
  var onEvent: (@EngineActor (HelperEvent) -> Void)?
  func open() {}
  func setCapture(v4: Bool, v6: Bool) {}
  func beat() {}
  func close() {}
}

@EngineActor final class SilentRoutes: RoutesPort {
  var onChange: (@EngineActor () -> Void)?
  func snapshot() -> RoutingTable { RoutingTable([]) }
}

@EngineActor final class SilentLinks: LinksPort {
  var onChange: (@EngineActor () -> Void)?
  func current() -> [LinkFacts] { [] }
  func counters() -> [String: ByteCounts] { [:] }
}

@EngineActor final class SilentTcp: TcpPort {
  var onEvent: (@EngineActor (TcpEvent) -> Void)?
  func listen(on address: IPAddress) throws(SocketError) -> UInt16 { 0 }
  func dial(_ id: FlowID, to destination: Endpoint, via interface: InterfaceID, options: DialOptions) {}
  func cancel(_ id: FlowID) {}
  func stopListening() {}
}

@EngineActor final class SilentDatagrams: DatagramsPort {
  func open(_ kind: DatagramKind, family: AddressFamily, via interface: InterfaceID) throws(SocketError)
    -> any DatagramSocket
  {
    throw .system(errno: ENOTSUP)
  }
}

@EngineActor final class SilentProbe: ProbePort {
  var onResult: (@EngineActor (LinkID, ProbeOutcome) -> Void)?
  func probe(_ link: LinkID) {}
}

@EngineActor final class SilentStore: StorePort {
  func load() -> PersistentState { PersistentState() }
  func save(_ state: PersistentState) {}
}

@MainActor struct EngineBackendTests {
  private static let everyCommand: [UserCommand] = [
    .setEnabled(true), .setRole(linkName: "en0", .reserve), .calibrate, .fetchDecisionLog,
    .installHelper, .uninstallHelper, .completeOnboarding,
  ]

  @Test func withoutEngineEveryCommandIsHarmless() {
    let backend = EngineBackend(engine: nil)
    let model = AppModel(backend: backend)
    backend.connect(model: model)
    for command in Self.everyCommand { backend.send(command) }
    backend.setListening(true)
    #expect(model.snapshot == .off)
  }

  @Test func connectWiresEngineSnapshotsToTheModel() async throws {
    let engine = await Engine(
      ports: EnginePorts(
        helper: SilentHelper(), routes: SilentRoutes(), links: SilentLinks(), tcp: SilentTcp(),
        datagrams: SilentDatagrams(), probe: SilentProbe(), store: SilentStore()),
      tuning: .standard, now: processClock())
    let backend = EngineBackend(engine: engine)
    let model = AppModel(backend: backend)
    backend.connect(model: model)
    backend.send(.setEnabled(true))
    backend.setListening(true)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await engine.onSnapshot != nil)

    let snapshot = StatusSnapshot(state: .helper(.notInstalled))
    await engine.onSnapshot?(snapshot)
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.snapshot == snapshot)
  }
}
