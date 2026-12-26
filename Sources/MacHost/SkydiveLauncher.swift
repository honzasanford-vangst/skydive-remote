import AppKit
import ApplicationServices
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
        var steps = SkydiveStart()
        let timer = Timer(timeInterval: 0.25, repeats: true) { timer in
            let action = steps.next(Self.situation(), now: ProcessInfo.processInfo.systemUptime)
            guard self.mayPerform(action) else { return timer.invalidate() }
            switch action {
            case .wait:
                break
            case .quitSkydive:
                SkydiveKeys.runningSkydive?.terminate()
            case .openSkydive, .bringSkydiveForward:
                let url = SkydiveKeys.appURL
                guard Bundle(url: url)?.bundleIdentifier == SkydiveKeys.skydiveBundleID else {
                    timer.invalidate()
                    report(.failed(SkydiveStart.didNotOpen))
                    return
                }
                let command = Process()
                command.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                command.arguments = [url.path]
                command.terminationHandler = { process in
                    if process.terminationStatus != 0 {
                        AppDelegate.logger.error("Skydive open exited with status \(process.terminationStatus)")
                    }
                }
                do {
                    try command.run()
                    AppDelegate.logger.notice("Requested direct launch of ~/.codex/skydive/Skydive.app")
                } catch {
                    timer.invalidate()
                    report(.failed(SkydiveStart.didNotOpen))
                }
            case .pressVoice:
                if let app = SkydiveKeys.runningSkydive, app.isActive {
                    _ = SkydiveKeys.voiceActive(app, startIfOff: true)
                }
            case .finished(let note):
                timer.invalidate()
                report(.ready(note: note))
            case .gaveUp(let why):
                timer.invalidate()
                report(.failed(why))
            }
        }
        // .common, so an open menu on the Mac doesn't pause it.
        RunLoop.main.add(timer, forMode: .common)
    }

    /// False once the call has ended. Records the usage before the action happens, so end() can't
    /// miss it.
    private func mayPerform(_ action: SkydiveStart.Action) -> Bool {
        state.withLock {
            guard !$0.hasEnded else { return false }
            switch action {
            case .openSkydive: $0.usage = .opening
            case .quitSkydive, .bringSkydiveForward, .pressVoice, .finished: $0.usage = .used
            case .wait, .gaveUp: break
            }
            return true
        }
    }

    private static func situation() -> SkydiveStart.Situation {
        let skydive = SkydiveKeys.runningSkydive
        return SkydiveStart.Situation(
            hasPermission: AXIsProcessTrusted(),
            skydivePid: skydive?.processIdentifier,
            skydiveInFront: skydive != nil
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == skydive?.processIdentifier,
            skydiveListening: skydive.flatMap { SkydiveKeys.voiceActive($0) }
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
