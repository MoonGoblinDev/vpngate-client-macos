import Foundation
import Darwin
import Security

/// What the app remembers about the running OpenVPN process, so it can reattach after a relaunch.
struct SessionInfo: Codable, Equatable {
    var port: UInt16
    var hostName: String
    var ip: String
    var countryShort: String
    var countryLong: String
    var protoLabel: String

    var label: String { "\(flagEmoji(countryShort)) \(countryLong) · \(hostName)" }
}

/// Starts OpenVPN as root (one administrator prompt per connection) and drives it
/// through its management interface: state, logs, traffic counters and disconnect.
@Observable
@MainActor
final class OpenVPNController {
    static let shared = OpenVPNController()

    enum Phase: Equatable {
        case idle
        case launching
        case connecting(String)
        case connected
        case disconnecting
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var session: SessionInfo?
    private(set) var localIP: String?
    private(set) var bytesIn: Int64 = 0
    private(set) var bytesOut: Int64 = 0
    private(set) var connectedSince: Date?
    private(set) var logLines: [String] = []

    @ObservationIgnored private var client: ManagementClient?
    @ObservationIgnored private var password = ""
    @ObservationIgnored private var userRequestedStop = false
    @ObservationIgnored private var lastFatal: String?

    var isActive: Bool {
        switch phase {
        case .idle, .failed: false
        default: true
        }
    }

    var statusText: String {
        switch phase {
        case .idle: "Disconnected"
        case .launching: "Starting OpenVPN…"
        case .connecting(let step): step
        case .connected: "Connected"
        case .disconnecting: "Disconnecting…"
        case .failed(let message): message
        }
    }

    static let openVPNCandidates = [
        "/opt/homebrew/opt/openvpn/sbin/openvpn",
        "/opt/homebrew/sbin/openvpn",
        "/usr/local/opt/openvpn/sbin/openvpn",
        "/usr/local/sbin/openvpn",
        "/opt/local/sbin/openvpn",
    ]

