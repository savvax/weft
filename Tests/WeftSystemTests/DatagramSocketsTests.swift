import Darwin
import Testing
import WeftCore
import WeftEngine
import WeftShared

@testable import WeftSystem

/// Both families, for `@Test(arguments:)` (which reads the collection outside the actor).
private let families: [AddressFamily] = [.v4, .v6]

private func isConnected(_ fd: Int32) -> Bool {
  var storage = sockaddr_storage()
  var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
  return withUnsafeMutablePointer(to: &storage) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &length) == 0 }
  }
}

/// `DatagramSockets` over real loopback sockets: UDP and ICMP echo, IPv4 and IPv6, no root.
@Suite @EngineActor struct DatagramSocketsTests {
  private func open(_ kind: DatagramKind, _ family: AddressFamily) throws -> BoundDatagram {
    try #require(DatagramSockets().open(kind, family: family, via: lo0()) as? BoundDatagram)
  }

  private func loopback(_ family: AddressFamily) -> IPAddress { family == .v4 ? loopback4 : loopback6 }

  @Test(arguments: families) func udpRoundTrip(family: AddressFamily) async throws {
    let (sender, receiver) = (try open(.udp, family), try open(.udp, family))
    let loopback = loopback(family)
    // Bound to the wildcard address, port picked by the kernel.
    let senderAddress = try Fd.localEndpoint(sender.fd)
    let receiverAddress = try Fd.localEndpoint(receiver.fd)
    #expect(senderAddress.address == (family == .v4 ? .v4(0) : .v6(0)))
    #expect(senderAddress.port != 0 && receiverAddress.port != 0 && senderAddress.port != receiverAddress.port)

    var readable = 0
    receiver.onReadable = { readable += 1 }
    #expect(sender.send(ArraySlice("hi".utf8), to: Endpoint(loopback, receiverAddress.port)))
    try await waitUntil("readable") { readable > 0 }
    var buffer = [UInt8](repeating: 0, count: 16)
    let received = try #require(receiver.receive(into: &buffer))
    #expect(received.length == 2 && buffer[0..<2].elementsEqual("hi".utf8))
    // The sender is the kernel-picked port of a loopback address.
    #expect(received.from == Endpoint(loopback, senderAddress.port))
    #expect(receiver.receive(into: &buffer) == nil)

    // An empty datagram is a datagram.
    #expect(sender.send(ArraySlice(), to: Endpoint(loopback, receiverAddress.port)))
    var empty: (length: Int, from: Endpoint)?
    try await waitUntil("the empty datagram") {
      empty = receiver.receive(into: &buffer)
      return empty != nil
    }
    #expect(empty?.length == 0 && empty?.from == Endpoint(loopback, senderAddress.port))
    sender.close()
    receiver.close()
  }

  @Test func closedSocketIsInert() async throws {
    let (sender, receiver) = (try open(.udp, .v4), try open(.udp, .v4))
    let port = try Fd.localEndpoint(receiver.fd).port
    var readable = 0
    receiver.onReadable = { readable += 1 }
    receiver.close()
    receiver.close()
    var buffer = [UInt8](repeating: 0, count: 4)
    #expect(!receiver.send(ArraySlice("x".utf8), to: Endpoint(loopback4, port)))
    #expect(receiver.receive(into: &buffer) == nil)
    receiver.onReadable = { readable += 1 }
    #expect(sender.send(ArraySlice("x".utf8), to: Endpoint(loopback4, port)))
    try await Task.sleep(for: .milliseconds(200))
    #expect(readable == 0)
    sender.close()
  }

  /// UDP sends are queued off the engine (`DatagramSender`): they still arrive in order, and a datagram
  /// past the queue's limit is refused.
  @Test func queuedSendsKeepTheirOrder() async throws {
    let (sender, receiver) = (try open(.udp, .v4), try open(.udp, .v4))
    let port = try Fd.localEndpoint(receiver.fd).port
    for n in 0..<200 { #expect(sender.send([UInt8(n)][...], to: Endpoint(loopback4, port))) }
    var got: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 4)
    try await waitUntil("200 datagrams") {
      while let received = receiver.receive(into: &buffer) { got.append(buffer[received.length - 1]) }
      return got.count == 200
    }
    #expect(got == (0..<200).map { UInt8($0) })
    let tooBig = [UInt8](repeating: 0, count: DatagramSender.limit + 1)
    #expect(!sender.send(tooBig[...], to: Endpoint(loopback4, port)))
    sender.close()
    receiver.close()
  }

