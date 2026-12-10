import Foundation
import WeftCore

/// Messages of the control socket: one request per connection, one line of JSON each way.
/// The console writes `ControlRequest` and half-closes; the app answers `ControlResponse` and closes.
enum ControlProtocol {
  /// Larger requests are answered with an error and dropped without being read further.
  static let maxRequestSize = 65_536
  static let socketFileName = "control.sock"

  /// `~/Library/Application Support/Weft`, the directory of the settings file.
  static func defaultDirectory() -> URL {
    let support =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    return support.appendingPathComponent("Weft", isDirectory: true)
  }

  /// Tests pass a temporary directory.
  static func socketURL(in directory: URL) -> URL {
    directory.appendingPathComponent(socketFileName, isDirectory: false)
  }

  enum Failure: Error, Sendable {
    case malformed(String)
  }

  static func encode<T: Encodable>(_ value: T) throws -> Data {
    // Sorted keys: the wire format must not depend on dictionary order, which changes between runs.
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(value)
  }

  /// Trailing whitespace and the newline are tolerated.
  static func decode<T: Decodable>(_ type: T.Type, from line: Data) throws(Failure) -> T {
    do {
      return try JSONDecoder().decode(type, from: line)
    } catch {
      throw .malformed("\(error)")
    }
  }
}

/// `{"command": <UserCommand JSON or null>}`; null only asks for the snapshot.
struct ControlRequest: Codable, Sendable, Equatable {
  var command: UserCommand?

  init(command: UserCommand?) {
    self.command = command
  }

  private enum CodingKeys: String, CodingKey { case command }

  /// Written as an explicit `null`, not as a missing key, so the wire format is exactly as documented.
  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(command, forKey: .command)
  }

  init(from decoder: Decoder) throws {
    command = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(UserCommand.self, forKey: .command)
  }
}

/// `{"snapshot": ...}` or `{"error": "..."}`.
struct ControlResponse: Codable, Sendable, Equatable {
  var snapshot: StatusSnapshot?
  var error: String?
}

extension ControlResponse {
  init(snapshot: StatusSnapshot) {
    self.snapshot = snapshot
  }

  init(error: String) {
    self.error = error
  }
}