    var openVPNPath: String? {
        Self.openVPNCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: Connect

    func connect(to server: VPNServer) async {
        if isActive { await disconnect() }
        guard let binary = openVPNPath else {
            phase = .failed("OpenVPN is not installed. Run: brew install openvpn")
            return
        }

        phase = .launching
        logLines = []
        bytesIn = 0
        bytesOut = 0
        localIP = nil
        connectedSince = nil
        lastFatal = nil
        userRequestedStop = false

        do {
            let port = try Self.freeLocalPort()
            password = Self.randomHex(bytes: 24)
            try server.config.write(to: AppPaths.config, atomically: true, encoding: .utf8)
            try Self.writePrivate(password + "\n", to: AppPaths.password)
            // Created by us so the root-run OpenVPN writes into files this user can read.
            try Self.writePrivate("", to: AppPaths.log)
            try Self.writePrivate("", to: AppPaths.pid)
            try Self.writePrivate(DNSScript.source, to: AppPaths.dnsScript, permissions: 0o700)

            let info = SessionInfo(port: port, hostName: server.hostName, ip: server.ip,
                                   countryShort: server.countryShort, countryLong: server.countryLong,
                                   protoLabel: server.protoLabel)
            try JSONEncoder().encode(info).write(to: AppPaths.session, options: .atomic)
            session = info

            let q = Privileged.quote
            let arguments = [
                q(binary),
                "--config", q(AppPaths.config.path),
                // Options after --config override the downloaded file.
                "--data-ciphers", "AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305:AES-128-CBC",
                "--data-ciphers-fallback", "AES-128-CBC",
                "--connect-retry-max", "2",
                "--connect-timeout", "15",
                "--resolv-retry", "10",
                "--management", "127.0.0.1", String(port), q(AppPaths.password.path),
                "--management-hold",
                // Apply the DNS servers the VPN pushes; restored on disconnect.
                "--script-security", "2",
                // OpenVPN splits --up/--down on whitespace, so the path ("Application Support")
                // must be quoted for OpenVPN as well as for the shell.
                "--up", q("\"\(AppPaths.dnsScript.path)\""),
                "--down", q("\"\(AppPaths.dnsScript.path)\""),
                "--writepid", q(AppPaths.pid.path),
                "--log", q(AppPaths.log.path),
                "--daemon", "vpngate-client",
            ]
            appendLog("Requesting administrator rights to start OpenVPN…")
            try await Privileged.run(arguments.joined(separator: " "),
                                     prompt: "VPN Gate Client needs administrator rights to start OpenVPN and create the VPN tunnel.")
            try await attach(port: port)
        } catch Privileged.Failure.cancelled {
            appendLog("Cancelled.")
            cleanUpSessionFiles()
            session = nil
            phase = .idle
        } catch {
            appendLog("Error: \(error.localizedDescription)")
            await killStrayProcess()
            fail(error.localizedDescription)
        }
    }

    /// Reattach to an OpenVPN this app started before it was quit or relaunched.
    func restore() async {
        guard client == nil,
              let data = try? Data(contentsOf: AppPaths.session),
              let info = try? JSONDecoder().decode(SessionInfo.self, from: data),
              let pid = Self.readPID(), Self.isOpenVPNRunning(pid: pid),
              let pw = try? String(contentsOf: AppPaths.password, encoding: .utf8)
        else { return }
        session = info
        password = pw.trimmingCharacters(in: .whitespacesAndNewlines)
        phase = .connecting("Reattaching…")
        do {
            try await attach(port: info.port, attempts: 4)
        } catch {
            fail("Found a running OpenVPN but could not attach to it.")
        }
    }

    private func attach(port: UInt16, attempts: Int = 40) async throws {
        var lastError: Error = ManagementClient.OpenError()
        for _ in 0..<attempts {
            let candidate = ManagementClient(port: port)
            do {
                try await candidate.open()
                candidate.onLine = { [weak self] line in MainActor.assumeIsolated { self?.handle(line) } }
                candidate.onClose = { [weak self] in MainActor.assumeIsolated { self?.managementClosed() } }
                client = candidate
                if phase == .launching { phase = .connecting("Waiting for OpenVPN…") }
                candidate.send(password)
                return
            } catch {
                lastError = error
                if let pid = Self.readPID(), !Self.isOpenVPNRunning(pid: pid) { break }
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        let tail = Self.logTail()
        if !tail.isEmpty { tail.forEach(appendLog) }
        throw tail.last.map { Privileged.Failure.failed("OpenVPN exited: \($0)") } ?? lastError
    }

    // MARK: Disconnect

    func disconnect() async {
        guard isActive else { return }
        userRequestedStop = true
        phase = .disconnecting
        if let client {
            client.send("signal SIGTERM")
            for _ in 0..<60 where self.client != nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        await killStrayProcess()
        client?.close()
        client = nil
        finishStopped()
    }

    /// Best-effort, synchronous stop used when the app quits.
    func stopForQuit() {
        guard let client, isActive else { return }
        userRequestedStop = true
        client.send("signal SIGTERM")
    }

    private func killStrayProcess() async {
        guard let pid = Self.readPID(), Self.isOpenVPNRunning(pid: pid) else { return }
        appendLog("Stopping OpenVPN (pid \(pid))…")
        try? await Privileged.run("/bin/kill -TERM \(pid)",
                                  prompt: "VPN Gate Client needs administrator rights to stop OpenVPN.")
    }

    // MARK: Management protocol

    private func handle(_ line: String) {
        if line.contains("SUCCESS: password is correct") {
            client?.send("log on")
            client?.send("state on")
            client?.send("bytecount 2")
            client?.send("state")
            client?.send("hold release")
            return
        }
        if line.contains("ERROR: bad password") {
            lastFatal = "Management password rejected."
            return
        }
        if line.hasPrefix(">STATE:") {
            handleState(String(line.dropFirst(7)))
        } else if line.hasPrefix(">LOG:") {
            let parts = line.dropFirst(5).split(separator: ",", maxSplits: 2, omittingEmptySubsequences: false)
            if parts.count == 3 { appendLog(String(parts[2])) }
        } else if line.hasPrefix(">BYTECOUNT:") {
            let parts = line.dropFirst(11).split(separator: ",")
            if parts.count == 2 {
                bytesIn = Int64(parts[0]) ?? bytesIn
                bytesOut = Int64(parts[1]) ?? bytesOut
            }
        } else if line.hasPrefix(">FATAL:") {
            let message = String(line.dropFirst(7))
            lastFatal = message
            appendLog("FATAL: \(message)")
        } else if !line.hasPrefix(">"), let first = line.split(separator: ",").first,
                  first.allSatisfy(\.isNumber), line.contains(",") {
            // Reply to the one-shot `state` command.
            handleState(line)
        }
    }

    private func handleState(_ payload: String) {
        let fields = payload.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 2 else { return }
        let name = fields[1]
        switch name {
        case "CONNECTED":
            if fields.count > 2, fields[2] != "SUCCESS" {
                appendLog("Connected with errors: \(fields[2])")
            }
            phase = .connected
            localIP = fields.count > 3 && !fields[3].isEmpty ? fields[3] : nil
            if let ts = Double(fields[0]) { connectedSince = Date(timeIntervalSince1970: ts) }
        case "EXITING":
            if !userRequestedStop, fields.count > 2 { lastFatal = lastFatal ?? "OpenVPN exited (\(fields[2]))." }
            phase = .disconnecting
        case "RECONNECTING":
            phase = .connecting("Reconnecting (\(fields.count > 2 ? fields[2] : "…"))")
            localIP = nil
            connectedSince = nil
        default:
            let pretty: [String: String] = [
                "CONNECTING": "Connecting…",
                "RESOLVE": "Resolving server…",
                "TCP_CONNECT": "Opening TCP connection…",
                "WAIT": "Waiting for server…",
                "AUTH": "Authenticating…",
                "GET_CONFIG": "Getting configuration…",
                "ASSIGN_IP": "Assigning IP address…",
                "ADD_ROUTES": "Adding routes…",
                "AUTH_PENDING": "Authentication pending…",
            ]
            if phase != .connected || name == "AUTH" {
                phase = .connecting(pretty[name] ?? name.capitalized)
            }
        }
    }

    private func managementClosed() {
        client = nil
        if userRequestedStop || phase == .idle {
            finishStopped()
        } else if phase == .connected {
            fail(lastFatal ?? "Connection to OpenVPN was lost.")
        } else {
            fail(lastFatal ?? "Could not connect to the server. See the log for details.")
        }
    }

    private func finishStopped() {
        guard phase != .idle else { return }
        appendLog("Disconnected.")
        cleanUpSessionFiles()
        session = nil
        localIP = nil
        connectedSince = nil
        phase = .idle
    }

    private func fail(_ message: String) {
        client?.close()
        client = nil
        cleanUpSessionFiles()
        localIP = nil
        connectedSince = nil
        phase = .failed(message)
    }

    private func appendLog(_ line: String) {
        logLines.append(line)
        if logLines.count > 800 { logLines.removeFirst(logLines.count - 800) }
    }

    private func cleanUpSessionFiles() {
        for url in [AppPaths.session, AppPaths.password] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Helpers

    static func readPID() -> pid_t? {
        guard let text = try? String(contentsOf: AppPaths.pid, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func isOpenVPNRunning(pid: pid_t) -> Bool {
        guard pid > 0, kill(pid, 0) == 0 || errno == EPERM else { return false }
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return false }
        return String(cString: name).hasPrefix("openvpn")
    }

    static func logTail(lines: Int = 6) -> [String] {
        guard let text = try? String(contentsOf: AppPaths.log, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(lines).map(String.init)
    }

    static func freeLocalPort() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
                bind(fd, ptr, length) == 0 && getsockname(fd, ptr, &length) == 0
            }
        }
        guard bound else { throw POSIXError(.EADDRINUSE) }
        return UInt16(bigEndian: addr.sin_port)
    }

    static func randomHex(bytes: Int) -> String {
        var data = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &data)
        return data.map { String(format: "%02x", $0) }.joined()
    }

    static func writePrivate(_ text: String, to url: URL, permissions: Int = 0o600) throws {
        let path = url.path
        if FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.removeItem(atPath: path)
        }
        guard FileManager.default.createFile(atPath: path, contents: Data(text.utf8),
                                             attributes: [.posixPermissions: permissions]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
        }
    }
}
