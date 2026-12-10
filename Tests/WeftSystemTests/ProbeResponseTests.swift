import Testing

@testable import WeftSystem

/// `ProbeResponse.classify` on the answers a probe can meet.
@Suite struct ProbeResponseTests {
  static let applePage = Array(
    "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 69\r\nConnection: close\r\n\r\n"
      .appending("<HTML><HEAD><TITLE>Success</TITLE></HEAD><BODY>Success</BODY></HTML>").utf8)
  static let redirect = Array(
    "HTTP/1.1 302 Found\r\nLocation: http://portal.example/login\r\nContent-Length: 0\r\n\r\n".utf8)
  static let portalPage = Array(
    "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 11\r\n\r\n<html>login".utf8)

  @Test func applesPageIsSuccess() {
    #expect(ProbeResponse.classify(Self.applePage, ended: false) == .success)
    #expect(ProbeResponse.classify(Self.applePage, ended: true) == .success)
  }

  @Test func anyOtherStatusIsACaptivePortal() {
    #expect(ProbeResponse.classify(Self.redirect, ended: false) == .captivePortal)
    // The status line alone decides: no headers needed.
    #expect(ProbeResponse.classify(Array("HTTP/1.0 404 Not Found\r\n".utf8), ended: false) == .captivePortal)
  }

  @Test func anotherBodyIsACaptivePortalOnceWhole() {
    #expect(ProbeResponse.classify(Self.portalPage, ended: false) == .captivePortal)
    // Body shorter than Content-Length: more may come.
    #expect(ProbeResponse.classify(Array(Self.portalPage.dropLast(3)), ended: false) == .needMore)
    #expect(ProbeResponse.classify(Self.portalPage, ended: true) == .captivePortal)
    // Without Content-Length only the peer's close makes the body whole.
    let open = Array("HTTP/1.1 200 OK\r\n\r\n<html>login".utf8)
    #expect(ProbeResponse.classify(open, ended: false) == .needMore)
    #expect(ProbeResponse.classify(open, ended: true) == .captivePortal)
    #expect(
      ProbeResponse.classify(Array("HTTP/1.1 200 OK\r\nContent-Length: \r\n\r\nx".utf8), ended: false) == .needMore)
  }

  @Test func partialAnswersWait() {
    #expect(ProbeResponse.classify([], ended: false) == .needMore)
    #expect(ProbeResponse.classify(Array("HT".utf8), ended: false) == .needMore)
    #expect(ProbeResponse.classify(Array("HTTP/1.1 200 OK\r\n".utf8), ended: false) == .needMore)
  }

  @Test func garbageAndNothingAreMalformed() {
    #expect(ProbeResponse.classify([], ended: true) == .malformed)
    #expect(ProbeResponse.classify(Array("hello there".utf8), ended: true) == .malformed)
    #expect(ProbeResponse.classify(Array("<html>Success</html>".utf8), ended: false) == .malformed)
    #expect(ProbeResponse.classify(Array("HTTP/2.0 200 OK\r\n\r\n".utf8), ended: false) == .malformed)
    #expect(ProbeResponse.classify(Array("HTTP/1.1 ABC OK\r\n".utf8), ended: false) == .malformed)
    #expect(ProbeResponse.classify(Array("HTTP/1.1 200 OK\r\n".utf8), ended: true) == .malformed)
  }
}
