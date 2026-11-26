import Foundation
import Network

/// Line-oriented client for OpenVPN's TCP management interface on 127.0.0.1.
final class ManagementClient: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "openvpn.management")
    private var buffer = Data()
    private let closeOnce = OnceFlag()

    /// Called on the main queue, in order, for every line received.
    var onLine: ((String) -> Void)?
    /// Called on the main queue once, when the connection ends.
    var onClose: (() -> Void)?

    init(port: UInt16) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    }

    struct OpenError: LocalizedError {
        var errorDescription: String? { "Could not reach the OpenVPN management interface." }
    }

    func open(timeout: TimeInterval = 2) async throws {
        let once = OnceFlag()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if once.fire() {
                        continuation.resume()
                        self.receive()
                    }
                case .waiting(let error), .failed(let error):
                    if once.fire() {
                        continuation.resume(throwing: error)
                        self.connection.cancel()
                    } else {
                        self.finish()
                    }
                case .cancelled:
                    if once.fire() { continuation.resume(throwing: OpenError()) } else { self.finish() }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                if once.fire() {
                    continuation.resume(throwing: OpenError())
                    self?.connection.cancel()
                }
            }
        }
    }

    func send(_ command: String) {
        connection.send(content: Data((command + "\n").utf8), completion: .contentProcessed { _ in })
    }

    func close() {
        connection.cancel()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.drainLines()
            }
            if isComplete || error != nil {
                self.connection.cancel()
                self.finish()
                return
            }
            self.receive()
        }
    }

    private func drainLines() {
        while let newline = buffer.firstIndex(of: 0x0A) {
            var lineData = Data(buffer[buffer.startIndex..<newline])
            buffer = Data(buffer[(newline + 1)...])
            if lineData.last == 0x0D { lineData.removeLast() }
            let line = String(decoding: lineData, as: UTF8.self)
            DispatchQueue.main.async { [weak self] in self?.onLine?(line) }
        }
    }

    private func finish() {
        guard closeOnce.fire() else { return }
        DispatchQueue.main.async { [weak self] in self?.onClose?() }
    }
}
