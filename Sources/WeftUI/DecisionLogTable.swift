import SwiftUI
import WeftCore

/// The decision log as a sortable table behind a text and a reason filter.
struct DecisionLogTable: View {
  let records: [DecisionRecord]
  @Bindable var filter: LogFilter

  var body: some View {
    let rows = records.filter { filter.matches($0) }.enumerated().map {
      DecisionRow(index: $0.offset, record: $0.element)
    }
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        TextField(localized("diag.log.filter"), text: $filter.text)
          .accessibilityLabel(localized("diag.log.filter"))
        Picker(localized("diag.log.reason"), selection: $filter.reason) {
          Text(localized("diag.log.anyReason")).tag(nil as Reason?)
          ForEach(Reason.allCases, id: \.self) { Text(text($0)).tag($0 as Reason?) }
        }
      }
      Table(rows) {
        TableColumn(localized("diag.log.time"), value: \.time)
        TableColumn(localized("diag.log.destination"), value: \.destination)
        TableColumn(localized("diag.log.site"), value: \.site)
        TableColumn(localized("diag.log.decision"), value: \.decision)
        TableColumn(localized("diag.log.reason"), value: \.reason)
      }
      .accessibilityLabel(localized("diag.log.title"))
    }
  }
}

/// One table row: everything pre-formatted, so sorting compares what the user sees.
private struct DecisionRow: Identifiable {
  let index: Int
  let record: DecisionRecord

  init(index: Int, record: DecisionRecord) {
    self.index = index
    self.record = record
  }

  var id: Int { index }

  /// Time since the engine started; `Instant` knows nothing about the wall clock.
  var time: String { record.at.sinceStart.formatted(.time(pattern: .hourMinuteSecond)) }

  var destination: String { "\(record.flow.destination.address):\(record.flow.destination.port)" }

  var site: String { record.site ?? localized("diag.unknown") }

  var decision: String { text(record.decision) }

  var reason: String { text(record.decision.reason) }
}
