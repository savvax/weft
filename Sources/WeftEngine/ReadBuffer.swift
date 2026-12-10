/// One read buffer shared by every relay on the engine queue. A relay uses it inside one event
/// only and copies whatever the destination did not take into its own pending buffer.
@EngineActor final class ReadBuffer {
  var bytes: [UInt8]

  init(size: Int) {
    bytes = [UInt8](repeating: 0, count: size)
  }
}
