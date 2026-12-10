import WeftCore

/// How a relay finished.
enum RelayEnd: Equatable {
  /// Both directions ended with an orderly FIN; both streams were closed.
  case closed
  /// A stream was reset or aborted, so the other peer saw RST, not FIN.
  case reset
}

/// Copies bytes both ways between the accepted (app) side and the outgoing side of one TCP connection.
/// Reads into the shared buffer and writes it out at once; a private buffer
/// exists only while a destination did not take everything, and that source is not read again until it does.
@EngineActor final class Relay {
  /// Reads per readable event; then the relay yields with the watch kept so one connection cannot starve the rest.
  private static let readsPerEvent = 16

  /// Bytes flowing one way.
  private struct Direction {
    var source: any StreamPort
    var destination: any StreamPort
    /// What the destination did not take of the last read; present only while blocked.
    var pending: [UInt8]?
    /// The destination got its FIN; this direction is done.
    var shutDown = false
    /// Bytes the destination took since the last `takeBytes()`.
    var moved: UInt64 = 0

    var isReading: Bool { pending == nil && !shutDown }
  }

  private let app: any StreamPort
  /// Changes once, in `replaceOutgoing(_:)` (silent transfer).
  private var outgoing: any StreamPort
  private let buffer: ReadBuffer
  private let onFinish: @EngineActor (RelayEnd) -> Void
  /// `directions[0]` is outgoing -> app (rx), `directions[1]` is app -> outgoing (tx).
  private var directions: [Direction]
  private var finished = false
  /// The first chunk read from the app, before any of it leaves; true to hold it for a silent
  /// transfer until `resume()` or `replaceOutgoing(_:)`. Asked once per relay, and not once
  /// a server byte reached the app: such a flow stays.
  var onFirstChunk: (@EngineActor (ArraySlice<UInt8>) -> Bool)?
  private var firstChunkSeen = false
  /// The held first chunk; present only between the hold and `resume()` / `replaceOutgoing(_:)`.
  private var held: [UInt8]?

  init(
    app: any StreamPort, outgoing: any StreamPort, buffer: ReadBuffer,
    onFinish: @escaping @EngineActor (RelayEnd) -> Void
  ) {
    self.app = app
    self.outgoing = outgoing
    self.buffer = buffer
    self.onFinish = onFinish
    directions = [Direction(source: outgoing, destination: app), Direction(source: app, destination: outgoing)]
  }

  /// Sets the handlers and turns reads on for both streams.
  func start() {
    observe(app)
    observe(outgoing)
    updateWatch()
  }

  /// Link lost or pass-through: both peers get RST. Nothing to do once finished.
  func abort() {
    guard !finished else { return }
    finish(.reset) { $0.abort() }
  }

  /// True while the first app chunk is held for a transfer.
  var isHolding: Bool { held != nil }

  /// Bytes written since the last call: rx = outgoing -> app, tx = app -> outgoing.
  func takeBytes() -> ByteCounts {
    let counts = ByteCounts(rx: directions[0].moved, tx: directions[1].moved)
    directions[0].moved = 0
    directions[1].moved = 0
    return counts
  }

  /// The transfer did not happen: the held chunk goes out on the outgoing there is.
  func resume() {
    guard let chunk = held else { return }
    held = nil
    directions[1].pending = chunk
    updateWatch()
    writePending(at: 1)
  }

  /// The flow was re-dialled through the site's link; bytes flow through `stream` from now
  /// on, the held chunk first, and the old outgoing gets RST.
  func replaceOutgoing(_ stream: any StreamPort) {
    guard let chunk = held else { return }
    held = nil
    let old = outgoing
    old.onEvent = nil
    old.watch(readable: false, writable: false)
    outgoing = stream
    observe(stream)
    directions[0].source = stream
    directions[1].destination = stream
    directions[1].pending = chunk
    old.abort()
    updateWatch()
    writePending(at: 1)
  }

  /// Weak on both ends: a stream must not keep its relay alive, and the handler must not keep the stream alive.
  private func observe(_ stream: any StreamPort) {
    stream.onEvent = { [weak self, weak stream] event in
      guard let self, let stream else { return }
      self.handle(event, from: stream)
    }
  }

