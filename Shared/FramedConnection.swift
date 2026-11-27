import Foundation
import Network

/// Length-prefixed frames over an NWConnection. Every callback runs on the
/// main queue, so callers can hop straight onto the main actor.
final class FramedConnection {
    let id = UUID()
    let connection: NWConnection

    var onState: ((NWConnection.State) -> Void)?
    var onFrame: ((Data) -> Void)?

    private static let maxFrame = 32 * 1024 * 1024
    private var cancelled = false

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.cancelled else { return }
            if case .ready = state { self.receiveHeader() }
            self.onState?(state)
        }
        connection.start(queue: .main)
    }

    func send(_ payload: Data) {
        guard !cancelled else { return }
        var length = UInt32(payload.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(payload)
        connection.send(content: frame, completion: .contentProcessed { _ in })
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        onState = nil
        onFrame = nil
        connection.cancel()
    }

    private func receiveHeader() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, isComplete, error in
            guard let self, !self.cancelled else { return }
            guard let data, data.count == 4, error == nil else {
                if isComplete || error != nil { self.fail() }
                return
            }
            let length = data.withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self))) }
            guard length <= Self.maxFrame else { self.fail(); return }
            if length == 0 {
                self.onFrame?(Data())
                self.receiveHeader()
            } else {
                self.receiveBody(length)
            }
        }
    }

    private func receiveBody(_ length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            guard let self, !self.cancelled else { return }
            guard let data, data.count == length, error == nil else { self.fail(); return }
            self.onFrame?(data)
            self.receiveHeader()
        }
    }

    private func fail() {
        let handler = onState
        cancel()
        handler?(.cancelled)
    }
}
