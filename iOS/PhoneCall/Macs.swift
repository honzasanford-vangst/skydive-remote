import CallCore
import SwiftUI
import VisionKit

struct SavedMac: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var host: String
    var port: String
    var relay: String

    var account: String { "mac-" + id.uuidString }
    static var all: [SavedMac] {
        get { (try? JSONDecoder().decode([SavedMac].self, from: UserDefaults.standard.data(forKey: "macs") ?? Data())) ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "macs") }
    }
}

@MainActor @Observable
final class NearbyMacs: NSObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    private var browser: NetServiceBrowser?
    private var services: [NetService] = []
    var resolved: [String: NetService] = [:]
    var unavailable = false

    struct CheckTarget: Equatable {
        let profile: UUID
        let saved: String
        let port: UInt16
        let localAlias: String?
    }

    func target(for mac: SavedMac) -> CheckTarget? {
        let saved = mac.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !saved.isEmpty, let port = UInt16(mac.port), port > 0 else { return nil }
        let alias = resolved.first { name, service in
            NearbyEndpoint(host: name, port: service.port, addresses: [])
                .isTailscaleCandidate(for: saved, port: mac.port)
        }?.key
        return CheckTarget(profile: mac.id, saved: saved, port: port, localAlias: alias)
    }

    enum Presence { case idle, checking, verified, reachable, unreachable, wrongMac }
    private(set) var presence = Presence.idle
    @ObservationIgnored private var check: CallConnection?

    func cancelCheck() {
        check?.close(sendBye: false)
        check = nil
        presence = .idle
    }

    func verify(_ target: CheckTarget, code: String) {
        cancelCheck()
        guard let key = try? PairingKey(code: code) else { return }
        presence = .checking
        verify(target, key: key, local: target.localAlias)
    }

    private func verify(_ target: CheckTarget, key: PairingKey, local: String?) {
        let connection = CallConnection(link: .direct(host: local ?? target.saved, port: target.port),
                                        pairing: key, answerTimeout: 4, verifyOnly: true)
        let finish: @Sendable (Presence) -> Void = { [weak self, weak connection] status in
            DispatchQueue.main.async {
                guard let self, let connection, self.check === connection else { return }
                self.check = nil
                if local != nil && status != .verified {
                    // A name collision or an unavailable LAN must not hide a working VPN route.
                    self.verify(target, key: key, local: nil)
                } else {
                    self.presence = status
                }
            }
        }
        connection.onReady = { finish(local == nil ? .reachable : .verified) }
        connection.onClosed = { _, refused in finish(refused ? .wrongMac : .unreachable) }
        check = connection
        connection.start()
    }

    func matches(host: String, port: String) -> Bool {
        resolved.contains { name, service in
            NearbyEndpoint(host: name, port: service.port, addresses: service.addresses ?? [])
                .matches(host: host, port: port)
        }
    }

    func stop() {
        cancelCheck()
        browser?.delegate = nil
        browser?.stop()
        browser = nil
        for service in services {
            service.delegate = nil
            service.stop()
        }
        services.removeAll()
        resolved.removeAll()
    }

    func start() {
        stop()
        unavailable = false
        let browser = NetServiceBrowser()
        self.browser = browser
        browser.delegate = self
        browser.searchForServices(ofType: Remote.service + ".", inDomain: "local.")
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard self.browser === browser else { return }
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 6)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let host = sender.hostName, sender.port > 0, services.contains(where: { $0 === sender }) else { return }
        unavailable = false
        resolved[host.trimmingCharacters(in: CharacterSet(charactersIn: "."))] = sender
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        guard self.browser === browser else { return }
        for match in services where match == service {
            match.delegate = nil
            match.stop()
        }
        services.removeAll { $0 == service }
        resolved = resolved.filter { $0.value != service }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        guard services.contains(where: { $0 === sender }) else { return }
        unavailable = resolved.isEmpty
        Task { [weak self, weak sender] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, let sender, self.services.contains(where: { $0 === sender }) else { return }
            sender.resolve(withTimeout: 6)
        }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        guard self.browser === browser else { return }
        unavailable = true
    }
}

struct PairScanner: UIViewControllerRepresentable {
    var result: (PairingInvitation?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(result) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        scanner.delegate = context.coordinator
        do { try scanner.startScanning() }
        catch { DispatchQueue.main.async { result(nil) } }
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var result: ((PairingInvitation?) -> Void)?
        init(_ result: @escaping (PairingInvitation?) -> Void) { self.result = result }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                guard let text = code.payloadStringValue else { continue }
                scanner.stopScanning()
                result?(PairingInvitation(scan: text))
                result = nil
                return
            }
        }

        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            result?(nil)
            result = nil
        }
    }
}
