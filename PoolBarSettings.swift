import AppKit
import ServiceManagement
import SwiftUI

struct PoolBarSettingsView: View {
    @ObservedObject var store: PoolBarStore
    let onStartBrowserOAuth: (ProviderKind) -> Void
    let onStartCopilotLogin: () -> Void
    let onImportLocalCLI: () -> Void
    let onCheckUpdates: () -> Void

    @State private var selectedTab: SettingsTab = .sources
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    // Add server form state
    @State private var showingAddServer = false
    @State private var newServerKind: PoolSourceKind = .easyCLIProxyAPI
    @State private var newServerName = ""
    @State private var newServerURL = "http://127.0.0.1:9317"
    @State private var newServerPassword = ""
    @State private var newServerRole = "admin"
    @State private var formError: String?

    enum SettingsTab: String, CaseIterable, Identifiable {
        case sources = "Sources"
        case statusBar = "Status Bar"
        case general = "General"
        var id: Self { self }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch selectedTab {
                    case .sources:
                        sourcesTab
                    case .statusBar:
                        statusBarTab
                    case .general:
                        generalTab
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 560, height: 520)
    }

    // MARK: - Sources Tab

    @ViewBuilder
    private var sourcesTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Direct Accounts").font(.system(size: 13, weight: .bold))
                Spacer()
                Button("Import Local CLI") { onImportLocalCLI() }
                    .controlSize(.small)
            }
            Text("Sign in directly with OAuth (stored locally in macOS Keychain) — no proxy or load balancer required.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("+ Claude") { onStartBrowserOAuth(.claude) }
                Button("+ Codex / ChatGPT") { onStartBrowserOAuth(.codex) }
                Button("+ GitHub Copilot") { onStartCopilotLogin() }
            }

            if store.directAccounts.isEmpty {
                Text("No direct accounts connected yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 6) {
                    ForEach(store.directAccounts) { rec in
                        HStack(spacing: 8) {
                            Text(rec.provider.displayName)
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(rec.email).font(.system(size: 12, weight: .medium))
                                if let note = rec.note, !note.isEmpty {
                                    Text(note).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if let plan = rec.cachedPlan {
                                Text(plan)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Button("Remove") {
                                store.removeDirectAccount(id: rec.id)
                            }
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.primary.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
        }

        Divider()

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Load Balancers & Proxies").font(.system(size: 13, weight: .bold))
                Spacer()
                Button(showingAddServer ? "Cancel" : "+ Add Server") {
                    showingAddServer.toggle()
                    formError = nil
                }
                .controlSize(.small)
            }
            Text("Optionally connect EasyCLIProxyAPI and/or codex-lb servers to monitor and manage pooled accounts together in one menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if showingAddServer {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Type:").frame(width: 72, alignment: .trailing)
                        Picker("", selection: $newServerKind) {
                            Text("EasyCLIProxyAPI").tag(PoolSourceKind.easyCLIProxyAPI)
                            Text("codex-lb").tag(PoolSourceKind.codexLB)
                        }
                        .labelsHidden()
                        .onChange(of: newServerKind) { kind in
                            if newServerURL == "http://127.0.0.1:9317" && kind == .codexLB {
                                newServerURL = "http://127.0.0.1:2455"
                            } else if newServerURL == "http://127.0.0.1:2455" && kind == .easyCLIProxyAPI {
                                newServerURL = "http://127.0.0.1:9317"
                            }
                        }
                    }
                    HStack {
                        Text("Name:").frame(width: 72, alignment: .trailing)
                        TextField("Optional label (e.g. Home Server)", text: $newServerName)
                    }
                    HStack {
                        Text("URL:").frame(width: 72, alignment: .trailing)
                        TextField("http://127.0.0.1:9317", text: $newServerURL)
                    }
                    if newServerKind == .codexLB {
                        HStack {
                            Text("Role:").frame(width: 72, alignment: .trailing)
                            Picker("", selection: $newServerRole) {
                                Text("Admin").tag("admin")
                                Text("Guest").tag("guest")
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 160)
                        }
                    }
                    HStack {
                        Text("Password:").frame(width: 72, alignment: .trailing)
                        SecureField("Dashboard password (saved in Keychain)", text: $newServerPassword)
                    }
                    if let formError {
                        Text(formError).font(.caption).foregroundStyle(.red)
                    }
                    HStack {
                        Spacer()
                        Button("Connect") {
                            do {
                                try store.addServerSource(
                                    kind: newServerKind,
                                    name: newServerName,
                                    rawURL: newServerURL,
                                    password: newServerPassword.isEmpty ? nil : newServerPassword,
                                    loginRole: newServerRole
                                )
                                newServerName = ""
                                newServerPassword = ""
                                formError = nil
                                showingAddServer = false
                            } catch {
                                formError = error.localizedDescription
                            }
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(12)
                .background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if store.serverSources.isEmpty {
                Text("No EasyCLIProxyAPI or codex-lb servers added.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 6) {
                    ForEach(store.serverSources) { server in
                        let health = store.sourceHealth[server.id]
                        HStack(spacing: 8) {
                            Circle()
                                .fill(health?.ok == true ? Color.green : (server.enabled ? Color.orange : Color.gray))
                                .frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 6) {
                                    Text(server.name).font(.system(size: 12, weight: .semibold))
                                    Text(server.kind.displayName)
                                        .font(.caption2)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.secondary.opacity(0.15))
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                }
                                Text(server.baseURL).font(.caption2).foregroundStyle(.secondary)
                                if let err = health?.error {
                                    Text(err).font(.caption2).foregroundStyle(.orange).lineLimit(1)
                                }
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { server.enabled },
                                set: { enabled in
                                    var copy = server
                                    copy.enabled = enabled
                                    store.updateServerSource(copy, newPassword: nil)
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            Button("Remove") {
                                store.removeServerSource(id: server.id)
                            }
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
        }
    }

    // MARK: - Status Bar Tab

    @ViewBuilder
    private var statusBarTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Menu Bar").font(.system(size: 13, weight: .bold))
            row("Display:") {
                Toggle("Usage meter", isOn: $store.preferences.showMeter)
                Toggle("Sparkline", isOn: $store.preferences.showSparkline)
            }
            row("Style:") { picker(MeterStyle.allCases, $store.preferences.meterRaw) }
            row("Colors:") { picker(MeterColors.allCases, $store.preferences.colorsRaw) }
            row("Windows:") {
                Toggle("5h", isOn: $store.preferences.showFiveHours)
                Toggle("Weekly", isOn: $store.preferences.showWeekly)
                Toggle("Fable / Mythos", isOn: $store.preferences.showFable)
            }
            row("Chart:") { picker(UsageChartStyle.allCases, $store.preferences.chartRaw) }
            row("Sort:") { picker(AccountSort.allCases, $store.preferences.sortRaw) }

            Divider()

            Text("Appearance & Menu").font(.system(size: 13, weight: .bold))
            row("Theme:") { picker(PoolTheme.allCases, $store.preferences.themeRaw) }
            row("Brightness:") {
                Slider(value: $store.preferences.brightness, in: 0.3...2).frame(width: 180)
                Button("Reset") { store.preferences.brightness = 1 }
            }
            row("Menu:") {
                Toggle("Show usage summary", isOn: $store.preferences.showUsage)
                Toggle("Needs attention only", isOn: $store.preferences.attentionOnly)
            }
            row("Usage period:") { picker(UsagePeriod.allCases, $store.preferences.periodRaw) }
        }
    }

    // MARK: - General Tab

    @ViewBuilder
    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("General").font(.system(size: 13, weight: .bold))
            row("") {
                Toggle("Launch PoolBar at login", isOn: $loginEnabled)
                    .onChange(of: loginEnabled) { enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                            loginError = SMAppService.mainApp.status == .requiresApproval
                                ? "Approve in System Settings → Login Items." : nil
                        } catch {
                            loginError = error.localizedDescription
                        }
                    }
            }
            if let loginError {
                row("") { Text(loginError).font(.caption).foregroundStyle(.secondary) }
            }
            row("Shortcut:") { Toggle("Open menu with ⌥⌘P", isOn: $store.preferences.shortcut) }
            row("Notifications:") { Toggle("Quota and reset credit alerts", isOn: $store.preferences.alerts) }
            row("Updates:") {
                Button("Check for Updates…") { onCheckUpdates() }
            }
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title).frame(width: 96, alignment: .trailing)
            content()
            Spacer(minLength: 0)
        }
    }

    private func picker<Value: RawRepresentable & Hashable>(_ values: [Value], _ selection: Binding<String>) -> some View where Value.RawValue == String {
        Picker("", selection: selection) {
            ForEach(values, id: \.self) { value in Text(value.rawValue).tag(value.rawValue) }
        }.labelsHidden().fixedSize()
    }
}
