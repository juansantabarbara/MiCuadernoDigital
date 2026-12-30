import Foundation
import SwiftUI
import Network
import Security
import CryptoKit
import AVFoundation
import UIKit

private let serviceType = "_micuaderno._tcp"
private let servicePrefix = "MiCuadernoDigital Seguro "
private let maxFrame = 8192
private let keychainService = "es.micuadernodigital.sidecar.lab.v2"

struct PairInvitation {
    let fingerprint: String
    let invite: String
    init?(_ raw: String) {
        let p = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 3, p[0] == "MCD2", p[1].count == 64, p[2].count == 48,
              p[1].allSatisfy({ "0123456789abcdef".contains($0) }),
              p[2].allSatisfy({ "0123456789abcdef".contains($0) }) else { return nil }
        fingerprint = String(p[1]); invite = String(p[2])
    }
}
struct PairCredential: Codable {
    let fingerprint: String
    let device: String
    let token: String
}
enum CredentialStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: keychainService,
        kSecAttrAccount as String: "paired-mac"
    ]
    static func load() throws -> PairCredential? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let d = item as? Data else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return try JSONDecoder().decode(PairCredential.self, from: d)
    }
    static func save(_ credential: PairCredential) throws {
        let d = try JSONEncoder().encode(credential)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: d] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query
            q[kSecValueData as String] = d
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    static func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
struct NearbyMac: Identifiable {
    let id: String
    let name: String
    let endpoint: NWEndpoint
    init?(_ endpoint: NWEndpoint) {
        guard case let .service(name, type, domain, _) = endpoint, name.hasPrefix(servicePrefix) else { return nil }
        self.id = name+"|"+type+"|"+domain; self.name = name; self.endpoint = endpoint
    }
}
struct ServerResponse: Decodable {
    let ok: Bool
    let token: String?
    let message: String?
    let error: String?
}

final class SecureSidecar: ObservableObject {
    @Published private(set) var devices = [NearbyMac]()
    @Published private(set) var credential: PairCredential?
    @Published private(set) var connected = false
    @Published private(set) var browserStatus = "Preparando…"
    @Published private(set) var status = "Sin emparejar"
    @Published private(set) var count = 0

    private var browser: NWBrowser?
    private var heartbeat: Timer?
    private var connection: NWConnection?
    private var generation: UUID?
    private var pending: PairInvitation?
    private var pairingDevice = UUID().uuidString.lowercased()
    private var blocked = false
    private var storageFailure = false

    init() {
        do {
            credential = try CredentialStore.load()
            if credential != nil { status = "Mac recordado · esperando conexión" }
        } catch {
            storageFailure = true
            status = "No se pudo leer el llavero. Olvida el dispositivo y vuelve a emparejar."
        }
    }

