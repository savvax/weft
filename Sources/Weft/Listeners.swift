/// Who needs per-second snapshots: the menu window, the settings window, each console
/// request in flight. One count, owned by the engine actor; the engine is told only when it crosses zero.
struct Listeners {
  private(set) var count = 0

  var listening: Bool { count > 0 }

  /// One more; true when the count crossed zero upwards.
  @discardableResult mutating func add() -> Bool {
    count += 1
    return count == 1
  }

  /// One fewer, never below zero (a window hidden twice); true when the count crossed zero downwards.
  @discardableResult mutating func remove() -> Bool {
    guard count > 0 else { return false }
    count -= 1
    return count == 0
  }
}
