import AppKit
import ServiceManagement
import SwiftUI

struct PoolBarSettingsView: View {
    @ObservedObject var store: PoolBarStore
    let onStartDirectLogin: (ProviderKind) -> Void
    let onImportLocalCLI: () -> Void
    let onImportLegacyServers: () -> Void
    let onPromptTotp: (PoolServerSourceConfig) -> Void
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
    @State private var newServerTestMessage: String?
    @State private var newServerTestOK = false
    @State private var testingNewServer = false

    // Edit server form state
    @State private var editingServerID: String?
    @State private var editName = ""
    @State private var editURL = ""
    @State private var editRole = "admin"
    @State private var editPassword = ""
    @State private var editError: String?
    @State private var serverTestStatus: [String: (ok: Bool, text: String)] = [:]
    @State private var testingServerIDs: Set<String> = []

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
        .frame(width: 580, height: 560)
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
                    .help("Imports Codex CLI (~/.codex/auth.json), GitHub Copilot, and Gemini CLI (~/.gemini/oauth_creds.json)")
            }
            Text("Sign in directly with OAuth (stored locally in macOS Keychain) — no proxy or load balancer required.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                Button("+ Claude") { onStartDirectLogin(.claude) }
                Button("+ Codex") { onStartDirectLogin(.codex) }
                Button("+ Copilot") { onStartDirectLogin(.copilot) }
                Button("+ Kimi") { onStartDirectLogin(.kimi) }
                Button("+ Grok") { onStartDirectLogin(.grok) }
            }
            .controlSize(.small)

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
            HStack(spacing: 8) {
                Text("Load Balancers & Proxies").font(.system(size: 13, weight: .bold))
                Spacer()
                Button("Import Existing Config") { onImportLegacyServers() }
                    .controlSize(.small)
                    .help("Import saved server URLs from CLIProxyAPI-Statusbar and codex-lb-statusbar")
                Button(showingAddServer ? "Cancel" : "+ Add Server") {
                    showingAddServer.toggle()
                    formError = nil
                    newServerTestMessage = nil
                }
                .controlSize(.small)
            }
            Text("Optionally connect EasyCLIProxyAPI and/or codex-lb servers to monitor and manage pooled accounts together in one menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if showingAddServer {
                addServerForm
            }

            if store.serverSources.isEmpty {
                Text("No EasyCLIProxyAPI or codex-lb servers added.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 6) {
                    ForEach(store.serverSources) { server in
                        serverRow(server)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var addServerForm: some View {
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
                    newServerTestMessage = nil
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
            if let msg = newServerTestMessage {
                Text(msg).font(.caption).foregroundStyle(newServerTestOK ? .green : .orange)
            }
            HStack {
                Button(testingNewServer ? "Testing…" : "Test Connection") {
                    testNewServer()
                }
                .disabled(testingNewServer)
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
                        newServerTestMessage = nil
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

    @ViewBuilder
    private func serverRow(_ server: PoolServerSourceConfig) -> some View {
        let health = store.sourceHealth[server.id]
        let isEditing = editingServerID == server.id
        let needsTotp = store.pendingTotpSource?.id == server.id

        VStack(alignment: .leading, spacing: 8) {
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
                        if server.kind == .codexLB, let role = server.loginRole {
                            Text(role.capitalized)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(server.baseURL).font(.caption2).foregroundStyle(.secondary)
                    if let test = serverTestStatus[server.id] {
                        Text(test.text)
                            .font(.caption2)
                            .foregroundStyle(test.ok ? .green : .orange)
                            .lineLimit(2)
                    } else if let err = health?.error {
                        Text(err).font(.caption2).foregroundStyle(.orange).lineLimit(1)
                    }
                }
                Spacer()
                if needsTotp {
                    Button("Enter 2FA") { onPromptTotp(server) }
                        .controlSize(.small)
                }
                Button(testingServerIDs.contains(server.id) ? "…" : "Test") {
                    testExistingServer(server)
                }
                .controlSize(.small)
                .disabled(testingServerIDs.contains(server.id))

                Button(isEditing ? "Close" : "Edit") {
                    if isEditing {
                        editingServerID = nil
                        editError = nil
                    } else {
                        editingServerID = server.id
                        editName = server.name
                        editURL = server.baseURL
                        editRole = server.loginRole ?? "admin"
                        editPassword = ""
                        editError = nil
                    }
                }
                .controlSize(.small)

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
                    if editingServerID == server.id { editingServerID = nil }
                    store.removeServerSource(id: server.id)
                }
                .controlSize(.small)
            }

            if isEditing {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Name:").font(.caption).frame(width: 68, alignment: .trailing)
                        TextField("Server name", text: $editName).controlSize(.small)
                    }
                    HStack {
                        Text("URL:").font(.caption).frame(width: 68, alignment: .trailing)
                        TextField("http://127.0.0.1:9317", text: $editURL).controlSize(.small)
                    }
                    if server.kind == .codexLB {
                        HStack {
                            Text("Role:").font(.caption).frame(width: 68, alignment: .trailing)
                            Picker("", selection: $editRole) {
                                Text("Admin").tag("admin")
                                Text("Guest").tag("guest")
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .controlSize(.small)
                            .frame(width: 150)
                        }
                    }
                    HStack {
                        Text("Password:").font(.caption).frame(width: 68, alignment: .trailing)
                        SecureField("Leave blank to keep saved password", text: $editPassword).controlSize(.small)
                    }
                    if let editError {
                        Text(editError).font(.caption2).foregroundStyle(.red)
                    }
                    HStack {
                        Spacer()
                        Button("Save Changes") {
                            guard let normalized = normalizeServerURL(editURL) else {
                                editError = "Please enter a valid http(s) URL."
                                return
                            }
                            var updated = server
                            let trimmedName = editName.trimmingCharacters(in: .whitespacesAndNewlines)
                            updated.name = trimmedName.isEmpty ? server.kind.displayName : trimmedName
                            updated.baseURL = normalized
                            updated.loginRole = editRole
                            store.updateServerSource(updated, newPassword: editPassword.isEmpty ? nil : editPassword)
                            serverTestStatus.removeValue(forKey: server.id)
                            editingServerID = nil
                            editPassword = ""
                            editError = nil
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private func testNewServer() {
        testingNewServer = true
        newServerTestMessage = nil
        formError = nil
        let kind = newServerKind
        let rawURL = newServerURL
        let pw = newServerPassword.isEmpty ? nil : newServerPassword
        let role = newServerRole
        Task {
            defer { testingNewServer = false }
            do {
                let res = try await store.testServerConnection(kind: kind, rawURL: rawURL, password: pw, loginRole: role)
                newServerTestOK = true
                newServerTestMessage = "Connected: \(res.summary)"
            } catch SourceError.totpRequired {
                newServerTestOK = false
                newServerTestMessage = "Server reachable — 2FA TOTP code will be requested after connecting."
            } catch {
                newServerTestOK = false
                newServerTestMessage = error.localizedDescription
            }
        }
    }

    private func testExistingServer(_ server: PoolServerSourceConfig) {
        testingServerIDs.insert(server.id)
        let pw = (editingServerID == server.id && !editPassword.isEmpty) ? editPassword : nil
        let url = (editingServerID == server.id && !editURL.isEmpty) ? editURL : server.baseURL
        let role = (editingServerID == server.id) ? editRole : (server.loginRole ?? "admin")
        Task {
            defer { testingServerIDs.remove(server.id) }
            do {
                let res = try await store.testServerConnection(
                    kind: server.kind, rawURL: url, password: pw, loginRole: role, existingSourceID: server.id
                )
                serverTestStatus[server.id] = (true, res.summary)
            } catch SourceError.totpRequired {
                serverTestStatus[server.id] = (false, "2FA TOTP required — click Enter 2FA.")
                store.pendingTotpSource = server
            } catch {
                serverTestStatus[server.id] = (false, error.localizedDescription)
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

            Text("Visibility & Deduplication").font(.system(size: 13, weight: .bold))
            row("Duplicates:") {
                Toggle("Deduplicate overlapping Direct + Server accounts", isOn: $store.preferences.deduplicateAccounts)
            }
            let activeProviders = Array(NSOrderedSet(array: store.visibleAccounts.map(\.providerKind))) as? [ProviderKind] ?? []
            if !activeProviders.isEmpty {
                row("Providers:") {
                    HStack(spacing: 10) {
                        ForEach(activeProviders, id: \.self) { provider in
                            Toggle(provider.displayName, isOn: Binding(
                                get: { !store.preferences.hiddenMenuBarProviders.contains(provider.rawIdentifier) },
                                set: { shown in
                                    if shown { store.preferences.hiddenMenuBarProviders.remove(provider.rawIdentifier) }
                                    else { store.preferences.hiddenMenuBarProviders.insert(provider.rawIdentifier) }
                                }
                            ))
                        }
                    }
                }
            }
            let hiddenCount = store.preferences.hiddenMenuBarAccountIDs.count + store.preferences.hiddenMenuBarProviders.count
            if hiddenCount > 0 {
                row("Hidden:") {
                    Button("Show All Hidden in Menu Bar (\(hiddenCount))") {
                        store.resetHiddenMenuBarAccounts()
                    }
                    .controlSize(.small)
                }
            }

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
