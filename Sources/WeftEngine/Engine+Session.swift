import WeftCore
import WeftShared

extension Engine {
  /// The app quits: captures go, the helper session closes and the adapter with its routes goes with it.
  /// The persisted "enabled" setting is not touched, so the next start resumes.
  public func stop() {
    disable()
  }

  func helperEvent(_ event: HelperEvent) {
    switch event {
    case .opened(let info, let version, let tun): opened(info, version: version, tun: tun)
    case .captureSet(let v4, let v6):
      // A reply that differs from the wish is not answered at once: the next tick's evaluation
      // asks again, at most one request per tick.
      guard session.isOpen else { return }
      mode.confirm(v4: v4, v6: v6)
    case .refused(let refusal):
      guard isEnabled else { return }
      // A refused `capture` or `beat` arrives with the session open: the adapter, listeners and flows go
      // with it, as when the adapter ends; only forgetting it left the adapter open and its reads unanswered.
      if session.isOpen { closeOpenSession() } else { session.refused() }
      fail(Self.problem(for: refusal))
    case .lost:
      guard isEnabled else { return }  // a lost connection is also the answer to a pending `open()`
      for family in mode.capturing { captureStopped(family) }
      sessionEnded()
      session.lost()
      mode.reset()
      oracle.adapterChanged(to: nil)
      fail(.unavailable)
    }
  }

  /// The adapter ended under us: everything goes as on `.lost`, and the helper connection is closed too,
  /// so the helper takes its routes away.
  private func adapterEnded() {
    guard isEnabled, session.isOpen else { return }
    closeOpenSession()
    fail(.unavailable)
  }

  private func closeOpenSession() {
    for family in mode.capturing { captureStopped(family) }
    sessionEnded()
    session.close()
    mode.reset()
    oracle.adapterChanged(to: nil)
  }

  private func opened(_ info: TunInfo, version: HelperVersion, tun: any TunPort) {
    guard isEnabled, let plan = info.addresses, session.opened(info, version: version, tun: tun),
      let port4 = session.listeners[.v4]
    else {  // a late answer to a session we already ended, or no usable adapter
      tun.close()
      session.close()
      if isEnabled { fail(.unavailable) }
      return
    }
    director.nat = NatTable(
      plan: plan, listenerPort4: port4, listenerPort6: session.listeners[.v6] ?? 0, capacity: tuning.maxTcpFlows)
    udp.adapterMTU = Int(info.mtu)
    tun.onReadable = { [weak self] in self?.tunReadable() }
    tun.onEnded = { [weak self] in self?.adapterEnded() }
    oracle.adapterChanged(to: info.name)
    mode.reset()
    linksChanged()
  }
}
