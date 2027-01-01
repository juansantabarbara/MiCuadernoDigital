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
// BEGIN PROFILE MODEL (also compiled independently by the Mac CI model tests)
struct PairCredential: Codable, Equatable {
    let fingerprint: String
    let device: String
    let token: String

    var isValid: Bool {
        let hex = "0123456789abcdef"
        return fingerprint.count == 64 && fingerprint.allSatisfy { hex.contains($0) }
            && token.count == 64 && token.allSatisfy { hex.contains($0) }
            && UUID(uuidString: device) != nil
    }
}
// Fictional-only attendance protocol. No real student names or identifiers.
enum DemoDate {
    private static func formatter() -> DateFormatter {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        f.isLenient = false
        return f
    }
    static func text(_ date: Date) -> String { formatter().string(from: date) }
    static func parse(_ raw: String) -> Date? {
        guard raw.count == 10, let date = formatter().date(from: raw), text(date) == raw,
              let year = Int(raw.prefix(4)), (2000...2100).contains(year) else { return nil }
        return date
    }
}
let demoIDs = Set((1...6).map { String(format:"demo-%02d", $0) })
let demoStates = Set(["U","P","F","R"])

struct AttendanceChange: Codable, Equatable {
    let day: String
    let student: String
    let state: String
    let expected: Int
    let operation: String
    var isValid: Bool {
        DemoDate.parse(day) != nil && demoIDs.contains(student) && demoStates.contains(state)
        && (0...999999999).contains(expected)
        && UUID(uuidString: operation)?.uuidString.lowercased() == operation
    }
}
struct DemoStudent: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let state: String
    let revision: Int
}
struct AttendanceSnapshot: Codable, Equatable {
    let day: String
    let students: [DemoStudent]
    let source: String?
    var isValid: Bool {
        DemoDate.parse(day) != nil && students.count == demoIDs.count
        && Set(students.map { $0.id }) == demoIDs
        && students.allSatisfy { demoStates.contains($0.state) && (0...999999999).contains($0.revision)
            && !$0.name.isEmpty && $0.name.count <= 80 }
    }
}
struct MacProfile: Codable, Identifiable, Equatable {
    var name: String
    let credential: PairCredential
    var pending: AttendanceChange? = nil
    var id: String { credential.fingerprint }
}
struct ProfileBook: Codable, Equatable {
    private(set) var version = 3
    private(set) var profiles: [MacProfile] = []
    private(set) var selectedID: String?
    var selected: MacProfile? { profiles.first { $0.id == selectedID } }

    enum StoreError: Error { case invalidData }

    static func decode(_ data: Data) throws -> ProfileBook {
        let decoder = JSONDecoder()
        // The previous app wrote a single PairCredential in this same Keychain item.
        // Never discard an unreadable book or silently create an empty one.
        if let old = try? decoder.decode(PairCredential.self, from: data), old.isValid {
            var book = ProfileBook()
            try book.authorize(old, name: "")
            return book
        }
        let book = try decoder.decode(ProfileBook.self, from: data)
        guard book.version == 3,
              book.profiles.allSatisfy({ $0.credential.isValid && !$0.name.isEmpty && $0.name.count <= 60 && ($0.pending == nil || $0.pending?.isValid == true) }),
              Set(book.profiles.map { $0.id }).count == book.profiles.count,
              book.selectedID == nil || book.selected != nil else { throw StoreError.invalidData }
        return book
    }
    private func cleanName(_ raw: String, fingerprint: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Mac " + String(fingerprint.prefix(8)) : String(trimmed.prefix(60))
    }
    mutating func authorize(_ credential: PairCredential, name: String) throws {
        guard credential.isValid else { throw StoreError.invalidData }
        let i = profiles.firstIndex { $0.id == credential.fingerprint }
        guard i.map({profiles[$0].pending == nil}) ?? true else { throw StoreError.invalidData }
        let alias = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (i.map { profiles[$0].name } ?? "") : name
        let p = MacProfile(name: cleanName(alias, fingerprint: credential.fingerprint), credential: credential)
        if let i = i { profiles[i] = p } else { profiles.append(p) }
        selectedID = p.id
    }
    @discardableResult mutating func choose(_ id: String) -> Bool {
        guard profiles.contains(where: { $0.id == id }) else { return false }
        selectedID = id
        return true
    }
    @discardableResult mutating func rename(_ id: String, name: String) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return false }
        profiles[i].name = cleanName(name, fingerprint: id)
        return true
    }
    @discardableResult mutating func queue(_ id: String, change: AttendanceChange) -> Bool {
        guard selectedID == id, change.isValid, let i = profiles.firstIndex(where: { $0.id == id }),
              profiles[i].pending == nil else { return false }
        profiles[i].pending = change
        return true
    }
    @discardableResult mutating func complete(_ id: String, operation: String) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == id }),
              profiles[i].pending?.operation == operation else { return false }
        profiles[i].pending = nil
        return true
    }
    @discardableResult mutating func remove(_ id: String) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return false }
        profiles.remove(at: i)
        // Do not silently switch to another Mac when a selected profile is removed.
        if selectedID == id { selectedID = nil }
        return true
    }
}
// END PROFILE MODEL

