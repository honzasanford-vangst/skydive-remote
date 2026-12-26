import SystemConfiguration
import CoreImage
import AppKit
import CallCore
import HostPolicy
import Network
import os

/// Mac helper: a menu-bar item that shows whether a phone is connected and lets you hang up,
/// copy the pairing code, revoke the pairing, and choose what happens during calls. Running it opens
/// a listening port.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static let defaultPort: UInt16 = 47_900
    /// Unified log (Console.app, or `log show --predicate 'subsystem == "local.phone-desktop-assistant"'`).
    /// Messages are the helper's own status lines: never audio, keys or pairing codes.
    static let logger = Logger(subsystem: "local.phone-desktop-assistant", category: "MacHost")

    private var statusItem: NSStatusItem!
    private var server: CallServer!
    private var pairing: PairingKey!
    private let stateItem = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
    /// Set if startup failed, so later menu actions can repeat it instead of hiding it.
    private var startupError: String?
    private var relay: RelayLink?
    private let relayStatusItem = NSMenuItem(title: RelayStatus.off.menuText, action: nil, keyEquivalent: "")
    private let awayCallsItem = NSMenuItem(title: "Away Calls (through your relay)", action: #selector(toggleAwayCalls), keyEquivalent: "")
    private let switchInputItem = NSMenuItem(title: "Switch Input During Calls", action: #selector(toggleSwitchInput), keyEquivalent: "")
    private let startSkydiveItem = NSMenuItem(title: "Open and Close Skydive with Calls", action: #selector(toggleStartSkydive), keyEquivalent: "")
    private var diagnosticItems: [NSMenuItem] = []
    private let diagnosticsAnchor = NSMenuItem.separator()
    /// The clipboard's state right after the pairing code was copied.
    private var copiedCodeChange: Int?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "☎︎"
        let menu = NSMenu()
        menu.addItem(stateItem)
        menu.addItem(withTitle: "Check Mac Setup…", action: #selector(setupAssistant), keyEquivalent: "")
        menu.addItem(withTitle: "Show Pairing QR Code…", action: #selector(showQR), keyEquivalent: "")
        refreshSharing()
        menu.addItem(sharing)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Hang Up", action: #selector(hangUp), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Copy Pairing Code", action: #selector(copyCode), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Revoke Pairing (new code)", action: #selector(revoke), keyEquivalent: ""))
        switchInputItem.state = InputSwitcher.isEnabled ? .on : .off
        menu.addItem(switchInputItem)
        startSkydiveItem.state = SkydiveLauncher.isEnabled ? .on : .off
        menu.addItem(startSkydiveItem)
        menu.addItem(.separator())
        relayStatusItem.isEnabled = false
        menu.addItem(relayStatusItem)
        menu.addItem(awayCallsItem)
        menu.addItem(NSMenuItem(title: "Set Up Relay…", action: #selector(setUpRelay), keyEquivalent: ""))
        menu.addItem(diagnosticsAnchor)
        menu.addItem(NSMenuItem(title: "Play Test Tone into Phone Mic", action: #selector(playTestTone), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        statusItem.menu = menu

        do {
            pairing = try PairingStore.loadOrCreate()
            server = CallServer(port: Self.port(), pairing: pairing)
            server.onStateChange = { [weak self] in self?.show($0) }
            server.onLog = { Self.logger.notice("\($0, privacy: .public)") }
            server.restoreInputAfterCrash()
            try server.start()
            let relay = RelayLink(queue: server.queue)
            relay.onJoined = { [weak server] link in server?.acceptRelayed(link) }
            relay.onStatus = { [weak self] in self?.relayStatusItem.title = $0.menuText }
            self.relay = relay
            applyRelaySettings()
        } catch {
            // Keychain errors carry only a status number; listener and other errors are reduced
            // to a category and code. The same safe text goes to the menu and the log.
            let message: String
            if let keychain = error as? KeychainError {
                message = keychain.description
            } else if let network = error as? NWError {
                message = "Listener couldn't start (\(NetworkErrorSummary.summary(network)))"
            } else {
                message = "Startup failed (\(SafeError.summary(error)))"
            }
            startupError = message
            stateItem.title = "Error: \(message)"
            Self.logger.error("\(message, privacy: .public)")
        }
    }

    private static func port() -> UInt16 {
        if let value = ProcessInfo.processInfo.environment["MACHOST_PORT"], let port = UInt16(value) { return port }
        return defaultPort
    }

    private func show(_ state: CallServer.State) {
        switch state {
        case .stopped:
            statusItem.button?.title = "☎︎ off"
            stateItem.title = "Can't take calls from home"
        case .listening(let port):
            statusItem.button?.title = "☎︎"
            stateItem.title = "Waiting for your phone (port \(port))"
        case .connected(let peer):
            if showingQR { NSApp.abortModal() }
            // The visible "phone connected" indicator: a call is never hidden.
            statusItem.button?.title = "☎︎ PHONE CONNECTED"
            stateItem.title = "Connected: \(peer)"
        }
    }

    private var showingQR = false
    private let sharing = NSMenuItem(title: "Share on Next Call", action: nil, keyEquivalent: "")

    private func refreshSharing() {
        let menu = NSMenu()
        let selected = UserDefaults.standard.integer(forKey: ScreenCapture.displayKey)
        func add(_ name: String, _ id: Int) {
            let item = menu.addItem(withTitle: name, action: #selector(selectDisplay), keyEquivalent: "")
            item.tag = id
            item.state = selected == id ? .on : .off
        }
        add("Main display", 0)
        for (index, screen) in NSScreen.screens.enumerated() {
            if let id = screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber {
                add("\(index + 1) · \(screen.localizedName)", id.intValue)
            }
        }
        menu.addItem(.separator())
        let item = menu.addItem(withTitle: "Skydive only", action: #selector(toggleAppOnly), keyEquivalent: "")
        item.state = UserDefaults.standard.bool(forKey: ScreenCapture.appOnlyKey) ? .on : .off
        sharing.submenu = menu
    }

    @objc private func selectDisplay(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.tag, forKey: ScreenCapture.displayKey)
    }

    @objc private func toggleAppOnly(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.state != .on, forKey: ScreenCapture.appOnlyKey)
    }

    @objc private func setupAssistant() {
        NSApp.activate(ignoringOtherApps: true)
        var testResult = ""
        while true {
            let alert = NSAlert()
            alert.messageText = "Mac setup"
            let screen = CGPreflightScreenCaptureAccess()
            let access = AXIsProcessTrusted()
            let mic = AudioDevices.find(named: PhoneMicOutput.deviceName) != nil
            let app = Bundle(url: SkydiveKeys.appURL)?.bundleIdentifier == SkydiveKeys.skydiveBundleID
            alert.informativeText = [
                stateItem.title, relayStatusItem.title,
                screen ? "✓ Screen recording allowed" : "Allow Screen & System Audio Recording, then reopen the helper.",
                access ? "✓ Accessibility allowed" : "Allow Accessibility for automatic voice control.",
                mic ? "✓ Phone Mic installed" : "Run make install-mac to install Phone Mic.",
                app ? "✓ Skydive installed" : "Open Skydive in ChatGPT to install it.",
                server?.diagnostics().prefix(3).joined(separator: "\n") ?? "", testResult
            ].joined(separator: "\n\n")
            alert.addButton(withTitle: "Done")
            alert.addButton(withTitle: "Test Setup")
            alert.addButton(withTitle: "Privacy Settings…")
            alert.addButton(withTitle: "Pair iPhone…")
            switch alert.runModal() {
            case .alertSecondButtonReturn:
                guard let server, mic else { testResult = "Install Phone Mic and start the helper to test audio."; continue }
                let progress = NSAlert()
                progress.messageText = "Testing Phone Mic…"
                progress.addButton(withTitle: "Close")
                let window = progress.window
                server.playTestTone { result in
                    DispatchQueue.main.async {
                        guard NSApp.modalWindow === window else { return }
                        testResult = result
                        NSApp.stopModal()
                    }
                }
                progress.runModal()
            case .alertThirdButtonReturn:
                let pane = screen ? "Accessibility" : "ScreenCapture"
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!)
            case .alertFirstButtonReturn: return
            case NSApplication.ModalResponse(rawValue: 1003): showQR(); return
            default: return
            }
        }
    }

    @objc private func showQR() {
        let alert = NSAlert()
        NSApp.activate(ignoringOtherApps: true)
        guard server?.active == false else {
            alert.messageText = "End the call before showing the pairing code."
            alert.runModal()
            return
        }
        guard let pairing, let host = SCDynamicStoreCopyLocalHostName(nil) as String?,
              let invite = PairingInvitation(host: host + ".local", port: Self.port(), code: pairing.code),
              let data = try? invite.data,
              let output = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": data])?.outputImage
        else {
            alert.messageText = "QR unavailable. Use Copy Pairing Code and enter the address manually."
            alert.runModal()
            return
        }
        let scaled = output.transformed(by: .init(scaleX: 5, y: 5))
        let view = NSImageView(frame: scaled.extent.insetBy(dx: -20, dy: -20))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.white.cgColor
        let image = NSImage(size: scaled.extent.size)
        image.addRepresentation(NSCIImageRep(ciImage: scaled))
        view.image = image
        alert.accessoryView = view
        alert.messageText = "Scan with Call Mac"
        alert.informativeText = "Keep this code private. Anyone with it can pair. This window closes in 60 seconds."
        alert.window.sharingType = .none
        let timer = Timer(timeInterval: 60, repeats: false) { _ in NSApp.abortModal() }
        RunLoop.main.add(timer, forMode: .modalPanel)
        showingQR = true
        alert.runModal()
        showingQR = false
        timer.invalidate()
    }

    @objc private func hangUp() { server?.hangUpFromUI() }

    @objc private func toggleSwitchInput() {
        let on = switchInputItem.state == .off
        switchInputItem.state = on ? .on : .off
        // Saved here too, so the choice sticks even if the server didn't start.
        InputSwitcher.isEnabled = on
        server?.setInputSwitching(on)
    }

    /// Applies from the next call.
    @objc private func toggleStartSkydive() {
        SkydiveLauncher.isEnabled.toggle()
        startSkydiveItem.state = SkydiveLauncher.isEnabled ? .on : .off
    }

    // MARK: - Away calls

    /// Starts or stops the waiting relay connection to match the settings.
    private func applyRelaySettings() {
        awayCallsItem.state = RelaySettings.awayCallsOn ? .on : .off
        guard let relay, let pairing else { return }
        guard RelaySettings.awayCallsOn else { return relay.stop(status: .off) }
        guard let config = RelaySettings.config() else { return relay.stop(status: .notSetUp) }
        relay.start(config: config, pairing: pairing)
    }

    @objc private func toggleAwayCalls() {
        RelaySettings.awayCallsOn.toggle()
        if RelaySettings.awayCallsOn && RelaySettings.config() == nil {
            setUpRelay()
        } else {
            applyRelaySettings()
        }
    }

    /// Asks for the relay address and access token. The token goes to the Keychain only.
    @objc private func setUpRelay() {
        // Plain frames, because NSAlert sizes its accessory view from its frame.
        let width: CGFloat = 280
        let address = NSTextField(string: RelaySettings.address)
        address.placeholderString = "relay.example.com"
        let token = NSSecureTextField(string: RelaySettings.loadToken() ?? "")
        token.placeholderString = "Paste the access token"
        for field in [address, token] {
            field.usesSingleLineMode = true
            field.lineBreakMode = .byTruncatingTail
            field.cell?.isScrollable = true
        }
        let addressLabel = NSTextField(labelWithString: "Relay address")
        let tokenLabel = NSTextField(labelWithString: "Access token")
        for label in [addressLabel, tokenLabel] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            label.textColor = .secondaryLabelColor
        }
        let stack = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 104))
        // Laid out top to bottom (AppKit's y axis grows upwards).
        addressLabel.frame = NSRect(x: 0, y: 86, width: width, height: 16)
        address.frame = NSRect(x: 0, y: 60, width: width, height: 24)
        tokenLabel.frame = NSRect(x: 0, y: 34, width: width, height: 16)
        token.frame = NSRect(x: 0, y: 8, width: width, height: 24)
        [addressLabel, address, tokenLabel, token].forEach(stack.addSubview)
        address.nextKeyView = token
        token.nextKeyView = address

        let alert = NSAlert()
        alert.messageText = "Relay for away calls"
        alert.informativeText = "Enter your relay's address and the access token you set when you deployed it. The same two go into the iPhone app."
        alert.accessoryView = stack
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = address
        guard alert.runModal() == .alertFirstButtonReturn else { return applyRelaySettings() }

        do {
            let config = try RelayConfig(address: address.stringValue, token: token.stringValue)
            try RelaySettings.saveToken(config.token)
            RelaySettings.address = address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            RelaySettings.awayCallsOn = true
            stateItem.title = "Relay saved (\(config.displayAddress))"
        } catch let error as RelayConfigError {
            switch error {
            case .badToken: stateItem.title = "Relay not saved: the token is 16 or more letters, digits, - _ . or ~"
            case .insecureAddress: stateItem.title = "Relay not saved: the address must use wss:// (secure)"
            case .badAddress: stateItem.title = "Relay not saved: check the address"
            }
        } catch {
            stateItem.title = "Relay not saved (\(SafeError.summary(error)))"
        }
        applyRelaySettings()
    }

    @objc private func playTestTone() { server?.playTestTone() }

    /// Refreshes the diagnostic lines each time the menu opens.
    func menuWillOpen(_ menu: NSMenu) {
        refreshSharing()
        diagnosticItems.forEach { menu.removeItem($0) }
        let lines = server?.diagnostics() ?? []
        let start = menu.index(of: diagnosticsAnchor) + 1
        diagnosticItems = lines.enumerated().map { offset, line in
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.insertItem(item, at: start + offset)
            return item
        }
    }

    /// Copies the code for pasting on the iPhone (Universal Clipboard, which goes through Apple's
    /// sync) and clears it from the clipboard after 60 s if it's still there.
    @objc private func copyCode() {
        guard let code = pairing?.code else {
            stateItem.title = "No pairing code: the helper didn't start (\(startupError ?? "unknown error"))."
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(code, forType: .string)
        // Convention honoured by clipboard managers: don't record this item.
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let change = pasteboard.changeCount
        copiedCodeChange = change
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            if self.copiedCodeChange == change { self.clearCopiedCode() }
        }
        stateItem.title = "Pairing code copied (cleared in 60 s)"
    }

    /// Clears the pairing code from the clipboard, unless something else was copied since.
    private func clearCopiedCode() {
        if let copiedCodeChange, NSPasteboard.general.changeCount == copiedCodeChange {
            NSPasteboard.general.clearContents()
        }
        copiedCodeChange = nil
    }

    /// The new key takes effect in memory first, so revocation works even if saving it fails.
    @objc private func revoke() {
        guard let server else {
            stateItem.title = "Nothing to revoke: the helper didn't start (\(startupError ?? "unknown error"))."
            return
        }
        let key = PairingKey.generate()
        server.replacePairing(key)
        pairing = key
        applyRelaySettings() // the meeting ID follows the pairing key
        let message: String
        do {
            try PairingStore.replace(with: key)
            message = "Pairing revoked. Copy the new code to pair again."
        } catch {
            // The old key is still stored, so it would come back on the next launch.
            message = "Revoked until the helper quits, but saving the new key failed (\(SafeError.summary(error))). The old code may work again after a restart: revoke again then."
            server.reportProblem(message)
        }
        // After the state change that ending a call has just queued, which would replace it.
        DispatchQueue.main.async { self.stateItem.title = message }
    }

    func applicationWillTerminate(_ notification: Notification) {
        clearCopiedCode()
        relay?.stop()
        server?.stopAndWait()
    }
}

// Read-only diagnostic for checking menu availability without starting a call.
if CommandLine.arguments.contains("--check-voice-menu") {
    let active = SkydiveKeys.runningSkydive.flatMap { SkydiveKeys.voiceActive($0) }
    let status = active.map { $0 ? "Stop Voice" : "Start Voice" } ?? "unavailable"
    AppDelegate.logger.notice("Skydive menu diagnostic: \(status, privacy: .public)")
    exit(active == nil ? 1 : 0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)

// A menu bar app shows no menu bar, but text fields still find ⌘X/⌘C/⌘V/⌘A/⌘Z through the main
// menu's key equivalents. Without this Edit menu, paste does nothing in the Set Up Relay dialog.
let mainMenu = NSMenu()
let editItem = NSMenuItem()
let editMenu = NSMenu(title: "Edit")
editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
editMenu.addItem(.separator())
editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
editItem.submenu = editMenu
mainMenu.addItem(editItem)
app.mainMenu = mainMenu

// Quit normally when asked to by `kill` or the install scripts, so a call ends cleanly.
signal(SIGTERM, SIG_IGN)
let terminationSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminationSignal.setEventHandler { app.terminate(nil) }
terminationSignal.resume()

app.run()
