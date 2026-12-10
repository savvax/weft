import Foundation
import Testing
import WeftShared

@testable import weft_helper

@Test func commandLine() {
  #expect(Install.parse([]) == .launchd)
  #expect(Install.parse(["uninstall"]) == .uninstall)
  // `version` needs no root and is its own command, not a flag of `install`.
  #expect(Install.parse(["version"]) == .version)
  #expect(
    Install.parse(["install", "--uid", "501", "--app", "/Applications/Weft.app"])
      == .install(uid: 501, app: "/Applications/Weft.app", trustAnyProcess: false))
  #expect(
    Install.parse(["install", "--app", "/x", "--trust-any-process", "--uid", "0"])
      == .install(uid: 0, app: "/x", trustAnyProcess: true))
  let malformed = [
    ["install"],
    ["install", "--uid", "501"],
    ["install", "--uid", "501", "--app"],
    ["install", "--uid", "x", "--app", "/x"],
    ["install", "--uid", "-1", "--app", "/x"],
    ["install", "--uid", "+501", "--app", "/x"],
    ["install", "--uid", "501", "--app", "/x", "--extra"],
    ["install", "--trust-any-process"],
    ["version", "now"],
    ["--help"],
    ["uninstall", "now"],
  ]
  for arguments in malformed {
    guard case .usage = Install.parse(arguments) else {
      Issue.record("\(arguments) must be a usage error")
      continue
    }
  }
}

@Test func launchdPlist() throws {
  let text = Install.plist(uid: 501)
  let data = try #require(text.data(using: .utf8))
  let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
  #expect(plist["Label"] as? String == HelperProtocol.label)
  #expect(plist["ProgramArguments"] as? [String] == [HelperProtocol.installedHelperPath])
  let sockets = try #require(plist["Sockets"] as? [String: [String: Any]])
  let control = try #require(sockets["control"])
  #expect(control["SockPathName"] as? String == HelperProtocol.socketPath)
  #expect(control["SockPathOwner"] as? Int == 501)
  #expect(control["SockPathMode"] as? Int == 384)
  #expect((plist["KeepAlive"] as? [String: Bool])?["Crashed"] == true)
  #expect(plist["RunAtLoad"] == nil)
  #expect(Install.plist(uid: 1234).contains("<key>SockPathOwner</key><integer>1234</integer>"))
}

@Test func recordRoundTrip() {
  let record = Install.Record(uid: 501, cdhash: [0x01, 0xab, 0xff, 0x00], trustAnyProcess: false)
  #expect(String(decoding: record.encoded, as: UTF8.self) == "uid=501\ncdhash=01abff00\ntrust=0\n")
  #expect(Install.Record.parse(record.encoded) == record)
  #expect(Install.Record.parse(Array("uid=501\ncdhash=01abff00\ntrust=0".utf8)) == record)
  // Lines may come in any order; uppercase hex is read, lowercase is written.
  let trusting = Install.Record(uid: 7, cdhash: [0xde, 0xad, 0xbe, 0xef], trustAnyProcess: true)
  #expect(Install.Record.parse(Array("cdhash=DEADBEEF\ntrust=1\nuid=7\n".utf8)) == trusting)
  #expect(String(decoding: trusting.encoded, as: UTF8.self) == "uid=7\ncdhash=deadbeef\ntrust=1\n")
  // A real cdhash is 20 or 32 bytes.
  let sha256 = Install.Record(uid: 1, cdhash: (0..<32).map { UInt8($0 * 8) }, trustAnyProcess: false)
  #expect(Install.Record.parse(sha256.encoded) == sha256)
}

