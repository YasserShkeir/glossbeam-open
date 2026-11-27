import Foundation
import Network

/// The Mac end of the link: advertises itself over Bonjour and talks to every
/// phone that connects with the right pairing code.
@MainActor
final class LinkServer: ObservableObject {
    struct Peer: Identifiable, Equatable {
        let id: UUID
        var name: String
    }

    /// Phones that have connected and said hello.
    @Published private(set) var peers: [Peer] = []
    @Published private(set) var port: UInt16 = 0
    @Published private(set) var problem: String?

    var onHello: ((UUID) -> Void)?
    var onMessage: ((UUID, PhoneMessage) -> Void)?

    private var listener: NWListener?
    private var connections: [UUID: FramedConnection] = [:]
    private var code = ""
    private var serviceName = ""
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    func start(code: String, serviceName: String) {
        stop()
        self.code = code
        self.serviceName = serviceName
        listen(on: GlossLink.defaultPort)
    }

    func stop() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        connections.values.forEach { $0.cancel() }
        connections = [:]
        peers = []
        port = 0
    }

    func broadcast(_ message: MacMessage) {
        guard !peers.isEmpty, let data = try? encoder.encode(message) else { return }
        for peer in peers {
            connections[peer.id]?.send(data)
        }
    }

    func send(_ message: MacMessage, to peerID: UUID) {
        guard let data = try? encoder.encode(message) else { return }
        connections[peerID]?.send(data)
    }

    // MARK: - Listening

    private func listen(on preferredPort: UInt16?) {
        let parameters = GlossLink.parameters(pairingCode: code)
        let newListener: NWListener
        do {
            if let preferredPort, let port = NWEndpoint.Port(rawValue: preferredPort) {
                newListener = try NWListener(using: parameters, on: port)
            } else {
                newListener = try NWListener(using: parameters)
            }
        } catch {
            if preferredPort != nil {
                listen(on: nil)
            } else {
                problem = L("Could not open the link: \(error.localizedDescription)")
            }
            return
        }

        newListener.service = NWListener.Service(name: serviceName, type: GlossLink.serviceType)
        newListener.stateUpdateHandler = { [weak self, weak newListener] state in
            MainActor.assumeIsolated {
                guard let self, let newListener, self.listener === newListener else { return }
                switch state {
                case .ready:
                    self.port = newListener.port?.rawValue ?? 0
                    self.problem = nil
                    glossLog.info("link is listening on port \(self.port, privacy: .public)")
                case .failed(let error):
                    newListener.cancel()
                    self.listener = nil
                    if preferredPort != nil {
                        // The usual port is taken; any free one will do.
                        self.listen(on: nil)
                    } else {
                        self.problem = L("The link stopped: \(error.localizedDescription)")
                    }
                case .waiting(let error):
                    self.problem = L("Waiting for the network: \(error.localizedDescription)")
                default:
                    break
                }
            }
        }
        newListener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener = newListener
        newListener.start(queue: .main)
    }

    private func accept(_ connection: NWConnection) {
        let framed = FramedConnection(connection)
        let id = framed.id
        connections[id] = framed

        framed.onState = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled:
                    self?.drop(id)
                default:
                    break
                }
            }
        }
        framed.onFrame = { [weak self] data in
            MainActor.assumeIsolated { self?.receive(data, from: id) }
        }
        framed.start()
    }

    private func receive(_ data: Data, from id: UUID) {
        guard let message = try? decoder.decode(PhoneMessage.self, from: data) else { return }
        if case .hello(let hello) = message {
            if let index = peers.firstIndex(where: { $0.id == id }) {
                peers[index].name = hello.name
            } else {
                peers.append(Peer(id: id, name: hello.name))
            }
            onHello?(id)
            return
        }
        onMessage?(id, message)
    }

    private func drop(_ id: UUID) {
        connections[id]?.cancel()
        connections[id] = nil
        if let peer = peers.first(where: { $0.id == id }) {
            glossLog.info("companion unlinked: \(peer.name, privacy: .private)")
        }
        peers.removeAll { $0.id == id }
    }
}
