import Dispatch
import Foundation
import WeftCore
import WeftEngine

/// `StorePort` over one JSON file, `state.json` in `directory`. `load` runs once at start
/// on the engine queue; `save` only remembers the latest state and writes it on a private serial queue,
/// at most once per `coalesce`: the first save opens a window, later ones inside it just replace what
/// the write takes. The write is atomic, the directory is 0700 and the file 0600, the JSON is
/// pretty-printed with sorted keys. A file that does not decode, or is of another schema, is moved aside
/// as `state.json.bak-<unix time>` and the defaults are returned.
@EngineActor public final class JSONStore: StorePort {
  private let directory: URL
  private let url: URL
  private let coalesce: Duration
  private let queue = DispatchQueue(label: "weft.store", qos: .utility)
  /// The state the pending write will take; nil when none is pending.
  private var latest: PersistentState?
  private var scheduled = false
  /// Writes started so far; tests watch it.
  private(set) var writes = 0

  public init(directory: URL, coalesce: Duration = .seconds(2)) {
    self.directory = directory
    self.url = directory.appendingPathComponent("state.json")
    self.coalesce = coalesce
  }

  public func load() -> PersistentState {
    let data = try? Data(contentsOf: url)
    if let data, let state = try? JSONDecoder().decode(PersistentState.self, from: data),
      state.schema == PersistentState.currentSchema
    {
      return state
    }
    // Missing: nothing to keep. Unreadable, undecodable or foreign: aside it goes.
    if data == nil, !FileManager.default.fileExists(atPath: url.path) { return PersistentState() }
    let backup = directory.appendingPathComponent("state.json.bak-\(Int(Date().timeIntervalSince1970))")
    try? FileManager.default.moveItem(at: url, to: backup)
    return PersistentState()
  }

  public func save(_ state: PersistentState) {
    latest = state
    guard !scheduled else { return }
    scheduled = true
    EngineActor.queue.asyncAfter(deadline: .now() + .milliseconds(milliseconds(coalesce))) {
      EngineActor.assumeIsolated { self.flush() }
    }
  }

  /// At quit: a pending state is written before this returns (a change inside the window would be lost).
  public func flushNow() {
    flush()
    queue.sync {}
  }

  /// Hands the latest state to the background queue; a failure there leaves the old file and the next
  /// change writes again.
  private func flush() {
    scheduled = false
    guard let state = latest else { return }
    latest = nil
    writes += 1
    let url = self.url
    let directory = self.directory
    queue.async { JSONStore.write(state, to: url, in: directory) }
  }

  private nonisolated static func write(_ state: PersistentState, to url: URL, in directory: URL) {
    let files = FileManager.default
    try? files.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(state) else { return }
    do {
      try data.write(to: url, options: .atomic)
      try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    } catch {
      // The old file stays; the next write tries again.
    }
  }
}

/// A coalescing window for `DispatchTime`, in whole milliseconds.
private func milliseconds(_ duration: Duration) -> Int {
  let parts = duration.components
  return Int(min(parts.seconds, 1_000_000_000)) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
}
