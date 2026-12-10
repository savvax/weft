import SwiftUI
import WeftCore

/// The speeds add up when the together download reaches this share of the sum of the alone
/// downloads. Not in `Tuning` (WeftCore) yet.
private let addUpFraction = 0.9

/// Whether the calibration shows that the speeds add up; nil until a link ran alone and all
/// ran together. Download only: it is the speed the whole interface shows, and upload is too
/// small to judge.
func speedsAddUp(_ report: CalibrationReport) -> Bool? {
  guard let together = report.together, !report.alone.isEmpty else { return nil }
  let alone = report.alone.values.reduce(0) { $0 + $1.down }
  return together.down >= addUpFraction * alone
}

/// "Diagnostics": what the user acts on first (share through Weft, why no gain, calibration), then
/// the engine counters and the decision log.
struct DiagnosticsSettingsView: View {
  let model: AppModel

  var body: some View {
    let snapshot = model.snapshot
    Form {
      Section {
        LabeledContent(localized("diag.throughWeft")) {
          Text(snapshot.throughWeft.map(share) ?? localized("diag.unknown")).font(.title3.weight(.semibold))
            .monospacedDigit()
        }
      } footer: {
        Text(localized("diag.throughWeft.rest")).font(.caption).foregroundStyle(.secondary)
      }
      Section(localized("whyNoGain.title")) { WhyNoGainView(model: model) }
      Section(localized("diag.calibrate.title")) {
        LabeledContent {
          Button(localized("calibrate")) { model.calibrate() }
        } label: {
          Text(localized("diag.calibrate.note")).font(.caption).foregroundStyle(.secondary)
        }
        if let report = snapshot.calibration { result(report, links: snapshot.links) }
      }
      Section(localized("diag.counters")) { counters(snapshot.counters) }
      logSection(model.decisionLog)
    }
    .formStyle(.grouped)
  }

  @ViewBuilder
  private func counters(_ counters: EngineCounters) -> some View {
    Group {
      LabeledContent(localized("counter.malformed"), value: counters.malformedPackets.formatted())
      LabeledContent(localized("counter.unsupported"), value: counters.unsupportedProtocol.formatted())
      LabeledContent(localized("counter.flowLimit"), value: counters.flowLimitHits.formatted())
      LabeledContent(localized("counter.loopDrops"), value: counters.loopDrops.formatted())
      LabeledContent(localized("counter.tcpFlows"), value: counters.tcpFlows.formatted())
      LabeledContent(localized("counter.udpSessions"), value: counters.udpSessions.formatted())
    }
  }

  /// The table fills in as each link is measured alone; the verdict comes once all ran together.
  @ViewBuilder
  private func result(_ report: CalibrationReport, links: [LinkStatus]) -> some View {
    if report.alone.isEmpty {
      Text(localized(report.phase == .failed ? "diag.calibrate.failed" : "diag.calibrate.running"))
    } else {
      table(report, links: links)
      if let addsUp = speedsAddUp(report) {
        Text(localized(addsUp ? "diag.calibrate.addUp" : "diag.calibrate.bottleneck"))
      } else {
        Text(localized("diag.calibrate.running")).font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  /// One row per link measured alone, then the sum of those and the rate of all links at once.
  private func table(_ report: CalibrationReport, links: [LinkStatus]) -> some View {
    let measured = links.filter { report.alone[$0.name] != nil }
    let sum = measured.compactMap { report.alone[$0.name] }.reduce(Rate.zero) {
      Rate(down: $0.down + $1.down, up: $0.up + $1.up)
    }
    return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
      GridRow {
        caption("diag.calibrate.link")
        caption("diag.calibrate.downUp")
      }
      ForEach(measured, id: \.name) { link in
        GridRow {
          Text(link.hardwarePort)
          Text(downUp(report.alone[link.name]))
        }
      }
      Divider()
      GridRow {
        Text(localized("diag.calibrate.sum"))
        Text(downUp(sum))
      }
      GridRow {
        Text(localized("diag.calibrate.together"))
        Text(downUp(report.together))
      }
    }
  }

  /// "332 Mbit/s / 11 Mbit/s"; the em dash until measured.
  private func downUp(_ value: Rate?) -> String {
    value.map { "\(rate($0.down)) / \(rate($0.up))" } ?? localized("diag.unknown")
  }

  private func caption(_ key: String.LocalizationValue) -> some View {
    Text(localized(key)).font(.caption).foregroundStyle(.secondary)
  }

  /// Only the "Show log" button until the engine answered `fetchDecisionLog`; nil means nothing to show.
  private func logSection(_ log: [DecisionRecord]?) -> some View {
    Section(localized("diag.log.title")) {
      if let log {
        DecisionLogTable(records: log, filter: model.logFilter).frame(minHeight: 260)
      } else {
        Button(localized("diag.log.show")) { model.fetchDecisionLog() }
      }
    }
  }
}
