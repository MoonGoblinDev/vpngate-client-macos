import AppKit
import SwiftUI

@main
struct VPNGateClientApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let store = ServerStore.shared
    private let vpn = OpenVPNController.shared

    var body: some Scene {
        Window("VPN Gate Client", id: "main") {
            ContentView()
                .environment(store)
                .environment(vpn)
                .frame(minWidth: 960, minHeight: 540)
        }
        .defaultSize(width: 1100, height: 680)
        .commands {
            CommandGroup(after: .appInfo) { CheckForUpdatesButton() }
        }

        MenuBarExtra {
            MenuBarView()
                .environment(store)
                .environment(vpn)
        } label: {
            MenuBarLabel(vpn: vpn)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            _ = AppUpdater.shared
            await OpenVPNController.shared.restore()
            ServerStore.shared.loadCache()
            await ServerStore.shared.refresh()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let vpn = OpenVPNController.shared
        guard vpn.isActive else { return .terminateNow }
        Task { @MainActor in
            await vpn.disconnect()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct MenuBarLabel: View {
    let vpn: OpenVPNController

    var body: some View {
        switch vpn.phase {
        case .connected: Image(systemName: "lock.shield.fill")
        case .launching, .connecting, .disconnecting: Image(systemName: "shield.lefthalf.filled")
        case .failed: Image(systemName: "exclamationmark.shield")
        case .idle: Image(systemName: "shield")
        }
    }
}

struct MenuBarView: View {
    @Environment(ServerStore.self) private var store
    @Environment(OpenVPNController.self) private var vpn
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(vpn.statusText)
        if let session = vpn.session {
            Text(session.label)
            if let ip = vpn.localIP { Text("Tunnel IP \(ip)") }
        }
        Divider()
        if vpn.isActive {
            Button("Disconnect") { Task { await vpn.disconnect() } }
        } else {
            Button("Connect to Top-Scored Server") {
                if let best = store.best { Task { await vpn.connect(to: best) } }
            }
            .disabled(store.best == nil || vpn.openVPNPath == nil)
        }
        Divider()
        Button("Show Server List…") {
            openWindow(id: "main")
            NSApp.activate()
        }
        CheckForUpdatesButton()
        Button("Quit VPN Gate Client") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
