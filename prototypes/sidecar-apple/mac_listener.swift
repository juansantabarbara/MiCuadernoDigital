import Foundation
import Network
import Darwin

setbuf(stdout, nil)

// Laboratorio aislado: no se abre SQLite y no se aceptan operaciones reales.
let serviceName = "MiCuadernoDigital Laboratorio"
let serviceType = "_micuaderno._tcp"
let request = Data("MCD1".utf8)
let response = Data("OK01".utf8)
let maximumClients = 32

final class ProbeServer {
    private let queue = DispatchQueue.main
    private var listener: NWListener?
    private var clients: [UUID: NWConnection] = [:]

    func start() throws {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.service = NWListener.Service(name: serviceName, type: serviceType)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                print("[LISTO] Bonjour: \(serviceName).\(serviceType) · Puerto: \(listener.port?.rawValue ?? 0)")
                print("Abre el prototipo del iPad. Ctrl+C para terminar.")
            case .waiting(let error):
                print("[ESPERANDO] \(error)")
            case .failed(let error):
                print("[ERROR] Listener: \(error)")
                exit(1)
            case .cancelled: print("[DETENIDO]")
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener.start(queue: queue)
    }

    private func finish(_ id: UUID) {
        clients.removeValue(forKey: id)?.cancel()
    }

    private func handle(_ connection: NWConnection) {
        guard clients.count < maximumClients else {
            connection.cancel()
            return
        }
        let id = UUID()
        clients[id] = connection
        queue.asyncAfter(deadline: .now() + 6) { [weak self] in self?.finish(id) }
        connection.stateUpdateHandler = { [weak self] state in
            guard let self = self, self.clients[id] != nil else { return }
            switch state {
            case .ready:
                connection.receive(minimumIncompleteLength: request.count, maximumLength: request.count) { [weak self] data, _, _, error in
                    guard let self = self, self.clients[id] != nil else { return }
                    guard error == nil, data == request else {
                        print("[RECHAZADO] Trama de prueba incorrecta")
                        self.finish(id)
                        return
                    }
                    connection.send(content: response, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] error in
                        if let error = error {
                            print("[ERROR] Respuesta: \(error)")
                        } else {
                            print("[PING OK] \(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium))")
                        }
                        self?.finish(id)
                    })
                }
            case .failed, .cancelled:
                self.finish(id)
            default: break
            }
        }
        connection.start(queue: queue)
    }
}

do {
    let server = ProbeServer()
    try server.start()
    print("Sidecar · laboratorio Bonjour/TCP v1 · Sin datos de alumnado")
    withExtendedLifetime(server) { RunLoop.main.run() }
} catch {
    print("[ERROR] \(error)")
    exit(1)
}
