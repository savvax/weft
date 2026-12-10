import WeftCore
import WeftShared

/// One session with the root helper: the adapter, its addresses, the local TCP
/// listeners and the heartbeat. The engine owns it; nothing here waits for an answer.
@EngineActor final class HelperSession {
  private enum Phase: Equatable { case down, connecting, open }

  private let helper: any HelperPort
  private let tcp: any TcpPort
  private var phase = Phase.down
  /// Set while the adapter exists.
  private(set) var info: TunInfo?
  private(set) var version: HelperVersion?
  private(set) var tun: (any TunPort)?
  /// Bound ports of the local listeners, for the packet path.
  private(set) var listeners: [AddressFamily: UInt16] = [:]

  init(helper: any HelperPort, tcp: any TcpPort) {
    self.helper = helper
    self.tcp = tcp
  }

  var isOpen: Bool { phase == .open }

  /// Asks the helper for the adapter; the answer arrives as `.opened` or `.refused`.
  func open() {
    guard phase == .down else { return }
    phase = .connecting
    helper.open()
  }

  /// Takes the adapter from `.opened`. False when the session cannot be used: no address plan, or the
  /// IPv4 listener failed to bind. The caller then releases `tun` and closes the session. The IPv6 listener
  /// is optional: the kernel may refuse or not yet accept the adapter's IPv6 address (seen as
  /// EADDRNOTAVAIL on a real Mac); IPv6 is then not captured (`hasIPv6`) and IPv4 works on.
  func opened(_ info: TunInfo, version: HelperVersion, tun: any TunPort) -> Bool {
    guard phase == .connecting, let plan = info.addresses else { return false }
    do {
      listeners = [.v4: try tcp.listen(on: plan.local4)]
    } catch {
      return false
    }
    listeners[.v6] = try? tcp.listen(on: plan.local6)
    self.info = info
    self.version = version
    self.tun = tun
    phase = .open
    return true
  }

  /// The session can carry IPv6 flows: its IPv6 listener is bound.
  var hasIPv6: Bool { listeners[.v6] != nil }

  /// Once per tick while open, from the engine queue.
  func beat() {
    guard isOpen else { return }
    helper.beat()
  }

  /// Ends the session. `close()` to the helper comes first, so the routes go while the adapter still
  /// exists, and is the last helper call.
  func close() {
    helper.close()
    tcp.stopListening()
    tun?.close()
    forget()
  }

  /// `.lost`: the helper and its routes are gone; the adapter is ours alone, so it closes
  /// with the listeners, else it and its descriptor outlive the session.
  func lost() {
    tcp.stopListening()
    tun?.onReadable = nil
    tun?.close()
    forget()
  }

  /// `.refused`: the helper's final answer to `open()`; nothing was opened.
  func refused() {
    forget()
  }

  private func forget() {
    phase = .down
    info = nil
    version = nil
    tun = nil
    listeners = [:]
  }
}
