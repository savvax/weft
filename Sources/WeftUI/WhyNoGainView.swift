import SwiftUI
import WeftCore

/// "Why no gain?" in the diagnostics tab: one sentence per blocker, in the snapshot's
/// order. The menu panel lists the same blockers when there are any.
public struct WhyNoGainView: View {
  private let model: AppModel

  public init(model: AppModel) { self.model = model }

  public var body: some View {
    let blockers = model.snapshot.gainBlockers
    if blockers.isEmpty {
      VStack(alignment: .leading, spacing: 2) {
        Text(localized("whyNoGain.none"))
        Text(localized("whyNoGain.hint")).font(.caption).foregroundStyle(.secondary)
      }
    } else {
      BulletList(items: blockers.map(text))
    }
  }
}
