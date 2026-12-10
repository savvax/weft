import Darwin

/// File descriptors passed along with a message over a Unix socket (`SCM_RIGHTS`): how the helper hands
/// over the adapter's descriptor. One descriptor per message, which is all the protocol has.
enum Ancillary {
  enum Received {
    /// The bytes read and the descriptor that came with them, if any.
    case bytes(Int, descriptor: Int32?)
    /// The peer closed its end.
    case end
    case wouldBlock
    case failed
  }

  /// One `cmsghdr` followed by one `Int32`: `CMSG_SPACE(sizeof(int))` on Darwin.
  private static let controlSize = MemoryLayout<cmsghdr>.size + MemoryLayout<Int32>.size

  /// One `recvmsg` on a non-blocking stream socket, filling `buffer` from its start. A descriptor arrives
  /// with the first bytes of its message, so a message read in pieces keeps it in its first piece.
  static func receive(from socket: Int32, into buffer: inout [UInt8]) -> Received {
    var control = [UInt8](repeating: 0, count: controlSize)
    return control.withUnsafeMutableBytes { control in
      buffer.withUnsafeMutableBytes { payload in
        var vector = iovec(iov_base: payload.baseAddress, iov_len: payload.count)
        var message = msghdr()
        message.msg_control = control.baseAddress
        message.msg_controllen = socklen_t(control.count)
        return withUnsafeMutablePointer(to: &vector) { vectors in
          message.msg_iov = vectors
          message.msg_iovlen = 1
          while true {
            let count = recvmsg(socket, &message, 0)
            if count > 0 { return received(count, from: control) }
            if count == 0 { return .end }
            if errno != EINTR { return errno == EAGAIN ? .wouldBlock : .failed }
          }
        }
      }
    }
  }

  /// The bytes and the descriptor in the first control message, when it is an `SCM_RIGHTS` one.
  private static func received(_ count: Int, from control: UnsafeMutableRawBufferPointer) -> Received {
    let header = control.loadUnaligned(as: cmsghdr.self)
    guard header.cmsg_len >= socklen_t(controlSize), header.cmsg_level == SOL_SOCKET,
      header.cmsg_type == SCM_RIGHTS
    else { return .bytes(count, descriptor: nil) }
    let descriptor = control.loadUnaligned(fromByteOffset: MemoryLayout<cmsghdr>.size, as: Int32.self)
    return .bytes(count, descriptor: descriptor)
  }
}
