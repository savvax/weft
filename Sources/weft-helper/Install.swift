import Darwin
import Security
import WeftShared

/// `install`, `uninstall` and `version` on the command line and the record
/// they leave: who may talk to the helper and with which code. Everything is written as root, atomically.
enum Install {
  enum Command: Equatable {
    case launchd, uninstall, version, usage
    case install(uid: UInt32, app: String, trustAnyProcess: Bool)
  }

  /// How a root command ended, as the installer's shell reads the exit status: 0 after
  /// `.done` (an install that replaced the helper or its plist: launchd re-registers it),
  /// `recordUpdatedStatus` after `.recordUpdated` (launchd leaves the running helper alone), 1 after a failure.
  enum Outcome: Equatable {
    case done, recordUpdated
    case failure(String)

    var status: Int32 {
      if case .failure = self { return 1 }
      return self == .recordUpdated ? recordUpdatedStatus : 0
    }
  }

  /// The exit status of a record-only update. `HelperInstaller.installCommand` tests for it: a success
  /// that must not restart the running helper.
  static let recordUpdatedStatus: Int32 = 2

  static let usageText =
    "usage: weft-helper [version | install --uid <uid> --app <Weft.app> [--trust-any-process] | uninstall]"

  /// The arguments after the program name.
  static func parse(_ arguments: [String]) -> Command {
    if arguments.isEmpty { return .launchd }
    if arguments == ["uninstall"] { return .uninstall }
    if arguments == ["version"] { return .version }
    guard arguments.first == "install" else { return .usage }
    var options: [String: String] = [:]
    var index = 1
    while index < arguments.count, ["--uid", "--app", "--trust-any-process"].contains(arguments[index]) {
      let option = arguments[index]
      let flag = option == "--trust-any-process"
      options[option] = flag ? "" : (index + 1 < arguments.count ? arguments[index + 1] : nil)
      index += flag ? 1 : 2
    }
    let uidText = options["--uid"] ?? ""
    guard index == arguments.count, uidText.allSatisfy({ ("0"..."9").contains($0) }), let uid = UInt32(uidText),
      let app = options["--app"]
    else { return .usage }
    return .install(uid: uid, app: app, trustAnyProcess: options["--trust-any-process"] != nil)
  }

  /// The exit status and one line on stdout: 0 with `success`, `recordUpdatedStatus` with "record
  /// updated", 1 with the failure. Root only (the installer asked for the administrator password).
  static func run(_ success: String, _ work: () -> Outcome) -> Int32 {
    let outcome = geteuid() == 0 ? work() : .failure("weft-helper: install and uninstall must run as root")
    switch outcome {
    case .failure(let text): print(text)
    case .recordUpdated: print("record updated")
    case .done: print(success)
    }
    return outcome.status
  }

  /// Copies this binary, writes the plist and the record; the first failure as text. With the
  /// helper in place byte-identical and its plist unchanged, only the record is rewritten.
  static func install(uid: UInt32, app: String, trustAnyProcess: Bool) -> Outcome {
    // Bug 4: root's uid would make the record and the launchd socket root's, and Weft's user could never
    // connect. `sudo weft helper install` passes the user behind sudo.
    guard uid != 0 else { return .failure("--uid 0 is refused: the helper serves Weft's user, not root") }
    // Root runs this binary, so it must be the helper of the very bundle named. The installer
    // spells its path out; a call through a PATH lookup cannot prove that and is refused.
    guard let own = CommandLine.arguments.first.flatMap(realPath), realPath(app + "/Contents/MacOS/weft-helper") == own,
      access(app + "/Contents/MacOS/Weft", F_OK) == 0
    else { return .failure("this binary is not Contents/MacOS/weft-helper of the bundle given with --app") }
    // Bug 8: what `ClientCheck` demands later must hold now, or the app is rejected forever. Developer
    // mode skips the hardened runtime here exactly as the check does.
    guard let cdhash = codeHash(atPath: app, hardenedRuntime: !trustAnyProcess) else {
      return
        .failure(
          "the app is not code-signed, its signature is not valid or it lacks the hardened runtime (codesign --options runtime)"
        )
    }
    guard let binary = Files.read(own) else { return .failure("cannot read \(own)") }
    if mkdir(Record.directory, 0o755) != 0, errno != EEXIST {
      return .failure("cannot create \(Record.directory): errno \(errno)")
    }
    // Bug 7: in a directory that is not root's the record could be swapped behind our back.
    guard isRoots(directory: Record.directory) else {
      return .failure("\(Record.directory) is not root's; no record goes there")
    }
    let record = Record(uid: uid, cdhash: cdhash, trustAnyProcess: trustAnyProcess).encoded
    let plistBytes = Array(plist(uid: uid).utf8)
    // Equal bytes rather than the output of `version`: the version is compiled into the binary,
    // so equal bytes mean the same version, and this is one file read where `version` would run a program
    // as root. A rebuild that differs in bytes at the same version is reinstalled: the safe side.
    let unchanged =
      Files.read(HelperProtocol.installedHelperPath) == binary
      && Files.read(HelperProtocol.launchDaemonPlistPath) == plistBytes
    let files =
      unchanged
      ? []
      : [
        (binary, HelperProtocol.installedHelperPath, mode_t(0o755)),
        (plistBytes, HelperProtocol.launchDaemonPlistPath, mode_t(0o644)),
      ]
    for (bytes, path, mode) in files + [(record, Record.path, mode_t(0o600))] {
      let failure = Files.write(bytes, to: path, mode: mode)
      if failure != 0 { return .failure("cannot write \(path): errno \(failure)") }
    }
    return unchanged ? .recordUpdated : .done
  }