    func start() {
        guard browser == nil else { return }
        let params = NWParameters.tcp
        let browser = NWBrowser(for: .bonjour(type: serviceType, domain: nil), using: params)
        self.browser = browser
        browserStatus = "Buscando Macs…"
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard let self = self, let browser = browser, self.browser === browser else { return }
            switch state {
            case .ready: self.browserStatus = "Buscando Macs en la red local"
            case .waiting(let error): self.browserStatus = "Esperando red: \(error)"
            case .failed(let error): self.browserStatus = "Búsqueda fallida: \(error)"
            default: break
            }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            guard let self = self, let browser = browser, self.browser === browser else { return }
            var unique: [String: NearbyMac] = [:]
            for result in results {
                if let mac = NearbyMac(result.endpoint) { unique[mac.id] = mac }
            }
            self.devices = unique.values.sorted { $0.name < $1.name }
            self.tick()
        }
        browser.start(queue: .main)
        heartbeat = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.tick() }
    }

    func pause() {
        heartbeat?.invalidate(); heartbeat = nil
        let old = browser; browser = nil; old?.cancel()
        stopConnection(); devices = []; connected = false
        if credential != nil { status = "Mac recordado · reanudaré al volver" }
    }
    func enterInvitation(_ raw: String) {
        guard !storageFailure else { return }
        guard credential == nil else { status = "Olvida el Mac anterior antes de emparejar otro"; return }
        guard let invitation = PairInvitation(raw) else { status = "Código de invitación no válido"; return }
        stopConnection()
        pending = invitation
        pairingDevice = UUID().uuidString.lowercased()
        blocked = false
        count = 0
        status = "Invitación leída · buscando el Mac"
        tick()
    }
    func forget() {
        stopConnection(); pending = nil; blocked = false; connected = false; count = 0
        do {
            try CredentialStore.forget()
            credential = nil
            storageFailure = false
            status = "Sin emparejar"
        } catch {
            storageFailure = true
            status = "No se pudo eliminar el registro del llavero"
        }
    }
    private func stopConnection() {
        generation = nil
        let old = connection; connection = nil; old?.cancel()
    }
    private func tick() {
        guard browser != nil, generation == nil, !blocked, !storageFailure else { return }
        let pin: String
        let payload: [String: String]
        let pairing: Bool
        if let c = credential {
            pin = c.fingerprint
            payload = ["type": "ping", "device": c.device, "token": c.token]
            pairing = false
        } else if let p = pending {
            pin = p.fingerprint
            payload = ["type": "pair", "device": pairingDevice, "invite": p.invite]
            pairing = true
        } else { return }
        guard let mac = devices.first(where: { $0.name.hasPrefix(servicePrefix + String(pin.prefix(8))) }) else {
            connected = false; status = "Mac no disponible · reintentaré automáticamente"; return
        }
        probe(mac, fingerprint: pin, payload: payload, pairing: pairing)
    }

    private func probe(_ mac: NearbyMac, fingerprint: String, payload: [String: String], pairing: Bool) {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        // The entire 256-bit fingerprint arrives out of band in the physical invitation.
        // Never allow a certificate merely because it was advertised through Bonjour.
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let trustRef = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(trustRef) as? [SecCertificate],
                  let leaf = chain.first else { complete(false); return }
            let der = SecCertificateCopyData(leaf) as Data
            let actual = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
            complete(actual == fingerprint)
        }, DispatchQueue(label: "sidecar.lab.tls.verify"))
        let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        let connection = NWConnection(to: mac.endpoint, using: params)
        let id = UUID(); generation = id; self.connection = connection
        if !connected { status = pairing ? "Estableciendo enlace cifrado…" : "Reconectando de forma segura…" }

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self = self, let connection = connection, self.generation == id else { return }
            switch state {
            case .ready:
                guard let body = try? JSONSerialization.data(withJSONObject: payload), body.count <= maxFrame else {
                    self.failure(id, "Petición no válida"); return
                }
                var header = UInt32(body.count).bigEndian
                var frame = Data(bytes: &header, count: 4); frame.append(body)
                connection.send(content: frame, completion: .contentProcessed { [weak self, weak connection] error in
                    guard let self = self, let connection = connection, self.generation == id else { return }
                    if let error = error { self.failure(id, "Envío: \(error)"); return }
                    self.receiveReply(connection, id: id, pairing: pairing, fingerprint: fingerprint)
                })
            case .failed(let error): self.failure(id, "TLS: \(error)")
            case .waiting(let error): if !self.connected { self.status = "Esperando red: \(error)" }
            default: break
            }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now()+8) { [weak self] in self?.failure(id, "Sin respuesta") }
    }

    private func receiveReply(_ connection: NWConnection, id: UUID, pairing: Bool, fingerprint: String) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self, weak connection] data, _, _, error in
            guard let self = self, let connection = connection, self.generation == id else { return }
            guard error == nil, let data = data, data.count == 4 else { self.failure(id,"Cabecera incorrecta"); return }
            let size = data.reduce(0) { ($0 << 8) | Int($1) }
            guard size > 0 && size <= maxFrame else { self.failure(id,"Trama rechazada");return }
            connection.receive(minimumIncompleteLength: size, maximumLength: size) { [weak self] data, _, _, error in
                guard let self = self, self.generation == id else { return }
                guard error == nil, let data = data, data.count == size,
                      let reply = try? JSONDecoder().decode(ServerResponse.self, from: data) else { self.failure(id,"Respuesta incorrecta"); return }
                self.stopConnection()
                guard reply.ok else {
                    self.connected = false
                    self.blocked = true
                    if pairing { self.pending = nil; self.status = "Invitación rechazada o caducada. Genera otra en el Mac." }
                    else { self.status = "Mac no autorizado. Olvida el Mac y vuelve a emparejar." }
                    return
                }
                if pairing {
                    guard let token = reply.token, token.count == 64,
                          token.allSatisfy({ "0123456789abcdef".contains($0) }) else {
                        self.pending=nil; self.status="Respuesta de emparejamiento no válida"; return
                    }
                    let c = PairCredential(fingerprint: fingerprint, device: self.pairingDevice, token: token)
                    do {
                        try CredentialStore.save(c)
                        self.credential=c; self.pending=nil; self.status="Mac autorizado y guardado en el llavero"
                        self.tick()
                    } catch {
                        self.pending=nil; self.storageFailure=true; self.status="No se pudo guardar la credencial en el llavero"
                    }
                } else if reply.message == "PONG" {
                    self.count += 1; self.connected = true; self.status = "Conexión segura verificada"
                } else { self.connected = false; self.status = "Respuesta de prueba no válida" }
            }
        }
    }
    private func failure(_ id: UUID, _ message: String) {
        guard generation == id else { return }
        stopConnection(); connected=false; status=message+" · reintentando"
    }
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String)->Void)?
    var onFailure: ((String)->Void)?
    private let session=AVCaptureSession()
    private let queue=DispatchQueue(label:"sidecar.camera")
    private var preview: AVCaptureVideoPreviewLayer?
    private var delivered=false
    private var appeared=true
    override func viewDidLoad() {
        super.viewDidLoad(); view.backgroundColor = .black
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self=self, self.appeared else { return }
                if granted { self.configure() } else { self.onFailure?("Permiso de cámara denegado. Puedes pegar la invitación.") }
            }
        }
    }
    private func configure() {
        guard let camera=AVCaptureDevice.default(for: .video),
              let input=try? AVCaptureDeviceInput(device:camera) else { onFailure?("Cámara no disponible"); return }
        let output=AVCaptureMetadataOutput()
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else { session.commitConfiguration();onFailure?("No se pudo iniciar el escáner");return }
        session.addInput(input);session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue:.main)
        guard output.availableMetadataObjectTypes.contains(.qr) else {session.commitConfiguration();onFailure?("Lectura QR no disponible");return}
        output.metadataObjectTypes=[.qr];session.commitConfiguration()
        let preview=AVCaptureVideoPreviewLayer(session:session);preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview);self.preview=preview;preview.frame=view.bounds
        queue.async { [session] in session.startRunning() }
    }
    override func viewDidLayoutSubviews(){super.viewDidLayoutSubviews();preview?.frame=view.bounds}
    override func viewDidDisappear(_ animated:Bool){super.viewDidDisappear(animated);appeared=false;queue.async{[session] in session.stopRunning()}}
    func metadataOutput(_ output:AVCaptureMetadataOutput,didOutput metadataObjects:[AVMetadataObject],from connection:AVCaptureConnection) {
        guard !delivered,let code=metadataObjects.compactMap({($0 as? AVMetadataMachineReadableCodeObject)?.stringValue}).first else{return}
        delivered=true;onCode?(code)
    }
}
struct QRScanner: UIViewControllerRepresentable {
    let onCode:(String)->Void
    let onFailure:(String)->Void
    func makeUIViewController(context:Context)->ScannerController {
        let c=ScannerController();c.onCode=onCode;c.onFailure=onFailure;return c
    }
    func updateUIViewController(_ uiViewController:ScannerController,context:Context){}
}

