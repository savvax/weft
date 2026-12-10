import Foundation

/// Bits per second -> "38 Mbit/s": kbit/s below 1 Mbit/s, Gbit/s from 1000 Mbit/s, one decimal below 10.
public func rate(_ bitsPerSecond: Double) -> String {
  // The unit is chosen on the rounded kbit value so that 999 600 bits/s is "1 Mbit/s", not "1000 kbit/s".
  let kbit = (bitsPerSecond / 1e3).rounded()
  return switch kbit {
  case 1_000_000...: "\(amount(kbit / 1e6)) \(localized("unit.gbit"))"
  case 1_000...: "\(amount(kbit / 1e3)) \(localized("unit.mbit"))"
  default: "\(amount(kbit)) \(localized("unit.kbit"))"
  }
}

/// At most one decimal below 10, none from 10; the decimal mark follows the user's locale.
private func amount(_ value: Double) -> String {
  let shown = value < 10 ? (value * 10).rounded() / 10 : value.rounded()
  return shown.formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
}

/// A share in 0...1 -> "11%".
public func share(_ fraction: Double) -> String {
  "\(Int((fraction * 100).rounded()))%"
}

/// Text from a number field -> number. Accepts the comma decimal mark of the user's locale; nil for anything
/// that is not a finite number.
public func decimal(_ text: String) -> Double? {
  let normalized = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
  guard let value = Double(normalized), value.isFinite else { return nil }
  return value
}
