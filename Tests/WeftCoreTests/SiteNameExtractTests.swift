import Testing

@testable import WeftCore

private func u16(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 0xff), UInt8(value & 0xff)] }

private func u24(_ value: Int) -> [UInt8] { [UInt8(value >> 16 & 0xff)] + u16(value) }

/// A TLS record with a ClientHello: a session id, one cipher suite, `leading` nameless extensions, then
/// `server_name` last, so the name is found only by walking the whole message.
private func clientHello(
  host: String, leading: Int = 1, recordType: UInt8 = 22, recordVersion: Int = 0x0303,
  handshakeType: UInt8 = 1
) -> [UInt8] {
  var extensions: [UInt8] = []
  for i in 0..<leading { extensions += u16(100 + i) + u16(0) }
  let name = Array(host.utf8)
  let entry = [0] + u16(name.count) + name
  let list = u16(entry.count) + entry
  extensions += u16(0) + u16(list.count) + list
  var hello: [UInt8] = [0x03, 0x03]
  hello += [UInt8](repeating: 0x11, count: 32)
  hello += [4, 1, 2, 3, 4]
  hello += u16(2) + [0x13, 0x01]
  hello += [1, 0]
  hello += u16(extensions.count) + extensions
  let handshake = [handshakeType] + u24(hello.count) + hello
  return [recordType] + u16(recordVersion) + u16(handshake.count) + handshake
}

/// The site name from the first segment an application sends, TLS or HTTP/1.x. Nothing else is
/// read, every cut or malformed byte is refused and nothing traps.
@Suite struct SiteNameExtractTests {
  private func http(_ text: String) -> String? { SiteName.extract(Array(text.utf8)[...]) }

  @Test func sniAfterOtherExtensions() {
    let hello = clientHello(host: "WWW.Example.COM", leading: 3)
    #expect(SiteName.extract(hello[...]) == "www.example.com")
    #expect(SiteName.extract(clientHello(host: "example.com.", leading: 0)[...]) == "example.com")
    #expect(SiteName.extract(clientHello(host: "_dmarc.example.org")[...]) == "_dmarc.example.org")
    #expect(SiteName.extract(clientHello(host: "exa_mple-.com")[...]) == "exa_mple-.com")
    #expect(SiteName.extract(clientHello(host: "192.0.2.1")[...]) == nil)
    #expect(SiteName.extract(clientHello(host: "bad!host.example")[...]) == nil)
    #expect(SiteName.extract(clientHello(host: String(repeating: "a.", count: 125) + "com")[...])?.count == 253)
    #expect(SiteName.extract(clientHello(host: String(repeating: "a.", count: 130) + "com")[...]) == nil)
  }

  @Test func tlsEnvelopeMustMatch() {
    #expect(SiteName.extract(clientHello(host: "example.com", recordType: 23)[...]) == nil)
    #expect(SiteName.extract(clientHello(host: "example.com", recordVersion: 0x0300)[...]) == nil)
    #expect(SiteName.extract(clientHello(host: "example.com", recordVersion: 0x0304)[...]) == "example.com")
    #expect(SiteName.extract(clientHello(host: "example.com", handshakeType: 2)[...]) == nil)
    #expect(SiteName.extract(clientHello(host: "example.com", leading: 0)[1...]) == nil)
    #expect(SiteName.extract([]) == nil)
  }

  /// The name is the last thing in the message: every proper prefix cuts it, and none may trap.
  @Test func everyPrefixOfAClientHelloIsRefused() {
    let hello = clientHello(host: "www.example.com", leading: 2)
    for end in 0..<hello.count {
      #expect(SiteName.extract(hello[..<end]) == nil, "prefix of \(end) bytes")
    }
    #expect(SiteName.extract(hello[...]) == "www.example.com")
  }

  /// A ClientHello that spans records arrives with lengths running past the segment: the name is still
  /// read when it lies inside, and refused when it is the cut part.
  @Test func lengthsMayRunPastTheSegmentWhileTheNameIsInside() {
    let name = "www.example.com"
    // Where the `server_name` extension starts: extensions length (2), type (2), length (2), list (2).
    let start = clientHello(host: name, leading: 0).count - name.count - 9 - 2
    var inflatedList = clientHello(host: name, leading: 0)
    inflatedList[start + 1] += 100
    inflatedList[start + 7] += 100
    #expect(SiteName.extract(inflatedList[...]) == name)
    var cutName = clientHello(host: name, leading: 0)
    cutName[start + 10] += 1
    #expect(SiteName.extract(cutName[...]) == nil)
  }