  /// Plist, binary, record and state file; missing files are fine. `remove` also takes an
  /// empty directory; one with other files in it is reported, not emptied.
  static func uninstall() -> Outcome {
    for path in [
      HelperProtocol.launchDaemonPlistPath, HelperProtocol.installedHelperPath, Record.path, StateFile.path,
      Record.directory,
    ] {
      if remove(path) != 0, errno != ENOENT { return .failure("cannot remove \(path): errno \(errno)") }
    }
    return .done
  }

  /// launchd.plist(5): launchd owns the socket (owner = the installing user, mode
  /// 0600) and restarts a crashed helper; one that exited waits for the next connection.
  static func plist(uid: UInt32) -> String {
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0"><dict><key>Label</key><string>\(HelperProtocol.label)</string><key>ProgramArguments</key><array><string>\(HelperProtocol.installedHelperPath)</string></array>
    <key>Sockets</key><dict><key>control</key><dict><key>SockPathName</key><string>\(HelperProtocol.socketPath)</string><key>SockPathOwner</key><integer>\(uid)</integer><key>SockPathMode</key><integer>384</integer></dict></dict>
    <key>KeepAlive</key><dict><key>Crashed</key><true/></dict></dict></plist>
    """
  }

  /// `kSecCodeInfoUnique` of the bundle at `path`: nil unless its signature is valid and, when
  /// `hardenedRuntime`, its flags carry the runtime (bug 8). What the client check compares later.
  static func codeHash(atPath path: String, hardenedRuntime: Bool) -> [UInt8]? {
    var code: SecStaticCode?
    guard let url = CFURLCreateFromFileSystemRepresentation(nil, Array(path.utf8), path.utf8.count, true),
      SecStaticCodeCreateWithPath(url, SecCSFlags(), &code) == errSecSuccess, let code,
      SecStaticCodeCheckValidity(code, SecCSFlags(), nil) == errSecSuccess,
      let information = ClientCheck.signingInformation(code),
      !hardenedRuntime || ClientCheck.flags(information).contains(.runtime)
    else { return nil }
    return ClientCheck.data(information, kSecCodeInfoUnique)
  }

  /// A directory that exists and belongs to root.
  static func isRoots(directory path: String) -> Bool {
    var info = stat()
    return stat(path, &info) == 0 && info.st_uid == 0 && info.st_mode & S_IFMT == S_IFDIR
  }

  /// `path` with symbolic links resolved; nil when it does not exist.
  static func realPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(validatingCString: resolved)
  }

  /// `/Library/Application Support/org.weft.helper/client`, read at every accepted connection (so
  /// one rewritten by `install` applies without a restart): three lines `uid=<n>`, `cdhash=<hex>`,
  /// `trust=<0|1>`, in any order. Nil (missing, malformed) rejects every client.
  struct Record: Equatable {
    static let directory = "/Library/Application Support/\(HelperProtocol.label)", path = directory + "/client"

    var uid: UInt32, cdhash: [UInt8], trustAnyProcess: Bool

    var encoded: [UInt8] {
      let hash = cdhash.map { (Int($0) < 16 ? "0" : "") + String($0, radix: 16) }.joined()
      return Array("uid=\(uid)\ncdhash=\(hash)\ntrust=\(trustAnyProcess ? 1 : 0)\n".utf8)
    }

    /// Nil unless the bytes are exactly the three `key=value` lines, with at most one trailing newline.
    static func parse(_ bytes: [UInt8]) -> Record? {
      guard let text = String(validating: bytes, as: UTF8.self) else { return nil }
      var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
      if lines.last == "" { lines.removeLast() }
      func value(_ key: String) -> String {
        lines.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) } ?? ""
      }
      // Digits only: `UInt32("+5")` is 5.
      let uidText = value("uid")
      guard lines.count == 3, uidText.allSatisfy({ ("0"..."9").contains($0) }), let uid = UInt32(uidText),
        ["0", "1"].contains(value("trust"))
      else { return nil }
      // ASCII hex digits only: `UInt8("+1", radix: 16)` would otherwise be 1.
      let hash = value("cdhash")
      guard !hash.isEmpty, hash.count % 2 == 0, hash.allSatisfy(\.isHexDigit) else { return nil }
      return Record(
        uid: uid,
        cdhash: stride(from: 0, to: hash.count, by: 2).map { UInt8(hash.dropFirst($0).prefix(2), radix: 16) ?? 0 },
        trustAnyProcess: value("trust") == "1")
    }
  }
}

/// Files of the helper: written as root through a temporary file and `rename`, so a
/// reader never sees a half-written file; read whole.
enum Files {
  /// Returns errno, 0 on success. Owner root:wheel, exactly `mode` (no umask). The temporary file is
  /// created fresh: no symlink followed, no leftover file reused (bug 7).
  static func write(_ bytes: [UInt8], to path: String, mode: mode_t) -> Int32 {
    let temporary = path + ".new"
    let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
    defer { close(descriptor) }
    guard descriptor >= 0, fchmod(descriptor, mode) == 0, fchown(descriptor, 0, 0) == 0,
      Darwin.write(descriptor, bytes, bytes.count) == bytes.count, rename(temporary, path) == 0
    else {
      let failure = errno
      unlink(temporary)
      return failure
    }
    return 0
  }

  /// The whole file; nil when it cannot be read (or is not a regular file).
  static func read(_ path: String) -> [UInt8]? {
    guard let file = fopen(path, "r") else { return nil }
    defer { fclose(file) }
    var info = stat()
    guard fstat(fileno(file), &info) == 0 else { return nil }
    var bytes = [UInt8](repeating: 0, count: Int(max(info.st_size, 0)))
    return fread(&bytes, 1, bytes.count, file) == bytes.count ? bytes : nil
  }
}
