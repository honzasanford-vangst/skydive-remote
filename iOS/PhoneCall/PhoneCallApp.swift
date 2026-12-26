import AppIntents
import SwiftUI

@main
struct PhoneCallApp: App {
    @MainActor static let model = CallModel()
    var body: some Scene {
        WindowGroup { CallView(model: Self.model) }
    }
}

struct CallMacIntent: AppIntent {
    static var title: LocalizedStringResource = "Call my Mac"
    static var openAppWhenRun = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = PhoneCallApp.model
        guard !model.isCalling, !model.isInCall, model.reconnectUntil == nil, model.unlockDeadline == nil else {
            return .result(dialog: "A call is already in progress.")
        }
        guard model.canCall, model.selected != nil, !model.editing else {
            return .result(dialog: "Finish setting up your Mac in Call Mac first.")
        }
        model.call()
        return .result(dialog: "Calling your Mac.")
    }
}

struct CallShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CallMacIntent(), phrases: ["Call my Mac with \(.applicationName)", "Start \(.applicationName)"],
                    shortTitle: "Call my Mac", systemImageName: "phone.fill")
    }
}
