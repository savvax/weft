import AppKit
import Dispatch
import Foundation
import WeftCore
import WeftEngine
import WeftSystem

/// The macOS ports: the implementations of WeftSystem. The store lives in the app's support
/// directory, next to the console's socket.
@EngineActor func makePorts() -> EnginePorts {
  EnginePorts(
    helper: HelperClient(), routes: RouteSocket(), links: LinkMonitor(), tcp: TcpSockets(),
    datagrams: DatagramSockets(), probe: Prober(),
    store: JSONStore(directory: ControlProtocol.defaultDirectory()))
}

/// Unix time of the start of the local day or month containing `date`. The engine reads no
/// clock and knows no calendar, so the app supplies this. A calendar without such intervals (none of the
/// shipped ones) gets UTC days, so the start stays put and quotas are not reset every tick.
func periodStart(_ period: QuotaPeriod, at date: Date, calendar: Calendar) -> Int64 {
  let component: Calendar.Component = period == .day ? .day : .month
  let start =
    calendar.dateInterval(of: component, for: date)?.start
    ?? Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / 86_400) * 86_400)
  return Int64(start.timeIntervalSince1970)
}

/// The composition root: builds the engine from the ports and owns what must live as long as
/// the app - the listener count, the console's socket, the ticker - and the ways to end it. It lives for
/// the whole process: the quit hook it installs retains it.
@EngineActor final class Composition {
  let engine: Engine
  private let ports: EnginePorts
  private var listeners = Listeners()
  private let ticker: Ticker
  private var controlSocket: ControlSocket?
  private var terminateObserver: NSObjectProtocol?
  private var signalSources: [DispatchSourceSignal] = []

  /// Loads the persisted state and subscribes to the ports. Does not enable Weft.
  init(ports: EnginePorts) {
    self.ports = ports
    let engine = Engine(ports: ports, tuning: .standard, now: processClock())
    engine.periodStart = { periodStart($0, at: Date(), calendar: .current) }
    engine.start()
    self.engine = engine
    ticker = Ticker { engine.tick() }
  }

  /// The console's socket and the one-second tick. A socket that cannot start (another instance is
  /// running) is logged and the app goes on without the console.
  func start(controlPath: String = ControlProtocol.socketURL(in: ControlProtocol.defaultDirectory()).path) {
    let socket = ControlSocket(path: controlPath) { [self] command in await serve(command) }
    do {
      try socket.start()
      controlSocket = socket
    } catch {
      warn("control socket unavailable: \(error); another Weft running? The console stays off.")
    }
    ticker.start()
  }

  /// One console request: a listener while it runs, the command if any, then a snapshot.
  private func serve(_ command: UserCommand?) -> StatusSnapshot {
    listener(true)
    defer { listener(false) }
    if let command { engine.handle(command) }
    return engine.snapshot
  }

  /// A window opened or closed, a request started or ended. The engine is told only when the count
  /// crosses zero.
  func listener(_ on: Bool) {
    let crossed = on ? listeners.add() : listeners.remove()
    if crossed { engine.setListening(on) }
  }

  var listening: Bool { listeners.listening }

  /// Quit: the captures go and the helper session closes, the persisted "enabled" stays,
  /// and a pending save is written before the process ends.
  func stop() {
    ticker.stop()
    controlSocket?.stop()
    engine.stop()
    (ports.store as? JSONStore)?.flushNow()
  }

  /// The GUI app quits: `stop()` on the engine actor, synchronously, before the process goes.
  func quitOnTermination() {
    terminateObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: nil
    ) { _ in EngineActor.queue.sync { EngineActor.assumeIsolated { self.stop() } } }
  }

  /// SIGTERM / SIGINT end `weft --headless` like Quit ends the app, with exit 0. The default action is
  /// ignored first, or it would kill the process before the source fires.
  func quitOnSignals() {
    for number in [SIGTERM, SIGINT] {
      signal(number, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: number, queue: EngineActor.queue)
      source.setEventHandler {
        EngineActor.assumeIsolated {
          self.stop()
          exit(0)
        }
      }
      source.resume()
      signalSources.append(source)
    }
  }
}

/// `weft --headless`: the composition without the interface, for tests and CI on a machine with the
/// helper. Built on the engine queue synchronously, so the console socket is up when the main queue
/// starts. Never returns.
func runHeadless() -> Never {
  EngineActor.queue.sync {
    EngineActor.assumeIsolated {
      let composition = Composition(ports: makePorts())
      composition.start()
      composition.quitOnSignals()
    }
  }
  dispatchMain()
}

func warn(_ message: String) {
  FileHandle.standardError.write(Data((message + "\n").utf8))
}
