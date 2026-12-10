import Testing
import WeftShared

@testable import weft_helper

private let info = TunInfo(unit: 3, plan: 1, mtu: 1500)
private func refused(_ status: HelperStatus) -> [Session.Action] {
  [.respond(HelperResponse(status: status), descriptor: nil), .end]
}

private func opened() -> Session {
  var session = Session(now: 0)
  session.begin(now: 0)
  #expect(session.request(HelperRequest(.open), now: 1) == [.openTun])
  #expect(session.opened(42, info, hasV6: true) == [.respond(HelperResponse(status: .ok, tun: info), descriptor: 42)])
  return session
}

/// An open session whose capture request at t = 2 installed both families.
private func captured() -> Session {
  var session = opened()
  #expect(session.request(HelperRequest(.capture(v4: true, v6: true)), now: 2) == [.setRoutes(v4: true, v6: true)])
  #expect(
    session.routesSet(v4: true, v6: true)
      == [.respond(HelperResponse(status: .ok, capturedV4: true, capturedV6: true), descriptor: nil)])
  return session
}

@Test func openAnswersOncePerSession() {
  var session = opened()
  #expect(session.request(HelperRequest(.open), now: 3) == refused(.badRequest))
  #expect(!session.isActive)
  // A second `opened` for a session that never asked is ignored.
  var idle = Session(now: 0)
  #expect(idle.opened(7, info, hasV6: true) == [])
}

@Test func failedOpenKeepsTheSessionForARetry() {
  var session = Session(now: 0)
  session.begin(now: 0)
  #expect(session.request(HelperRequest(.open), now: 1) == [.openTun])
  #expect(session.opened(-1, nil, hasV6: false) == [.respond(HelperResponse(status: .failed), descriptor: nil)])
  #expect(session.isActive)
  #expect(session.request(HelperRequest(.open), now: 2) == [.openTun])
}

@Test func captureBeforeOpenIsABadRequest() {
  var session = Session(now: 0)
  session.begin(now: 0)
  #expect(session.request(HelperRequest(.capture(v4: false, v6: false)), now: 1) == refused(.badRequest))
}

@Test func captureReportsWhatEndedUpInstalled() {
  var session = opened()
  #expect(session.request(HelperRequest(.capture(v4: true, v6: true)), now: 2) == [.setRoutes(v4: true, v6: true)])
  #expect(
    session.routesSet(v4: true, v6: false) == [.respond(HelperResponse(status: .ok, capturedV4: true), descriptor: nil)]
  )
  // Results nobody waits for are dropped.
  #expect(session.routesSet(v4: false, v6: false) == [])
  // Asking for the same state again is fine and answers again.
  #expect(session.request(HelperRequest(.capture(v4: true, v6: false)), now: 3) == [.setRoutes(v4: true, v6: false)])
  #expect(session.routesSet(v4: true, v6: false).count == 1)
}

@Test func noIPv6RoutesWithoutAnIPv6Address() {
  var session = Session(now: 0)
  session.begin(now: 0)
  _ = session.request(HelperRequest(.open), now: 1)
  _ = session.opened(42, info, hasV6: false)
  #expect(session.request(HelperRequest(.capture(v4: true, v6: true)), now: 2) == [.setRoutes(v4: true, v6: false)])
}

@Test func closeRemovesRoutesAndEndsTheSession() {
  var session = captured()
  #expect(
    session.request(HelperRequest(.close), now: 3)
      == [.setRoutes(v4: false, v6: false), .respond(HelperResponse(status: .ok), descriptor: nil), .end])
  #expect(!session.isActive)
  #expect(session.request(HelperRequest(.beat), now: 4) == [])
  // Ten seconds after the session ended the helper still exits.
  #expect(session.tick(now: 10_002) == [])
  #expect(session.tick(now: 10_003) == [.exit])
}

@Test func disconnectRemovesRoutes() {
  var session = captured()
  #expect(session.disconnect(now: 3) == [.setRoutes(v4: false, v6: false), .end])
  #expect(session.disconnect(now: 4) == [])
  var idle = opened()
  #expect(idle.disconnect(now: 3) == [.end])
}

@Test func watchdogRemovesRoutesAfterThreeSecondsOnlyWhileInstalled() {
  var session = captured()  // last request at t = 2
  #expect(session.tick(now: 3_001) == [])
  #expect(session.tick(now: 3_002) == [.setRoutes(v4: false, v6: false)])
  // The session stays, nothing repeats, and a later capture may reinstall.
  #expect(session.isActive)
  #expect(session.tick(now: 9_000) == [])
  #expect(
    session.request(HelperRequest(.capture(v4: false, v6: true)), now: 9_001) == [.setRoutes(v4: false, v6: true)])
  var withoutRoutes = opened()  // last request at t = 1
  #expect(withoutRoutes.tick(now: 500_000) == [])
  #expect(withoutRoutes.isActive)
}

@Test func beatRefreshesTheWatchdogAndEchoesTheFlags() {
  var session = captured()  // last request at t = 2
  #expect(
    session.request(HelperRequest(.beat), now: 2_500)
      == [.respond(HelperResponse(status: .ok, capturedV4: true, capturedV6: true), descriptor: nil)])
  #expect(session.tick(now: 5_499) == [])
  #expect(session.tick(now: 5_500) == [.setRoutes(v4: false, v6: false)])
}

@Test func versionMismatchAndGarbageEndTheSession() {
  var session = Session(now: 0)
  session.begin(now: 0)
  #expect(
    session.request(HelperRequest(.open, major: 2), now: 1)
      == [.respond(HelperResponse(status: .versionMismatch, major: 1, minor: 0), descriptor: nil), .end])
  session.begin(now: 2)
  #expect(session.request(nil, now: 3) == refused(.badRequest))
  // Nothing is answered once the session is over.
  #expect(session.request(HelperRequest(.beat), now: 4) == [])
}

@Test func helperExitsAfterTenSecondsWithoutAClient() {
  var session = Session(now: 100)
  #expect(session.tick(now: 10_099) == [])
  #expect(session.tick(now: 10_100) == [.exit])
  session.begin(now: 10_100)
  #expect(session.disconnect(now: 20_000) == [.end])
  #expect(session.tick(now: 29_999) == [])
  #expect(session.tick(now: 30_000) == [.exit])
}

@Test func aNewSessionStartsClean() {
  var session = captured()
  _ = session.disconnect(now: 3)
  session.begin(now: 4)
  #expect(session.tick(now: 1_000_000) == [])
  #expect(session.request(HelperRequest(.open), now: 1_000_001) == [.openTun])
  #expect(session.opened(9, info, hasV6: true) == [.respond(HelperResponse(status: .ok, tun: info), descriptor: 9)])
  #expect(
    session.request(HelperRequest(.capture(v4: false, v6: true)), now: 1_000_002) == [.setRoutes(v4: false, v6: true)])
  #expect(
    session.request(HelperRequest(.beat), now: 1_000_003) == [.respond(HelperResponse(status: .ok), descriptor: nil)])
}

/// A stop signal takes the routes down and ends the helper with status 0, through `.exit`.
@Test func stopRemovesRoutesEndsTheSessionAndExits() {
  var session = captured()
  #expect(session.stop() == [.setRoutes(v4: false, v6: false), .end, .exit])
  var idle = opened()
  #expect(idle.stop() == [.end, .exit])
}
