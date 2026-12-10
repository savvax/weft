import Foundation
import Testing
import WeftCore

@testable import Weft

/// The JSON parser and the order of the steps with a fake `measure`: the real one starts `networkQuality`.
struct CalibratorTests {
  /// What `networkQuality -c` prints (macOS 14), bits per second.
  static let sample = """
    {
      "dl_throughput" : 332400123,
      "ul_throughput" : 11045678,
      "dl_flows" : 16,
      "ul_flows" : 12,
      "dl_latency" : 18,
      "ul_latency" : 21,
      "dl_stddev" : 2,
      "ul_stddev" : 1,
      "dl_responsiveness" : 1234,
      "ul_responsiveness" : 1180,
      "rlt_aggregate" : 1200,
      "rlt_confidence_interval" : 0.9,
      "test_started_time" : "2025-01-01 12:00:00 +0000",
      "test_ended_time" : "2025-01-01 12:00:30 +0000"
    }
    """

  /// Records what the fake was asked; `run` is synchronous, so no lock.
  private final class Recorder: @unchecked Sendable {
    var calls: [[String]] = []
  }

  @Test func parsesBothThroughputs() {
    #expect(Calibrator.parse(Data(Self.sample.utf8)) == Rate(down: 332_400_123, up: 11_045_678))
  }

  @Test func missingDownloadMeansNoValue() {
    let withoutDown = Self.sample.replacingOccurrences(of: "\"dl_throughput\" : 332400123,", with: "")
    #expect(Calibrator.parse(Data(withoutDown.utf8)) == nil)
    #expect(Calibrator.parse(Data("{\"dl_throughput\": 1}".utf8)) == nil)
    #expect(Calibrator.parse(Data("not json".utf8)) == nil)
  }

  @Test func aloneInNameOrderThenAllTogetherThenFinished() {
    let recorder = Recorder()
    let calibrator = Calibrator(measure: { interfaces in
      recorder.calls.append(interfaces)
      return switch interfaces {
      case ["en0"]: Rate.mbps(300, 30)
      case ["en1"]: Rate.mbps(100, 10)
      case ["en0", "en1"]: Rate.mbps(360, 36)
      default: nil
      }
    })
    var reports: [CalibrationReport] = []
    calibrator.run(interfaces: ["en1", "en0"]) { reports.append($0) }
    #expect(recorder.calls == [["en0"], ["en1"], ["en0", "en1"]])
    #expect(reports.first == CalibrationReport(phase: .running))
    #expect(reports.dropFirst().dropLast().map(\.alone.count) == [1, 2])
    #expect(
      reports.last
        == CalibrationReport(
          phase: .finished, alone: ["en0": .mbps(300, 30), "en1": .mbps(100, 10)], together: .mbps(360, 36)))
  }

  /// A link that failed alone is left out of the together step, so both numbers describe the same links.
  @Test func aLinkThatFailedAloneIsNotMeasuredTogether() {
    let recorder = Recorder()
    let calibrator = Calibrator(measure: { interfaces in
      recorder.calls.append(interfaces)
      return switch interfaces {
      case ["en0"]: Rate.mbps(300, 30)
      default: nil
      }
    })
    var last = CalibrationReport(phase: .running)
    calibrator.run(interfaces: ["en0", "en1"]) { last = $0 }
    #expect(recorder.calls == [["en0"], ["en1"], ["en0"]])
    #expect(last == CalibrationReport(phase: .finished, alone: ["en0": .mbps(300, 30)], together: .mbps(300, 30)))
  }

  @Test func nothingMeasuredIsFailed() {
    let recorder = Recorder()
    let calibrator = Calibrator(measure: { interfaces in
      recorder.calls.append(interfaces)
      return nil
    })
    var last = CalibrationReport(phase: .running)
    calibrator.run(interfaces: ["en0", "en1"]) { last = $0 }
    #expect(last == CalibrationReport(phase: .failed))
    #expect(recorder.calls == [["en0"], ["en1"]])

    recorder.calls = []
    calibrator.run(interfaces: []) { last = $0 }
    #expect(last == CalibrationReport(phase: .failed))
    #expect(recorder.calls.isEmpty)
  }
}
