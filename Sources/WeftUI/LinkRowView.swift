import SwiftUI
import WeftCore

/// One row per link: hardware port name, role, rate, share as a bar, reason line. The reason of a
/// working link only repeats the rate and share beside it, and "not combining" only repeats the state line
/// above, so neither is shown.
struct LinkRowView: View {
  let link: LinkStatus
  let among: [LinkStatus]

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Self.symbol(link.kind)
        .font(.body.weight(.medium))
        .foregroundStyle(link.reason == .working ? Color.accentColor : .secondary)
        .frame(width: 22)
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(link.hardwarePort).lineLimit(1)
          if link.role != .active {
            Text(text(link.role))
              .font(.caption2.weight(.medium))
              .padding(.horizontal, 5)
              .padding(.vertical, 1)
              .background(.quaternary, in: .capsule)
          }
          Spacer(minLength: 6)
          Text(rate(link.rate.down)).monospacedDigit()
        }
        HStack(spacing: 8) {
          ProgressView(value: min(max(link.share, 0), 1)).progressViewStyle(.linear).controlSize(.small)
          Text(share(link.share)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            .frame(minWidth: 32, alignment: .trailing)
        }
        if ![.working, .notAggregating].contains(link.reason) {
          Text(text(link.reason, link: link, among: among)).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(text(link, among: among))
  }

  static func symbol(_ kind: LinkKind) -> Image {
    switch kind {
    case .ethernet: Image(systemName: "cable.connector")
    case .wifi: Image(systemName: "wifi")
    case .tether: Image(systemName: "iphone")
    case .other: Image(systemName: "network")
    }
  }
}

@available(macOS, deprecated: 27.0, message: "PreviewProvider is deprecated in the macOS 27 SDK; #Preview needs Xcode.")
@MainActor struct LinkRowViewPreviews: PreviewProvider {
  static let previews: some View = VStack(alignment: .leading) {
    ForEach(Array(PreviewBackend.working.links.enumerated()), id: \.offset) { _, link in
      LinkRowView(link: link, among: PreviewBackend.working.links)
    }
  }
  .padding()
  .frame(width: 288)
}
