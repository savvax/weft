import SwiftUI

/// Weft's mark: the merge arrow on a rounded tile, tinted by state in the menu panel and accent in onboarding.
struct AppBadge: View {
  let tint: Color
  var size: CGFloat = 32

  var body: some View {
    Image(systemName: "arrow.triangle.merge")
      .font(.system(size: size * 0.5, weight: .semibold))
      .foregroundStyle(.white)
      .frame(width: size, height: size)
      .background(tint.gradient, in: .rect(cornerRadius: size * 0.25))
      .accessibilityHidden(true)
  }
}