  private func handle(_ event: StreamEvent, from stream: any StreamPort) {
    guard !finished else { return }
    switch event {
    case .readable:
      if let i = directions.firstIndex(where: { $0.source === stream }) { readAvailable(at: i) }
    case .writable:
      if let i = directions.firstIndex(where: { $0.destination === stream }) { writePending(at: i) }
    }
  }

  /// Rules 1, 4 and 6: read the source and write the destination while both keep up.
  private func readAvailable(at i: Int) {
    guard directions[i].isReading, i == 0 || held == nil else { return }
    for _ in 0..<Self.readsPerEvent {
      let count: Int
      switch directions[i].source.read(into: &buffer.bytes) {
      case .data(let n):
        count = n
      case .wouldBlock:
        return  // still watching readable
      case .end:
        shutDownDestination(at: i)
        return
      case .reset:
        fail(closing: directions[i].source, aborting: directions[i].destination)
        return
      }
      if i == 1, holdFirstChunk(buffer.bytes[0..<count]) { return }
      let written: Int
      switch directions[i].destination.write(buffer.bytes[0..<count]) {
      case .wrote(let n):
        written = n
      case .wouldBlock:
        written = 0
      case .reset:
        fail(closing: directions[i].destination, aborting: directions[i].source)
        return
      }
      directions[i].moved += UInt64(written)
      // A server byte that reaches the app while a transfer is dialling rules the transfer out.
      if i == 0, written > 0, held != nil {
        resume()
        guard !finished else { return }
      }
      if written == count { continue }
      // Rule 2: keep what did not fit and wait for writable before reading this source again.
      directions[i].pending = Array(buffer.bytes[written..<count])
      updateWatch()
      return
    }
  }

  /// Rule 4: the source's FIN goes out once nothing is pending; the other direction continues.
  private func shutDownDestination(at i: Int) {
    directions[i].shutDown = true
    updateWatch()
    directions[i].destination.shutdownWrite()
    if directions.allSatisfy(\.shutDown) {
      finish(.closed) { $0.close() }  // rule 5
    }
  }

  /// Rules 3 and 7: the destination takes pending bytes; the source is read again once they are all out.
  private func writePending(at i: Int) {
    guard let pending = directions[i].pending else { return }
    let written: Int
    switch directions[i].destination.write(pending[...]) {
    case .wrote(let n):
      written = n
    case .wouldBlock:
      return
    case .reset:
      fail(closing: directions[i].destination, aborting: directions[i].source)
      return
    }
    directions[i].moved += UInt64(written)
    // Server bytes that reach the app while a transfer dials rule the transfer out. These
    // were read while the app took nothing (`readAvailable`), so the hold outlived their reading.
    if i == 0, written > 0, held != nil {
      resume()
      guard !finished else { return }
    }
    guard written == pending.count else {
      directions[i].pending = Array(pending[written...])
      return
    }
    directions[i].pending = nil
    updateWatch()
    readAvailable(at: i)  // the source may have more data or its FIN waiting
  }

  /// The first chunk from the app is shown to `onFirstChunk` while no server byte reached the
  /// app; true when it is held.
  private func holdFirstChunk(_ chunk: ArraySlice<UInt8>) -> Bool {
    guard !firstChunkSeen, let onFirstChunk else { return false }
    firstChunkSeen = true
    guard directions[0].moved == 0, onFirstChunk(chunk) else { return false }
    held = Array(chunk)
    updateWatch()
    return true
  }

  /// Rules 6 and 7: the failed side is closed; the live side is aborted so its peer sees RST, not FIN.
  private func fail(closing: any StreamPort, aborting: any StreamPort) {
    finish(.reset) { stream in
      if stream === closing { stream.close() } else { stream.abort() }
    }
  }

  /// Rules 5-9: stop both streams, make exactly one closing call on each, report once.
  private func finish(_ end: RelayEnd, lastCall: @EngineActor (any StreamPort) -> Void) {
    finished = true
    for stream in [app, outgoing] { stream.watch(readable: false, writable: false) }
    lastCall(app)
    lastCall(outgoing)
    onFinish(end)
  }

  /// Rule 10: a stream watches readable while a direction reads from it and writable while a direction
  /// holds bytes for it. A held first chunk reads from nothing and waits for no one.
  private func updateWatch() {
    app.watch(readable: directions[1].isReading && held == nil, writable: directions[0].pending != nil)
    outgoing.watch(readable: directions[0].isReading, writable: directions[1].pending != nil)
  }
}
