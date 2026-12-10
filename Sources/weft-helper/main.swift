import Darwin
import WeftShared

// The root helper: the installer's command line, or launchd mode.

switch Install.parse(Array(CommandLine.arguments.dropFirst())) {
case .launchd: exit(LaunchdSocket.serve())
case .version:
  // Needs no root: `weft-helper version` is what a user or `weft doctor` may run.
  print("\(HelperProtocol.major).\(HelperProtocol.minor)")
  exit(0)
case .install(let uid, let app, let trust):
  exit(Install.run("installed") { Install.install(uid: uid, app: app, trustAnyProcess: trust) })
case .uninstall: exit(Install.run("uninstalled", Install.uninstall))
case .usage:
  print(Install.usageText)
  exit(EX_USAGE)
}
