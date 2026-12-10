import AppKit
import SwiftUI
import WeftEngine
import WeftUI

/// The menu-bar app. The model comes from one factory so the composition root has one place.
struct WeftApp: App {
  /// Builds the engine and its services on the engine queue, synchronously: the first snapshot, with the
  /// persisted `onboardingDone`, is in the model before the first frame, and its first pass
  /// through `EngineBackend` applies the login item and the update check from the
  /// stored settings. The composition keeps the engine's services alive for the life of the process.
  static func makeModel() -> AppModel {
    let (composition, snapshot) = EngineActor.queue.sync {
      EngineActor.assumeIsolated {
        let composition = Composition(ports: makePorts())
        composition.start()
        composition.quitOnTermination()
        return (composition, composition.engine.snapshot)
      }
    }
    let backend = EngineBackend(engine: composition.engine, composition: composition)
    let model = AppModel(backend: backend)
    backend.connect(model: model)
    backend.receive(snapshot)
    return model
  }

  private let model = WeftApp.makeModel()

  /// A template image, so the menu bar tints it; when links are not combined it is drawn at 35 %
  /// opacity, the HIG's look for an inactive menu bar extra.
  static func icon(active: Bool) -> NSImage {
    let symbol = NSImage(systemSymbolName: "arrow.triangle.merge", accessibilityDescription: "Weft") ?? NSImage()
    let image = NSImage(size: symbol.size, flipped: false) { rect in
      symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: active ? 1 : 0.35)
      return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "Weft"
    return image
  }
  @Environment(\.openWindow) private var openWindow

  var body: some Scene {
    MenuBarExtra {
      MenuPanel(model: model, activate: { NSApp.activate() }, quit: { NSApp.terminate(nil) })
    } label: {
      Image(nsImage: Self.icon(active: MenuPanel.isCombining(model.snapshot.state)))
    }
    .menuBarExtraStyle(.window)
    // First run: opened when the scene appears and onboarding is not done. The composition root
    // must apply the persisted `onboardingDone` before the first frame, or the window opens on every launch.
    .onChange(of: model.snapshot.onboardingDone, initial: true) { _, done in
      if !done { openWindow(id: OnboardingView.windowID) }
    }
    Settings { SettingsView(model: model) }
    Window(OnboardingView.title, id: OnboardingView.windowID) { OnboardingView(model: model) }
  }
}
