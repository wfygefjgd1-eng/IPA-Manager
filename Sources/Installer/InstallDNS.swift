import Foundation
import Network
import Security

/// Device-local DNS over HTTPS experiment. No upstream resolver or general proxy.
final class InstallDNS {
    static let shared = InstallDNS()
    static let key = "setting_experimental_install_doh"
    static let port: UInt16 = 48443
    static let endpoint = "https://127.0.0.1:48443/dns-query"
    static var enabled: Bool {
        UserDefaults.standard.bool(forKey: Installer.localOnlyKey) &&
        UserDefaults.standard.bool(forKey: key)
    }

    static func profile() throws -> Data {
        let settings: [String: Any] = [
            "DNSProtocol": "HTTPS", "ServerURL": endpoint,
            "ServerAddresses": ["127.0.0.1"],
            "SupplementalMatchDomains": [LoopbackDomain.host]
        ]
        let name = "IPA GaN Local DNS"
        let tag = "com.ipamanager.install-dns"
        let payload: [String: Any] = [
            "PayloadType": "com.apple.dnsSettings.managed", "PayloadVersion": 1,
            "PayloadIdentifier": tag + ".resolver", "PayloadUUID": UUID().uuidString,
            "PayloadDisplayName": name, "DNSSettings": settings
        ]
        let document: [String: Any] = [
            "PayloadType": "Configuration", "PayloadVersion": 1,
            "PayloadIdentifier": tag, "PayloadUUID": UUID().uuidString,
            "PayloadDisplayName": name, "PayloadContent": [payload],
            "PayloadDescription": "仅匹配 ipa-gan.backloop.dev 及其子域。关闭实验或切回 Loon 前请移除此配置。"
        ]
        return try PropertyListSerialization.data(fromPropertyList: document, format: .xml, options: 0)
    }

    // Single uncompressed IN question. Do not echo additional records or answer unrelated names.
    static func answer(_ data: Data, host: String = LoopbackDomain.host) -> Data? {
        let q = Array(data)
        guard (17...4096).contains(q.count), q[2] & 0xf8 == 0,
              Array(q[4..<10]) == [0,1,0,0,0,0] else { return nil }
        var offset = 12
        for label in host.split(separator: ".") {
            let end = offset + 1 + label.utf8.count
            guard end < q.count, q[offset] == UInt8(label.utf8.count),
                  String(bytes: q[(offset+1)..<end], encoding: .ascii)?.lowercased() == String(label)
            else { return nil }
            offset = end
        }
        guard offset + 5 <= q.count, q[offset] == 0, q[offset+3] == 0, q[offset+4] == 1 else { return nil }
        let type = Int(q[offset+1]) * 256 + Int(q[offset+2])
        // Return IPv4 only, matching the working Loon mapping. AAAA/HTTPS get NOERROR/NODATA.
        var response: [UInt8] = [q[0], q[1], 0x80 | (q[2] & 1), 0x80, 0,1, 0, type == 1 ? 1 : 0, 0,0,0,0]
        response.append(contentsOf: q[12..<(offset+5)])
        if type == 1 {
            response += [0xc0,12, 0,1, 0,1, 0,0,0,10, 0,4, 127,0,0,1]
        }
        return Data(response)
    }

    private let queue = DispatchQueue(label: "IPA.GaN.DNS")
    private var listener: NWListener?
    private var ready = false
    private var clients: [NWConnection] = []
    private var replies = 0
    private var probes = [String: Bool]()

    func checkRoute() throws -> Bool {
        let name = UUID().uuidString.lowercased() + "." + LoopbackDomain.host
        queue.sync { probes[name] = false }
        defer { queue.sync { probes[name] = nil } }
        try LoopbackDomain.checkResolution(name)
        return queue.sync { probes[name] == true }
    }

    var replyCount: Int { queue.sync { replies } }

    static func refresh() {
        DispatchQueue.global(qos: .utility).async {
            guard enabled else { shared.stop(); return }
            do {
                let identity = try LoopbackTLS.load().identity()
                if enabled { try shared.start(identity) }
            } catch {
                ExternalDeliveryJournal.record("独立 DNS 未启动 " + error.localizedDescription, level: .error)
            }
        }
    }

