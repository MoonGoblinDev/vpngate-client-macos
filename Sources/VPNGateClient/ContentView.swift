import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(ServerStore.self) private var store
    @Environment(OpenVPNController.self) private var vpn

    @State private var search = ""
    @AppStorage("countryFilter") private var country = ""
    @AppStorage("tcpOnly") private var tcpOnly = false
    @State private var selection: VPNServer.ID?
    @State private var sortOrder = [KeyPathComparator(\VPNServer.score, order: .reverse)]

    private var filtered: [VPNServer] {
        store.servers
            .filter { country.isEmpty || $0.countryLong == country }
            .filter { !tcpOnly || $0.proto == "tcp" }
            .filter { server in
                search.isEmpty
                    || server.hostName.localizedCaseInsensitiveContains(search)
                    || server.ip.contains(search)
                    || server.countryLong.localizedCaseInsensitiveContains(search)
                    || server.operatorName.localizedCaseInsensitiveContains(search)
            }
            .sorted(using: sortOrder)
    }

    private var selectedServer: VPNServer? {
        store.servers.first { $0.id == selection }
    }

    var body: some View {
        VStack(spacing: 0) {
            if vpn.openVPNPath == nil { MissingOpenVPNBanner() }
            if let error = store.lastError {
                Banner(symbol: "wifi.exclamationmark", text: "Could not refresh the server list: \(error)", tint: .orange)
            }
            serverTable
            Divider()
            StatusPanel(selected: selectedServer)
        }
        .searchable(text: $search, prompt: "Host, IP, country or operator")
        .toolbar { toolbar }
        .navigationSubtitle(subtitle)
    }

    private var subtitle: String {
        let count = "\(filtered.count) of \(store.servers.count) servers"
        guard let updated = store.lastUpdated else { return count }
        return count + " · updated " + updated.formatted(.relative(presentation: .named))
    }

    private var serverTable: some View {
        Table(filtered, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Country", value: \.countryLong) { server in
                Text("\(server.flag)  \(server.countryLong)")
                    .help(server.operatorName.isEmpty ? server.countryLong : "Operator: \(server.operatorName)")
            }
            .width(min: 120, ideal: 150)
            TableColumn("Host", value: \.hostName) { server in
                HStack(spacing: 4) {
                    if vpn.session?.hostName == server.hostName && vpn.session?.ip == server.ip {
                        Image(systemName: vpn.phase == .connected ? "lock.fill" : "ellipsis.circle")
                            .foregroundStyle(vpn.phase == .connected ? .green : .secondary)
                    }
                    Text(server.hostName)
                }
            }
            .width(min: 110, ideal: 140)
            TableColumn("IP", value: \.ip) { Text($0.ip).monospacedDigit() }
                .width(min: 100, ideal: 120)
            TableColumn("Protocol", value: \.protoLabel)
                .width(min: 64, ideal: 76)
            TableColumn("Ping", value: \.pingSort) { server in
                Text(server.ping.map { "\($0) ms" } ?? "–").monospacedDigit()
                    .help("Ping from VPN Gate's measurement server in Japan")
            }
            .width(min: 50, ideal: 60)
            TableColumn("Latency", value: \.latencySort) { server in
                Text(server.latency.map { "\($0) ms" } ?? "–").monospacedDigit()
                    .foregroundStyle(latencyColor(server.latency))
                    .help("TCP connect time from this Mac (use Measure Latency)")
            }
            .width(min: 56, ideal: 66)
            TableColumn("Speed", value: \.speed) { Text($0.speedText).monospacedDigit() }
                .width(min: 74, ideal: 86)
            TableColumn("Sessions", value: \.sessions) { Text("\($0.sessions)").monospacedDigit() }
                .width(min: 56, ideal: 64)
            TableColumn("Uptime", value: \.uptime) { Text($0.uptimeText).monospacedDigit() }
                .width(min: 60, ideal: 72)
            TableColumn("Score", value: \.score) { Text($0.score.formatted()).monospacedDigit() }
                .width(min: 70, ideal: 84)
        }
        .contextMenu(forSelectionType: VPNServer.ID.self) { ids in
            if let id = ids.first, let server = store.servers.first(where: { $0.id == id }) {
                Button("Connect") { Task { await vpn.connect(to: server) } }
                    .disabled(vpn.openVPNPath == nil)
                Button("Copy IP Address") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(server.ip, forType: .string)
                }
                Button("Save OpenVPN Config…") { saveConfig(server) }
            }
        } primaryAction: { ids in
            if let id = ids.first, let server = store.servers.first(where: { $0.id == id }) {
                Task { await vpn.connect(to: server) }
            }
        }
        .overlay {
            if store.servers.isEmpty {
                if store.isLoading {
                    ProgressView("Loading VPN Gate servers…")
                } else {
                    ContentUnavailableView("No Servers", systemImage: "network.slash",
                                           description: Text("Refresh to download the VPN Gate server list."))
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Picker("Country", selection: $country) {
                Text("All Countries").tag("")
                Divider()
                ForEach(store.countries, id: \.self) { name in
                    let code = store.servers.first { $0.countryLong == name }?.countryShort ?? ""
                    Text("\(flagEmoji(code))  \(name)").tag(name)
                }
            }
            .frame(width: 190)
            Toggle(isOn: $tcpOnly) { Label("TCP Only", systemImage: "point.3.connected.trianglepath.dotted") }
                .help("Show only TCP servers (more likely to pass through firewalls)")
            Button {
                Task { await store.measureLatency(of: filtered.map(\.id)) }
            } label: {
                Label("Measure Latency", systemImage: store.isMeasuring ? "timer" : "stopwatch")
            }
            .disabled(store.isMeasuring || filtered.isEmpty)
            .help("Measure TCP connect time to the listed TCP servers")
            Button {
                Task { await store.refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(store.isLoading)
            .keyboardShortcut("r")
        }
    }

    private func latencyColor(_ ms: Int?) -> Color {
        guard let ms else { return .secondary }
        switch ms {
        case ..<120: return .green
        case ..<300: return .primary
        default: return .orange
        }
    }

    private func saveConfig(_ server: VPNServer) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "vpngate_\(server.hostName)_\(server.proto)_\(server.remotePort ?? 0).ovpn"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? server.config.write(to: url, atomically: true, encoding: .utf8)
    }
}

struct StatusPanel: View {
    let selected: VPNServer?
    @Environment(OpenVPNController.self) private var vpn
    @AppStorage("showLog") private var showLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Circle().fill(dotColor).frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(vpn.statusText)
                        .font(.headline)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    if let session = vpn.session {
                        Text("\(session.label) · \(session.ip) · \(session.protoLabel)")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else if let selected {
                        Text("Selected: \(selected.flag) \(selected.countryLong) · \(selected.hostName) · \(selected.protoLabel)")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text("Double-click a server to connect.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if vpn.phase == .connected {
                    TrafficView()
                }
                Button(showLog ? "Hide Log" : "Show Log") { showLog.toggle() }
                if vpn.isActive {
                    Button("Disconnect", role: .destructive) { Task { await vpn.disconnect() } }
                        .disabled(vpn.phase == .disconnecting)
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    Button("Connect") {
                        if let selected { Task { await vpn.connect(to: selected) } }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected == nil || vpn.openVPNPath == nil)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
            if showLog { LogView(lines: vpn.logLines) }
            Text("Servers are volunteer relays from the VPN Gate academic experiment (University of Tsukuba). Operators may keep connection logs; this is not an anonymity service.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(.bar)
    }

    private var dotColor: Color {
        switch vpn.phase {
        case .connected: .green
        case .launching, .connecting, .disconnecting: .yellow
        case .failed: .red
        case .idle: .gray
        }
    }
}

struct TrafficView: View {
    @Environment(OpenVPNController.self) private var vpn

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let ip = vpn.localIP {
                Text("Tunnel IP \(ip)").font(.caption).monospacedDigit()
            }
            HStack(spacing: 10) {
                Label(format(vpn.bytesIn), systemImage: "arrow.down")
                Label(format(vpn.bytesOut), systemImage: "arrow.up")
                if let since = vpn.connectedSince {
                    Text(since, style: .timer).monospacedDigit()
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }
}

struct LogView: View {
    let lines: [String]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                }
                .textSelection(.enabled)
                .padding(6)
            }
            .frame(height: 160)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            .onChange(of: lines.count) { _, count in
                if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
            }
            .onAppear {
                if !lines.isEmpty { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
            }
        }
    }
}

struct Banner: View {
    let symbol: String
    let text: String
    let tint: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).textSelection(.enabled)
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tint.opacity(0.12))
    }
}

struct MissingOpenVPNBanner: View {
    var body: some View {
        Banner(symbol: "exclamationmark.triangle.fill",
               text: "OpenVPN is not installed. Install it with Homebrew: brew install openvpn — then relaunch.",
               tint: .orange)
    }
}
