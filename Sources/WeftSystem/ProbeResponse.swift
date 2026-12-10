import WeftCore

/// What the probe server answered, judged from the bytes received so far. Pure: the engine
/// side reads until this says the answer is complete. Apple's page is
/// `<HTML><HEAD><TITLE>Success</TITLE></HEAD><BODY>Success</BODY></HTML>` with status 200; anything else
/// that is HTTP - a redirect, another page - is a captive portal; what is not HTTP is malformed.
enum ProbeResponse {
  enum Verdict: Equatable {
    /// The bytes so far do not decide; reading goes on.
    case needMore
    case success
    case captivePortal
    case malformed
  }

  /// `HTTP/1.`, then 0 where the version digit and the three status digits go; the space is fixed.
  private static let statusLine: [UInt8] = [0x48, 0x54, 0x54, 0x50, 0x2f, 0x31, 0x2e, 0, 0x20, 0, 0, 0]

  /// Whether `byte` fits a digit slot of the status line (version or status digit).
  private static func statusDigit(_ index: Int, _ byte: UInt8) -> Bool {
    index == 7 ? byte == 0x30 || byte == 0x31 : (0x30...0x39).contains(byte)
  }

  /// - Parameter ended: no more bytes will come (the peer closed, or the reader gives up).
  static func classify(_ response: [UInt8], ended: Bool) -> Verdict {
    if response.isEmpty { return ended ? .malformed : .needMore }
    // The status line `HTTP/1.x ddd`: a byte that does not fit already can never be fixed by more.
    for (index, byte) in response.enumerated() where index < statusLine.count {
      guard byte == statusLine[index] || (statusLine[index] == 0 && statusDigit(index, byte)) else {
        return .malformed
      }
    }
    guard response.count >= statusLine.count else { return ended ? .malformed : .needMore }
    let status = response[9...11].reduce(0) { $0 * 10 + Int($1 - 0x30) }
    guard let lineEnd = response[12...].firstRange(of: [0x0d, 0x0a]) else {
      return ended ? .malformed : .needMore
    }
    if status != 200 { return .captivePortal }
    // From the status line's own CRLF: it may be the first half of the empty line.
    guard let headerEnd = response[lineEnd.lowerBound...].firstRange(of: [0x0d, 0x0a, 0x0d, 0x0a]) else {
      return ended ? .malformed : .needMore
    }
    let body = response[headerEnd.upperBound...]
    if body.firstRange(of: Array("Success".utf8)) != nil { return .success }
    // A 200 without the page is a portal once the body is whole: the peer closed, or `Content-Length`
    // bytes arrived even where a server ignores `Connection: close`.
    let whole = ended || contentLength(response[12..<headerEnd.lowerBound]).map { body.count >= $0 } == true
    return whole ? .captivePortal : .needMore
  }

  /// Value of the `Content-Length` header in `headers` (CRLF lines, the last one may lack its CRLF);
  /// nil when absent or unreadable.
  private static func contentLength(_ headers: ArraySlice<UInt8>) -> Int? {
    var rest = headers
    while !rest.isEmpty {
      let end = rest.firstRange(of: [0x0d, 0x0a])
      let stop = end.map { $0.lowerBound } ?? rest.endIndex
      let line = rest[..<stop]
      rest = end.map { rest[$0.upperBound...] } ?? rest[rest.endIndex...]
      guard let colon = line.firstIndex(of: 0x3a) else { continue }
      let name = line[..<colon]
      guard name.count == 14, zip(name, "content-length".utf8).allSatisfy({ ($0 | 0x20) == $1 }) else {
        continue
      }
      let digits = line[line.index(after: colon)...].drop(while: { $0 == 0x20 }).prefix {
        (0x30...0x39).contains($0)
      }
      return digits.isEmpty ? nil : digits.reduce(0) { $0 * 10 + Int($1 - 0x30) }
    }
    return nil
  }
}
