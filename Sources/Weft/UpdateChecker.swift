import Foundation

/// Looks for a newer release on GitHub. Opt-in: with the setting off or no
/// repository, nothing touches the network. Compares version numbers only; nothing is downloaded or
/// installed. Used on the main actor only: `UserDefaults` is not `Sendable`.
struct UpdateChecker {
  /// set when the repository is published
  static let releasesURL: URL? = nil
  /// At most one request per day, counted across launches.
  static let interval: TimeInterval = 24 * 60 * 60
  static let lastCheckKey = "updateCheck.lastCheck"

  struct Release: Decodable {
    var tag: String
    var page: URL
    enum CodingKeys: String, CodingKey {
      case tag = "tag_name"
      case page = "html_url"
    }
  }

  let defaults: UserDefaults
  /// `CFBundleShortVersionString`; empty outside a bundle, where nothing is newer.
  let currentVersion: String

  init(
    defaults: UserDefaults = .standard,
    currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
  ) {
    self.defaults = defaults
    self.currentVersion = currentVersion
  }

  /// Checks when enabled, the URL is set and a day passed since the last check; `found` gets the version
  /// without its `v` and the release page, on any thread.
  func check(enabled: Bool, found: @escaping @Sendable (String, URL) -> Void) {
    let now = Date()
    guard enabled, let url = Self.releasesURL,
      Self.isDue(lastCheck: defaults.object(forKey: Self.lastCheckKey) as? Date, now: now)
    else { return }
    defaults.set(now, forKey: Self.lastCheckKey)
    let currentVersion = self.currentVersion
    Task.detached(priority: .background) {
      // Offline or malformed: nothing to show; the next due check tries again.
      guard let reply = try? await URLSession.shared.data(from: url),
        let release = Self.latestRelease(in: reply.0), Self.isNewer(tag: release.tag, than: currentVersion)
      else { return }
      found(Self.version(release.tag), release.page)
    }
  }

  /// `tag_name` and `html_url` of GitHub's "latest release" JSON; nil when either is missing.
  static func latestRelease(in json: Data) -> Release? {
    guard let release = try? JSONDecoder().decode(Release.self, from: json), !release.tag.isEmpty else {
      return nil
    }
    return release
  }

  /// Numeric component by component (`1.10.0` > `1.9.9`); a `v` prefix is ignored; malformed is never newer.
  static func isNewer(tag: String, than current: String) -> Bool {
    guard let tag = components(tag), let current = components(current) else { return false }
    for i in 0..<max(tag.count, current.count) {
      let theirs = i < tag.count ? tag[i] : 0
      let mine = i < current.count ? current[i] : 0
      if theirs != mine { return theirs > mine }
    }
    return false
  }

  /// `v1.2.3` -> `[1, 2, 3]`; nil for anything that is not dot-separated numbers, a pre-release suffix too.
  static func components(_ version: String) -> [Int]? {
    let body = version.hasPrefix("v") ? version.dropFirst() : version[...]
    var numbers: [Int] = []
    for part in body.split(separator: ".", omittingEmptySubsequences: false) {
      guard let number = Int(part), number >= 0 else { return nil }
      numbers.append(number)
    }
    return numbers.isEmpty ? nil : numbers
  }

  /// The tag as the user reads it: `v1.2.3` -> `1.2.3`.
  static func version(_ tag: String) -> String {
    tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
  }

  /// Whether a day passed since the last check; never checked is always due.
  static func isDue(lastCheck: Date?, now: Date) -> Bool {
    guard let lastCheck else { return true }
    return now.timeIntervalSince(lastCheck) >= interval
  }
}