enum CredentialStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: keychainService,
        kSecAttrAccount as String: "paired-mac"
    ]
    static func load() throws -> ProfileBook {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return ProfileBook() }
        guard status == errSecSuccess, let d = item as? Data else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        let book = try ProfileBook.decode(d)
        // Upgrade is atomic; the legacy credential remains usable if this write fails.
        if (try? JSONDecoder().decode(PairCredential.self, from: d)) != nil { try save(book) }
        return book
    }
    static func save(_ book: ProfileBook) throws {
        let d = try JSONEncoder().encode(book)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: d] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query
            q[kSecValueData as String] = d
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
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
    let attendance: AttendanceSnapshot?
    let operation: String?
    let replayed: Bool?
}

final class SecureSidecar: ObservableObject {
    @Published private(set) var devices = [NearbyMac]()
    @Published private(set) var book = ProfileBook()
    @Published private(set) var isPairing = false
    @Published private(set) var storageFailure = false
    var credential: PairCredential? { book.selected?.credential }
    @Published private(set) var connected = false
    @Published private(set) var browserStatus = "Preparando…"
    @Published private(set) var status = "Sin emparejar"
    @Published private(set) var count = 0
    @Published private(set) var demoDay = Date()
    @Published private(set) var demoSnapshot: AttendanceSnapshot?
    @Published private(set) var demoSupported = false
    @Published private(set) var demoMessage = ""
    var selectedChange: AttendanceChange? { book.selected?.pending }
    var canMark: Bool {
        connected && demoSupported && !storageFailure && !isPairing && selectedChange == nil
        && demoSnapshot?.day == DemoDate.text(demoDay)
    }

    private var browser: NWBrowser?
    private var heartbeat: Timer?
    private var connection: NWConnection?
    private var generation: UUID?
    private var pending: PairInvitation?
    private var pairingDevice = UUID().uuidString.lowercased()
    private var blocked = false
    private var pendingName = ""

    private func resetDemo() {
        demoSnapshot = nil; demoSupported = false; demoMessage = ""
        if let change = selectedChange, let date = DemoDate.parse(change.day) { demoDay = date }
    }
    func setDemoDay(_ date: Date) {
        guard selectedChange == nil, !isPairing, DemoDate.parse(DemoDate.text(date)) != nil else { return }
        demoDay = date; demoSnapshot = nil; demoMessage = ""
        stopConnection(); tick()
    }
    func mark(_ student: DemoStudent, state: String) {
        guard canMark, let selected = book.selected, let snap = demoSnapshot,
              snap.students.contains(student), demoStates.contains(state), student.state != state else { return }
        let change = AttendanceChange(day:snap.day, student:student.id, state:state,
                                      expected:student.revision,operation:UUID().uuidString.lowercased())
        var updated = book
        guard updated.queue(selected.id,change:change), persist(updated) else { return }
        demoMessage = "Marca pendiente de confirmación del Mac"
        stopConnection(); tick()
    }
    func discardPending() {
        guard let selected=book.selected, let change=selected.pending else { return }
        stopConnection()
        var updated=book
        guard updated.complete(selected.id,operation:change.operation), persist(updated) else { return }
        connected=false; blocked=false; demoSnapshot=nil; demoSupported=false
        demoMessage="Pendiente descartado en este iPad; consultando el estado guardado"
        tick()
    }
    init() { reloadBook() }

