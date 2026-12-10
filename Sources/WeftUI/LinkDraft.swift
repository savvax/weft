import Foundation
import Observation
import WeftCore

/// What the user types into one link row of the Links tab. The draft starts from the stored
/// profile values the snapshot carries (`userRole`, `manualCapacity`, `quota`, `allowDuplicate`), so
/// "Apply" with untouched fields sends the stored values back. Empty text means "automatic" or "no quota".
@Observable final class LinkDraft {
  /// Nil shows "default" in the role picker: the engine then uses the role of the link kind.
  /// It is what the user set, not the effective `role` of the link.
  var role: LinkRole?
  /// Mbit/s text, down and up.
  var capacityDown = ""
  var capacityUp = ""
  /// Gigabytes of the quota, decimal like the carrier's bill.
  var quotaGB = ""
  var quotaPeriod: QuotaPeriod = .month
  /// Shown only while the snapshot reports `.sameRouter`; false until the user flips it.
  var useAnyway = false
  var capacityError: FormError?
  var quotaError: FormError?

  init(_ link: LinkStatus) {
    role = link.userRole
    if let capacity = link.manualCapacity {
      capacityDown = Self.field(capacity.down / 1e6)
      capacityUp = Self.field(capacity.up / 1e6)
    }
    if let quota = link.quota {
      quotaGB = Self.field(Double(quota.bytes) / 1e9)
      quotaPeriod = quota.period
    }
    useAnyway = link.allowDuplicate
  }

  /// Both fields empty -> nil (automatic). Otherwise both must be positive numbers.
  func capacity() -> Result<Rate?, FormError> {
    if capacityDown.isEmpty && capacityUp.isEmpty { return .success(nil) }
    guard !capacityDown.isEmpty, !capacityUp.isEmpty else { return .failure(.bothOrNeither) }
    guard let down = decimal(capacityDown), down > 0, let up = decimal(capacityUp), up > 0 else {
      return .failure(.invalidNumber)
    }
    return .success(.mbps(down, up))
  }

  /// Empty -> nil (no quota). Otherwise a positive amount in decimal gigabytes.
  func quota() -> Result<Quota?, FormError> {
    guard !quotaGB.isEmpty else { return .success(nil) }
    guard let gigabytes = decimal(quotaGB), gigabytes > 0,
      let bytes = UInt64(exactly: (gigabytes * 1e9).rounded())
    else { return .failure(.invalidNumber) }
    return .success(Quota(bytes: bytes, period: quotaPeriod))
  }

  /// A stored number as the field shows it: whole numbers without ".0", the rest as `Double` spells it,
  /// which reads back as the same value. Always a dot: `decimal` accepts it in any locale.
  private static func field(_ value: Double) -> String {
    let text = "\(value)"
    return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
  }
}