struct ContentView: View {
    @StateObject private var probe=SecureSidecar()
    @Environment(\.scenePhase) private var scenePhase
    @State private var scan=false
    @State private var code=""
    @State private var cameraError=""
    @State private var forgetConfirm=false
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment:.leading,spacing:22){
                    VStack(alignment:.leading,spacing:8){
                        Label("Laboratorio de emparejamiento",systemImage:"lock.shield")
                            .font(.subheadline.weight(.semibold)).foregroundColor(.secondary)
                        Text("Tu Mac, de confianza").font(.largeTitle.bold())
                        Text("Prueba de conexión cifrada y autorización persistente. Sin datos de alumnado.").foregroundColor(.secondary)
                    }
                    VStack(alignment:.leading,spacing:10){
                        Label(probe.status,systemImage:probe.connected ? "checkmark.shield.fill":"wifi")
                            .font(.headline).foregroundColor(probe.connected ? .green:.primary)
                        if let c=probe.credential {
                            Text("Mac autorizado · "+String(c.fingerprint.prefix(8))).foregroundColor(.secondary)
                            Text("Respuestas TLS correctas: \(probe.count)").font(.subheadline)
                            Button("Olvidar Mac",role:.destructive){forgetConfirm=true}.buttonStyle(.bordered)
                        } else {
                            Button { scan=true } label:{Label("Escanear invitación",systemImage:"qrcode.viewfinder")}
                                .buttonStyle(.borderedProminent)
                            TextField("O pega el código MCD2…",text:$code).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                            Button("Autorizar con el código"){probe.enterInvitation(code);code=""}
                                .buttonStyle(.bordered).disabled(code.isEmpty)
                            if !cameraError.isEmpty { Text(cameraError).font(.footnote).foregroundColor(.secondary) }
                        }
                    }.padding(18).frame(maxWidth:.infinity,alignment:.leading)
                        .background(Color.secondary.opacity(0.10),in:RoundedRectangle(cornerRadius:16))
                    Text("Macs cercanos").font(.title2.bold())
                    Text(probe.browserStatus).foregroundColor(.secondary)
                    ForEach(probe.devices){mac in Label(mac.name,systemImage:"desktopcomputer").padding(.vertical,4)}
                    if probe.devices.isEmpty { Text("Arranca secure_listener.py en el Mac con ambos en la misma red Wi-Fi.").foregroundColor(.secondary) }
                    Text("El Mac autoriza solo una invitación física de un uso. Puedes revocar dispositivos desde el laboratorio del Mac.").font(.footnote).foregroundColor(.secondary)
                }.padding(24).frame(maxWidth:720).frame(maxWidth:.infinity)
            }.navigationTitle("MiCuaderno Sidecar").navigationBarTitleDisplayMode(.inline)
        }.navigationViewStyle(.stack)
        .onAppear{probe.start()}
        .onChange(of:scenePhase){phase in if phase == .active {probe.start()} else if phase == .background {probe.pause()} }
        .onDisappear{probe.pause()}
        .sheet(isPresented:$scan){
            VStack {
                HStack{Text("Invitación del Mac").font(.headline);Spacer();Button("Cancelar"){scan=false}}.padding()
                QRScanner(onCode:{value in scan=false;probe.enterInvitation(value)},onFailure:{message in cameraError=message;scan=false})
                Text("Enfoca el código QR que aparece en Terminal.").padding()
            }
        }
        .confirmationDialog("¿Olvidar este Mac?",isPresented:$forgetConfirm){
            Button("Olvidar",role:.destructive){probe.forget()}
        } message:{Text("Se borra la credencial de este iPad. Para revocarla también en el Mac, usa el comando de revocación del laboratorio.")}
    }
}