    func reloadBook() {
        stopConnection(); pending = nil; isPairing = false; blocked = false
        connected = false; count = 0
        do {
            book = try CredentialStore.load()
            resetDemo()
            storageFailure = false
            status = credential != nil ? "Mac recordado · esperando conexión" :
                (book.profiles.isEmpty ? "Sin emparejar" : "Elige un Mac autorizado")
            tick()
        } catch {
            storageFailure = true
            status = "No se pudo leer o actualizar el llavero. No se han borrado tus Macs."
        }
    }

    private func persist(_ updated: ProfileBook) -> Bool {
        do {
            try CredentialStore.save(updated)
            book = updated
            return true
        } catch {
            stopConnection(); pending = nil; isPairing = false
            connected = false; demoSupported = false; storageFailure = true
            status = "No se pudo guardar en el llavero · reintenta la lectura"
            return false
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
        stopConnection(); devices = []; connected = false; demoSupported = false
        if storageFailure { return }
        if isPairing { status = "Invitación pendiente · reanudaré al volver" }
        else if credential != nil { status = "Mac recordado · reanudaré al volver" }
    }
    func enterInvitation(_ raw: String, name: String = "") {
        guard !storageFailure else { return }
        guard let invitation = PairInvitation(raw) else { status = "Código de invitación no válido"; return }
        guard !book.profiles.contains(where: { $0.id == invitation.fingerprint && $0.pending != nil }) else {
            status = "Hay una marca pendiente en ese Mac. Selecciónalo y resuélvela antes de volver a emparejar."
            return
        }
        stopConnection()
        pending = invitation
        pendingName = name
        isPairing = true
        pairingDevice = UUID().uuidString.lowercased()
        blocked = false
        connected = false
        count = 0
        resetDemo()
        status = "Invitación leída · buscando el nuevo Mac"
        tick()
    }
    func cancelPairing() {
        stopConnection(); pending = nil; isPairing = false; blocked = false
        connected = false; count = 0
        resetDemo()
        status = credential != nil ? "Mac recordado · esperando conexión" : "Elige o añade un Mac"
        tick()
    }
    func choose(_ id: String) {
        guard !storageFailure else { return }
        var updated = book
        guard updated.choose(id) else { return }
        stopConnection(); pending = nil; isPairing = false; blocked = false
        connected = false; count = 0
        guard persist(updated) else { return }
        resetDemo()
        status = "Conectando a " + (book.selected?.name ?? "Mac")
        tick()
    }
    func rename(_ id: String, name: String) {
        guard !storageFailure else { return }
        var updated = book
        guard updated.rename(id, name: name) else { return }
        _ = persist(updated)
    }
    func forget(_ id: String) {
        guard !storageFailure else { return }
        var updated = book
        guard updated.remove(id) else { return }
        let wasSelected = book.selectedID == id
        if wasSelected {
            stopConnection(); pending = nil; isPairing = false; blocked = false; connected = false; count = 0
        }
        guard persist(updated) else { return }
        if wasSelected {
            resetDemo()
            status = book.profiles.isEmpty ? "Sin emparejar" : "Elige un Mac autorizado"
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
        let sentChange: AttendanceChange?
        let requestedDay: String?
        if let p = pending {
            pin = p.fingerprint
            payload = ["type": "pair", "device": pairingDevice, "invite": p.invite]
            pairing = true; sentChange=nil; requestedDay=nil
        } else if let c = credential {
            pin = c.fingerprint
            pairing = false
            if demoSupported, let change=selectedChange {
                sentChange=change; requestedDay=change.day
                payload=["type":"attendance_set","device":c.device,"token":c.token,
                         "day":change.day,"student":change.student,"state":change.state,
                         "expected":String(change.expected),"operation":change.operation]
            } else {
                sentChange=nil
                let day=selectedChange?.day ?? DemoDate.text(demoDay)
                requestedDay=day
                payload=["type":"ping","device":c.device,"token":c.token,"day":day]
            }
        } else { return }
        guard let mac = devices.first(where: { $0.name.hasPrefix(servicePrefix + String(pin.prefix(8))) }) else {
            connected = false; demoSupported = false; status = "Mac no disponible · reintentaré automáticamente"; return
        }
        probe(mac, fingerprint: pin, payload: payload, pairing: pairing, sentChange:sentChange, requestedDay:requestedDay)
    }

    private func probe(_ mac: NearbyMac, fingerprint: String, payload: [String: String], pairing: Bool, sentChange:AttendanceChange?, requestedDay:String?) {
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
                    self.receiveReply(connection, id: id, pairing: pairing, fingerprint: fingerprint, sentChange:sentChange, requestedDay:requestedDay)
                })
            case .failed(let error): self.failure(id, "TLS: \(error)")
            case .waiting(let error): if !self.connected { self.status = "Esperando red: \(error)" }
            default: break
            }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now()+8) { [weak self] in self?.failure(id, "Sin respuesta") }
    }

    private func receiveReply(_ connection: NWConnection, id: UUID, pairing: Bool, fingerprint: String, sentChange:AttendanceChange?, requestedDay:String?) {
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
                if let change=sentChange {
                    self.handleAttendanceReply(reply, change:change, fingerprint:fingerprint)
                    return
                }
                guard reply.ok else {
                    self.connected = false
                    self.demoSupported = false
                    self.blocked = true
                    if pairing { self.pending = nil; self.isPairing = false; self.status = "Invitación rechazada o caducada. Genera otra o selecciona un Mac recordado." }
                    else { self.status = "Mac no autorizado. Añade una nueva invitación o elige otro Mac." }
                    return
                }
                if pairing {
                    guard let token = reply.token, token.count == 64,
                          token.allSatisfy({ "0123456789abcdef".contains($0) }) else {
                        self.pending=nil; self.isPairing=false; self.blocked=true; self.status="Respuesta de emparejamiento no válida"; return
                    }
                    let c = PairCredential(fingerprint: fingerprint, device: self.pairingDevice, token: token)
                    var updated = self.book
                    do { try updated.authorize(c, name: self.pendingName) }
                    catch { self.pending=nil; self.isPairing=false; self.blocked=true; self.status="Credencial no válida"; return }
                    self.pending=nil; self.isPairing=false
                    guard self.persist(updated) else { return }
                    self.resetDemo()
                    self.status="Mac autorizado y guardado en el llavero"
                    self.tick()
                } else if reply.message == "PONG" {
                    self.count += 1; self.connected = true; self.status = "Conexión segura verificada"
                    if let snap=reply.attendance, snap.isValid, snap.day == requestedDay {
                        self.demoSupported=true
                        self.demoSnapshot=snap
                        if self.selectedChange != nil { self.tick() }
                    } else {
                        self.demoSupported=false; self.demoSnapshot=nil
                    }
                } else { self.connected = false; self.demoSupported=false; self.status = "Respuesta de prueba no válida" }
            }
        }
    }
    private func handleAttendanceReply(_ reply:ServerResponse, change:AttendanceChange, fingerprint:String) {
        guard let selected=book.selected, selected.id == fingerprint, selected.pending == change else { return }
        if reply.error == "demo_disabled" {
            demoSupported=false; demoSnapshot=nil
            demoMessage="El Mac debe arrancarse con --attendance-demo. La marca sigue pendiente."
            return
        }
        let conflict = !reply.ok && reply.error == "conflict"
        let saved = reply.ok && reply.message == "ATTENDANCE_SAVED"
        guard (saved || conflict), reply.operation == change.operation,
              let snap=reply.attendance, snap.isValid, snap.day == change.day else {
            connected=false; demoSupported=false; blocked=true
            status = reply.error == "unauthorized" ? "Mac no autorizado" : "No se pudo confirmar la marca"
            demoMessage="La marca se mantiene pendiente. Selecciona de nuevo el Mac para reintentar o descártala explícitamente."
            return
        }
        var updated=book
        guard updated.complete(fingerprint,operation:change.operation),persist(updated) else { return }
        demoSnapshot=snap; demoSupported=true; connected=true
        status="Conexión segura verificada"
        demoMessage=conflict ? "Otra sesión cambió esa marca. No se ha sobrescrito; revisa el estado y vuelve a marcar si procede."
            : (reply.replayed == true ? "Marca confirmada tras reconectar" : "Marca guardada y confirmada por el Mac")
    }
    private func failure(_ id: UUID, _ message: String) {
        guard generation == id else { return }
        stopConnection(); connected=false; demoSupported=false; status=message+" · reintentando"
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
    @State private var alias=""
    @State private var forgetTarget: MacProfile?
    @State private var forgetConfirm=false
    @State private var renameTarget: MacProfile?
    @State private var renameText=""
    @State private var renameConfirm=false
    @State private var discardConfirm=false
    private func stateLabel(_ state:String)->String {
        switch state { case "P": return "Presente"; case "F": return "Falta"; case "R": return "Retraso"; default: return "Sin registrar" }
    }
    private func stateColor(_ state:String)->Color {
        switch state { case "P": return .green; case "F": return .red; case "R": return .orange; default: return .secondary }
    }
    private func attendanceRow(_ student:DemoStudent)->some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(student.name).font(.headline)
                Spacer()
                Text(stateLabel(student.state)).font(.caption.weight(.semibold))
                    .foregroundColor(stateColor(student.state))
            }
            HStack(spacing:8) {
                ForEach(["P","F","R","U"],id:\.self) { state in
                    Button { probe.mark(student,state:state) } label: {
                        Text(state == "U" ? "Quitar" : stateLabel(state))
                            .font(.subheadline.weight(.semibold)).frame(maxWidth:.infinity)
                            .padding(.vertical,8)
                    }
                    .buttonStyle(.bordered)
                    .tint(student.state == state ? stateColor(state) : .secondary)
                    .disabled(!probe.canMark || student.state == state)
                    .accessibilityLabel(stateLabel(state) + " · " + student.name)
                }
            }
        }.padding(12)
            .background(Color.secondary.opacity(0.08),in:RoundedRectangle(cornerRadius:12))
    }
    private var attendanceSection:some View {
        VStack(alignment:.leading,spacing:14) {
            Label("Asistencia ficticia",systemImage:"list.clipboard").font(.title2.bold())
            Text((probe.demoSnapshot?.source == "cuaderno-lab" ? "Cuaderno LAB · " : "Solo alumnado de prueba · ") + (probe.book.selected?.name ?? "Mac"))
                .font(.subheadline).foregroundColor(.secondary)
            DatePicker("Fecha",selection:Binding(get:{probe.demoDay},set:{probe.setDemoDay($0)}),
                       displayedComponents:.date)
                .disabled(probe.selectedChange != nil || probe.storageFailure)
            if let change=probe.selectedChange {
                Label("Pendiente de confirmación · " + change.student + " · " + stateLabel(change.state),
                      systemImage:"clock").foregroundColor(.orange).font(.subheadline)
                Button("Descartar pendiente",role:.destructive){discardConfirm=true}
                    .buttonStyle(.bordered).disabled(probe.storageFailure)
            }
            if let snap=probe.demoSnapshot {
                if !probe.connected || !probe.demoSupported {
                    Text("Vista anterior · sin conexión. No se pueden enviar nuevas marcas.")
                        .font(.footnote).foregroundColor(.orange)
                }
                ForEach(snap.students) { student in attendanceRow(student) }
            } else if !probe.demoSupported {
                Text("Abre el Cuaderno LAB y el enlace del Mac, o inicia el laboratorio de asistencia.")
                    .foregroundColor(.secondary).font(.subheadline)
            }
            if !probe.demoMessage.isEmpty { Text(probe.demoMessage).font(.footnote).foregroundColor(.secondary) }
        }.padding(18).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color.secondary.opacity(0.06),in:RoundedRectangle(cornerRadius:16))
    }
    private enum Section: String, CaseIterable { case home, attendance, macs }
    @State private var section:Section = .home
    private var connectionCard:some View {
        VStack(alignment:.leading,spacing:10){
            Label(probe.status,systemImage:probe.connected ? "checkmark.shield.fill":"wifi")
                .font(.headline).foregroundColor(probe.connected ? .green:.primary)
            if let selected=probe.book.selected, !probe.isPairing {
                Text(selected.name + " · " + String(selected.id.prefix(8))).foregroundColor(.secondary)
                Text("Respuestas TLS correctas: \(probe.count)").font(.subheadline)
            }
            if probe.storageFailure {
                Button("Reintentar lectura del llavero"){probe.reloadBook()}.buttonStyle(.bordered)
            }
        }.padding(18).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color.secondary.opacity(0.10),in:RoundedRectangle(cornerRadius:16))
    }
    private var homePage:some View {
        VStack(alignment:.leading,spacing:20){
            Text("MiCuaderno Sidecar").font(.largeTitle.bold())
            connectionCard
            Button { section = .attendance } label: {
                Label("Pasar lista",systemImage:"list.clipboard").font(.headline)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(10)
            }.buttonStyle(.borderedProminent)
            Button { section = .macs } label: {
                Label("Gestionar Macs",systemImage:"desktopcomputer").font(.headline)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(10)
            }.buttonStyle(.bordered)
            Text("Laboratorio · sin datos reales del alumnado").font(.footnote).foregroundColor(.secondary)
        }
    }
    private var macsPage:some View {
        VStack(alignment:.leading,spacing:20){
            Text("Tus Macs, de confianza").font(.largeTitle.bold())
            connectionCard
        if !probe.book.profiles.isEmpty {
            Text("Macs autorizados").font(.title2.bold())
            ForEach(probe.book.profiles) { profile in
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Button { probe.choose(profile.id) } label: {
                            HStack {
                                Image(systemName: "desktopcomputer")
                                VStack(alignment:.leading) {
                                    Text(profile.name).font(.headline)
                                    Text(String(profile.id.prefix(8)) + (profile.pending != nil ? " · marca pendiente" : "")).font(.caption).foregroundColor(.secondary)
                                }
                                Spacer()
                                if probe.book.selectedID == profile.id && !probe.isPairing {
                                    Image(systemName: probe.connected ? "checkmark.circle.fill":"checkmark.circle")
                                        .foregroundColor(probe.connected ? .green:.accentColor)
                                        .accessibilityLabel("Seleccionado")
                                }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Menu {
                            Button("Renombrar"){renameTarget=profile;renameText=profile.name;renameConfirm=true}
                            Button("Olvidar Mac",role:.destructive){forgetTarget=profile;forgetConfirm=true}
                        } label: { Image(systemName:"ellipsis.circle").font(.title2).accessibilityLabel("Opciones de " + profile.name) }
                    }
                }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                    .background(Color.secondary.opacity(0.08),in:RoundedRectangle(cornerRadius:12))
                    .disabled(probe.storageFailure)
            }
        }
        VStack(alignment:.leading,spacing:10) {
            Text("Añadir un Mac").font(.title2.bold())
            if probe.isPairing {
                Button("Cancelar emparejamiento"){probe.cancelPairing()}.buttonStyle(.bordered)
            } else {
                TextField("Nombre (p. ej., MacBook del cole)",text:$alias).textFieldStyle(.roundedBorder)
                Button { scan=true } label:{Label("Escanear invitación",systemImage:"qrcode.viewfinder")}
                    .buttonStyle(.borderedProminent)
                TextField("O pega el código MCD2…",text:$code).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                Button("Autorizar con el código"){probe.enterInvitation(code,name:alias);code="";alias=""}
                    .buttonStyle(.bordered).disabled(code.isEmpty)
                if !cameraError.isEmpty { Text(cameraError).font(.footnote).foregroundColor(.secondary) }
            }
        }.disabled(probe.storageFailure)
        Text("Macs cercanos").font(.title2.bold())
        Text(probe.browserStatus).foregroundColor(.secondary)
        ForEach(probe.devices){mac in Label(mac.name,systemImage:"desktopcomputer").padding(.vertical,4)}
        if probe.devices.isEmpty { Text("Arranca secure_listener.py en el Mac con ambos en la misma red Wi-Fi.").foregroundColor(.secondary) }
        Text("El Mac autoriza solo una invitación física de un uso. Puedes revocar dispositivos desde el laboratorio del Mac.").font(.footnote).foregroundColor(.secondary)
        }
    }
    private var attendancePage:some View {
        VStack(alignment:.leading,spacing:16){
            Text("Asistencia").font(.largeTitle.bold())
            if probe.book.selected != nil && !probe.isPairing {
                connectionCard
                attendanceSection
                    .confirmationDialog("¿Descartar la marca pendiente?",isPresented:$discardConfirm){
                        Button("Descartar pendiente",role:.destructive){probe.discardPending()}
                    } message:{Text("Es posible que el Mac ya haya guardado la marca aunque no se recibiera confirmación. Se volverá a consultar su estado; no se deshace ningún cambio en el Mac.")}
            } else {
                Text("Selecciona un Mac autorizado para pasar lista.").foregroundColor(.secondary)
                Button("Elegir Mac"){section = .macs}.buttonStyle(.borderedProminent)
            }
        }
    }
    private func page<Content:View>(@ViewBuilder _ content:()->Content)->some View {
        ScrollView { content().padding(24).frame(maxWidth:720).frame(maxWidth:.infinity) }
    }
    var body: some View {
        TabView(selection:$section){
            page { homePage }.tabItem{Label("Inicio",systemImage:"house")}.tag(Section.home)
            page { attendancePage }.tabItem{Label("Asistencia",systemImage:"list.clipboard")}.tag(Section.attendance)
            page { macsPage }.tabItem{Label("Macs",systemImage:"desktopcomputer")}.tag(Section.macs)
        }
        .onAppear{probe.start()}
        .onChange(of:scenePhase){phase in if phase == .active {probe.start()} else if phase == .background {probe.pause()} }
        .onDisappear{probe.pause()}
        .sheet(isPresented:$scan){
            VStack {
                HStack{Text("Invitación del Mac").font(.headline);Spacer();Button("Cancelar"){scan=false}}.padding()
                QRScanner(onCode:{value in scan=false;probe.enterInvitation(value,name:alias);alias=""},onFailure:{message in cameraError=message;scan=false})
                Text("Enfoca el código QR que aparece en Terminal.").padding()
            }
        }
        .confirmationDialog("¿Olvidar este Mac?",isPresented:$forgetConfirm){
            Button("Olvidar",role:.destructive){if let profile=forgetTarget {probe.forget(profile.id)};forgetTarget=nil}
        } message:{Text("Se borra solo la credencial y cualquier marca pendiente de \(forgetTarget?.name ?? "este Mac") en el iPad. Para revocarla también en el Mac, usa el comando de revocación del laboratorio.")}
        .alert("Renombrar Mac",isPresented:$renameConfirm){
            TextField("Nombre",text:$renameText)
            Button("Guardar"){if let profile=renameTarget {probe.rename(profile.id,name:renameText)};renameTarget=nil}
            Button("Cancelar",role:.cancel){renameTarget=nil}
        }
    }
}
