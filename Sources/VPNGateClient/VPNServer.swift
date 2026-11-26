import Foundation

/// One relay server from the VPN Gate public list (https://www.vpngate.net/api/iphone/).
struct VPNServer: Identifiable, Hashable, Sendable {
    let id: String
    let hostName: String
    let ip: String
    let score: Int
    let ping: Int?
    /// Line speed in bits per second, as measured by VPN Gate.
    let speed: Int
    let countryLong: String
    let countryShort: String
    let sessions: Int
    /// Uptime in milliseconds.
    let uptime: Int
    let totalUsers: Int
    let totalTraffic: Int
    let logType: String
    let operatorName: String
    let message: String
    /// The decoded OpenVPN client configuration.
    let config: String
    let proto: String
    let remoteHost: String
    let remotePort: Int?

    /// TCP connect time measured from this Mac, in milliseconds.
    var latency: Int?

    var flag: String { flagEmoji(countryShort) }
    var pingSort: Int { ping ?? .max }
    var latencySort: Int { latency ?? .max }
    var protoLabel: String {
        proto.uppercased() + (remotePort.map { " \($0)" } ?? "")
    }
    var speedText: String { String(format: "%.1f Mbps", Double(speed) / 1_000_000) }
    var uptimeText: String {
        let seconds = uptime / 1000
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3600
        let minutes = (seconds % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        return "\(hours)h \(minutes)m"
    }
}

func flagEmoji(_ countryCode: String) -> String {
    let scalars = countryCode.uppercased().unicodeScalars.compactMap { Unicode.Scalar(127_397 + $0.value) }
    return String(String.UnicodeScalarView(scalars))
}

enum ServerListParser {
    /// Parses the VPN Gate CSV: a `*vpn_servers` line, a `#HostName,...` header,
    /// one row per server whose last field is the base64 OpenVPN config, and a closing `*`.
    static func parse(_ data: Data) -> [VPNServer] {
        let text = String(decoding: data, as: UTF8.self)
        var servers: [VPNServer] = []
        var seen = Set<String>()

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("*"), !line.hasPrefix("#") else { continue }
            let fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 15 else { continue }

            // The message field may contain commas; everything between field 13 and the last is message.
            let message = fields[13..<(fields.count - 1)].joined(separator: ",")
            guard let configData = Data(base64Encoded: fields[fields.count - 1], options: .ignoreUnknownCharacters),
                  let configText = String(data: configData, encoding: .utf8) ?? String(data: configData, encoding: .isoLatin1)
            else { continue }
            let config = configText.replacingOccurrences(of: "\r\n", with: "\n")
            let (proto, host, port) = remote(in: config, fallbackHost: fields[1])

            let id = "\(fields[0])|\(fields[1])"
            guard seen.insert(id).inserted else { continue }

            servers.append(VPNServer(
                id: id,
                hostName: fields[0],
                ip: fields[1],
                score: Int(fields[2]) ?? 0,
                ping: Int(fields[3]),
                speed: Int(fields[4]) ?? 0,
                countryLong: fields[5],
                countryShort: fields[6],
                sessions: Int(fields[7]) ?? 0,
                uptime: Int(fields[8]) ?? 0,
                totalUsers: Int(fields[9]) ?? 0,
                totalTraffic: Int(fields[10]) ?? 0,
                logType: fields[11],
                operatorName: fields[12].replacingOccurrences(of: "_", with: ","),
                message: message,
                config: config,
                proto: proto,
                remoteHost: host,
                remotePort: port,
                latency: nil
            ))
        }
        return servers
    }

    private static func remote(in config: String, fallbackHost: String) -> (String, String, Int?) {
        var proto = "udp"
        var host = fallbackHost
        var port: Int?
        for line in config.split(separator: "\n") {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard let keyword = parts.first else { continue }
            if keyword == "proto", parts.count > 1 {
                proto = parts[1].hasPrefix("tcp") ? "tcp" : "udp"
            } else if keyword == "remote", parts.count > 1, port == nil {
                host = String(parts[1])
                port = parts.count > 2 ? Int(parts[2]) : 1194
                if parts.count > 3 { proto = parts[3].hasPrefix("tcp") ? "tcp" : "udp" }
            }
        }
        return (proto, host, port)
    }
}
