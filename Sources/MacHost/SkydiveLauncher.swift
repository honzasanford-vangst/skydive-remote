import AppKit
import CoreGraphics
import HostPolicy
import os

/// Opens Skydive fresh, with voice on, for one call. SkydiveStart decides each step; this gathers
/// the situation and acts. It also remembers whether the call used Skydive, so that only those calls
/// close it. It never reads Skydive's window, files or conversations.
///
/// Unchecked because the lock guards all mutable state.
final class SkydiveLauncher: @unchecked Sendable {
    enum Report {
        case ready(note: String?)
        /// Opened and ⌘D pressed, but voice couldn't be confirmed.
        case readyUnconfirmed
        case failed(String)
    }

    /// What this call did with Skydive.
    enum Usage {
        case untouched
        /// A launch was requested, so Skydive may still appear.
        case opening
        case used
    }

    private static let enabledKey = "startSkydiveWithCalls"

    /// The menu setting, on by default. Read once per call, when it starts.
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    private struct State {
        var hasEnded = false
        var usage = Usage.untouched
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Starts opening Skydive. `report` is called at most once, on the main thread.
    func start(report: @escaping (Report) -> Void) {
        DispatchQueue.main.async { self.run(report) }
    }

    /// Stops any start still running and returns what the call did with Skydive. After this returns,
    /// no further key is pressed. Any thread.
    func end() -> Usage {
        state.withLock {
            $0.hasEnded = true
            return $0.usage
        }
    }

    private func run(_ report: @escaping (Report) -> Void) {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/skydive/Skydive.app")
        let direct = Bundle(url: url)?.bundleIdentifier == SkydiveKeys.skydiveBundleID
        var steps = SkydiveStart(directLaunch: direct)
        let timer = Timer(timeInterval: 0.25, repeats: true) { timer in
            let action = steps.next(Self.situation(), now: ProcessInfo.processInfo.systemUptime)
            guard self.mayPerform(action) else { return timer.invalidate() }
            switch action {
            case .wait:
                break
            case .quitSkydive:
                SkydiveKeys.runningSkydive?.terminate()
            case .openDirectly:
                Self.openSkydive(at: url)
            case .openChatGPT:
                if let path = SkydiveKeys.chatGPTAppPaths.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
                }
            case .pressOpenShortcut:
                SkydiveKeys.pressOpenSkydive()
            case .bringSkydiveForward:
                if direct { Self.openSkydive(at: url) }
                else { SkydiveKeys.runningSkydive?.activate() }
            case .pressVoice:
                SkydiveKeys.pressVoice()
            case .finished(let note):
                timer.invalidate()
                report(.ready(note: note))
            case .finishedUnconfirmed:
                timer.invalidate()
                report(.readyUnconfirmed)
            case .gaveUp(let why):
                timer.invalidate()
                report(.failed(why))
            }
        }
        // .common, so an open menu on the Mac doesn't pause it.
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func openSkydive(at url: URL) {
        guard Bundle(url: url)?.bundleIdentifier == SkydiveKeys.skydiveBundleID else { return }
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        command.arguments = [url.path]
        do {
            try command.run()
        } catch {
            AppDelegate.logger.error("Could not request a direct Skydive launch")
        }
    }

    /// False once the call has ended. Records the usage before the action happens, so end() can't
    /// miss it.
    private func mayPerform(_ action: SkydiveStart.Action) -> Bool {
        state.withLock {
            guard !$0.hasEnded else { return false }
            switch action {
            case .openDirectly: $0.usage = .opening
            case .pressOpenShortcut: $0.usage = .opening
            case .quitSkydive, .bringSkydiveForward, .pressVoice, .finished, .finishedUnconfirmed: $0.usage = .used
            case .wait, .openChatGPT, .gaveUp: break
            }
            return true
        }
    }

    private static func situation() -> SkydiveStart.Situation {
        let skydive = SkydiveKeys.runningSkydive
        return SkydiveStart.Situation(
            hasPermission: CGPreflightPostEventAccess(),
            chatGPTRunning: SkydiveKeys.runningChatGPT != nil,
            skydivePid: skydive?.processIdentifier,
            skydiveInFront: skydive != nil
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == skydive?.processIdentifier,
            skydiveListening: AudioDevices.isUsingInput(bundlePrefix: SkydiveKeys.skydiveBundleID)
        )
    }

    // MARK: - Closing (any thread)

    /// Asks Skydive to quit, as its Dock menu does, and never forces it. Returns its process, or nil
    /// if it isn't open.
    static func askToQuit() -> pid_t? {
        guard let skydive = SkydiveKeys.runningSkydive else { return nil }
        skydive.terminate()
        return skydive.processIdentifier
    }

    /// Signal 0 only asks whether the process exists. Unlike NSRunningApplication, it stays current
    /// while the main thread is blocked.
    static func isRunning(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }
}
