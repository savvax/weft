import Testing
import WeftCore
import WeftFakes

@testable import WeftEngine

/// Every `onFinish` call of one relay, in order.
@EngineActor private final class FinishLog {
  var ends: [RelayEnd] = []
}

/// A started relay over two fake streams, with every `onFinish` call recorded.
@EngineActor private final class Rig {
  let app = FakeStream()
  let outgoing = FakeStream()
  let log = FinishLog()
  let relay: Relay

  init(bufferSize: Int = 64 * 1024) {
    let log = self.log
    relay = Relay(app: app, outgoing: outgoing, buffer: ReadBuffer(size: bufferSize)) { log.ends.append($0) }
    relay.start()
  }
}

/// The relay copies bytes between the two sides of a TCP connection with back-pressure,
/// passes half-close through and turns a reset on one side into a reset on the other.
@Suite @EngineActor struct RelayTests {
  @Test func startTurnsOnReadsForBothSides() {
    let a = FakeStream()
    let o = FakeStream()
    let log = FinishLog()
    let relay = Relay(app: a, outgoing: o, buffer: ReadBuffer(size: 8)) { log.ends.append($0) }
    #expect(!a.watchingReadable && !o.watchingReadable && !a.watchingWritable && !o.watchingWritable)
    relay.start()
    #expect(a.watchingReadable && o.watchingReadable && !a.watchingWritable && !o.watchingWritable)
  }

  @Test func copiesBothWaysInChunks() {
    let r = Rig(bufferSize: 4)
    let a = r.app
    let o = r.outgoing
    a.feed(.data(Array(0..<10)), .data([100, 101]))
    #expect(o.received == Array(0..<10) + [100, 101])
    #expect(a.incoming.isEmpty && o.incoming.isEmpty)
    #expect(a.reads == 5)  // three full buffers, one partial, then wouldBlock
    o.feed(.data([200, 201, 202, 203, 204, 205, 206]))
    #expect(a.received == [200, 201, 202, 203, 204, 205, 206])
    #expect(a.watchingReadable && o.watchingReadable && r.log.ends.isEmpty)
    #expect(r.relay.takeBytes() == ByteCounts(rx: 7, tx: 12))
  }

