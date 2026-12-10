import Foundation
import Testing
import WeftCore
import WeftEngine

@testable import WeftSystem

/// `JSONStore` in a temporary directory: real files, a short coalescing window.
@Suite @EngineActor struct JSONStoreTests {
  static let window = Duration.milliseconds(60)

  static func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("weft-store-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  static func stateURL(_ directory: URL) -> URL { directory.appendingPathComponent("state.json") }

  static func backups(in directory: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("state.json.bak-") }
  }

  static func mode(_ url: URL) throws -> Int {
    try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
  }

  static func varied(_ onboardingDone: Bool) -> PersistentState {
    var state = PersistentState()
    state.settings.activeProbe = false
    state.settings.swarm = false
    state.onboardingDone = onboardingDone
    return state
  }

  @Test func roundTrip() async throws {
    let directory = try Self.temporaryDirectory()
    let store = JSONStore(directory: directory, coalesce: Self.window)
    let state = Self.varied(true)
    store.save(state)
    try await waitUntil("the write") { FileManager.default.fileExists(atPath: Self.stateURL(directory).path) }
    #expect(store.load() == state)
    // 0600 file in a 0700 directory, pretty-printed with sorted keys.
    #expect(try Self.mode(Self.stateURL(directory)) == 0o600)
    #expect(try Self.mode(directory) == 0o700)
    let text = try String(contentsOf: Self.stateURL(directory), encoding: .utf8)
    #expect(text.hasPrefix("{\n  \"onboardingDone\" : true,\n  \"profiles\" : ["))
  }

  @Test func missingFileGivesDefaults() throws {
    let store = JSONStore(directory: try Self.temporaryDirectory(), coalesce: Self.window)
    #expect(store.load() == PersistentState())
  }

  @Test func corruptFileIsKeptAside() throws {
    let directory = try Self.temporaryDirectory()
    let store = JSONStore(directory: directory, coalesce: Self.window)
    try Data("{ not json".utf8).write(to: Self.stateURL(directory))
    #expect(store.load() == PersistentState())
    let backups = try Self.backups(in: directory)
    #expect(backups.count == 1 && !FileManager.default.fileExists(atPath: Self.stateURL(directory).path))
    let kept = try String(contentsOf: directory.appendingPathComponent(try #require(backups.first)), encoding: .utf8)
    #expect(kept == "{ not json")
  }

  @Test func foreignSchemaIsKeptAside() throws {
    let directory = try Self.temporaryDirectory()
    let store = JSONStore(directory: directory, coalesce: Self.window)
    var other = Self.varied(true)
    other.schema = PersistentState.currentSchema + 1
    try JSONEncoder().encode(other).write(to: Self.stateURL(directory))
    #expect(store.load() == PersistentState())
    #expect(try Self.backups(in: directory).count == 1)
  }

  /// Two saves inside the window: nothing written before the window closes, then one write with the
  /// latest content and no second one.
  @Test func savesInsideTheWindowCoalesce() async throws {
    let directory = try Self.temporaryDirectory()
    let store = JSONStore(directory: directory, coalesce: Self.window)
    store.save(Self.varied(false))
    store.save(Self.varied(true))
    #expect(!FileManager.default.fileExists(atPath: Self.stateURL(directory).path))
    try await waitUntil("the write") { FileManager.default.fileExists(atPath: Self.stateURL(directory).path) }
    #expect(store.load() == Self.varied(true))
    try await Task.sleep(for: .milliseconds(200))
    #expect(store.writes == 1)
    #expect(store.load() == Self.varied(true))
  }

  @Test func savesOutsideTheWindowEachWrite() async throws {
    let directory = try Self.temporaryDirectory()
    let store = JSONStore(directory: directory, coalesce: Self.window)
    store.save(Self.varied(false))
    try await waitUntil("the first write") { store.writes == 1 }
    try await Task.sleep(for: .milliseconds(30))
    store.save(Self.varied(true))
    try await waitUntil("the second write") { store.writes == 2 }
    try await waitUntil("the latest content") { store.load() == Self.varied(true) }
  }
}
