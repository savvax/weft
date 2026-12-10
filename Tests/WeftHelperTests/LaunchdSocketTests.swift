import Darwin
import Testing

@testable import weft_helper

/// The handler the poll loop installs for `SIGTERM` (launchd's), `SIGINT` and `SIGHUP` only
/// sets the flag it acts on. Delivered for real: a handler that were not a plain C function would end the
/// test process instead of returning.
@Test func stopSignalHandlersOnlySetTheFlag() {
  // The test harness blocks signals on its threads and refuses thread-directed delivery, so the signal
  // goes to the process and is taken by this thread: unblocked first, then awaited briefly.
  var mask = sigset_t()
  for number in [SIGTERM, SIGINT, SIGHUP] {
    sigemptyset(&mask)
    sigaddset(&mask, number)
    sigprocmask(SIG_UNBLOCK, &mask, nil)
    LaunchdSocket.stopRequested = false
    signal(number, LaunchdSocket.noteStop)
    kill(getpid(), number)
    for _ in 0..<1_000 where !LaunchdSocket.stopRequested { usleep(1_000) }
    #expect(LaunchdSocket.stopRequested, "signal \(number) was not noted")
  }
}
