import VisionKit
import CallCore
import SwiftUI

struct CallView: View {
    @Bindable var model: CallModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var sillUnavailable = false
    @State private var showsControls = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let deadline = model.reconnectUntil {
                VStack(spacing: 18) {
                    ProgressView()
                    Text("Reconnecting…").font(.title2.bold())
                    Text(deadline, style: .timer).monospacedDigit()
                    Button("End Session", role: .destructive) { model.hangUp() }
                }.preferredColorScheme(.dark)
            } else if let deadline = model.unlockDeadline {
                unlockScreen(deadline)
            } else if model.isInCall {
                callScreen
            } else {
                home
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { nearby.start() }
            if phase == .background { nearby.stop() }
            if phase == .background { model.leaveForUnlock() }
            if phase == .active { model.returnFromUnlock() }
        }
        .onChange(of: model.unlockDeadline) { _, deadline in
            if deadline != nil && scenePhase == .background { model.leaveForUnlock() }
            if deadline == nil { sillUnavailable = false }
        }
    }

    private func unlockScreen(_ deadline: Date) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "lock.desktopcomputer").font(.largeTitle).foregroundStyle(.cyan)
                Text("Mac locked").font(.title.bold())
                Text("Unlock your Mac in Sill, then return here. Your call will resume automatically.")
                    .foregroundStyle(.secondary)
                Text(deadline, style: .timer).monospacedDigit().font(.title2)
                    .accessibilityLabel("Time remaining")
                Button {
                    openURL(URL(string: "sill://")!) { accepted in
                        sillUnavailable = !accepted
                    }
                } label: {
                    Label("Open Sill", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                if sillUnavailable {
                    Text("Open Sill manually or unlock your Mac in person.")
                        .font(.callout).foregroundStyle(.orange)
                }
                Button("Cancel call", role: .destructive) { model.hangUp() }
            }
            .multilineTextAlignment(.center).frame(maxWidth: 400).padding(28)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .preferredColorScheme(.dark)
    }

    @State private var nearby = NearbyMacs()
    @State private var scanner = false
    @State private var recoveryChoice = false
    @State private var scanFailed = false
    @State private var confirmForget = false
    @State private var previous: SavedMac?
    @State private var hideTask: Task<Void, Never>?
    @State private var pipUnavailable = false
    @AppStorage("recoverCalls") private var recoverCalls = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private func edit(new: Bool) {
        recoveryChoice = recoverCalls
        scanFailed = false
        previous = model.saved.first { $0.id == model.selected }
        if new { model.select(nil) }
        model.editing = true
    }

    private var checkTarget: NearbyMacs.CheckTarget? {
        guard scenePhase == .active, !model.editing, !model.isCalling else { return nil }
        return model.saved.first { $0.id == model.selected }.flatMap { nearby.target(for: $0) }
    }

    private var availability: some View {
        let found = nearby.matches(host: model.host, port: model.port)
        let label: String
        let color: Color
        switch nearby.presence {
        case .verified:
            label = "Available nearby"
            color = .mint
        case .reachable:
            label = found ? "Available nearby" : model.host.lowercased().hasSuffix(".ts.net") ? "Reachable via Tailscale" : "Mac reachable"
            color = .mint
        case .wrongMac:
            label = "Check the Mac address and pairing code"
            color = .orange
        case .checking:
            label = "Checking connection…"
            color = .secondary
        default:
            label = found ? "Found via Bonjour" : !model.relayAddress.isEmpty ? "Away calls configured" :
                nearby.presence == .unreachable ? "No response from saved address" : "Looking for Mac…"
            color = .secondary
        }
        return Label(label, systemImage: "circle.fill").font(.subheadline).foregroundStyle(color)
    }

    private var home: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 80, weight: .light))
                        .foregroundStyle(.mint)
                        .frame(width: 180, height: 180)
                        .background(.mint.opacity(0.09), in: Circle())
                    if model.saved.isEmpty {
                        Text("Pair your Mac").font(.largeTitle.bold())
                        Text("Open the ☎︎ menu on your Mac and choose Show Pairing QR Code.")
                            .foregroundStyle(.secondary)
                        primary("Add Mac", icon: "qrcode.viewfinder") { edit(new: true) }
                        if model.status.contains("Keychain") { Text(model.status) }
                    } else {
                        VStack(spacing: 10) {
                            Menu {
                                ForEach(model.saved) { mac in
                                    Button(mac.name) { model.select(mac) }
                                }
                                Button("Add Mac…", systemImage: "plus") { edit(new: true) }
                            } label: {
                                HStack {
                                    Text(model.name).font(.largeTitle.bold())
                                    Image(systemName: "chevron.down.circle.fill").foregroundStyle(.secondary)
                                }
                            }.tint(.primary).disabled(model.isCalling)
                            availability
                        }
                        if model.isCalling {
                            Button("Cancel call", role: .destructive) { model.hangUp() }
                                .buttonStyle(.bordered).controlSize(.large)
                        } else {
                            primary("Call Mac", icon: "phone.fill") { model.call() }.disabled(!model.canCall)
                        }
                        if model.status != "Not connected" {
                            Text(model.status).foregroundStyle(.secondary)
                        }
                    }
                }
                .multilineTextAlignment(.center).frame(maxWidth: 390).padding(28).frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .background(LinearGradient(colors: [.mint.opacity(0.09), .clear], startPoint: .top, endPoint: .center))
            .toolbar {
                if !model.saved.isEmpty {
                    Button("Settings", systemImage: "gearshape") { edit(new: false) }.disabled(model.isCalling)
                }
            }
        }
        .task(id: checkTarget) {
            guard let target = checkTarget else { nearby.cancelCheck(); return }
            // Give Bonjour a chance to finish before trying the saved route.
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            nearby.verify(target, code: model.pairingCode)
        }
        .sheet(isPresented: $model.editing) { settings.interactiveDismissDisabled() }
    }

    private func primary(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.title3.bold()).frame(maxWidth: .infinity).padding(.vertical, 9)
        }
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(.mint).foregroundStyle(.black)
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Scan pairing QR code", systemImage: "qrcode.viewfinder") {
                        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                            scanner = true
                        } else { scanFailed = true }
                    }
                    if scanFailed { Text("Couldn’t scan. Check camera access or enter the details below.").foregroundStyle(.orange) }
                } footer: {
                    Text("Scan only the code shown by your own Mac. Scanning replaces the address and pairing code.")
                }
                Section("Nearby Macs") {
                    Button("Refresh nearby Macs", systemImage: "arrow.clockwise") { nearby.start() }
                    if !nearby.resolved.isEmpty {
                        ForEach(nearby.resolved.keys.sorted(), id: \.self) { host in
                            if let service = nearby.resolved[host] {
                                Button(service.name) {
                                    model.host = host
                                    model.name = service.name
                                    model.port = String(service.port)
                                }
                            }
                        }
                    }
                    if nearby.resolved.isEmpty {
                        Text(nearby.unavailable ? "Discovery failed. Check Local Network access in Settings, then refresh." :
                             "No Macs found yet. Check that the helper is running and both devices are on the same network.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Mac") {
                    TextField("Name", text: $model.name)
                    TextField("Address or .local name", text: $model.host)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    LabeledContent("Port") {
                        TextField("Port", text: $model.port).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    }
                    SecureField("Paste pairing code", text: $model.pairingCode)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !model.pairingCode.isEmpty && (try? PairingKey(code: model.pairingCode)) == nil {
                        Text("Check the pairing code.").foregroundStyle(.orange)
                    }
                }
                Section {
                    TextField("Relay address", text: $model.relayAddress).keyboardType(.URL)
                    SecureField("Relay access token", text: $model.relayToken)
                } header: { Text("Away from home (optional)") }
                footer: { Text(model.relayProblem ?? "Used when the home address doesn’t answer.") }
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                Section {
                    Toggle("Reconnect dropped calls", isOn: $recoveryChoice)
                } footer: {
                    Text("Applies to all Macs. Skydive may keep working for 15 seconds after the Mac detects a drop. Audio and screen sharing pause.")
                }
                if model.selected != nil {
                    Button("Forget this Mac", role: .destructive) { confirmForget = true }
                        .confirmationDialog("Remove this Mac and its credentials?", isPresented: $confirmForget) {
                            Button("Forget Mac", role: .destructive) { model.forgetPairing(); model.editing = false }
                        }
                }
                if model.status.contains("Keychain") { Text(model.status) }
            }
            .navigationTitle(model.selected == nil ? "Add Mac" : "Settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.select(previous); model.editing = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if model.save() { recoverCalls = recoveryChoice; model.editing = false }
                    }.disabled(!model.canCall || model.relayProblem != nil)
                }
            }
            .sheet(isPresented: $scanner) {
                NavigationStack {
                    PairScanner { invite in
                        scanner = false
                        scanFailed = invite == nil
                        guard let invite else { return }
                        model.host = invite.host
                        model.name = String(invite.host.dropLast(6))
                        model.port = String(invite.port)
                        model.pairingCode = invite.code
                    }
                    .navigationTitle("Scan Mac code")
                    .toolbar { Button("Cancel") { scanner = false } }
                }
            }
        }
    }

    private func reveal() {
        showsControls = true
        hideTask?.cancel()
        guard !voiceOver else { return }
        hideTask = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            showsControls = false
        }
    }

    private struct CallButton: ButtonStyle {
        var end = false
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .frame(width: end ? 60 : 48, height: end ? 60 : 48)
                .background(end ? Color.red : Color.white.opacity(0.16), in: Circle())
                .contentShape(Circle()).opacity(configuration.isPressed ? 0.55 : 1)
        }
    }

    private var callScreen: some View {
        ZStack {
            VideoView(layer: model.videoLayer) {
                if showsControls { showsControls = false } else { reveal() }
            }.ignoresSafeArea()
            VStack {
                if model.constrained { Label("Weak connection", systemImage: "wifi.exclamationmark").foregroundStyle(.orange) }
                if model.muted { Label("Muted", systemImage: "mic.slash.fill").foregroundStyle(.orange) }
                if showsControls {
                    VStack(spacing: 5) {
                        if model.messages.items.isEmpty { Text(model.status) }
                        ForEach(model.messages.items, id: \.self) { Text($0) }
                        if pipUnavailable { Text("Picture in Picture needs live video. Try again in a moment.") }
                    }
                    .font(.footnote).padding(10).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
                Spacer()
                if showsControls {
                    HStack(spacing: 18) {
                        Button(model.muted ? "Unmute" : "Mute", systemImage: model.muted ? "mic.slash.fill" : "mic.fill") {
                            model.muted.toggle()
                            reveal()
                        }.buttonStyle(CallButton())
                        HStack(spacing: 3) {
                            ForEach([0.4, 0.8, 1.0, 0.6, 0.35], id: \.self) { factor in
                                Capsule().fill(.mint).frame(width: 3, height: 4 + 33 * factor * model.level)
                            }
                        }.animation(.linear(duration: 0.08), value: model.level).accessibilityLabel("Microphone level")
                        if model.pip.supported {
                            Button("Picture in Picture", systemImage: "pip.enter") {
                                pipUnavailable = !model.pip.start()
                                reveal()
                            }.buttonStyle(CallButton())
                        }
                        Button("Hang Up", systemImage: "phone.down.fill") { model.hangUp() }
                            .buttonStyle(CallButton(end: true))
                    }
                    .labelStyle(.iconOnly).font(.title2).foregroundStyle(.white)
                    .padding(10).background(.ultraThinMaterial, in: Capsule())
                }
            }.padding().preferredColorScheme(.dark)
        }
        .statusBarHidden(!showsControls)
        .onAppear { pipUnavailable = false; reveal() }
        .onDisappear { hideTask?.cancel() }
        .onChange(of: model.messages.items) { reveal() }
        .onChange(of: voiceOver) { reveal() }
    }
}
