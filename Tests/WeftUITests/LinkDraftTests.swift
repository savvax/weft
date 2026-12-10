import Testing
import WeftCore

@testable import WeftUI

/// The two number forms of the Links tab: decimal gigabytes and Mbit/s, empty meaning "none"/"automatic".
/// A draft starts from the stored profile values, so an untouched form sends them back.
@Suite @MainActor struct LinkDraftTests {
  /// The user set nothing: the engine's effective role does not count as a stored value.
  private static let plain = LinkStatus(
    name: "en0", hardwarePort: "Ethernet", kind: .ethernet, role: .active, health: .working, rate: .zero, share: 0,
    reason: .working)
  private static let stored = LinkStatus(
    name: "en1", hardwarePort: "Wi-Fi", kind: .wifi, role: .reserve, health: .working, rate: .zero, share: 0,
    reason: .reserve, userRole: .reserve, manualCapacity: .mbps(332, 11),
    quota: Quota(bytes: 1_500_000_000, period: .day), allowDuplicate: true)

  @Test func quotaInDecimalGigabytes() throws {
    let d = LinkDraft(Self.plain)
    d.quotaGB = "1.5"
    #expect(try d.quota().get() == Quota(bytes: 1_500_000_000, period: .month))
    d.quotaGB = "1,5"
    d.quotaPeriod = .day
    #expect(try d.quota().get() == Quota(bytes: 1_500_000_000, period: .day))
    d.quotaGB = ""
    #expect(try d.quota().get() == nil)
  }

  @Test func quotaRefusesNonPositiveNumbers() {
    let d = LinkDraft(Self.plain)
    d.quotaGB = "abc"
    #expect(d.quota() == .failure(.invalidNumber))
    d.quotaGB = "0"
    #expect(d.quota() == .failure(.invalidNumber))
    d.quotaGB = "1e30"
    #expect(d.quota() == .failure(.invalidNumber))
  }

  @Test func manualCapacityInMbitPerSecond() throws {
    let d = LinkDraft(Self.plain)
    d.capacityDown = "332"
    d.capacityUp = "11"
    #expect(try d.capacity().get() == Rate(down: 332_000_000, up: 11_000_000))
    d.capacityDown = ""
    d.capacityUp = ""
    #expect(try d.capacity().get() == nil)
  }

  @Test func capacityNeedsBothFields() {
    let d = LinkDraft(Self.plain)
    d.capacityDown = "100"
    #expect(d.capacity() == .failure(.bothOrNeither))
    d.capacityUp = "-5"
    #expect(d.capacity() == .failure(.invalidNumber))
  }

  @Test func withoutStoredValuesEveryFieldStartsEmpty() throws {
    let d = LinkDraft(Self.plain)
    #expect(d.role == nil)  // "default" in the picker, although the effective role is `.active`
    #expect(d.capacityDown.isEmpty && d.capacityUp.isEmpty)
    #expect(d.quotaGB.isEmpty && d.quotaPeriod == .month)
    #expect(!d.useAnyway)
    #expect(try d.capacity().get() == nil)
    #expect(try d.quota().get() == nil)
  }

  @Test func draftStartsFromTheStoredValues() {
    let d = LinkDraft(Self.stored)
    #expect(d.role == .reserve)
    #expect(d.capacityDown == "332" && d.capacityUp == "11")
    #expect(d.quotaGB == "1.5" && d.quotaPeriod == .day)
    #expect(d.useAnyway)
  }

  /// "Apply" with untouched fields keeps what is stored.
  @Test func untouchedDraftSendsTheStoredValuesBack() throws {
    let d = LinkDraft(Self.stored)
    #expect(try d.capacity().get() == Self.stored.manualCapacity)
    #expect(try d.quota().get() == Self.stored.quota)
    #expect(d.role == Self.stored.userRole)
  }

  /// Numbers with decimals and odd byte counts read back as the same stored value.
  @Test func fractionalValuesSurviveTheRoundTrip() throws {
    var link = Self.stored
    link.manualCapacity = Rate.mbps(1.25, 0.5)
    link.quota = Quota(bytes: 1_234_567_890, period: .month)
    let d = LinkDraft(link)
    #expect(d.capacityDown == "1.25" && d.capacityUp == "0.5")
    #expect(d.quotaGB == "1.23456789")
    #expect(try d.capacity().get() == link.manualCapacity)
    #expect(try d.quota().get() == link.quota)
  }
}
