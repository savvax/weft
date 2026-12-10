import Darwin
import Dispatch
import OSLog
import WeftEngine

/// `TunPort` over the descriptor the helper sent. Every packet on a utun carries
/// four bytes in front: the address family in network byte order, `AF_INET` (2) or `AF_INET6` (30).
/// Contract: `read` and `write` are single syscalls that never block; `onReadable` fires on the engine
/// queue while it is set and a packet waits; after `close` every method is inert and nothing fires.
/// Closing the descriptor destroys the adapter with its routes - intended. The descriptor
/// closes in the cancel handler of the source, or at once when none is alive.
@EngineActor public final class UtunDevice: TunPort {
  public var onReadable: (@EngineActor () -> Void)? {
    didSet { watch(reading: onReadable != nil) }
  }
  public var onEnded: (@EngineActor () -> Void)?

  private let fd: Int32
  private var source: DispatchSourceRead?
  /// Sources created whose cancel handler has not run yet.
  private var liveSources = 0
  private var closed = false
  /// End of stream or a hard error seen by `read`. On a real Mac a utun read once returned 0 for good,
  /// and the loop that skipped it as a short packet held the engine queue at 100 % for ever.
  private var ended = false

  /// Takes ownership of `fd`. A device that cannot be made non-blocking is closed and inert.
  init(fd: Int32) {
    self.fd = fd
    do {
      try Fd.setNonBlocking(fd)
    } catch {
      Fd.close(fd)
      closed = true
    }
  }

  /// One packet, minus its header. Nil when nothing is left to read; a packet shorter than its header,
  /// or an error, is skipped rather than reported as a packet.
  public func read(into buffer: inout [UInt8]) -> Int? {
    guard !closed, !ended, !buffer.isEmpty else { return nil }
    var empty = 0
    while true {
      var header: UInt32 = 0
      let count = withUnsafeMutableBytes(of: &header) { header in
        buffer.withUnsafeMutableBytes { packet in
          let vectors = [
            iovec(iov_base: header.baseAddress, iov_len: MemoryLayout<UInt32>.size),
            iovec(iov_base: packet.baseAddress, iov_len: packet.count),
          ]
          return readv(fd, vectors, 2)
        }
      }
      if count < 0 {
        if errno == EINTR { continue }
        if errno != EAGAIN {
          Self.log.error("adapter read failed: errno \(errno, privacy: .public)")
          ended = true
        }
        return nil
      }
      // 0 is an empty datagram or the end of the stream; only the end gives it again and again.
      if count == 0 {
        empty += 1
        if empty < Self.emptyReadsForEnd { continue }
        Self.log.error("adapter stream ended")
        ended = true
        return nil
      }
      if count >= MemoryLayout<UInt32>.size { return count - MemoryLayout<UInt32>.size }
    }
  }

  /// The family comes from the IP version nibble; anything else is dropped. EAGAIN / ENOBUFS drop the
  /// packet silently: the device is full and TCP retransmits.
  public func write(_ buffer: [UInt8], length: Int) {
    guard !closed, length > 0, length <= buffer.count else { return }
    let version = buffer[0] >> 4
    guard version == 4 || version == 6 else { return }
    let header = UInt32(version == 4 ? AF_INET : AF_INET6).bigEndian
    while true {
      let count = withUnsafeBytes(of: header) { header in
        buffer.withUnsafeBufferPointer { packet in
          let vectors = [
            iovec(iov_base: UnsafeMutableRawPointer(mutating: header.baseAddress), iov_len: MemoryLayout<UInt32>.size),
            iovec(iov_base: UnsafeMutableRawPointer(mutating: packet.baseAddress), iov_len: length),
          ]
          return writev(fd, vectors, 2)
        }
      }
      if count >= 0 || errno != EINTR { return }
    }
  }

  static let emptyReadsForEnd = 64
  private static let log = Logger(subsystem: "org.weft", category: "tun")

  public func close() {
    guard !closed else { return }
    closed = true
    if let source = source {
      self.source = nil
      source.cancel()
    }
    if liveSources == 0 { Fd.close(fd) }
  }

  private func watch(reading: Bool) {
    guard !closed else { return }
    if reading, source == nil {
      let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: EngineActor.queue)
      // Strong on purpose: the owner's `close()` cancels the source, which ends the cycle and closes the device.
      source.setEventHandler {
        EngineActor.assumeIsolated {
          if !self.closed { self.onReadable?() }
          if self.ended, !self.closed, let source = self.source {
            self.source = nil
            source.cancel()  // an ended device stays readable: the source would fire for ever
            self.onEnded?()
          }
        }
      }
      source.setCancelHandler { EngineActor.assumeIsolated { self.sourceCancelled() } }
      liveSources += 1
      self.source = source
      source.resume()
    } else if !reading, let source = source {
      self.source = nil
      source.cancel()
    }
  }

  private func sourceCancelled() {
    liveSources -= 1
    if closed, liveSources == 0 { Fd.close(fd) }
  }
}
