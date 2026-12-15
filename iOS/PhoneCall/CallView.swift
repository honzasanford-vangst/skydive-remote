import SwiftUI

/// The "FaceTime" screen: the Mac fills the screen, and a tap hides or shows the messages and the
/// Hang Up button. Before a call, a form for the Mac's address and the pairing code.
struct CallView: View {
    @State private var model = CallModel()
    @State private var showsControls = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if model.isInCall {
                callScreen
            } else {
                setup
            }
        }
    }

    private var callScreen: some View {
        ZStack {
            VideoView(layer: model.videoLayer).ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { showsControls.toggle() }
                .accessibilityElement()
                .accessibilityLabel("Mac screen")
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(showsControls ? "Hides the controls" : "Shows the controls")
            if showsControls {
                VStack {
                    messages
                    Spacer()
                    hangUpButton
                }
                .padding()
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showsControls)
        .statusBarHidden(!showsControls)
        .onAppear { showsControls = true }
        // A new message, such as an audio problem, is never missed.
        .onChange(of: model.messages.items) { showsControls = true }
    }

    private var messages: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.messages.items.isEmpty {
                Text(model.status)
            } else {
                ForEach(model.messages.items, id: \.self) { Text($0) }
            }
        }
        .font(.footnote).padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var setup: some View {
        Form {
            Section("Mac") {
                TextField("Address (e.g. 192.168.1.20)", text: $model.host)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Port", text: $model.port).keyboardType(.numberPad)
            }
            Section {
                TextField("Relay address (e.g. relay.example.com)", text: $model.relayAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                SecureField("Relay access token", text: $model.relayToken)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: {
                Text("Away from home (optional)")
            } footer: {
                Text(model.relayProblem ?? "Used when the address above doesn't answer. The Mac needs Away Calls turned on.")
            }
            Section("Pairing code") {
                TextField("Paste the code from the Mac", text: $model.pairingCode, axis: .vertical)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
            }
            Section {
                if model.isCalling {
                    Button("Cancel", role: .cancel) { model.hangUp() }
                } else {
                    Button("Call Mac") { model.call() }.disabled(!model.canCall)
                }
            } footer: {
                Text(model.status)
            }
            Section {
                Button("Forget Pairing Code", role: .destructive) { model.forgetPairing() }
            }
        }
    }

    private var hangUpButton: some View {
        Button { model.hangUp() } label: {
            Image(systemName: "phone.down.fill").font(.title2).frame(width: 64, height: 64)
                .background(.red.opacity(0.85), in: Circle())
                .foregroundStyle(.white)
        }
        .accessibilityLabel("Hang Up")
    }
}

/// Hosts the AVSampleBufferDisplayLayer that shows the Mac's screen.
struct VideoView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayerBox

    func makeUIView(context: Context) -> UIView {
        let view = LayerView()
        view.backgroundColor = .black
        view.displayLayer = layer.layer
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    final class LayerView: UIView {
        var displayLayer: CALayer? {
            didSet {
                oldValue?.removeFromSuperlayer()
                if let displayLayer { layer.addSublayer(displayLayer) }
            }
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            displayLayer?.frame = bounds
        }
    }
}