  /// A socket that sent only to one peer gets connected to it; the first datagram to another destination
  /// still goes out, and from then on the socket hears anyone again.
  @Test(arguments: families) func connectedToOnePeerUntilASecondOne(family: AddressFamily) async throws {
    let (socket, first, second) = (try open(.udp, family), try open(.udp, family), try open(.udp, family))
    let third = try open(.udp, family)
    let address = loopback(family)
    let (one, two) = (try Fd.localEndpoint(first.fd).port, try Fd.localEndpoint(second.fd).port)
    let me = Endpoint(address, try Fd.localEndpoint(socket.fd).port)
    var buffer = [UInt8](repeating: 0, count: 4)
    for n in 0...DatagramSender.connectAfter { #expect(socket.send([UInt8(n)][...], to: Endpoint(address, one))) }
    var count = 0
    try await waitUntil("datagrams to the first peer") {
      while first.receive(into: &buffer) != nil { count += 1 }
      return count == DatagramSender.connectAfter + 1
    }
    #expect(isConnected(socket.fd))
    #expect(socket.send([7][...], to: Endpoint(address, two)))
    try await waitUntil("a datagram to the second peer") { second.receive(into: &buffer) != nil }
    #expect(!isConnected(socket.fd))
    #expect(third.send([9][...], to: me))
    try await waitUntil("a stranger is heard") { socket.receive(into: &buffer)?.length == 1 && buffer[0] == 9 }
    for item in [socket, first, second, third] { item.close() }
  }

  /// Sends are drained in batches: a burst spanning many batches still arrives in order, and once it is
  /// sent the byte count is back to zero, so a datagram of exactly the limit is accepted.
  @Test func batchedSendsKeepTheirOrderAndReleaseTheLimit() async throws {
    let (sender, receiver) = (try open(.udp, .v4), try open(.udp, .v4))
    let port = try Fd.localEndpoint(receiver.fd).port
    let count = 1000
    var got: [Int] = []
    var buffer = [UInt8](repeating: 0, count: 4)
    for n in 0..<count {
      #expect(sender.send([UInt8(n >> 8), UInt8(n & 0xFF)][...], to: Endpoint(loopback4, port)))
      // Reading as we go keeps the receive buffer from overflowing; the yield lets batches form and drain.
      if n % 100 == 99 {
        await Task.yield()
        while let received = receiver.receive(into: &buffer), received.length == 2 {
          got.append(Int(buffer[0]) << 8 | Int(buffer[1]))
        }
      }
    }
    try await waitUntil("\(count) datagrams") {
      while let received = receiver.receive(into: &buffer), received.length == 2 {
        got.append(Int(buffer[0]) << 8 | Int(buffer[1]))
      }
      return got.count == count
    }
    #expect(got == Array(0..<count))
    let full = [UInt8](repeating: 0, count: DatagramSender.limit)
    // The count drops just after `sendto` returns, which may be after the receiver has the datagram.
    try await waitUntil("the limit released") { sender.send(full[...], to: Endpoint(loopback4, port)) }
    sender.close()
    receiver.close()
  }

  /// An echo request with checksum 0, identifier 0x1234, sequence 7 and four bytes of data.
  private func echoRequest(family: AddressFamily) -> [UInt8] {
    var request: [UInt8] = [UInt8(family == .v4 ? ICMP_ECHO : ICMP6_ECHO_REQUEST), 0, 0, 0, 0x12, 0x34, 0, 7]
    request += Array("weft".utf8)
    if family == .v4 {
      // For IPv4 the sender computes the checksum; for ICMPv6 the kernel does it on these sockets.
      let checksum = icmpChecksum(request)
      request[2] = UInt8(checksum >> 8)
      request[3] = UInt8(checksum & 0xFF)
    }
    return request
  }

  @Test(arguments: families) func echoReply(family: AddressFamily) async throws {
    let socket = try open(.icmpEcho, family)
    let loopback = loopback(family)
    let request = echoRequest(family: family)
    var readable = 0
    socket.onReadable = { readable += 1 }
    // The destination port is ignored.
    #expect(socket.send(ArraySlice(request), to: Endpoint(loopback, 9)))
    // The read source must report the reply before it is drained: a reply read first may never wake it.
    try await waitUntil("readable") { readable > 0 }
    var buffer = [UInt8](repeating: 0, count: 64)
    var answer: (length: Int, from: Endpoint)?
    try await waitUntil("the reply") {
      answer = socket.receive(into: &buffer)
      return answer != nil
    }
    let reply = try #require(answer)
    #expect(reply.from == Endpoint(loopback, 0))
    // Whole message without the IPv4 header: echo reply, same size, same sequence and data.
    #expect(reply.length == request.count)
    #expect(buffer[0] == UInt8(family == .v4 ? ICMP_ECHOREPLY : ICMP6_ECHO_REPLY) && buffer[1] == 0)
    #expect([UInt8](buffer[6..<8]) == [0, 7])
    #expect(buffer[8..<reply.length].elementsEqual("weft".utf8))
    // The identifier (bytes 4-5) came back unchanged (0x1234) for both families on macOS 27.2, but the
    // kernel may rewrite it on datagram sockets, so it is not asserted.
    socket.close()
  }
}

/// ICMP checksum (RFC 1071) of a message whose checksum field is zero.
private func icmpChecksum(_ message: [UInt8]) -> UInt16 {
  var sum: UInt32 = 0
  var index = 0
  while index < message.count {
    sum += UInt32(message[index]) << 8 | (index + 1 < message.count ? UInt32(message[index + 1]) : 0)
    index += 2
  }
  while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
  return ~UInt16(sum)
}
