import Foundation
import Observation
import WeftCore

/// Filter state of the decision-log table: an address or site substring, and a reason.
@Observable final class LogFilter {
  var text = ""
  var reason: Reason?

  func matches(_ record: DecisionRecord) -> Bool {
    if let reason, record.decision.reason != reason { return false }
    let needle = text.trimmingCharacters(in: .whitespaces)
    guard !needle.isEmpty else { return true }
    return record.flow.destination.address.description.localizedStandardContains(needle)
      || (record.site ?? "").localizedStandardContains(needle)
  }
}
