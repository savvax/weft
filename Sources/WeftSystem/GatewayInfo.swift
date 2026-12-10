import Darwin
import Foundation
import WeftCore
import WeftShared

/// The MAC address of a link's IPv4 gateway, from the ARP table as `sysctl` returns it
/// (`NET_RT_FLAGS`, `RTF_LLINFO`): each entry names its interface and carries the IPv4 address as its
/// destination and the link-layer address as an `AF_LINK` gateway. `SCDynamicStore` has no such data.
/// Where the kernel shows no ARP entries to an unprivileged process, every answer is nil.
enum GatewayInfo {
  private static let headerSize = MemoryLayout<rt_msghdr>.size
  private static let familyOffset = MemoryLayout<sockaddr>.offset(of: \.sa_family) ?? 1
  private static let addressOffset = MemoryLayout<sockaddr_in>.offset(of: \.sin_addr) ?? 4
  private static let lengthOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_len) ?? 0
  private static let nameLengthOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_nlen) ?? 5
  private static let addressLengthOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_alen) ?? 6
  private static let dataOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) ?? 8

  /// The whole ARP table read once: IPv4 -> MAC per interface index; empty where the kernel shows none.
  static func arpTable() -> [UInt32: [IPAddress: String]] {
    Fd.routingList([CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]).map(parse) ?? [:]
  }

  /// The IPv4 -> MAC pairs of the ARP messages in `bytes`, by interface index. Pure and bounds-checked
  /// like `RouteMessages.parse`: a malformed message ends the table, nothing traps.
  static func parse(_ bytes: [UInt8]) -> [UInt32: [IPAddress: String]] {
    var table: [UInt32: [IPAddress: String]] = [:]
    var offset = 0
    while offset + headerSize <= bytes.count {
      let header = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self) }
      let end = offset + Int(header.rtm_msglen)
      guard header.rtm_msglen >= headerSize, end <= bytes.count else { break }
      if let entry = entry(bytes[offset..<end], header: header) {
        table[UInt32(header.rtm_index), default: [:]][entry.0] = entry.1
      }
      offset = end
    }
    return table
  }

  private static func entry(_ message: ArraySlice<UInt8>, header: rt_msghdr) -> (IPAddress, String)? {
    var address: IPAddress?
    var mac: String?
    var cursor = headerSize
    for slot in 0..<RTAX_MAX where header.rtm_addrs & (1 << slot) != 0 {
      guard let sockaddr = Sockaddr(message, at: cursor) else { break }
      cursor += sockaddr.padded
      switch slot {
      case RTAX_DST: address = sockaddr.address
      case RTAX_GATEWAY: mac = sockaddr.mac
      default: break
      }
    }
    if let address, let mac { return (address, mac) }
    return nil
  }

  /// The link-layer address of the `sockaddr_dl` at the start of `sdl`: `sdl_alen` bytes after the
  /// `sdl_nlen` name bytes, lowercase hex with colons. Nil without one, or when `sdl_len` or the buffer
  /// cuts it short.
  static func macAddress(_ sdl: ArraySlice<UInt8>) -> String? {
    let base = sdl.startIndex
    guard sdl.count > addressLengthOffset else { return nil }
    let declared = Int(sdl[base + lengthOffset])
    let name = Int(sdl[base + nameLengthOffset])
    let count = Int(sdl[base + addressLengthOffset])
    let start = dataOffset + name
    guard count > 0, start + count <= sdl.count, start + count <= declared else { return nil }
    return sdl[base + start..<base + start + count].map { String(format: "%02x", $0) }.joined(separator: ":")
  }

  /// One `sockaddr` inside a message, read as `RouteMessages` reads them: bytes past `sa_len` are zero.
  private struct Sockaddr {
    let bytes: ArraySlice<UInt8>
    let start: Int
    let length: Int
    let family: Int32

    init?(_ bytes: ArraySlice<UInt8>, at offset: Int) {
      let start = bytes.startIndex + offset
      guard start < bytes.endIndex else { return nil }
      self.bytes = bytes
      self.start = start
      length = Int(bytes[start])
      family = bytes.indices.contains(start + familyOffset) ? Int32(bytes[start + familyOffset]) : 0
    }

    /// `sa_len` rounded up to 4 bytes, 4 at least.
    var padded: Int { max(4, (length + 3) & ~3) }

    func byte(_ index: Int) -> UInt8 {
      let i = start + index
      return index < length && i < bytes.endIndex ? bytes[i] : 0
    }

    var address: IPAddress? {
      family == AF_INET ? IPAddress(bytes: (0..<4).map { byte(addressOffset + $0) }) : nil
    }

    var mac: String? {
      guard family == AF_LINK, length <= bytes.endIndex - start else { return nil }
      return GatewayInfo.macAddress(bytes[start..<start + length])
    }
  }
}
