import Charts
import SwiftUI

/// Download rate over the last minute: x = seconds, y = Mbit/s, fixed height.
struct SpeedChart: View {
  let history: [Double]
  /// The current total in bits/s, for the VoiceOver label.
  let current: Double

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      chart
      // The axis shows bare numbers: the unit and the span go under the chart.
      Text(localized("chart.caption")).font(.caption2).foregroundStyle(.tertiary).accessibilityHidden(true)
    }
  }

  private var chart: some View {
    Chart {
      ForEach(Array(history.enumerated()), id: \.offset) { second, bits in
        let x = PlottableValue.value(localized("chart.seconds"), Double(second))
        let y = PlottableValue.value(localized("unit.mbit"), bits / 1e6)
        AreaMark(x: x, y: y)
          .foregroundStyle(
            .linearGradient(
              colors: [Color.accentColor.opacity(0.35), Color.accentColor.opacity(0.02)],
              startPoint: .top, endPoint: .bottom)
          )
          .interpolationMethod(.monotone)
        LineMark(x: x, y: y)
          .foregroundStyle(Color.accentColor)
          .lineStyle(StrokeStyle(lineWidth: 1.5))
          .interpolationMethod(.monotone)
      }
    }
    .chartXAxis(.hidden)
    .chartYAxis {
      AxisMarks(position: .trailing, values: .automatic(desiredCount: 2)) {
        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
        AxisValueLabel()
      }
    }
    .chartYScale(domain: .automatic(includesZero: true))
    .frame(height: 64)
    .accessibilityLabel(localized("chart.label"))
    .accessibilityValue(
      String(localized: "chart.now", defaultValue: "now \(rate(current))", bundle: .module))
  }
}
