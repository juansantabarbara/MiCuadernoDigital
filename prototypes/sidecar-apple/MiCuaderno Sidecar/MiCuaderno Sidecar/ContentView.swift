import Foundation
import SwiftUI
import Network

enum ProbeProtocol {
    static let request = Data("MCD1".utf8)
    static let response = Data("OK01".utf8)
    static func validates(_ data: Data?) -> Bool { data == response }
}

struct SidecarMac: Identifiable {
    let id: String
    let name: String
    let endpoint: NWEndpoint

    init?(endpoint: NWEndpoint) {
        guard case let .service(name, type, domain, _) = endpoint else { return nil }
        guard name.hasPrefix("MiCuadernoDigital Laboratorio") else { return nil }
        self.id = "\(name)|\(type)|\(domain)"
        self.name = name
        self.endpoint = endpoint
    }
}

final class SidecarProbe: ObservableObject {
    @Published private(set) var devices: [SidecarMac] = []
    @Published private(set) var browserStatus = "Preparando búsqueda…"
    @Published private(set) var linkStatus = "Sin conexión"
    @Published private(set) var selectedID: String?
    @Published private(set) var selectedName: String?
    @Published private(set) var lastPing: String?
    @Published private(set) var connected = false
    @Published private(set) var successes = 0

    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var probeID: UUID?
    private var started = Date()
    private var heartbeat: Timer?

    func start() {
        guard browser == nil else { return }
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_micuaderno._tcp", domain: nil), using: parameters)
        self.browser = browser
        browserStatus = "Buscando por Bonjour…"
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard let self = self, let browser = browser, self.browser === browser else { return }
            switch state {
            case .ready: self.browserStatus = "Buscando Macs disponibles"
            case .failed(let error): self.browserStatus = "Búsqueda fallida: \(error)"
            case .waiting(let error): self.browserStatus = "Esperando red local: \(error)"
            case .cancelled: self.browserStatus = "Búsqueda pausada"
            default: break
            }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            guard let self = self, let browser = browser, self.browser === browser else { return }
            var byID: [String: SidecarMac] = [:]
            for result in results {
                if let device = SidecarMac(endpoint: result.endpoint) { byID[device.id] = device }
            }
            self.devices = byID.values.sorted { $0.name < $1.name }
            if let id = self.selectedID, !self.devices.contains(where: { $0.id == id }) {
                self.cancelProbe()
                self.connected = false
                self.linkStatus = "Mac no disponible · volveré a intentarlo"
            }
            self.pingIfNeeded()
        }
        browser.start(queue: .main)
        heartbeat = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.pingIfNeeded()
        }
    }

    func choose(_ device: SidecarMac) {
        disconnect()
        selectedID = device.id
        selectedName = device.name
        successes = 0
        lastPing = nil
        linkStatus = "Conectando…"
        pingIfNeeded()
    }

    func disconnect() {
        cancelProbe()
        selectedID = nil
        selectedName = nil
        connected = false
        lastPing = nil
        successes = 0
        linkStatus = "Sin conexión"
    }

    func restartSearch() {
        pause()
        start()
    }

    func pause() {
        cancelProbe()
        heartbeat?.invalidate()
        heartbeat = nil
        let oldBrowser = browser
        browser = nil
        oldBrowser?.cancel()
        devices = []
        connected = false
        browserStatus = "Búsqueda pausada"
        if selectedID != nil { linkStatus = "Pausado · reconectaré al volver" }
    }

    private func cancelProbe() {
        probeID = nil
        let old = connection
        connection = nil
        old?.cancel()
    }

    private func pingIfNeeded() {
        guard browser != nil, probeID == nil, let id = selectedID,
              let device = devices.first(where: { $0.id == id }) else { return }
        let generation = UUID()
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let connection = NWConnection(to: device.endpoint, using: parameters)
        self.connection = connection
        probeID = generation
        started = Date()
        if !connected { linkStatus = "Conectando…" }

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self = self, let connection = connection, self.probeID == generation else { return }
            switch state {
            case .ready:
                connection.send(content: ProbeProtocol.request, completion: .contentProcessed { [weak self, weak connection] error in
                    guard let self = self, let connection = connection, self.probeID == generation else { return }
                    if let error = error {
                        self.complete(generation, error: "Envío: \(error)")
                        return
                    }
                    connection.receive(minimumIncompleteLength: ProbeProtocol.response.count, maximumLength: ProbeProtocol.response.count) { [weak self] data, _, _, error in
                        guard let self = self, self.probeID == generation else { return }
                        if error == nil && ProbeProtocol.validates(data) {
                            self.complete(generation, error: nil)
                        } else {
                            self.complete(generation, error: "Respuesta incorrecta o incompleta")
                        }
                    }
                })
            case .failed(let error):
                self.complete(generation, error: "\(error)")
            case .waiting(let error):
                if !self.connected { self.linkStatus = "Esperando conexión: \(error)" }
            default: break
            }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.complete(generation, error: "Sin respuesta en 5 segundos")
        }
    }

    private func complete(_ generation: UUID, error: String?) {
        guard probeID == generation else { return }
        cancelProbe()
        if let error = error {
            connected = false
            linkStatus = "\(error) · reintentando"
        } else {
            let duration = Int(Date().timeIntervalSince(started) * 1000)
            connected = true
            successes += 1
            lastPing = "\(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)) · \(duration) ms"
            linkStatus = "Conexión de prueba verificada"
        }
    }
}

