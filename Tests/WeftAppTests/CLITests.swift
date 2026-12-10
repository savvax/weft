import Testing

@testable import Weft

/// `weft <command>` -> `CLICommand`; the GUI starts only when nothing but macOS-added arguments remain.
struct CLIParseTests {
  @Test func everyCommand() {
    #expect(CLI.parse(["status"]) == .status)
    #expect(CLI.parse(["on"]) == .on)
    #expect(CLI.parse(["off"]) == .off)
    #expect(CLI.parse(["doctor"]) == .doctor)
    #expect(CLI.parse(["helper", "install"]) == .helperInstall(developer: false))
    #expect(CLI.parse(["helper", "install", "--developer"]) == .helperInstall(developer: true))
    #expect(CLI.parse(["helper", "uninstall"]) == .helperUninstall)
    #expect(CLI.parse(["help"]) == .help)
    #expect(CLI.parse(["--headless"]) == .headless)
  }

  @Test func unknownInputIsNil() {
    #expect(CLI.parse([]) == nil)
    #expect(CLI.parse(["bogus"]) == nil)
    #expect(CLI.parse(["status", "extra"]) == nil)
    #expect(CLI.parse(["Status"]) == nil)
    #expect(CLI.parse(["helper"]) == nil)
    #expect(CLI.parse(["helper", "install", "--developer", "x"]) == nil)
    #expect(CLI.parse(["--developer"]) == nil)
    #expect(CLI.parse(["helper", "uninstall", "--developer"]) == nil)
  }

  @Test func macOSAddedArgumentsAreNotCommands() {
    #expect(CLI.withoutMacOSArguments([]) == [])
    #expect(CLI.withoutMacOSArguments(["-psn_0_123456"]) == [])
    #expect(CLI.withoutMacOSArguments(["-NSDocumentRevisionsDebugModeEnabled", "YES"]) == [])
    #expect(CLI.withoutMacOSArguments(["-NSQuitAlwaysKeepsWindows", "NO", "-psn_0_1"]) == [])
    #expect(CLI.parse(["-psn_0_123456"]) == nil)
    #expect(CLI.parse(["-psn_0_123456", "status"]) == .status)
    #expect(CLI.parse(["-NSQuitAlwaysKeepsWindows", "NO", "doctor"]) == .doctor)
    // Only the exact `-NS... YES|NO` pair is dropped: a real command is never swallowed.
    #expect(CLI.withoutMacOSArguments(["-NSFoo", "status"]) == ["status"])
  }
}