  @Test func partialWriteStopsReadingUntilDrained() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    o.writeBudget = 3
    a.feed(.data(Array(0..<10)), .data([42, 43]))
    #expect(o.received == [0, 1, 2])
    #expect(a.incoming == [.data([42, 43])])
    #expect(!a.watchingReadable && !a.watchingWritable && o.watchingWritable && o.watchingReadable)
    o.drain()
    #expect(o.received == Array(0..<10) + [42, 43])
    #expect(a.incoming.isEmpty && a.watchingReadable && !o.watchingWritable)
    #expect(r.log.ends.isEmpty)
  }

  @Test func wouldBlockKeepsEverything() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    o.writeBudget = 0
    a.feed(.data([1, 2, 3]))
    #expect(o.received.isEmpty && !a.watchingReadable)
    o.drain()
    #expect(o.received == [1, 2, 3] && a.watchingReadable && !o.watchingWritable)
  }

  @Test func pendingBytesGoOutInOrderAcrossSeveralPartials() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    o.writeBudget = 0
    a.feed(.data(Array(0..<5)))
    o.drain(budget: 2)
    #expect(o.received == [0, 1] && o.watchingWritable && !a.watchingReadable)
    o.drain(budget: 1)
    #expect(o.received == [0, 1, 2] && o.watchingWritable && !a.watchingReadable)
    o.drain()
    #expect(o.received == Array(0..<5) && !o.watchingWritable && a.watchingReadable)
    #expect(r.relay.takeBytes() == ByteCounts(rx: 0, tx: 5))
  }

  @Test func halfClosePassesThroughAndOtherDirectionContinues() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    a.feed(.end)
    #expect(o.shutDown && !o.isGone && !a.isGone)
    #expect(!a.watchingReadable && o.watchingReadable)
    o.feed(.data([7, 8]))
    #expect(a.received == [7, 8])
    o.feed(.end)
    #expect(a.shutDown)
    #expect(a.closed && o.closed && !a.aborted && !o.aborted)
    #expect(r.log.ends == [.closed])
    #expect(!a.watchingReadable && !a.watchingWritable && !o.watchingReadable && !o.watchingWritable)
  }

  @Test func serverHalfCloseThenAppDataStillFlows() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    o.feed(.end)
    #expect(a.shutDown && !a.isGone && a.watchingReadable && !o.watchingReadable)
    a.feed(.data([5]))
    #expect(o.received == [5])
    a.feed(.end)
    #expect(o.shutDown && a.closed && o.closed && r.log.ends == [.closed])
  }

  @Test func finWhilePendingWaitsForTheWrite() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    o.writeBudget = 0
    a.feed(.data([1, 2, 3]), .end)
    #expect(o.received.isEmpty && !o.shutDown)
    #expect(a.incoming == [.end] && !a.watchingReadable)
    o.drain()
    #expect(o.received == [1, 2, 3] && o.shutDown)
    #expect(a.incoming == [.end] && !a.watchingReadable && o.watchingReadable)  // the fake keeps a read FIN
    #expect(r.log.ends.isEmpty)  // the other direction is still open
  }

  @Test func serverResetReachesAppAsReset() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    o.feed(.reset)
    #expect(a.aborted && !a.shutDown && !a.closed)
    #expect(o.closed && !o.aborted)
    #expect(r.log.ends == [.reset])
    #expect(!a.watchingReadable && !a.watchingWritable && !o.watchingReadable && !o.watchingWritable)
  }

  @Test func appResetReachesServerAsReset() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    a.feed(.reset)
    #expect(o.aborted && !o.shutDown && !o.closed)
    #expect(a.closed && !a.aborted)
    #expect(r.log.ends == [.reset])
  }

  @Test func resetAfterHalfCloseIsStillAReset() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    a.feed(.end)
    o.feed(.reset)
    #expect(a.aborted && o.closed && r.log.ends == [.reset])
  }

  @Test func writeResetToServerAbortsTheApp() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    o.writeResets = true
    a.feed(.data([1]))
    #expect(a.aborted && !a.shutDown && !a.closed)
    #expect(o.closed && !o.aborted)
    #expect(o.received.isEmpty && r.log.ends == [.reset])
  }

  @Test func writeResetToAppAbortsTheServer() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    a.writeResets = true
    o.feed(.data([1]))
    #expect(o.aborted && a.closed && !o.shutDown && r.log.ends == [.reset])
  }

  @Test func writeResetWhileDrainingPendingAbortsTheOtherSide() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    o.writeBudget = 0
    a.feed(.data([1, 2]))
    o.writeResets = true
    o.drain()
    #expect(a.aborted && o.closed && r.log.ends == [.reset])
  }

  @Test func abortResetsBothSidesOnceAndIgnoresWhatFollows() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    o.writeBudget = 0
    a.feed(.data([1]))  // one direction left blocked
    r.relay.abort()
    #expect(a.aborted && o.aborted && !a.closed && !o.closed)
    #expect(r.log.ends == [.reset])
    r.relay.abort()
    a.feed(.data([2]))
    o.drain()
    o.feed(.reset)
    a.onEvent?(.readable)
    #expect(r.log.ends == [.reset])
    #expect(a.received.isEmpty && o.received.isEmpty && !a.closed && !o.closed)
  }

  @Test func bothDirectionsBlockedAtOnce() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    o.writeBudget = 0
    a.writeBudget = 0
    a.feed(.data([1]))
    o.feed(.data([2]))
    // Each stream is a blocked source and a blocked destination.
    #expect(!a.watchingReadable && a.watchingWritable && !o.watchingReadable && o.watchingWritable)
    o.drain()
    #expect(o.received == [1] && a.received.isEmpty)
    #expect(a.watchingReadable && a.watchingWritable && !o.watchingReadable && !o.watchingWritable)
    a.drain()
    #expect(a.received == [2] && a.watchingReadable && o.watchingReadable)
    #expect(!a.watchingWritable && !o.watchingWritable)
  }

  @Test func readsAreBoundedPerEvent() {
    let r = Rig(bufferSize: 1)
    let a = r.app
    let o = r.outgoing
    let chunks = Array(repeating: FakeStream.Incoming.data([1]), count: 20)
    a.incoming += chunks
    a.onEvent?(.readable)  // one event, 20 chunks waiting
    #expect(o.received.count == 16 && a.incoming.count == 4 && a.watchingReadable)
    a.feed(.data([2]))
    #expect(o.received.count == 21 && o.received.last == 2 && a.incoming.isEmpty)
  }

  @Test func takeBytesCountsEachDirectionAndResets() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    #expect(r.relay.takeBytes() == ByteCounts(rx: 0, tx: 0))
    o.feed(.data([1, 2, 3]))
    o.writeBudget = 2
    a.feed(.data(Array(0..<5)))
    #expect(r.relay.takeBytes() == ByteCounts(rx: 3, tx: 2))  // 3 of the app's 5 bytes are pending
    #expect(r.relay.takeBytes() == ByteCounts(rx: 0, tx: 0))
    o.drain()
    #expect(r.relay.takeBytes() == ByteCounts(rx: 0, tx: 3))
  }

  /// Server bytes that reach the app only once its pending write drains rule the
  /// transfer out, like bytes the app took at once do.
  @Test func pendingServerBytesReachingTheAppReleaseTheHeldChunk() {
    let r = Rig()
    let a = r.app
    let o = r.outgoing
    r.relay.onFirstChunk = { _ in true }
    a.writeBudget = 0
    a.feed(.data([1, 2, 3]))
    #expect(r.relay.isHolding && o.received.isEmpty)
    o.feed(.data([7]))
    #expect(a.received.isEmpty && r.relay.isHolding)  // the app took nothing: the transfer is still on
    a.drain()
    #expect(a.received == [7] && !r.relay.isHolding && o.received == [1, 2, 3])
    #expect(a.watchingReadable && o.watchingReadable && r.log.ends.isEmpty)
  }
}
