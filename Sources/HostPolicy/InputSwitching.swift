/// Decides when a call changes the Mac's input and what to put back afterwards. Works on
/// device identifiers only, so it never touches real audio.
public enum InputSwitching {
    public enum BeforeCall: Equatable, Sendable {
        /// Phone Mic is already the input. Any input saved by an earlier, failed restore stays saved.
        case alreadySelected
        /// Save `remember`, then select Phone Mic.
        case switchInput(remember: String?)
    }

    public enum AfterCall: Equatable, Sendable {
        /// Nothing to restore, or the user chose another input during the call.
        case leaveAlone
        case select(String)
        /// Phone Mic is still selected and there's no real microphone to go back to.
        case noMicrophone
    }

    public static func beforeCall(current: String?, phoneMic: String) -> BeforeCall {
        current == phoneMic ? .alreadySelected : .switchInput(remember: current)
    }

    /// Also used at startup, to recover from a crash during a call.
    public static func afterCall(current: String?, phoneMic: String?, remembered: String?,
                                 available: Set<String>, builtIn: String?) -> AfterCall {
        guard let phoneMic, current == phoneMic, let remembered else { return .leaveAlone }
        if available.contains(remembered) { return .select(remembered) }
        return builtIn.map { .select($0) } ?? .noMicrophone
    }
}
