import Testing
import WeftShared

@testable import weft_helper

@Test func planTakesTheFirstFreeCandidate() {
  let candidates = TunAddressPlan.candidates
  #expect(candidates.count == 4)
  #expect(Tun.plan(avoiding: []) == 0)
  #expect(Tun.plan(avoiding: [candidates[0].network4]) == 1)
  // An interface subnet inside a candidate's network takes the candidate.
  #expect(Tun.plan(avoiding: [CIDR(.v4(0xC612_0100), prefix: 24)]) == 1)
  #expect(Tun.plan(avoiding: [candidates[0].network4, candidates[1].network6]) == 2)
  #expect(Tun.plan(avoiding: [candidates[0].network6, candidates[1].network4]) == 2)
  // 198.18.0.0/15 covers all four IPv4 networks.
  #expect(Tun.plan(avoiding: [CIDR(.v4(0xC612_0000), prefix: 15)]) == nil)
  #expect(Tun.plan(avoiding: candidates.map(\.network6)) == nil)
}

@Test func onlyOverlappingPrefixesOfTheSameFamilyMatter() {
  #expect(Tun.plan(avoiding: [CIDR(.v4(0x0A00_0000), prefix: 8), CIDR(.v6(0x2000 << 112), prefix: 3)]) == 0)
  #expect(Tun.plan(avoiding: [CIDR(.v4(0xC613_FFFE), prefix: 32), CIDR(.v6(UInt128(1)), prefix: 128)]) == 0)
  #expect(Tun.overlaps(CIDR(.v4(0xC612_0000), prefix: 18), CIDR(.v4(0xC612_4000), prefix: 18)) == false)
  #expect(Tun.overlaps(CIDR(.v4(0xC612_0000), prefix: 18), CIDR(.v4(0xC612_0100), prefix: 24)))
  #expect(Tun.overlaps(CIDR(.v4(0xC612_0100), prefix: 24), CIDR(.v4(0xC612_0000), prefix: 18)))
  #expect(Tun.overlaps(CIDR(.v4(0xC612_0000), prefix: 18), CIDR(.v6(UInt128(0xC612_0000)), prefix: 18)) == false)
}

@Test func theAdapterAddressesFollowThePlan() {
  let plan = TunAddressPlan.candidates[0]
  #expect(plan.local4 == .v4(0xC612_0001))
  #expect(plan.local6 == .v6((0xfd77_6566_7400 << 80) | 1))
  #expect(Tun.mtu == 9000)  // measured on the target system
}
