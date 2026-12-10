import Dispatch
import Foundation
import WeftCore

/// Calibration: Apple's `networkQuality` on each link alone, then on all of them at once, so
/// the user sees whether the speeds add up. Only on the user's command. `run` blocks until the
/// processes end: the caller keeps it off the main thread and off the engine queue.
struct Calibrator: Sendable {
  /// A process still running after that is terminated and counts as failed.
  static let timeout: DispatchTimeInterval = .seconds(60)
  static let executable = "/usr/bin/networkQuality"

  /// Starts one `networkQuality` per interface at the same time and adds the rates; nil unless every process
  /// exited 0 with both throughputs. A property so tests can fake it: the real one runs a process.
  var measure: @Sendable ([String]) -> Rate? = Calibrator.measure

  /// Reports `.running` with the alone values as they come, then `.finished` with the together rate, or
  /// `.failed` when not one link could be measured.
  func run(interfaces: [String], report: (CalibrationReport) -> Void) {
    var alone: [String: Rate] = [:]
    report(CalibrationReport(phase: .running))
    for interface in interfaces.sorted() {
      if let rate = measure([interface]) { alone[interface] = rate }
      report(CalibrationReport(phase: .running, alone: alone))
    }
    // Only the links that measured alone run together, so both numbers describe the same set of links.
    let together = alone.isEmpty ? nil : measure(alone.keys.sorted())
    report(CalibrationReport(phase: alone.isEmpty ? .failed : .finished, alone: alone, together: together))
  }

  /// `-c` computer-readable JSON, `-s` the tests one after another, `-I` bound to the interface.
  static func measure(_ interfaces: [String]) -> Rate? {
    let started = interfaces.compactMap { interface -> (Process, Pipe, DispatchWorkItem)? in
      let process = Process()
      process.executableURL = URL(fileURLWithPath: executable)
      process.arguments = ["-c", "-s", "-I", interface]
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = FileHandle.nullDevice
      let timer = DispatchWorkItem { process.terminate() }
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timer)
      do {
        try process.run()
      } catch {
        timer.cancel()
        return nil
      }
      return (process, pipe, timer)
    }
    guard started.count == interfaces.count, !started.isEmpty else {
      for (process, _, timer) in started {
        timer.cancel()
        process.terminate()
      }
      return nil
    }
    var sum = Rate.zero
    var complete = true
    for (process, pipe, timer) in started {
      // Drained before waiting: a full pipe would deadlock the child. The JSON is a few hundred bytes, so
      // the other children never fill their pipes while this one is read.
      let output = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      timer.cancel()
      guard process.terminationStatus == 0, let rate = parse(output) else {
        complete = false
        continue
      }
      sum.down += rate.down
      sum.up += rate.up
    }
    return complete ? sum : nil
  }

  /// `dl_throughput` and `ul_throughput` in bits per second; nil when either is missing or not a number.
  static func parse(_ json: Data) -> Rate? {
    struct Output: Decodable {
      var down: Double?
      var up: Double?
      enum CodingKeys: String, CodingKey {
        case down = "dl_throughput"
        case up = "ul_throughput"
      }
    }
    guard let output = try? JSONDecoder().decode(Output.self, from: json), let down = output.down,
      let up = output.up, down >= 0, up >= 0
    else { return nil }
    return Rate(down: down, up: up)
  }
}
