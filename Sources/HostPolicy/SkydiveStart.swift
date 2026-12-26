/// Decides each step of opening Skydive fresh, with voice on, when a call starts. Pure: the
/// caller reports the situation every so often and carries out the one action returned. Stop calling
/// after `.finished`, `.finishedUnconfirmed` or `.gaveUp`.
public struct SkydiveStart: Sendable {
    public struct Situation: Equatable, Sendable {
        public var hasPermission: Bool
        public var chatGPTRunning: Bool
        public var skydivePid: Int32?
        public var skydiveInFront: Bool
        /// True only if Skydive is known to be using a microphone, so voice is on. It normally records
        /// through a macOS service that the helper's own screen capture also uses, so false means unknown.
        public var skydiveListening: Bool

        public init(hasPermission: Bool, chatGPTRunning: Bool, skydivePid: Int32?, skydiveInFront: Bool, skydiveListening: Bool) {
            self.hasPermission = hasPermission
            self.chatGPTRunning = chatGPTRunning
            self.skydivePid = skydivePid
            self.skydiveInFront = skydiveInFront
            self.skydiveListening = skydiveListening
        }
    }

    public enum Action: Equatable, Sendable {
        case wait
        /// Ask it to quit normally; never force it.
        case quitSkydive
        case openDirectly
        case openChatGPT
        /// ⌃Space. Only returned while Skydive is closed: when it's open, this would minimise it.
        case pressOpenShortcut
        case bringSkydiveForward
        /// ⌘D. Returned at most once, and only while Skydive is in front.
        case pressVoice
        case finished(note: String?)
        /// ⌘D was pressed, but whether voice is on can't be told. This is the normal result: worth
        /// logging, not a warning.
        case finishedUnconfirmed
        case gaveUp(String)
    }

    public static let noPermission =
        "Skydive wasn't started: allow Phone Call Helper under Accessibility in the Mac's Privacy & Security settings."
    public static let stayedOpen = "Skydive didn't quit, so the call uses the one that was already open."
    public static let chatGPTDidNotOpen = "Skydive wasn't started: ChatGPT didn't open on the Mac."
    public static let didNotOpen = "Skydive didn't open. Check that its shortcut in ChatGPT's settings is Control-Space."
    public static let notInFront = "Skydive is open but not in front, so voice wasn't turned on."

    private enum Phase {
        case begin
        case quitting(pid: Int32, until: Double)
        case reopen(at: Double)
        case waitingForChatGPT(until: Double)
        /// Gives macOS and ChatGPT a moment before the shortcut. `cold`: ChatGPT was just opened.
        case settling(until: Double, cold: Bool)
        case opening(until: Double, retryAt: Double?)
        case voice(since: Double, broughtForward: Bool)
        case checkingVoice(since: Double)
    }

    private var phase = Phase.begin
    private var note: String?

    private let directLaunch: Bool

    public init(directLaunch: Bool = false) {
        self.directLaunch = directLaunch
    }

    public mutating func next(_ s: Situation, now: Double) -> Action {
        switch phase {
        case .begin:
            guard s.hasPermission else { return .gaveUp(Self.noPermission) }
            guard let pid = s.skydivePid else { return prepareToOpen(s, now) }
            phase = .quitting(pid: pid, until: now + 5)
            return .quitSkydive

        case .quitting(let pid, let until):
            guard let current = s.skydivePid else { return prepareToOpen(s, now) }
            if current == pid {
                guard now >= until else { return .wait }
                note = Self.stayedOpen
            }
            return startVoice(s, now)

        case .reopen(let at):
            // A second open brings the floating panel forward without toggling it away.
            guard now >= at else { return .wait }
            phase = .opening(until: now + 10, retryAt: nil)
            return .openDirectly

        case .waitingForChatGPT(let until):
            if s.skydivePid != nil { return startVoice(s, now) }
            if s.chatGPTRunning {
                phase = .settling(until: now + 4, cold: true)
                return .wait
            }
            return now >= until ? .gaveUp(Self.chatGPTDidNotOpen) : .wait

        case .settling(let until, let cold):
            if s.skydivePid != nil { return startVoice(s, now) }
            guard now >= until else { return .wait }
            phase = .opening(until: now + 10, retryAt: cold ? now + 5 : nil)
            return .pressOpenShortcut

        case .opening(let until, let retryAt):
            if s.skydivePid != nil { return startVoice(s, now) }
            if now >= until {
                return .gaveUp(directLaunch ? "Skydive didn't open. Try opening it from ChatGPT." : Self.didNotOpen)
            }
            if let retryAt, now >= retryAt {
                phase = .opening(until: until, retryAt: nil)
                return .pressOpenShortcut
            }
            return .wait

        case .voice(let since, let broughtForward):
            if s.skydiveListening { return .finished(note: note) }
            // Voice may come on by itself; pressing ⌘D too early would turn it off again.
            guard now >= since + 2.5 else { return .wait }
            if s.skydiveInFront {
                phase = .checkingVoice(since: now)
                return .pressVoice
            }
            if !broughtForward {
                phase = .voice(since: since, broughtForward: true)
                return .bringSkydiveForward
            }
            return now >= since + 8 ? .gaveUp(Self.notInFront) : .wait

        case .checkingVoice(let since):
            if s.skydiveListening { return .finished(note: note) }
            guard now >= since + 1 else { return .wait }
            return note.map { .finished(note: $0) } ?? .finishedUnconfirmed
        }
    }

    private mutating func prepareToOpen(_ s: Situation, _ now: Double) -> Action {
        if directLaunch {
            phase = .reopen(at: now + 2)
            return .openDirectly
        }
        if s.chatGPTRunning {
            phase = .settling(until: now + 1, cold: false)
            return .wait
        }
        phase = .waitingForChatGPT(until: now + 20)
        return .openChatGPT
    }

    private mutating func startVoice(_ s: Situation, _ now: Double) -> Action {
        phase = .voice(since: now, broughtForward: false)
        return s.skydiveListening ? .finished(note: note) : .wait
    }
}
