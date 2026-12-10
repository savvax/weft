/// A moment on the engine's monotonic clock. WeftCore never reads a clock: time is always an argument.
public struct Instant: Sendable, Hashable, Comparable, Codable {
  public var sinceStart: Duration

  public init(_ sinceStart: Duration) { self.sinceStart = sinceStart }

  public static let zero = Instant(.zero)

  public static func < (a: Instant, b: Instant) -> Bool { a.sinceStart < b.sinceStart }
  public static func + (a: Instant, d: Duration) -> Instant { Instant(a.sinceStart + d) }
  public static func - (a: Instant, d: Duration) -> Instant { Instant(a.sinceStart - d) }
  public static func - (a: Instant, b: Instant) -> Duration { a.sinceStart - b.sinceStart }
}
