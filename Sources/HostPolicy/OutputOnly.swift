/// Phone Mic playback only ever outputs sound, so the output unit's input side should be off.
///
/// Phone Mic also has an input side. If the output unit's input side is on, macOS can ask for
/// Microphone access even though the helper never records. The helper therefore switches it off
/// before choosing the device and reports what it found. This never fails a start: playback works
/// either way.
public enum OutputOnly {
    public struct Report: Equatable, Sendable {
        public var setStatus: Int32
        public var readStatus: Int32
        /// The unit's input-enable value read back (0 = off), or nil if it couldn't be read.
        public var inputEnabled: UInt32?

        public init(setStatus: Int32, readStatus: Int32, inputEnabled: UInt32?) {
            self.setStatus = setStatus
            self.readStatus = readStatus
            self.inputEnabled = inputEnabled
        }

        public var inputIsOff: Bool { readStatus == 0 && inputEnabled == 0 }

        /// A fixed sentence with numeric codes only.
        public var summary: String {
            if inputIsOff {
                return setStatus == 0 ? "input side off" : "input side off (switching it off returned osstatus \(setStatus))"
            }
            if readStatus != 0 { return "input side unknown (read-back osstatus \(readStatus), switch-off osstatus \(setStatus))" }
            return "input side still on (switch-off osstatus \(setStatus))"
        }
    }
}
