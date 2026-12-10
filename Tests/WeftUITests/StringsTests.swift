import Foundation
import Testing

/// The English table: nothing is empty, and every key the sources use exists in it. `Bundle.module` is WeftUI's own, so the files are read by path from the package root.
struct StringsTests {
  /// `Tests/WeftUITests/StringsTests.swift` -> three levels up is the package root.
  private static let ui = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/WeftUI")

  private static func table(_ language: String) throws -> [String: String] {
    let url = ui.appendingPathComponent("Resources/\(language).lproj/Localizable.strings")
    return try #require(NSDictionary(contentsOf: url) as? [String: String], "unreadable: \(url.path)")
  }

  /// Every key-shaped string literal in the sources, comment lines and SF symbol names aside, plus every
  /// `localized("...")` argument, an interpolation counted as `%@`.
  private static func usedKeys() throws -> Set<String> {
    let files = try FileManager.default.contentsOfDirectory(at: ui, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "swift" }
    var keys = Set<String>()
    for file in files {
      let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
      let code = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        .replacing(/system(?:Image|Name):\s*"[^"]*"/, with: "symbol:")
      for match in code.matches(of: /"([a-z][a-zA-Z0-9]*(?:\.[a-zA-Z0-9]+)+)"/) { keys.insert(String(match.1)) }
      for match in code.matches(of: /localized:?\s*"((?:[^"\\]|\\.)*)"/) {
        keys.insert(String(match.1).replacing(/\\\((?:[^()]|\([^()]*\))*\)/, with: "%@"))
      }
    }
    return keys
  }

  @Test func noValueIsEmpty() throws {
    #expect(try Self.table("en").values.allSatisfy { !$0.isEmpty })
  }

  @Test func everyKeyTheSourcesUseExists() throws {
    let used = try Self.usedKeys()
    #expect(used.contains("app.name"))  // proof the scan saw the sources
    let keys = Set(try Self.table("en").keys)
    #expect(used.isSubset(of: keys), "missing: \(used.subtracting(keys).sorted())")
  }
}
