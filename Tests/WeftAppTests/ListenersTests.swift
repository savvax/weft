import Testing

@testable import Weft

struct ListenersTests {
  @Test func crossesZeroBothWays() {
    var listeners = Listeners()
    #expect(!listeners.listening)
    let first = listeners.add()
    let second = listeners.add()
    #expect(first)
    #expect(!second, "a second window changes nothing for the engine")
    #expect(listeners.count == 2)
    let closed = listeners.remove()
    #expect(!closed)
    #expect(listeners.listening)
    let last = listeners.remove()
    #expect(last)
    #expect(!listeners.listening)
  }

  @Test func neverNegativeAndRepeatedHidesStaySilent() {
    var listeners = Listeners()
    let extra = listeners.remove()
    #expect(!extra)
    #expect(listeners.count == 0)
    listeners.add()
    listeners.add()
    listeners.remove()
    let last = listeners.remove()
    let again = listeners.remove()
    #expect(last)
    #expect(!again)
    #expect(listeners.count == 0)
    #expect(!listeners.listening)
    // After the extra hide the next show is still a crossing.
    let shown = listeners.add()
    #expect(shown)
  }
}
