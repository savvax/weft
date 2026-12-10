/// Wire protocol between the app and the root helper.
///
/// Messages have a fixed size and carry no lengths, strings, addresses or paths. All multi-byte fields are
/// big-endian. Decoders reject anything that is not exactly well-formed, including non-zero reserved bytes.
///
/// Request, `requestSize` = 8 bytes:
/// ```
/// 0-1 magic 0x57 0x46 ("WF")   2 major   3 command code   4 flags   5-7 reserved, zero
/// command: 1 open, 2 capture, 3 beat, 4 close
/// flags:   bit 0 capture IPv4, bit 1 capture IPv6; only the capture command may set flags, other bits zero
/// ```
/// Response, `responseSize` = 16 bytes:
/// ```
/// 0-1 magic   2 major   3 minor   4 status   5 flags   6 plan index   7 reserved, zero
/// 8-11 utun unit (utunN has unit N)   12-15 MTU
/// flags: bit 0 IPv4 captured, bit 1 IPv6 captured, bit 2 tun present; other bits zero
/// plan index, unit and MTU are zero unless bit 2 is set; plan index must be < TunAddressPlan.candidates.count
/// ```
/// The adapter's file descriptor travels with the `open` response as SCM_RIGHTS ancillary data.
public enum HelperProtocol {
  /// The app works only with a helper of the same major version.
  public static let major: UInt8 = 1
  public static let minor: UInt8 = 0
  public static let magic: (UInt8, UInt8) = (0x57, 0x46)
  public static let requestSize = 8
  public static let responseSize = 16

  /// Reverse-DNS label; the bundle, the launchd label and the helper path derive from it.
  public static let label = "org.weft.helper"
  public static let socketPath = "/var/run/org.weft.helper.sock"
  public static let installedHelperPath = "/Library/PrivilegedHelperTools/org.weft.helper"
  public static let launchDaemonPlistPath = "/Library/LaunchDaemons/org.weft.helper.plist"
}

public enum HelperCommand: Sendable, Hashable {
  /// Create the adapter, assign addresses and MTU, return its descriptor.
  case open
  /// Install (true) or remove (false) the capture routes of each family.
  case capture(v4: Bool, v6: Bool)
  /// Heartbeat.
  case beat
  /// Remove routes, destroy the adapter, end the session.
  case close
}

public struct HelperRequest: Sendable, Hashable {
  public var major: UInt8
  public var command: HelperCommand

  public init(_ command: HelperCommand, major: UInt8 = HelperProtocol.major) {
    self.command = command
    self.major = major
  }

  /// Exactly `HelperProtocol.requestSize` bytes.
  public func encoded() -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: HelperProtocol.requestSize)
    bytes[0] = HelperProtocol.magic.0
    bytes[1] = HelperProtocol.magic.1
    bytes[2] = major
    switch command {
    case .open: bytes[3] = 1
    case .capture(let v4, let v6):
      bytes[3] = 2
      bytes[4] = (v4 ? 1 : 0) | (v6 ? 2 : 0)
    case .beat: bytes[3] = 3
    case .close: bytes[3] = 4
    }
    return bytes
  }

  /// Nil unless `bytes` is exactly one well-formed request.
  public init?(decoding bytes: [UInt8]) {
    guard bytes.count == HelperProtocol.requestSize, bytes[0] == HelperProtocol.magic.0,
      bytes[1] == HelperProtocol.magic.1, bytes[5] == 0, bytes[6] == 0, bytes[7] == 0
    else { return nil }
    let flags = bytes[4]
    switch (bytes[3], flags) {
    case (1, 0): command = .open
    case (2, 0...3): command = .capture(v4: flags & 1 != 0, v6: flags & 2 != 0)
    case (3, 0): command = .beat
    case (4, 0): command = .close
    default: return nil
    }
    major = bytes[2]
  }
}

public enum HelperStatus: UInt8, Sendable, Hashable {
  case ok = 0
  /// Malformed request; the helper also closes the connection.
  case badRequest = 1
  /// Request major differs from the helper's; the response carries the helper's version.
  case versionMismatch = 2
  /// Client failed the user / code-hash check.
  case clientRejected = 3
  /// Another session is active.
  case busy = 4
  /// The system refused (adapter or route creation failed).
  case failed = 5
}

public struct TunInfo: Sendable, Hashable {
  /// `utunN` has unit N.
  public var unit: UInt32
  /// Index into `TunAddressPlan.candidates`.
  public var plan: UInt8
  public var mtu: UInt32

  public init(unit: UInt32, plan: UInt8, mtu: UInt32) {
    self.unit = unit
    self.plan = plan
    self.mtu = mtu
  }

  public var name: String { "utun\(unit)" }

  /// Nil when `plan` is out of range.
  public var addresses: TunAddressPlan? {
    Int(plan) < TunAddressPlan.candidates.count ? TunAddressPlan.candidates[Int(plan)] : nil
  }
}

public struct HelperResponse: Sendable, Hashable {
  public var status: HelperStatus
  public var major: UInt8
  public var minor: UInt8
  public var capturedV4: Bool
  public var capturedV6: Bool
  public var tun: TunInfo?

  public init(
    status: HelperStatus, major: UInt8 = HelperProtocol.major, minor: UInt8 = HelperProtocol.minor,
    capturedV4: Bool = false, capturedV6: Bool = false, tun: TunInfo? = nil
  ) {
    self.status = status
    self.major = major
    self.minor = minor
    self.capturedV4 = capturedV4
    self.capturedV6 = capturedV6
    self.tun = tun
  }

  /// Exactly `HelperProtocol.responseSize` bytes.
  public func encoded() -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: HelperProtocol.responseSize)
    bytes[0] = HelperProtocol.magic.0
    bytes[1] = HelperProtocol.magic.1
    bytes[2] = major
    bytes[3] = minor
    bytes[4] = status.rawValue
    if capturedV4 { bytes[5] |= 1 }
    if capturedV6 { bytes[5] |= 2 }
    if let tun {
      bytes[5] |= 4
      bytes[6] = tun.plan
      bytes.replaceSubrange(8..<12, with: IPAddress.bigEndianBytes(of: tun.unit))
      bytes.replaceSubrange(12..<16, with: IPAddress.bigEndianBytes(of: tun.mtu))
    }
    return bytes
  }

  /// Nil unless `bytes` is exactly one well-formed response.
  public init?(decoding bytes: [UInt8]) {
    guard bytes.count == HelperProtocol.responseSize, bytes[0] == HelperProtocol.magic.0,
      bytes[1] == HelperProtocol.magic.1, let status = HelperStatus(rawValue: bytes[4]),
      bytes[7] == 0, bytes[5] & ~0b111 == 0
    else { return nil }
    self.status = status
    major = bytes[2]
    minor = bytes[3]
    capturedV4 = bytes[5] & 1 != 0
    capturedV6 = bytes[5] & 2 != 0
    if bytes[5] & 4 != 0 {
      guard Int(bytes[6]) < TunAddressPlan.candidates.count,
        let unit = IPAddress.bigEndianValue(bytes[8..<12], as: UInt32.self),
        let mtu = IPAddress.bigEndianValue(bytes[12..<16], as: UInt32.self)
      else { return nil }
      tun = TunInfo(unit: unit, plan: bytes[6], mtu: mtu)
    } else {
      // Without a tun the three tun fields must be zero.
      guard bytes[6] == 0, bytes[8..<16].allSatisfy({ $0 == 0 }) else { return nil }
      tun = nil
    }
  }
}
