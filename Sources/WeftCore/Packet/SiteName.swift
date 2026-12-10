import WeftShared

/// Site name from the first segment an app sends. Reads nothing else; changes nothing.
public enum SiteName {
  /// SNI from a TLS ClientHello, or the `Host` header of an HTTP/1.x request; lowercase, without port.
  /// Nil when the segment is neither or is truncated before the name.
  public static func extract(_ segment: ArraySlice<UInt8>) -> String? {
    guard let first = segment.first else { return nil }
    return first == 22 ? serverName(segment) : hostHeader(segment)
  }

  /// Registrable domain (eTLD+1) using the embedded public suffix snapshot: "a.b.example.co.uk" ->
  /// "example.co.uk". Returns the input when it has no registrable part. Lowercase.
  public static func registrableDomain(_ host: String) -> String {
    let name = host.lowercased()
    if IPAddress(name) != nil { return name }
    let labels = name.split(separator: ".")
    guard !labels.isEmpty else { return name }
    // The longest listed suffix of the trailing labels is the public suffix; an unlisted last label is one
    // too (any generic TLD), so the search stops there.
    var suffix = labels.count
    while suffix > 1, !PublicSuffixes.all.contains(labels.suffix(suffix).joined(separator: ".")) { suffix -= 1 }
    guard suffix < labels.count else { return labels.joined(separator: ".") }
    return labels.suffix(suffix + 1).joined(separator: ".")
  }

  /// RFC 8446 section 4.1.2. Length fields are stepped over, not enforced: a ClientHello that spans several
  /// records or segments arrives cut anywhere, so the walk simply stops at the end of the bytes and the
  /// name is taken only when it lies completely inside (`hostName`).
  private static func serverName(_ segment: ArraySlice<UInt8>) -> String? {
    var reader = Reader(segment)
    guard let type = reader.u8(), type == 22, let version = reader.u16(), (0x0301...0x0304).contains(version),
      reader.skip(2),
      let handshake = reader.u8(), handshake == 1,
      reader.skip(3 + 2 + 32)
    else { return nil }
    guard let session = reader.u8(), reader.skip(Int(session)),
      let ciphers = reader.u16(), reader.skip(Int(ciphers)),
      let methods = reader.u8(), reader.skip(Int(methods)),
      reader.skip(2)
    else { return nil }
    while reader.remaining >= 4 {
      guard let kind = reader.u16(), let length = reader.u16() else { return nil }
      let body = reader.prefix(Int(length))
      if kind == 0, let name = hostName(body) { return name }
    }
    return nil
  }

  /// RFC 6066 section 3: list length, then entries of a name type, a length and a name; type 0 is `host_name`.
  /// Nil when the name is cut short by the end of the bytes.
  private static func hostName(_ body: ArraySlice<UInt8>) -> String? {
    var reader = Reader(body)
    guard reader.skip(2) else { return nil }
    while reader.remaining >= 3 {
      guard let type = reader.u8(), let length = reader.u16() else { return nil }
      let name = reader.prefix(Int(length))
      if type == 0 { return name.count == Int(length) ? normalize(name) : nil }
    }
    return nil
  }

  private static let methods = ["GET ", "POST ", "HEAD ", "PUT ", "DELETE ", "OPTIONS ", "PATCH ", "CONNECT "]
  private static let crlf: [UInt8] = [0x0D, 0x0A]

  /// RFC 9112 section 5: the request line is skipped, header lines follow until an empty line, and only the first
  /// 4 096 bytes are looked at. A line that does not end with CRLF is cut: nothing is guessed.
  private static func hostHeader(_ segment: ArraySlice<UInt8>) -> String? {
    guard methods.contains(where: { segment.starts(with: $0.utf8) }) else { return nil }
    var rest = segment.prefix(4096)
    guard let requestLine = rest.firstRange(of: crlf) else { return nil }
    rest = rest[requestLine.upperBound...]
    while let end = rest.firstRange(of: crlf) {
      let line = rest[..<end.lowerBound]
      if line.isEmpty { return nil }
      if let host = hostValue(line) { return host }
      rest = rest[end.upperBound...]
    }
    return nil
  }

  /// The value of a `Host` header line: the name is case-insensitive and spaces may surround the colon;
  /// the port and IPv6 brackets go ("[::1]:443" -> "::1", which the charset then refuses).
  private static func hostValue(_ line: ArraySlice<UInt8>) -> String? {
    let text = String(decoding: line, as: UTF8.self)
    guard text.prefix(4).lowercased() == "host" else { return nil }
    let rest = text.dropFirst(4).drop(while: isSpace)
    guard rest.first == ":" else { return nil }
    let value = String(rest.dropFirst().drop(while: isSpace).reversed().drop(while: isSpace).reversed())
    var host = value
    if host.hasPrefix("[") {
      guard let close = host.firstIndex(of: "]") else { return nil }
      host = String(host[host.index(after: host.startIndex)..<close])
    } else if let colon = host.lastIndex(of: ":") {
      host = String(host[..<colon])
    }
    return normalize(host.utf8)
  }

  private static func isSpace(_ character: Character) -> Bool { character == " " || character == "\t" }

  /// The rules for a name read from a segment: ASCII letters, digits, `-`, `.`, `_`; lowercase, without
  /// the root dot, at most 253 bytes (RFC 1035 section 2.3.4), and not an IP literal (the bytes are
  /// the application's, so every check refuses rather than trusts).
  private static func normalize(_ bytes: some Sequence<UInt8>) -> String? {
    var name: [UInt8] = []
    for byte in bytes {
      guard let allowed = lowercased(byte) else { return nil }
      name.append(allowed)
    }
    if name.last == UInt8(ascii: ".") { name.removeLast() }
    let text = String(decoding: name, as: UTF8.self)
    guard !name.isEmpty, name.count <= 253, IPAddress(text) == nil else { return nil }
    return text
  }

  private static func lowercased(_ byte: UInt8) -> UInt8? {
    switch byte {
    case UInt8(ascii: "A")...UInt8(ascii: "Z"): byte + 32
    case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"),
      UInt8(ascii: "."), UInt8(ascii: "_"):
      byte
    default: nil
    }
  }

  /// Sequential reader over attacker-controlled bytes: every read fails (nil) instead of trapping once
  /// it would run past the end, so a cut or malformed segment is refused.
  private struct Reader {
    private let bytes: ArraySlice<UInt8>
    private var at = 0

    init(_ bytes: ArraySlice<UInt8>) { self.bytes = bytes }

    var remaining: Int { bytes.count - at }

    mutating func u8() -> UInt8? {
      guard remaining >= 1 else { return nil }
      let byte = bytes[bytes.startIndex + at]
      at += 1
      return byte
    }

    mutating func u16() -> UInt16? {
      guard let high = u8(), let low = u8() else { return nil }
      return UInt16(high) << 8 | UInt16(low)
    }

    /// Steps over `count` bytes; false when fewer remain.
    mutating func skip(_ count: Int) -> Bool {
      guard count <= remaining else { return false }
      at += count
      return true
    }

    /// The next `count` bytes, or all that remain when fewer.
    mutating func prefix(_ count: Int) -> ArraySlice<UInt8> {
      let start = bytes.startIndex + at
      let end = start + min(count, remaining)
      at = end - bytes.startIndex
      return bytes[start..<end]
    }
  }
}
