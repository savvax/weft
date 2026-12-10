import SwiftUI

/// What the installer is doing or how it ended, under the Helper buttons: a progress
/// indicator while it runs; the outcome as one sentence, read by VoiceOver as one element.
struct HelperActionLine: View {
  let action: HelperAction

  var body: some View {
    HStack(spacing: 8) {
      if action.isRunning { ProgressView().controlSize(.small) }
      Text(text(action))
    }
    .font(.caption)
    .accessibilityElement(children: .combine)
  }
}