struct ContentView: View {
    @StateObject private var probe = SidecarProbe()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Laboratorio de conexión", systemImage: "ipad.and.iphone")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.secondary)
                        Text("Tu cuaderno, a un toque")
                            .font(.largeTitle.bold())
                        Text("Comprueba el enlace entre el iPad y el Mac. No se accede a datos reales.")
                            .foregroundColor(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top) {
                            Image(systemName: probe.connected ? "checkmark.circle.fill" : "wifi")
                                .font(.title2)
                                .foregroundColor(probe.connected ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(probe.linkStatus).font(.headline)
                                if let name = probe.selectedName { Text(name).foregroundColor(.secondary) }
                                if let ping = probe.lastPing {
                                    Text("Último ping: \(ping)").font(.subheadline)
                                    Text("Respuestas correctas: \(probe.successes)").font(.subheadline)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        if probe.selectedID != nil {
                            Button("Desconectar") { probe.disconnect() }
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))

                    HStack {
                        Text("Macs cercanos").font(.title2.bold())
                        Spacer()
                        Button { probe.restartSearch() } label: { Label("Buscar", systemImage: "arrow.clockwise") }
                    }
                    Text(probe.browserStatus).foregroundColor(.secondary).font(.subheadline)
                    if probe.devices.isEmpty {
                        Text("Inicia el laboratorio en el Mac. Si aparece el permiso de red local, acéptalo.")
                            .foregroundColor(.secondary)
                            .padding(.vertical, 8)
                    }
                    ForEach(probe.devices) { device in
                        Button { probe.choose(device) } label: {
                            HStack {
                                Image(systemName: "desktopcomputer").font(.title2)
                                Text(device.name).font(.headline)
                                Spacer()
                                if probe.selectedID == device.id {
                                    Image(systemName: "checkmark.circle")
                                } else {
                                    Image(systemName: "chevron.right")
                                }
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    Text("Solo diagnóstico. El emparejamiento seguro y la conexión a MiCuadernoDigital se añadirán después.")
                        .font(.footnote).foregroundColor(.secondary)
                }
                .padding(24)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("MiCuaderno Sidecar")
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(.stack)
        .onAppear { probe.start() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { probe.start() }
            else if phase == .background { probe.pause() }
        }
        .onDisappear { probe.pause() }
    }
}
