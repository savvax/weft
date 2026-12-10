import Testing
import WeftCore
import WeftEngine
import WeftFakes
import WeftUI

@testable import Weft

/// Regression: after Install / Update / Approve succeeds, the engine is asked to enable again while the
/// state is `.helper(_)`; otherwise "Done." sits under the button until the switch is flipped twice.
@MainActor struct EngineBackendInstallTests {
  /// A running engine whose helper refuses: the state the three buttons are pressed in.
  private static func blockedHelper() async -> (EngineBackend, AppModel, FakeHelper) {
    let helper = await FakeHelper()
    let engine = await Engine(
      ports: EnginePorts(
        helper: helper, routes: await FakeRoutes(), links: await FakeLinks(), tcp: await FakeTcp(),
        datagrams: await FakeDatagrams(), probe: await FakeProbe(), store: await FakeStore()),
      tuning: .standard, now: { .zero })
    await engine.start()  // wires the helper's events, as the composition root does
    let backend = EngineBackend(engine: engine)
    let model = AppModel(backend: backend)
    backend.connect(model: model)
    backend.send(.setEnabled(true))
    try? await Task.sleep(for: .milliseconds(100))  // the engine asks the helper first, as the real client does
    await helper.emit(.refused(.notInstalled))
    return (backend, model, helper)
  }

  /// How often the helper was asked for an adapter; the fake's `calls` themselves are not `Sendable`.
  private func opens(_ helper: FakeHelper) async -> Int {
    await Task { @EngineActor in helper.calls.filter { $0 == .open }.count }.value
  }

  @Test func aSuccessfulInstallEnablesAgainWhileTheHelperIsTheProblem() async throws {
    let (backend, model, helper) = await Self.blockedHelper()
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.snapshot.state == .helper(.notInstalled))
    #expect(await opens(helper) == 1)

    backend.installed(.success, installing: true)  // the installer's outcome, without the password dialog
    try await Task.sleep(for: .milliseconds(100))
    #expect(await opens(helper) == 2)
    #expect(model.snapshot.state == .starting)
    #expect(model.helperAction == .succeeded)
  }

  @Test func aRemovalOrAFailedInstallLeavesTheSwitchAlone() async throws {
    let (backend, model, helper) = await Self.blockedHelper()
    try await Task.sleep(for: .milliseconds(100))
    backend.installed(.success, installing: false)
    backend.installed(.cancelled, installing: true)
    backend.installed(.failed(exitCode: 1, stderr: "x"), installing: true)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await opens(helper) == 1)
    #expect(model.snapshot.state == .helper(.notInstalled))
    // The texts are localized; the shape of the failure line is what the model carries.
    guard case .failed(let line) = model.helperAction else {
      Issue.record("expected a failure")
      return
    }
    #expect(line.hasSuffix(": x"))
  }
}
