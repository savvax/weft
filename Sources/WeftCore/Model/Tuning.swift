/// Every tuning number, written once. Passed explicitly; tests substitute their own.
public struct Tuning: Sendable, Hashable {
  // Engine clock
  public var tick: Duration = .seconds(1)
  public var chartSeconds = 60

  // Link health
  public var dataMeansHealthy: Duration = .seconds(5)
  public var failuresForNoInternet = 3
  public var expensiveProbeInterval: Duration = .seconds(300)

  // Pass-through exit delay and decision log
  public var passThroughExitStable: Duration = .seconds(5)
  public var decisionLogCapacity = 2000

  // Attempt timeout = clamp(rttFactor x rtt, min, max); unknown rtt -> max.
  public var dialTimeoutMin: Duration = .seconds(1)
  public var dialTimeoutMax: Duration = .seconds(3)
  public var dialTimeoutRttFactor = 3
  // Relay buffers
  public var relayBufferMin = 64 * 1024
  // Keep-alive
  public var keepAlive: Duration = .seconds(60)
  public var keepAliveExpensive: Duration = .seconds(120)
  /// A closed flow keeps its pool endpoint this long, so the RST the kernel sends when the
  /// socket really closes (after `abort()` returned) still reaches the app. A chosen value; one tick
  /// at least, so a close right before a tick is covered too.
  public var natEntryGrace: Duration = .seconds(1)
  // Flow limit
  public var maxTcpFlows = 16_000

  // UDP swarm detection
  public var swarmDestinations = 16
  public var swarmWindow: Duration = .seconds(10)
  public var udpIdleUnanswered: Duration = .seconds(30)
  public var udpIdleAnswered: Duration = .seconds(120)
  public var maxUdpSessions = 8000
  // UDP datagram size and reassembly
  public var maxDatagram = 65_507
  /// Fragments of one datagram must all arrive within this time (RFC 791 / RFC 8200 practice).
  public var reassemblyTimeout: Duration = .seconds(30)
  /// Datagrams being reassembled at once; the oldest is dropped beyond this (bounded memory).
  public var maxReassemblies = 64

  // Scheduler
  public var affinityLinger: Duration = .seconds(15 * 60)
  /// Fraction of capacity over the last second above which a link counts as loaded.
  public var loadThreshold = 0.8
  /// Concurrent connections to one key that make a group.
  public var bulkGroupSize = 4
  /// Expected load of a newly assigned flow is replaced by measurement within this time.
  public var anticipation: Duration = .seconds(3)
  /// Estimate goes down only after the group stays below it this long.
  public var capacityDecreaseAfter: Duration = .seconds(30)
  /// Unknown capacity counts as this fraction of the fastest link.
  public var unknownCapacityShare = 0.10
  /// Capacity of a link when nothing at all is known.
  public var minimumCapacity = Rate.mbps(1, 1)
  /// Addresses with a learned site name kept in memory; the oldest leaves first.
  public var siteLimit = 10_000
  /// A bulk flow leaves the Sainte-Lague choice for the link with the highest measured speed per
  /// connection when the choice's speed per connection is below this share of it.
  public var equalizeShare = 0.5

  // Diagnosis
  public var tooSlowShare = 0.10

  public init() {}

  public static let standard = Tuning()
}
