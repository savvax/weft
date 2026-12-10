import Darwin
import Testing
import WeftEngine

@testable import WeftSystem

/// `UtunDevice` over one end of a socket pair; the test plays the kernel, prefixing packets with the utun
/// header (the family in network byte order: `AF_INET` = 2, `AF_INET6` = 30). No root, no real utun.
@Suite @EngineActor struct UtunDeviceTests {
  private let v4: [UInt8] = [0x45, 0, 0, 40, 1, 2, 3, 4]
  private let v6: [UInt8] = [0x60, 0, 0, 0, 0, 8, 59, 0, 0, 0, 0, 1]

  /// The kernel hands `packet` to the device, header included.
  private func kernelSends(_ packet: [UInt8], family: UInt8 = 2, to device: Int32) {
    let bytes: [UInt8] = [0, 0, 0, family] + packet
    _ = bytes.withUnsafeBufferPointer { send(device, $0.baseAddress, $0.count, 0) }
  }

  /// One datagram waiting at the kernel end; nil when nothing waits.
  private func kernelReceives(_ fd: Int32) -> [UInt8]? {
    var buffer = [UInt8](repeating: 0, count: 1500)
    let count = recv(fd, &buffer, buffer.count, 0)
    return count > 0 ? Array(buffer[0..<count]) : nil
  }

  @Test func readStripsTheHeader() async throws {
    let (device, kernel) = try socketPair()
    let tun = UtunDevice(fd: device)
    var fired = 0
    var buffer = [UInt8](repeating: 0, count: 1500)
    var packets: [[UInt8]] = []
    // One packet per fire, as the engine's loop drains: a packet left unread fires the level-triggered
    // source again once the handler returns, and a drained device stays quiet.
    tun.onReadable = {
      fired += 1
      if let count = tun.read(into: &buffer) { packets.append(Array(buffer[0..<count])) }
    }
    kernelSends(v4, to: kernel)
    try await waitUntil("readable") { packets.count == 1 }
    kernelSends(v4, to: kernel)
    kernelSends(v6, family: 30, to: kernel)
    try await waitUntil("readable again") { packets.count == 3 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(fired == 3)
    #expect(packets == [v4, v4, v6])
    #expect(tun.read(into: &buffer) == nil)  // EAGAIN: nothing is left
    tun.close()
  }

  @Test func shortPacketIsSkipped() throws {
    let (device, kernel) = try socketPair()
    let tun = UtunDevice(fd: device)
    // Shorter than its header: not a packet. Sent raw, since `kernelSends` adds the header.
    _ = [UInt8(0), 0].withUnsafeBufferPointer { send(kernel, $0.baseAddress, $0.count, 0) }
    kernelSends(v4, to: kernel)
    var buffer = [UInt8](repeating: 0, count: 1500)
    #expect(tun.read(into: &buffer) == v4.count && buffer[0..<v4.count].elementsEqual(v4))
    #expect(tun.read(into: &buffer) == nil)
    tun.close()
  }

  /// Seen on a real Mac: reads returned 0 for good and the engine queue spun. The end of the stream ends
  /// the device once, and it goes quiet; a single empty datagram does not.
  @Test func endOfStreamEndsTheDevice() async throws {
    let (device, kernel) = try socketPair()
    let tun = UtunDevice(fd: device)
    var buffer = [UInt8](repeating: 0, count: 1500)
    _ = send(kernel, nil, 0, 0)  // one empty datagram, then a packet
    kernelSends(v4, to: kernel)
    #expect(tun.read(into: &buffer) == v4.count)
    var ended = 0
    var fired = 0
    tun.onEnded = { ended += 1 }
    tun.onReadable = {
      fired += 1
      while tun.read(into: &buffer) != nil {}
    }
    shutdown(device, SHUT_RD)
    try await waitUntil("ended") { ended == 1 }
    try await Task.sleep(for: .milliseconds(100))
    #expect(ended == 1 && fired == 1)
    tun.close()
    Darwin.close(kernel)
  }

  @Test func writeAddsTheFamily() throws {
    let (device, kernel) = try socketPair()
    let tun = UtunDevice(fd: device)
    tun.write(v6, length: v6.count)
    #expect(kernelReceives(kernel) == [0, 0, 0, 30] + v6)
    tun.write(v4, length: 4)  // `length` bytes of the buffer
    #expect(kernelReceives(kernel) == [0, 0, 0, 2] + Array(v4[0..<4]))
    tun.write([0x70, 1, 2], length: 3)  // not IP: dropped
    tun.write([], length: 0)
    #expect(kernelReceives(kernel) == nil)
    tun.close()
  }

  @Test func closeIsFinal() async throws {
    let (device, kernel) = try socketPair()
    let tun = UtunDevice(fd: device)
    tun.close()
    tun.close()
    // Closing the descriptor destroys the adapter: the kernel end sees the close.
    #expect(peerClosed(kernel))
    var buffer = [UInt8](repeating: 0, count: 16)
    #expect(tun.read(into: &buffer) == nil)
    tun.write(v4, length: v4.count)
    var fired = 0
    tun.onReadable = { fired += 1 }
    try await Task.sleep(for: .milliseconds(100))
    #expect(fired == 0)
  }

  @Test func closedWhileWatchedClosesTheDescriptor() async throws {
    let (device, kernel) = try socketPair()
    let tun = UtunDevice(fd: device)
    var fired = 0
    var buffer = [UInt8](repeating: 0, count: 1500)
    tun.onReadable = {
      fired += 1
      _ = tun.read(into: &buffer)
    }
    kernelSends(v4, to: kernel)
    try await waitUntil("readable") { fired >= 1 }
    tun.close()
    // The descriptor closes in the cancel handler of the source, a moment later.
    try await waitUntil("the kernel end sees the close") { peerClosed(kernel) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(fired == 1)  // drained before the close, nothing fires after it
  }
}
