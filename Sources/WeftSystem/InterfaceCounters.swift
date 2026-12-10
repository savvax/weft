import Darwin
import WeftCore

/// Cumulative 64-bit interface byte counters from the kernel's interface MIB: one `sysctl`
/// per interface index (`ifmibdata`, an `if_data64`). `getifaddrs` only has the 32-bit `if_data`, which
/// wraps at 4 GiB, so it is not used for this. Indices with gaps (interfaces that come and go) fail
/// quietly and are skipped; only candidate interfaces are reported.
enum InterfaceCounters {
  static func read() -> [String: ByteCounts] {
    var countMib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_SYSTEM, IFMIB_IFCOUNT]
    var count: Int32 = 0
    var countLength = MemoryLayout<Int32>.size
    guard sysctl(&countMib, u_int(countMib.count), &count, &countLength, nil, 0) == 0, count > 0 else {
      return [:]
    }
    var counters: [String: ByteCounts] = [:]
    for index in 1...count {
      var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, index, IFDATA_GENERAL]
      var data = ifmibdata()
      var length = MemoryLayout<ifmibdata>.size
      guard sysctl(&mib, u_int(mib.count), &data, &length, nil, 0) == 0 else { continue }
      let name = withUnsafeBytes(of: data.ifmd_name) { bytes in
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
      }
      guard InterfaceAddresses.isCandidate(name) else { continue }
      counters[name] = ByteCounts(rx: data.ifmd_data.ifi_ibytes, tx: data.ifmd_data.ifi_obytes)
    }
    return counters
  }
}