    // Called only off the main queue. Wait for the socket before triggering getaddrinfo.
    func start(_ identity: SecIdentity) throws {
        try queue.sync {
            if listener != nil { return }
            guard let tlsIdentity = sec_identity_create(identity) else {
                throw AppError.installFailed("本机 DNS 证书不可用")
            }
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, tlsIdentity)
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
            let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
            let service = try NWListener(using: parameters)
            self.listener = service
            service.stateUpdateHandler = { [weak self, weak service] state in
                guard let self, let service, self.listener === service else { return }
                switch state {
                case .ready:
                    self.ready = true
                    ExternalDeliveryJournal.record("独立 DNS 已监听本机 DoH 48443，等待 iOS 查询")
                case .failed(let error):
                    ExternalDeliveryJournal.record("独立 DNS 监听失败 " + error.localizedDescription, level: .error)
                    self.shutdown()
                default: break
                }
            }
            service.newConnectionHandler = { [weak self, weak service] client in
                guard let self, let service, self.listener === service, self.clients.count < 16 else {
                    client.cancel()
                    return
                }
                self.clients.append(client)
                ExternalDeliveryJournal.record("本机 DNS 收到连接")
                client.stateUpdateHandler = { state in
                    switch state {
                    case .ready: ExternalDeliveryJournal.record("本机 DNS TLS 握手通过")
                    case .failed(let error): ExternalDeliveryJournal.record("本机 DNS TLS 连接失败 " + error.localizedDescription)
                    default: break
                    }
                }
                client.start(queue: self.queue)
                self.receive(client, Data())
                self.queue.asyncAfter(deadline: .now() + 5) { [weak self, weak client] in
                    if let client { self?.close(client) }
                }
            }
            service.start(queue: queue)
        }
        for _ in 0..<60 {
            if queue.sync(execute: { ready }) { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw AppError.installFailed("独立 DNS 未就绪，请检查本机端口 48443")
    }

    func stop() { queue.sync { shutdown() } }

    private var recordToken: UUID?

    func tryLocalRecord() throws {
        let code = queue.sync { () -> Int32 in
            guard Self.enabled, ready else { return -1 }
            let token = UUID()
            recordToken = token
            let result = gan_register_install_record(queue) { status in
                ExternalDeliveryJournal.record("本机 DNS-SD 注册回调 " + String(status))
            }
            queue.asyncAfter(deadline: .now() + 90) { [weak self] in
                guard self?.recordToken == token else { return }
                gan_remove_install_record()
                self?.recordToken = nil
            }
            return result
        }
        ExternalDeliveryJournal.record("本机 DNS-SD 提交结果 " + String(code))
        guard code == 0 else { throw AppError.installFailed("系统未接受本机记录（" + String(code) + "），请检查 DNS 配置") }
        Thread.sleep(forTimeInterval: 0.3)
        try LoopbackDomain.checkResolution()
    }

    private func shutdown() {
        if recordToken != nil {
            gan_remove_install_record()
            recordToken = nil
        }
        listener?.cancel()
        listener = nil
        ready = false
        clients.forEach { $0.cancel() }
        clients.removeAll()
    }

    private func close(_ client: NWConnection) {
        clients.removeAll { $0 === client }
        client.cancel()
    }

    private func receive(_ client: NWConnection, _ partial: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] bytes, _, done, error in
            guard let self else { client.cancel(); return }
            guard error == nil, let bytes, partial.count + bytes.count <= 16384 else {
                self.close(client); return
            }
            let input = partial + bytes
            guard let separator = input.range(of: Data("\r\n\r\n".utf8)) else {
                if done { self.close(client) } else { self.receive(client, input) }
                return
            }
            let lines = String(decoding: input[..<separator.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let request = lines[0].split(separator: " ")
            guard request.count == 3 else { self.close(client); return }
            let query: Data?
            if request[0] == "POST", request[1] == "/dns-query",
               let field = lines.first(where: { $0.lowercased().hasPrefix("content-length:") }),
               let count = Int(field.dropFirst(15).trimmingCharacters(in: .whitespaces)), (1...4096).contains(count) {
                guard input.count >= separator.upperBound + count else {
                    if done { self.close(client) } else { self.receive(client, input) }
                    return
                }
                query = input.subdata(in: separator.upperBound..<(separator.upperBound + count))
            } else if request[0] == "GET", request[1].hasPrefix("/dns-query?dns=") {
                var value = String(request[1].dropFirst("/dns-query?dns=".count))
                    .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                while value.count % 4 != 0 { value.append("=") }
                query = Data(base64Encoded: value)
            } else { query = nil }
            let probe = query.flatMap { packet in self.probes.keys.first { Self.answer(packet, host: $0) != nil } }
            let reply = query.flatMap { Self.answer($0, host: probe ?? LoopbackDomain.host) }
            if let probe, let reply, reply[7] == 1 { self.probes[probe] = true }
            let body = reply ?? Data()
            let status = reply == nil ? "400 Bad Request" : "200 OK"
            let header = "HTTP/1.1 \(status)\r\nContent-Type: application/dns-message\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            client.send(content: Data(header.utf8) + body, completion: .contentProcessed { error in
                if error == nil, reply != nil {
                    self.replies += 1
                    ExternalDeliveryJournal.record("本机 DoH 已响应安装域名查询")
                }
                self.close(client)
            })
        }
    }
}
