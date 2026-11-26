import Foundation
import Network

@Observable
@MainActor
final class ServerStore {
    static let shared = ServerStore()

    static let apiURL = URL(string: "https://www.vpngate.net/api/iphone/")!

    private(set) var servers: [VPNServer] = []
    private(set) var isLoading = false
    private(set) var isMeasuring = false
    private(set) var lastUpdated: Date?
    private(set) var lastError: String?

    var countries: [String] {
        Array(Set(servers.map(\.countryLong))).sorted()
    }

    /// Highest-scored server, VPN Gate's own overall quality ranking.
    var best: VPNServer? { servers.max { $0.score < $1.score } }

    func loadCache() {
        guard servers.isEmpty, let data = try? Data(contentsOf: AppPaths.serverCache) else { return }
        let parsed = ServerListParser.parse(data)
        guard !parsed.isEmpty else { return }
        servers = parsed
        lastUpdated = (try? FileManager.default.attributesOfItem(atPath: AppPaths.serverCache.path))?[.modificationDate] as? Date
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        lastError = nil
        defer { isLoading = false }
        do {
            var request = URLRequest(url: Self.apiURL, timeoutInterval: 30)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw StoreError.http(http.statusCode)
            }
            let parsed = ServerListParser.parse(data)
            guard !parsed.isEmpty else { throw StoreError.empty }
            let previous = Dictionary(servers.map { ($0.id, $0.latency) }, uniquingKeysWith: { a, _ in a })
            servers = parsed.map { server in
                var server = server
                server.latency = previous[server.id] ?? nil
                return server
            }
            lastUpdated = Date()
            try? data.write(to: AppPaths.serverCache, options: .atomic)
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Measures TCP connect time from this Mac to each TCP server's OpenVPN port.
    func measureLatency(of ids: [VPNServer.ID]) async {
        guard !isMeasuring else { return }
        isMeasuring = true
        defer { isMeasuring = false }

        let targets = servers.filter { ids.contains($0.id) && $0.proto == "tcp" && $0.remotePort != nil }
        let results = await withTaskGroup(of: (String, Int?).self) { group in
            var results: [String: Int?] = [:]
            var iterator = targets.makeIterator()
            func addNext() -> Bool {
                guard let server = iterator.next() else { return false }
                group.addTask {
                    (server.id, await Self.tcpConnectTime(host: server.remoteHost, port: server.remotePort!))
                }
                return true
            }
            for _ in 0..<16 { if !addNext() { break } }
            for await (id, ms) in group {
                results[id] = ms
                _ = addNext()
            }
            return results
        }
        for index in servers.indices {
            if let measured = results[servers[index].id] {
                servers[index].latency = measured
            }
        }
    }

    nonisolated static func tcpConnectTime(host: String, port: Int, timeout: TimeInterval = 3) async -> Int? {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return nil }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "latency")
        let once = OnceFlag()
        let start = DispatchTime.now()
        return await withCheckedContinuation { continuation in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.fire() {
                        let ms = Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
                        continuation.resume(returning: ms)
                        connection.cancel()
                    }
                case .waiting, .failed:
                    if once.fire() {
                        continuation.resume(returning: nil)
                        connection.cancel()
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                if once.fire() {
                    continuation.resume(returning: nil)
                    connection.cancel()
                }
            }
        }
    }

    enum StoreError: LocalizedError {
        case http(Int)
        case empty
        var errorDescription: String? {
            switch self {
            case .http(let code): "VPN Gate returned HTTP \(code)."
            case .empty: "VPN Gate returned no servers."
            }
        }
    }
}

/// A thread-safe flag that can be fired exactly once.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}

enum AppPaths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("VPNGateClient", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    static var serverCache: URL { support.appendingPathComponent("servers.csv") }
    static var config: URL { support.appendingPathComponent("current.ovpn") }
    static var log: URL { support.appendingPathComponent("openvpn.log") }
    static var pid: URL { support.appendingPathComponent("openvpn.pid") }
    static var password: URL { support.appendingPathComponent("management.pw") }
    static var session: URL { support.appendingPathComponent("session.json") }
    static var dnsScript: URL { support.appendingPathComponent("dns-updown.sh") }
}