  @Test func garbageIsRefusedWithoutTrapping() {
    let patterns: [[UInt8]] = [
      Array(UInt8(0)...UInt8(255)),
      [UInt8](repeating: 0x16, count: 64),
      (0..<600).map { UInt8(truncatingIfNeeded: $0 &* 31) },
      [0x16, 0x03, 0x01, 0xff, 0xff, 0x01, 0xff, 0xff, 0xff] + [UInt8](repeating: 0xff, count: 40),
      [0x16, 0x03, 0x01, 0x00, 0x20, 0x01, 0x00, 0x00, 0x1a] + [UInt8](repeating: 0, count: 26),
      Array("GET / HTTP/1.1\r\nHost: ".utf8) + [0xff, 0xfe, 0x80] + Array("\r\n\r\n".utf8),
    ]
    for pattern in patterns {
      for end in 0...pattern.count { _ = SiteName.extract(pattern[..<end]) }
      #expect(SiteName.extract(pattern[...]) == nil)
    }
  }

  @Test func httpHostHeader() {
    #expect(http("GET / HTTP/1.1\r\nHost: Example.COM:443\r\nAccept: */*\r\n\r\n") == "example.com")
    #expect(http("POST /x HTTP/1.1\r\nX-A: 1\r\nhOsT : foo.example.org \t\r\n\r\n") == "foo.example.org")
    #expect(http("OPTIONS * HTTP/1.0\r\nHost:example.com\r\n") == "example.com")
    #expect(http("CONNECT db.example.net:8443 HTTP/1.1\r\nHost: db.example.net\r\n\r\n") == "db.example.net")
    #expect(http("DELETE / HTTP/1.1\r\nHost: localhost\r\n\r\n") == "localhost")
    for method in ["GET", "POST", "HEAD", "PUT", "DELETE", "OPTIONS", "PATCH", "CONNECT"] {
      let request = "\(method) / HTTP/1.1\r\nHost: \(method.lowercased()).example\r\n\r\n"
      #expect(http(request) == "\(method.lowercased()).example")
    }
  }

  @Test func httpHostRefusals() {
    // IP literals, with or without a port and brackets.
    #expect(http("GET / HTTP/1.1\r\nHost: [2001:db8::1]:443\r\n\r\n") == nil)
    #expect(http("GET / HTTP/1.1\r\nHost: [2001:db8::1]\r\n\r\n") == nil)
    #expect(http("GET / HTTP/1.1\r\nHost: 192.0.2.1:8080\r\n\r\n") == nil)
    // The line is cut: a bare LF or the end of the segment does not end it.
    #expect(http("GET / HTTP/1.1\r\nHost: example.com") == nil)
    #expect(http("GET / HTTP/1.1\r\nHost: example.com\n\r\n") == nil)
    #expect(http("GET / HTTP/1.1\r\nHost: example.com\r") == nil)
    // Not the Host header, not a header, wrong method, past the end of the headers, or empty.
    #expect(http("GET / HTTP/1.1\r\nX-Host: example.com\r\n\r\n") == nil)
    #expect(http("GET / HTTP/1.1\r\nHostname: example.com\r\n\r\n") == nil)
    #expect(http("GET /Host:example.com HTTP/1.1\r\nX: y\r\n\r\n") == nil)
    #expect(http("TRACE / HTTP/1.1\r\nHost: example.com\r\n\r\n") == nil)
    #expect(http("GET / HTTP/1.1\r\n\r\nHost: example.com\r\n") == nil)
    #expect(http("GET / HTTP/1.1\r\nHost:\r\n\r\n") == nil)
    #expect(http("\0GET / HTTP/1.1\r\nHost: example.com\r\n\r\n") == nil)
    // Only the first 4 096 bytes are looked at.
    let far = "GET / HTTP/1.1\r\nX-Pad: " + String(repeating: "a", count: 5000) + "\r\nHost: example.com\r\n\r\n"
    let near = "GET / HTTP/1.1\r\nX-Pad: " + String(repeating: "a", count: 4000) + "\r\nHost: example.com\r\n\r\n"
    #expect(http(far) == nil)
    #expect(http(near) == "example.com")
  }
}
