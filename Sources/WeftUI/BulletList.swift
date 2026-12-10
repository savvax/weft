import SwiftUI

/// A short list with bullets, read by VoiceOver as one element.
struct BulletList: View {
  let items: [String]

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(items, id: \.self) { item in
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text("\u{2022}")
          Text(item)
        }
      }
    }
    .accessibilityElement(children: .combine)
  }
}
