import Testing
import WeftCore

@testable import WeftUI

/// The model shows what the installer is doing, and a failure is one short line.
@Suite @MainActor struct HelperActionTests {
  @Test func installAndUninstallSetTheirStateBeforeSending() {
    let b = PreviewBackend()
    let m = AppModel(backend: b)
    #expect(m.helperAction == nil)
    m.installHelper()
    #expect(m.helperAction == .installing)
    #expect(b.sent == [.installHelper])
    m.helperActionChanged(.succeeded)
    #expect(m.helperAction == .succeeded)
    m.uninstallHelper()
    #expect(m.helperAction == .uninstalling)
    #expect(b.sent == [.installHelper, .uninstallHelper])
    m.helperActionChanged(.failed("x"))
    #expect(m.helperAction == .failed("x"))
    m.helperActionChanged(.cancelled)
    #expect(m.helperAction == .cancelled)
    #expect(m.helperAction?.isRunning == false)
    #expect(HelperAction.installing.isRunning)
    #expect(HelperAction.uninstalling.isRunning)
  }

  /// The run's language is unknown: the head is looked up the same way the code does it.
  private func head(_ exitCode: Int) -> String {
    String(localized: "helper.action.failed", defaultValue: "Failed, exit code \(exitCode)", bundle: .module)
  }

  /// The line of a `.failed` action, nil for any other outcome.
  private func failureText(_ action: HelperAction) -> String? {
    if case .failed(let text) = action { text } else { nil }
  }

  @Test func failureIsTheExitCodeAndTheLastNonEmptyStderrLine() {
    #expect(HelperAction.failure(exitCode: 1, stderr: "") == .failed(head(1)))
    #expect(HelperAction.failure(exitCode: 1, stderr: " \n\n") == .failed(head(1)))
    let text = failureText(HelperAction.failure(exitCode: 1, stderr: "first\nsecond\n   \nlast line\n"))
    #expect(text?.hasPrefix(head(1) + ": ") == true)
    #expect(text?.hasSuffix("last line") == true)
    #expect(text?.contains("second") == false)
  }

  @Test func failureTextIsAtMost200Characters() throws {
    let long = failureText(HelperAction.failure(exitCode: 127, stderr: String(repeating: "y", count: 300)))
    let text = try #require(long)
    #expect(text.count == 200)
    #expect(text.hasPrefix(head(127) + ": "))
    let many = HelperAction.failure(exitCode: 127, stderr: String(repeating: "line\n", count: 100))
    #expect(try #require(failureText(many)).count <= 200)
  }
}
