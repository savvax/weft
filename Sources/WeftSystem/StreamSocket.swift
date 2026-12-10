import Darwin
import Dispatch
import WeftEngine

/// One TCP connection on a non-blocking BSD socket, created by `TcpSockets` with the options
/// already set. Contract: `read` and `write` are single syscalls that never block and say `.wouldBlock`;
/// `.readable` / `.writable` arrive on the engine queue only while watched; after `abort` or `close` every
/// method is a no-op and nothing fires. The descriptor closes in the cancel handler of the last source,
/// or at once when none is alive.
@EngineActor public final class StreamSocket: StreamPort {
  public var onEvent: (@EngineActor (StreamEvent) -> Void)?

  private let fd: Int32
  private var readSource: DispatchSourceRead?
  private var writeSource: DispatchSourceWrite?
  /// Sources created whose cancel handler has not run yet.
  private var liveSources = 0
  private var closed = false

  /// Takes ownership of `fd`, which must be non-blocking.
  init(fd: Int32) {
    self.fd = fd
  }

  public func read(into buffer: inout [UInt8]) -> StreamRead {
    guard !closed, !buffer.isEmpty else { return .wouldBlock }
    while true {
      let count = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
      if count > 0 { return .data(count) }
      if count == 0 { return .end }
      if errno != EINTR { return errno == EAGAIN ? .wouldBlock : .reset }
    }
  }

  public func write(_ bytes: ArraySlice<UInt8>) -> StreamWrite {
    guard !closed else { return .wouldBlock }
    while true {
      let count = bytes.withUnsafeBufferPointer { send(fd, $0.baseAddress, $0.count, 0) }
      if count >= 0 { return .wrote(count) }
      if errno != EINTR { return errno == EAGAIN ? .wouldBlock : .reset }
    }
  }

  public func shutdownWrite() {
    if !closed { _ = Darwin.shutdown(fd, SHUT_WR) }
  }

  public func abort() { shut(aborting: true) }

  public func close() { shut(aborting: false) }

  public func watch(readable: Bool, writable: Bool) {
    guard !closed else { return }
    if readable, readSource == nil {
      let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: EngineActor.queue)
      // Both handlers hold `self` strongly on purpose: `close()` / `abort()` cancels the sources, which
      // ends the cycles and closes the socket.
      source.setEventHandler { EngineActor.assumeIsolated { self.fire(.readable) } }
      source.setCancelHandler { EngineActor.assumeIsolated { self.sourceCancelled() } }
      liveSources += 1
      readSource = source
      source.resume()
    } else if !readable, let source = readSource {
      readSource = nil
      source.cancel()
    }
    if writable, writeSource == nil {
      let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: EngineActor.queue)
      source.setEventHandler { EngineActor.assumeIsolated { self.fire(.writable) } }
      source.setCancelHandler { EngineActor.assumeIsolated { self.sourceCancelled() } }
      liveSources += 1
      writeSource = source
      source.resume()
    } else if !writable, let source = writeSource {
      writeSource = nil
      source.cancel()
    }
  }

  /// Only a watched, open socket reports; a handler queued before its source was dropped stays silent.
  private func fire(_ event: StreamEvent) {
    let watching = event == .readable ? readSource != nil : writeSource != nil
    if !closed, watching { onEvent?(event) }
  }

  private func shut(aborting: Bool) {
    guard !closed else { return }
    closed = true
    if aborting { try? Fd.setAbortOnClose(fd) }
    if let source = readSource {
      readSource = nil
      source.cancel()
    }
    if let source = writeSource {
      writeSource = nil
      source.cancel()
    }
    if liveSources == 0 { Fd.close(fd) }
  }

  private func sourceCancelled() {
    liveSources -= 1
    if closed, liveSources == 0 { Fd.close(fd) }
  }
}
