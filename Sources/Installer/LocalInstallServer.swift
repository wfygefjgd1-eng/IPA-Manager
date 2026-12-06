import Foundation
import Network

final class LocalInstallServer {
    static let shared = LocalInstallServer()

    private let queue = DispatchQueue(label: "com.ipamanager.server", qos: .userInitiated)
    private var listener: NWListener?
    private var connections: [NWConnection] = []

    func start(ipaURL: URL, app: AppInfo) async throws -> URL {
        let tls = NWProtocolTLS.Options()
        guard let identity = ServerIdentityProvider.shared.currentIdentity else {
            throw AppError.installFailed("缺少安装服务证书")
        }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
        let parameters = NWParameters(tls: tls)
        parameters.requiredInterfaceType = .loopback
        let next = try NWListener(using: parameters, on: .any)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.listener?.cancel()
                self.connections.forEach { $0.cancel() }
                self.listener = next
                var pending: CheckedContinuation<URL, Error>? = continuation
                var manifest: Data?
                next.newConnectionHandler = { connection in
                    guard let manifest else { connection.cancel(); return }
                    self.accept(connection, ipa: ipaURL, manifest: manifest)
                }
                next.stateUpdateHandler = { [weak next] state in
                    switch state {
                    case .ready:
                        guard let next, let port = next.port,
                              let base = URL(string: "https://127.0.0.1:\(port.rawValue)") else { return }
                        do {
                            manifest = try Installer.manifest(for: app, base: base)
                            pending?.resume(returning: base)
                        } catch {
                            pending?.resume(throwing: error)
                            next.cancel()
                        }
                        pending = nil
                    case .waiting(let error), .failed(let error):
                        pending?.resume(throwing: error)
                        pending = nil
                        next?.cancel()
                    case .cancelled:
                        pending?.resume(throwing: AppError.installFailed("安装服务已停止"))
                        pending = nil
                    default: break
                    }
                }
                next.start(queue: self.queue)
            }
        }
    }

    func stop(serving base: URL) {
        queue.async {
            guard self.listener?.port.map({ Int($0.rawValue) }) == base.port else { return }
            self.listener?.cancel()
            self.listener = nil
            self.connections.forEach { $0.cancel() }
        }
    }

    private func accept(_ connection: NWConnection, ipa: URL, manifest: Data) {
        connections.append(connection)
        connection.stateUpdateHandler = { [weak connection] state in
            guard let connection else { return }
            switch state {
            case .failed: connection.cancel()
            case .cancelled: self.connections.removeAll { $0 === connection }
            default: break
            }
        }
        connection.start(queue: queue)
        receiveRequest(connection, prefix: Data(), ipa: ipa, manifest: manifest)
    }

    private func receiveRequest(_ connection: NWConnection, prefix: Data, ipa: URL, manifest: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192 - prefix.count) { data, _, end, error in
            guard error == nil, let data, !data.isEmpty else { connection.cancel(); return }
            let request = prefix + data
            guard let newline = request.range(of: Data("\r\n".utf8)) else {
                if end || request.count >= 8192 { connection.cancel(); return }
                self.receiveRequest(connection, prefix: request, ipa: ipa, manifest: manifest)
                return
            }
            let parts = String(decoding: request[..<newline.lowerBound], as: UTF8.self).split(separator: " ")
            guard parts.count == 3, ["GET", "HEAD"].contains(String(parts[0])) else { connection.cancel(); return }
            let head = parts[0] == "HEAD"
            switch parts[1] {
            case "/manifest.plist":
                var data = self.header("200 OK", type: "application/xml", length: UInt64(manifest.count))
                if !head { data.append(manifest) }
                connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
            case "/package.ipa":
                do {
                    let file = try FileHandle(forReadingFrom: ipa)
                    let length = try file.seekToEnd()
                    try file.seek(toOffset: 0)
                    let data = self.header("200 OK", type: "application/octet-stream", length: length)
                    connection.send(content: data, completion: .contentProcessed { error in
                        if head || error != nil { connection.cancel(); return }
                        self.sendFile(file, connection: connection)
                    })
                } catch {
                    self.notFound(connection)
                }
            default: self.notFound(connection)
            }
        }
    }

    private func header(_ status: String, type: String, length: UInt64) -> Data {
        Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(length)\r\nConnection: close\r\n\r\n".utf8)
    }

    private func notFound(_ connection: NWConnection) {
        connection.send(content: header("404 Not Found", type: "text/plain", length: 0),
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    private func sendFile(_ file: FileHandle, connection: NWConnection) {
        do {
            guard let data = try file.read(upToCount: 256 * 1024), !data.isEmpty else {
                connection.cancel()
                return
            }
            connection.send(content: data, completion: .contentProcessed { error in
                guard error == nil else { connection.cancel(); return }
                self.sendFile(file, connection: connection)
            })
        } catch {
            connection.cancel()
        }
    }
}
