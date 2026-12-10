import Dispatch

/// One isolation domain for all engine state: a global actor running on one serial queue.
/// The only file in WeftEngine allowed to use `unsafe` and to import Dispatch.
@globalActor public actor EngineActor {
  public static let shared = EngineActor()
  public static let queue = DispatchSerialQueue(label: "weft.engine", qos: .userInitiated)
  public nonisolated var unownedExecutor: UnownedSerialExecutor { unsafe Self.queue.asUnownedSerialExecutor() }

  /// For OS callbacks that already run on `queue` (DispatchSource handlers): enter isolation without a hop.
  public static func assumeIsolated<T>(_ body: @EngineActor () throws -> T) rethrows -> T {
    shared.preconditionIsolated()
    return try withoutActuallyEscaping(body) { fn in
      try unsafe unsafeBitCast(fn, to: (() throws -> T).self)()
    }
  }
}
