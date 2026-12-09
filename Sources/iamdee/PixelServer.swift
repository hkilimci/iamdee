import Foundation
import Network

/// A loopback HTTP server for the self-test. It answers every request with
/// a 1×1 PNG and records the paths asked for, so a test can tell whether the
/// page reached the network.
final class PixelServer: @unchecked Sendable {
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    private(set) var port: UInt16 = 0
    private let listener: NWListener
    private let lock = NSLock()
    private var paths: [String] = []

    /// Paths requested so far, in order.
    var requests: [String] { lock.withLock { paths } }

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        self.listener = listener
        // Set before starting: a listener without one fails with EINVAL.
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: .global())
        }
    }

    func url(_ path: String) -> String {
        "http://127.0.0.1:\(port)/\(path)"
    }

    func stop() {
        listener.cancel()
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: .global())
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            // "GET /path HTTP/1.1"
            let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let parts = request.prefix { $0 != "\r" && $0 != "\n" }.split(separator: " ")
            if parts.count >= 2, let self {
                self.lock.withLock { self.paths.append(String(parts[1])) }
            }
            let header = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(Self.png.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(header.utf8) + Self.png, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
