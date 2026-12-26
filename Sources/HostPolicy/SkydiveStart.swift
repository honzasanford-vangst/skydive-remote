/// Decides each step of opening Skydive fresh, with voice on, when a call starts. Pure: the
/// caller reports the situation every so often and carries out the one action returned. Stop calling
/// after `.finished` or `.gaveUp`.
public struct SkydiveStart: Sendable {
    public struct Situation: Equatable, Sendable {
        public var hasPermission: Bool
        public var skydivePid: Int32?
        public var skydiveInFront: Bool
        /// nil while the Session menu is unavailable or Start Voice is disabled.
        public var skydiveListening: Bool?

        public init(hasPermission: Bool, skydivePid: Int32?, skydiveInFront: Bool, skydiveListening: Bool?) {
            self.hasPermission = hasPermission
            self.skydivePid = skydivePid
            self.skydiveInFront = skydiveInFront
            self.skydiveListening = skydiveListening
        }
    }

    public enum Action: Equatable, Sendable {
        case wait
        /// Ask it to quit normally; never force it.
        case quitSkydive
        case openSkydive
        case bringSkydiveForward
        /// Start Voice. Returned at most once, and only while Skydive is in front.
        case pressVoice
        case finished(note: String?)
        case gaveUp(String)
    }

    public static let unavailable = "Skydive’s Session menu didn’t offer Start Voice."
    public static let unconfirmed = "Skydive didn’t confirm voice started. Check Session → Start Voice."
    public static let noPermission =
        "Skydive wasn't started: allow Phone Call Helper under Accessibility in the Mac's Privacy & Security settings."
    public static let stayedOpen = "Skydive didn't quit, so the call uses the one that was already open."
    public static let didNotOpen = "Skydive didn't open. Check ~/.codex/skydive/Skydive.app."
    public static let notInFront = "Skydive is open but not in front, so voice wasn't turned on."

    private enum Phase {
        case begin
        case quitting(pid: Int32, until: Double)
        case reopen(at: Double)
        case opening(until: Double)
        case voice(since: Double, broughtForward: Bool)
        case checkingVoice(since: Double)
    }

    private var phase = Phase.begin
    private var note: String?

    public init() {}

    public mutating func next(_ s: Situation, now: Double) -> Action {
        switch phase {
        case .begin:
            guard s.hasPermission else { return .gaveUp(Self.noPermission) }
            guard let pid = s.skydivePid else { return prepareToOpen(now) }
            phase = .quitting(pid: pid, until: now + 5)
            return .quitSkydive

        case .quitting(let pid, let until):
            guard let current = s.skydivePid else { return prepareToOpen(now) }
            if current == pid {
                guard now >= until else { return .wait }
                note = Self.stayedOpen
            }
            return startVoice(s, now)

        case .reopen(let at):
            // Reopen even when the process started but its panel is behind ChatGPT.
            guard now >= at else { return .wait }
            phase = .opening(until: now + 10)
            return .openSkydive

        case .opening(let until):
            if s.skydivePid != nil { return startVoice(s, now) }
            return now >= until ? .gaveUp(Self.didNotOpen) : .wait

        case .voice(let since, let broughtForward):
            if s.skydiveListening == true { return .finished(note: note) }
            // Give automatic voice startup time to finish.
            guard now >= since + 2.5 else { return .wait }
            if s.skydiveInFront {
                guard s.skydiveListening == false else {
                    return now >= since + 10 ? .gaveUp(Self.unavailable) : .wait
                }
                phase = .checkingVoice(since: now)
                return .pressVoice
            }
            if !broughtForward {
                phase = .voice(since: since, broughtForward: true)
                return .bringSkydiveForward
            }
            return now >= since + 8 ? .gaveUp(Self.notInFront) : .wait

        case .checkingVoice(let since):
            if s.skydiveListening == true { return .finished(note: note) }
            return now >= since + 8 ? .gaveUp(Self.unconfirmed) : .wait
        }
    }

    private mutating func prepareToOpen(_ now: Double) -> Action {
        phase = .reopen(at: now + 2)
        return .openSkydive
    }

    private mutating func startVoice(_ s: Situation, _ now: Double) -> Action {
        phase = .voice(since: now, broughtForward: false)
        return s.skydiveListening == true ? .finished(note: note) : .wait
    }
}
