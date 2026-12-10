import Foundation
import Testing

@testable import Weft

/// Only the plist text: a real call registers a login item.
struct LaunchAtLoginTests {
  @Test func launchAgentPlistStartsTheAppAtLoad() throws {
    let data = try LaunchAtLogin.launchAgentPlist(executable: "/Users/x/Applications/Weft.app/Contents/MacOS/Weft")
    let agent = try #require(
      PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    #expect(agent["Label"] as? String == "org.weft.app")
    #expect(agent["ProgramArguments"] as? [String] == ["/Users/x/Applications/Weft.app/Contents/MacOS/Weft"])
    #expect(agent["RunAtLoad"] as? Bool == true)
    #expect(agent.count == 3)
  }

  @Test func pathsWithXmlCharactersSurvive() throws {
    let data = try LaunchAtLogin.launchAgentPlist(executable: "/Users/tom&jerry/My <Apps>/Weft.app/Contents/MacOS/Weft")
    let agent = try #require(
      PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    #expect(agent["ProgramArguments"] as? [String] == ["/Users/tom&jerry/My <Apps>/Weft.app/Contents/MacOS/Weft"])
  }
}
