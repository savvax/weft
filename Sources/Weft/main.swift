import Darwin
import Foundation

// Entry point: the GUI app when started without arguments, the `weft` console otherwise.
// A write that races a peer's death gets EPIPE, never SIGPIPE (every socket sets SO_NOSIGPIPE too).
signal(SIGPIPE, SIG_IGN)
raiseFileLimit()

let arguments = Array(CommandLine.arguments.dropFirst())

guard let command = CLI.parse(arguments) else {
  if CLI.withoutMacOSArguments(arguments).isEmpty {
    // One app at a time: a second one (`weft` run bare, bypassing Launch Services) would start a second
    // engine and fight the first for the helper.
    if ControlSocket.isLive(ControlProtocol.socketURL(in: ControlProtocol.defaultDirectory()).path) {
      FileHandle.standardError.write(Data("Weft is already running.\n".utf8))
      exit(0)
    }
    WeftApp.main()
  }
  FileHandle.standardError.write(Data((CLI.usage + "\n").utf8))
  exit(64)
}
exit(CLI.run(command))
