import WeftCore
import WeftEngine
import WeftShared

@EngineActor public final class FakeDatagrams: DatagramsPort {
  public var sockets: [FakeDatagramSocket] = []
  public var openError: SocketError?

  public init() {}

  public func open(_ kind: DatagramKind, family: AddressFamily, via interface: InterfaceID) throws(SocketError)
    -> any DatagramSocket
  {
    if let e = openError { throw e }
    let s = FakeDatagramSocket(kind: kind, family: family, interface: interface)
    sockets.append(s)
    return s
  }
}

@EngineActor public final class FakeDatagramSocket: DatagramSocket {
  public let kind: DatagramKind
  public let family: AddressFamily
  public let interface: InterfaceID
  public var onReadable: (@EngineActor () -> Void)?
  public var sent: [(payload: [UInt8], to: Endpoint)] = []
  public var inbox: [(payload: [UInt8], from: Endpoint)] = []
  public private(set) var closed = false

  init(kind: DatagramKind, family: AddressFamily, interface: InterfaceID) {
    self.kind = kind
    self.family = family
    self.interface = interface
  }

  public func send(_ payload: ArraySlice<UInt8>, to destination: Endpoint) -> Bool {
    sent.append((Array(payload), destination))
    return true
  }

  public func receive(into buffer: inout [UInt8]) -> (length: Int, from: Endpoint)? {
    guard !inbox.isEmpty else { return nil }
    let d = inbox.removeFirst()
    if buffer.count < d.payload.count { buffer += [UInt8](repeating: 0, count: d.payload.count - buffer.count) }
    buffer.replaceSubrange(0..<d.payload.count, with: d.payload)
    return (d.payload.count, d.from)
  }

  public func close() { closed = true }

  public func deliver(_ payload: [UInt8], from: Endpoint) {
    inbox.append((payload, from))
    onReadable?()
  }
}