@Test func malformedRecordsAreRejected() {
  let malformed = [
    "",
    "uid=501\ncdhash=01abff00\n",
    "uid=501\ncdhash=01abff00\ntrust=0\nextra=1",
    "uid=501\ncdhash=01abff00\ntrust=0\n\n",
    "uid=x\ncdhash=01abff00\ntrust=0",
    "uid=+501\ncdhash=01abff00\ntrust=0",
    "uid=501 \ncdhash=01abff00\ntrust=0",
    "uid=4294967296\ncdhash=01abff00\ntrust=0",
    "uid=\u{FF15}\u{FF10}\u{FF11}\ncdhash=01abff00\ntrust=0",
    "uid=501\nuid=501\ncdhash=01abff00",
    "uid=501\ncdhash=abc\ntrust=0",
    "uid=501\ncdhash=zz\ntrust=0",
    "uid=501\ncdhash=+fabcd01abff00\ntrust=0",
    "uid=501\ncdhash=\ntrust=0",
    "uid=501\ncdhash=01abff00\ntrust=2",
    "uid=501\ncdhash=01abff00\ntrust=0\r\n",
    "uid=501\n\ncdhash=01abff00\ntrust=0",
    "cdhash=01abff00\ntrust=0\n",
  ]
  for text in malformed {
    #expect(Install.Record.parse(Array(text.utf8)) == nil, "accepted \(text.debugDescription)")
  }
  // Invalid UTF-8 anywhere is a rejection too.
  #expect(Install.Record.parse([0xff, 0xfe]) == nil)
}

/// Bug 4: root as the client would make the record and the launchd socket root's. Refused before any
/// file is looked at, so the test needs no bundle.
@Test func rootIsRefusedAsTheClient() {
  #expect(
    Install.install(uid: 0, app: "/nonexistent", trustAnyProcess: true)
      == .failure("--uid 0 is refused: the helper serves Weft's user, not root"))
}

/// A record-only update is a success of its own, which the installer's shell tells from 0
/// (re-register the helper) and 1 (failure): the record is rewritten, the running helper is left alone.
/// The decision itself needs root (`/Library`), so the shell side runs for real in `WeftAppTests`.
@Test func recordOnlyUpdateIsItsOwnSuccess() {
  #expect(Install.Outcome.recordUpdated.status == 2)
  #expect(Install.recordUpdatedStatus == 2)
  #expect(Install.Outcome.done.status == 0)
  #expect(Install.Outcome.failure("x").status == 1)
}

private func scratchDirectory() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("weft-helper-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

/// Bug 7: the record must sit in a directory root owns; the tests run as a user, so theirs is not root's.
@Test func recordDirectoryMustBeRoots() throws {
  let directory = try scratchDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  #expect(!Install.isRoots(directory: directory.path))
  #expect(!Install.isRoots(directory: directory.appendingPathComponent("missing").path))
}

/// Bug 7: the temporary file is created fresh. A symlink at its path is refused, not followed - `fopen`
/// would have truncated whatever it pointed at - and a leftover is refused (`EEXIST`), not reused.
@Test func writeFollowsNoSymlinkAndReusesNoLeftover() throws {
  let directory = try scratchDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let target = directory.appendingPathComponent("target")
  try Data([9]).write(to: target)
  let path = directory.appendingPathComponent("state").path
  try FileManager.default.createSymbolicLink(atPath: path + ".new", withDestinationPath: target.path)
  // `O_EXCL` names the existing link `EEXIST` (a bare `O_NOFOLLOW` would say `ELOOP`); the failure path
  // removes the link itself, never its target.
  #expect([EEXIST, ELOOP].contains(Files.write([1], to: path, mode: 0o600)))
  #expect(try Data(contentsOf: target) == Data([9]))
  #expect(!FileManager.default.fileExists(atPath: path))
  // A leftover from an interrupted write is refused too, and removed, not reused.
  try Data().write(to: URL(fileURLWithPath: path + ".new"))
  #expect(Files.write([1], to: path, mode: 0o600) == EEXIST)
  #expect(!FileManager.default.fileExists(atPath: path + ".new"))
}

/// Bug 8: the install reads the same two facts as `ClientCheck` - the flags of the signing information
/// carry the hardened runtime - and records nothing from code that is not validly signed.
@Test func codeHashRequiresValidCodeWithTheRuntimeFlag() throws {
  let none: [String: Any] = ["flags": 0]
  let runtime: [String: Any] = ["flags": 0x10000]  // kSecCodeSignatureRuntime
  #expect(ClientCheck.flags(none as CFDictionary).isEmpty)
  #expect(ClientCheck.flags(runtime as CFDictionary) == .runtime)
  let directory = try scratchDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let bundle = directory.appendingPathComponent("Unsigned.app")
  try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
  #expect(Install.codeHash(atPath: bundle.path, hardenedRuntime: false) == nil)
  #expect(Install.codeHash(atPath: bundle.path, hardenedRuntime: true) == nil)
}
