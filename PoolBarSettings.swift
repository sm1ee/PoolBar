import AppKit
import ServiceManagement
import SwiftUI

struct PoolBarSettingsView: View {
    @ObservedObject var store: PoolBarStore
    let onStartDirectLogin: (ProviderKind) -> Void
    let onAutoDetectAll: () -> Void
    let onImportLocalCLI: () -> Void
    let onImportLegacyServers: () -> Void
    let onPromptTotp: (PoolServerSourceConfig) -> Void
    let onCheckUpdates: () -> Void

    @State private var selectedTab: SettingsTab = .sources
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var credentialBackend = PoolBarKeychain.backend
    @State private var credentialMigrationMessage: String?
    @State private var migratingCredentials = false

    // Smart Add Server form state
    @State private var showingAddServer = false
    @State private var newServerKind: PoolSourceKind = .easyCLIProxyAPI
    @State private var newServerName = ""
    @State private var newServerURL = "http://127.0.0.1:9317"
    @State private var newServerPassword = ""
    @State private var newServerRole = "admin"
    @State private var formError: String?
    @State private var newServerTestMessage: String?
    @State private var newServerTestOK = false
    @State private var newServerLocalNetworkBlocked = false
    @State private var testingNewServer = false
    @State private var detectingServer = false
    @State private var detectedInfo: DetectedServerInfo?

    // Edit server form state
    @State private var editingServerID: String?
    @State private var editName = ""
    @State private var editURL = ""
    @State private var editRole = "admin"
    @State private var editPassword = ""
    @State private var editError: String?
    @State private var savingServerID: String?
    @State private var serverTestStatus: [String: (ok: Bool, text: String)] = [:]
    @State private var testingServerIDs: Set<String> = []
    @State private var localNetworkBlockedServerIDs: Set<String> = []
    @State private var pendingRemoveDirect: DirectAccountRecord?

    // Agents tab (CLI command link + agent skill)
    @State private var skillReport = AgentSkillInstaller.report()
    @State private var selectedSkillAgents: Set<String> = {
        let report = AgentSkillInstaller.report()
        // Once the skill is installed, an agent without a link is one that the user left out.
        return Set(report.targets
            .filter { $0.state == .installed || $0.state == .outdated || ($0.detected && $0.state == .notInstalled && report.universal == .notInstalled) }
            .map(\.id))
    }()
    @State private var skillMessage: String?
    @State private var skillMessageIsError = false
    @State private var commandLink = AgentSkillInstaller.commandLink()
    @State private var skillAutoUpdate = AgentSkillInstaller.autoUpdateEnabled
    @State private var pendingRemoveServer: PoolServerSourceConfig?

    enum SettingsTab: String, CaseIterable, Identifiable {
        case sources = "Sources"
        case statusBar = "Status Bar"
        case agents = "Agents"
        case general = "General"
        var id: Self { self }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings section", selection: $selectedTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .labelsHidden()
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
                    case .agents:
                        agentsTab
                    case .general:
                        generalTab
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 580, height: 580)
        // A newer refresh outdates an earlier "✓", so that the row shows the current error.
        .onValueChange(of: store.fetchedAt) { _ in
            serverTestStatus = serverTestStatus.filter { !$0.value.ok || store.sourceHealth[$0.key]?.ok != false }
        }
        .alert("Remove Direct Account?", isPresented: Binding(
            get: { pendingRemoveDirect != nil },
            set: { if !$0 { pendingRemoveDirect = nil } }
        )) {
            Button("Remove", role: .destructive) {
                if let rec = pendingRemoveDirect {
                    store.removeDirectAccount(id: rec.id)
                }
                pendingRemoveDirect = nil
            }
            Button("Cancel", role: .cancel) { pendingRemoveDirect = nil }
        } message: {
            Text("This removes \(pendingRemoveDirect?.email ?? "this account") and its saved credentials from PoolBar.")
        }
        .alert("Remove Server?", isPresented: Binding(
            get: { pendingRemoveServer != nil },
            set: { if !$0 { pendingRemoveServer = nil } }
        )) {
            Button("Remove", role: .destructive) {
                if let srv = pendingRemoveServer {
                    if editingServerID == srv.id { editingServerID = nil }
                    localNetworkBlockedServerIDs.remove(srv.id)
                    serverTestStatus.removeValue(forKey: srv.id)
                    store.removeServerSource(id: srv.id)
                }
                pendingRemoveServer = nil
            }
            Button("Cancel", role: .cancel) { pendingRemoveServer = nil }
        } message: {
            Text("This removes \(pendingRemoveServer?.name ?? "this server") and its saved password from PoolBar.")
        }
    }

    // MARK: - Sources Tab

    @ViewBuilder
    private var sourcesTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Direct Accounts").font(.system(size: 13, weight: .bold))
                Spacer()
                Button("Auto-Detect") { onAutoDetectAll() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button("Import CLI") { onImportLocalCLI() }
                    .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    directLoginButton(.claude, label: "Claude")
                    directLoginButton(.codex, label: "Codex")
                    directLoginButton(.copilot, label: "Copilot")
                    directLoginButton(.kimi, label: "Kimi")
                    directLoginButton(.grok, label: "Grok")
                    directLoginButton(.antigravity, label: "Antigravity")
                }
                HStack(spacing: 6) {
                    directLoginButton(.opencode, label: "OpenCode")
                    directLoginButton(.devin, label: "Devin")
                    directLoginButton(.zcode, label: "Z.ai")
                    directLoginButton(.openrouter, label: "OpenRouter")
                    directLoginButton(.deepseek, label: "DeepSeek")
                }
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
                            Image(nsImage: providerIconImage(rec.provider, size: 15))
                                .frame(width: 16, height: 16)
                            Text(rec.provider.displayName)
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(rec.email)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if let note = rec.note, !note.isEmpty {
                                    Text(note)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                            Spacer()
                            Text(inferDirectAuthMethod(for: rec))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.secondary.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                            if let plan = rec.cachedPlan {
                                Text(plan)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Button("Remove") {
                                pendingRemoveDirect = rec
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
                Button("Import Existing") { onImportLegacyServers() }
                    .controlSize(.small)
                Button(showingAddServer ? "Cancel" : "+ Add Server") {
                    showingAddServer.toggle()
                    formError = nil
                    newServerTestMessage = nil
                    newServerLocalNetworkBlocked = false
                    detectedInfo = nil
                    if !showingAddServer {
                        newServerPassword = ""
                    }
                }
                .controlSize(.small)
            }

            if showingAddServer {
                addServerForm
            }

            if store.serverSources.isEmpty {
                Text("No load balancers or proxies added.")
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
                Text(newServerKind == .ccSwitch ? "Database:" : "URL:").frame(width: 72, alignment: .trailing)
                TextField(defaultServerURL(for: newServerKind), text: $newServerURL)
                    .onValueChange(of: newServerURL) { updatedURL in
                        if updatedURL != detectedInfo?.baseURL {
                            detectedInfo = nil
                            newServerLocalNetworkBlocked = false
                        }
                    }
                if !newServerKind.isReadOnlyGateway {
                    Button(detectingServer ? "Detecting…" : "Detect") {
                        detectNewServer()
                    }
                    .controlSize(.small)
                    .disabled(detectingServer || newServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            HStack {
                Text("Type:").frame(width: 72, alignment: .trailing)
                Picker("Type", selection: $newServerKind) {
                    Text("EasyCLIProxyAPI").tag(PoolSourceKind.easyCLIProxyAPI)
                    Text("codex-lb").tag(PoolSourceKind.codexLB)
                    Text("Sub2API (not tested)").tag(PoolSourceKind.sub2api)
                    ForEach(PoolSourceKind.allCases.filter(\.isReadOnlyGateway)) { kind in
                        Text(kind.displayName + " · Read only").tag(kind)
                    }
                }
                .labelsHidden()
                .disabled(detectingServer || testingNewServer)
                .onValueChange(of: newServerKind) { kind in
                    if kind == detectedInfo?.kind { return } // set by detection, not by hand
                    detectedInfo = nil
                    newServerPassword = ""
                    formError = nil
                    let defaults = PoolSourceKind.allCases.map { defaultServerURL(for: $0) }
                    if defaults.contains(newServerURL) || newServerURL.isEmpty || kind == .ccSwitch
                        || newServerURL.hasPrefix("/") || newServerURL.hasPrefix("~/") {
                        newServerURL = defaultServerURL(for: kind)
                    }
                    newServerTestMessage = nil
                    newServerLocalNetworkBlocked = false
                }
                if let info = detectedInfo {
                    Text(info.authRequired ? "Detected · Auth required" : "Detected · Open")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }
            HStack {
                Text("Name:").frame(width: 72, alignment: .trailing)
                TextField("Auto-named from host if left blank", text: $newServerName)
            }
            if newServerKind == .codexLB {
                HStack {
                    Text("Role:").frame(width: 72, alignment: .trailing)
                    Picker("Role", selection: $newServerRole) {
                        Text("Admin").tag("admin")
                        Text("Guest").tag("guest")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 160)
                }
            }
            if let hint = newServerKind.gatewayHint {
                Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if newServerKind.usesCredentialField && detectedInfo?.authRequired != false {
                HStack {
                    Text(newServerKind.credentialLabel).frame(width: 72, alignment: .trailing)
                    SecureField(newServerKind.credentialHint, text: $newServerPassword)
                }
            }
            if let formError {
                Text(formError).font(.caption).foregroundStyle(.red)
            }
            if let msg = newServerTestMessage {
                Text(msg).font(.caption).foregroundStyle(newServerTestOK ? .green : .orange)
            }
            if newServerLocalNetworkBlocked {
                Button("Open Local Network Settings…") {
                    triggerLocalNetworkPermissionPrompt(servers: store.serverSources.map(\.baseURL))
                            NSWorkspace.shared.open(localNetworkPrivacySettingsURL)
                }
                .buttonStyle(.link)
                .font(.caption2)
            }
            HStack {
                Button(testingNewServer ? "Testing…" : "Test Connection") {
                    testNewServer()
                }
                .disabled(testingNewServer || newServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                Button("Connect") {
                    connectNewServerSmart()
                }
                .disabled(detectingServer || testingNewServer || newServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func detectNewServer() {
        detectingServer = true
        formError = nil
        newServerTestMessage = nil
        newServerLocalNetworkBlocked = false
        let raw = newServerURL
        Task {
            defer { detectingServer = false }
            if let info = await store.probeServer(rawURL: raw, kind: newServerKind) {
                detectedInfo = info
                newServerKind = info.kind
                newServerURL = info.baseURL
                if newServerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    newServerName = info.suggestedName
                }
                let ver = info.version.map { " v\($0)" } ?? ""
                newServerTestOK = true
                newServerTestMessage = "Detected \(info.kind.displayName)\(ver)" + (info.authRequired ? " (password required)" : " (no password required)")
            } else {
                detectedInfo = nil
                newServerTestOK = false
                newServerTestMessage = "Could not auto-detect server type — choose Type manually or check the URL."
            }
        }
    }

    private func connectNewServerSmart() {
        formError = nil
        if newServerKind.isReadOnlyGateway || detectedInfo != nil {
            commitNewServer(kind: newServerKind, name: newServerName, url: newServerURL)
            return
        }
        detectingServer = true
        let raw = newServerURL
        Task {
            defer { detectingServer = false }
            let found = await store.probeServer(rawURL: raw, kind: newServerKind)
            guard showingAddServer else { return } // Cancel was pressed during the check
            if let info = found {
                detectedInfo = info
                newServerKind = info.kind
                newServerURL = info.baseURL
                let finalName = newServerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? info.suggestedName : newServerName
                commitNewServer(kind: info.kind, name: finalName, url: info.baseURL)
            } else {
                commitNewServer(kind: newServerKind, name: newServerName, url: raw)
            }
        }
    }

    private func commitNewServer(kind: PoolSourceKind, name: String, url: String) {
        guard let normalized = kind.normalizedEndpoint(url) else {
            formError = kind.gatewayHint ?? "Please enter a valid http(s) URL."
            return
        }
        if store.serverSources.contains(where: { $0.kind == kind && kind.isSameServer($0.baseURL, normalized) }) {
            formError = "This \(kind.displayName) server URL is already added."
            return
        }
        do {
            try store.addServerSource(
                kind: kind,
                name: name,
                rawURL: url,
                password: newServerPassword.isEmpty ? nil : newServerPassword,
                loginRole: newServerRole
            )
            newServerName = ""
            newServerPassword = ""
            newServerURL = defaultServerURL(for: kind)
            formError = nil
            newServerTestMessage = nil
            newServerLocalNetworkBlocked = false
            detectedInfo = nil
            showingAddServer = false
        } catch {
            formError = error.localizedDescription
        }
    }

    @ViewBuilder
    private func serverRow(_ server: PoolServerSourceConfig) -> some View {
        let health = store.sourceHealth[server.id]
        let isEditing = editingServerID == server.id
        let needsTotp = store.pendingTotpSource?.id == server.id

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(!server.enabled ? Color.gray : (health?.ok == true ? Color.green : Color.orange))
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(server.name)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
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
                    Text(server.baseURL)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if testingServerIDs.contains(server.id) {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("Testing connection…").font(.caption2).foregroundStyle(.secondary)
                        }
                    } else if savingServerID == server.id {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("Signing in…").font(.caption2).foregroundStyle(.secondary)
                        }
                    } else if let test = serverTestStatus[server.id] {
                        Text(test.text)
                            .font(.caption2)
                            .foregroundStyle(test.ok ? .green : .red)
                            .lineLimit(3)
                    } else if let err = health?.error {
                        Text(err).font(.caption2).foregroundStyle(.orange).lineLimit(3)
                    } else if server.kind.isReadOnlyGateway, let health, health.ok {
                        Text(health.summary).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if health?.localNetworkBlocked == true || (health?.ok != true && localNetworkBlockedServerIDs.contains(server.id)) {
                        Button("Open Local Network Settings…") {
                            triggerLocalNetworkPermissionPrompt(servers: store.serverSources.map(\.baseURL))
                            NSWorkspace.shared.open(localNetworkPrivacySettingsURL)
                        }
                        .buttonStyle(.link)
                        .font(.caption2)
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

                Toggle("Use \(server.name)", isOn: Binding(
                    get: { server.enabled },
                    set: { enabled in
                        store.setServerEnabled(id: server.id, enabled: enabled)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)

                Button("Remove") {
                    pendingRemoveServer = server
                }
                .controlSize(.small)
            }

            if isEditing {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Name:").font(.caption).frame(width: 68, alignment: .trailing)
                        TextField("Server name", text: $editName)
                            .controlSize(.small)
                            .onSubmit { saveEditedServer(server) }
                    }
                    HStack {
                        Text(server.kind == .ccSwitch ? "Database:" : "URL:").font(.caption).frame(width: 68, alignment: .trailing)
                        TextField(defaultServerURL(for: server.kind), text: $editURL)
                            .controlSize(.small)
                            .onSubmit { saveEditedServer(server) }
                    }
                    if server.kind == .codexLB {
                        HStack {
                            Text("Role:").font(.caption).frame(width: 68, alignment: .trailing)
                            Picker("Role", selection: $editRole) {
                                Text("Admin").tag("admin")
                                Text("Guest").tag("guest")
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .controlSize(.small)
                            .frame(width: 150)
                        }
                    }
                    if server.kind.usesCredentialField {
                        HStack {
                            Text(server.kind.credentialLabel).font(.caption).frame(width: 68, alignment: .trailing)
                            SecureField("Leave blank to keep the saved credential", text: $editPassword)
                                .controlSize(.small)
                                .onSubmit { saveEditedServer(server) }
                        }
                    }
                    if let editError {
                        Text(editError).font(.caption2).foregroundStyle(.red)
                    }
                    HStack {
                        if savingServerID == server.id {
                            ProgressView().controlSize(.small)
                            Text("Verifying login…").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(savingServerID == server.id ? "Signing in…" : "Save & Connect") {
                            saveEditedServer(server)
                        }
                        .controlSize(.small)
                        .disabled(savingServerID == server.id)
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
        newServerLocalNetworkBlocked = false
        formError = nil
        let pw = newServerPassword.isEmpty ? nil : newServerPassword
        let role = newServerRole
        Task {
            defer { testingNewServer = false }
            var kind = newServerKind
            var rawURL = newServerURL
            if !kind.isReadOnlyGateway, detectedInfo == nil, let info = await store.probeServer(rawURL: rawURL, kind: kind) {
                detectedInfo = info
                kind = info.kind
                rawURL = info.baseURL
                newServerURL = rawURL
                newServerKind = info.kind
            }
            do {
                let res = try await store.testServerConnection(kind: kind, rawURL: rawURL, password: pw, loginRole: role)
                newServerTestOK = true
                newServerLocalNetworkBlocked = false
                newServerTestMessage = "Connected: \(res.summary)"
            } catch SourceError.totpRequired {
                newServerTestOK = false
                newServerLocalNetworkBlocked = false
                newServerTestMessage = "Server reachable — 2FA TOTP code will be requested after connecting."
            } catch {
                newServerTestOK = false
                newServerLocalNetworkBlocked = isLocalNetworkBlockedError(error)
                newServerTestMessage = error.localizedDescription
            }
        }
    }

    private func saveEditedServer(_ server: PoolServerSourceConfig) {
        guard let normalized = server.kind.normalizedEndpoint(editURL) else {
            editError = server.kind.gatewayHint ?? "Please enter a valid http(s) URL."
            return
        }
        var updated = server
        let trimmedName = editName.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.name = trimmedName.isEmpty ? server.kind.displayName : trimmedName
        updated.baseURL = normalized
        updated.loginRole = editRole
        let newPw = editPassword.isEmpty ? nil : editPassword

        savingServerID = server.id
        editError = nil
        serverTestStatus.removeValue(forKey: server.id)
        // The form can belong to another server when the answer comes.
        func closeForm() {
            guard editingServerID == server.id else { return }
            editingServerID = nil
            editPassword = ""
            editError = nil
        }
        Task {
            defer { if savingServerID == server.id { savingServerID = nil } }
            do {
                let res = try await store.saveAndVerifyServerSource(updated, newPassword: newPw)
                localNetworkBlockedServerIDs.remove(server.id)
                serverTestStatus[server.id] = (true, "✓ Connected: \(res.summary)")
                closeForm()
            } catch SourceError.totpRequired {
                store.pendingTotpSource = updated
                closeForm()
            } catch {
                let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
                let msg = "✗ \(error.localizedDescription) (\(stamp))"
                if isLocalNetworkBlockedError(error) { localNetworkBlockedServerIDs.insert(server.id) }
                if editingServerID == server.id { editError = msg }
                serverTestStatus[server.id] = (false, msg)
            }
        }
    }

    private func testExistingServer(_ server: PoolServerSourceConfig) {
        testingServerIDs.insert(server.id)
        serverTestStatus.removeValue(forKey: server.id)
        let pw = (editingServerID == server.id && !editPassword.isEmpty) ? editPassword : nil
        let url = (editingServerID == server.id && !editURL.isEmpty) ? editURL : server.baseURL
        let role = (editingServerID == server.id) ? editRole : (server.loginRole ?? "admin")
        Task {
            defer { testingServerIDs.remove(server.id) }
            let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
            do {
                let res = try await store.testServerConnection(
                    kind: server.kind, rawURL: url, password: pw, loginRole: role, existingSourceID: server.id
                )
                localNetworkBlockedServerIDs.remove(server.id)
                serverTestStatus[server.id] = (true, "✓ \(res.summary) (\(stamp))")
            } catch SourceError.totpRequired {
                store.pendingTotpSource = server
            } catch {
                if isLocalNetworkBlockedError(error) { localNetworkBlockedServerIDs.insert(server.id) }
                serverTestStatus[server.id] = (false, "✗ \(error.localizedDescription) (\(stamp))")
            }
        }
    }

    // MARK: - Status Bar Tab

    @ViewBuilder
    private var statusBarTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Quick Presets").font(.system(size: 13, weight: .bold))
                Spacer()
                HStack(spacing: 6) {
                    ForEach(PoolDisplayPreset.allCases) { preset in
                        Button(preset.rawValue) { store.applyPreset(preset) }
                            .controlSize(.small)
                    }
                }
            }

            Divider()

            Text("Menu Bar").font(.system(size: 13, weight: .bold))
            row("Display:") {
                Toggle("Usage meter", isOn: $store.preferences.showMeter)
                Toggle("Sparkline", isOn: $store.preferences.showSparkline)
            }
            pickerRow("Style:", MeterStyle.allCases, $store.preferences.meterRaw)
            pickerRow("Colors:", MeterColors.allCases, $store.preferences.colorsRaw)
            row("Windows:") {
                Toggle("5h", isOn: $store.preferences.showFiveHours)
                Toggle("Weekly", isOn: $store.preferences.showWeekly)
                Toggle("Fable / Mythos", isOn: $store.preferences.showFable)
            }
            pickerRow("Chart:", UsageChartStyle.allCases, $store.preferences.chartRaw)
            pickerRow("Sort:", AccountSort.allCases, $store.preferences.sortRaw)

            Divider()

            Text("Visibility & Deduplication").font(.system(size: 13, weight: .bold))
            row("Duplicates:") {
                Toggle("Deduplicate overlapping Direct + Server accounts", isOn: $store.preferences.deduplicateAccounts)
            }
            let activeProviders = Array(NSOrderedSet(array: store.visibleAccounts.map(\.providerKind))) as? [ProviderKind] ?? []
            if !activeProviders.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Text("Providers:").frame(width: 96, alignment: .trailing).padding(.top, 2)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), alignment: .leading)], alignment: .leading, spacing: 6) {
                        ForEach(activeProviders, id: \.self) { provider in
                            Toggle(isOn: Binding(
                                get: { !store.preferences.hiddenMenuBarProviders.contains(provider.rawIdentifier) },
                                set: { shown in
                                    if shown { store.preferences.hiddenMenuBarProviders.remove(provider.rawIdentifier) }
                                    else { store.preferences.hiddenMenuBarProviders.insert(provider.rawIdentifier) }
                                }
                            )) {
                                HStack(spacing: 4) {
                                    Image(nsImage: providerIconImage(provider, size: 12))
                                        .frame(width: 13, height: 13)
                                    Text(provider.displayName).lineLimit(1)
                                }
                            }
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
            pickerRow("Theme:", PoolTheme.allCases, $store.preferences.themeRaw)
            row("Brightness:") {
                Slider(value: $store.preferences.brightness, in: 0.3...2)
                    .accessibilityLabel("Brightness")
                    .frame(width: 165)
                    .disabled(store.preferences.colors == .mono)
                Text("\(Int((store.preferences.brightness * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .trailing)
                Button("Reset") { store.preferences.brightness = 1 }
                    .disabled(store.preferences.colors == .mono)
            }
            pickerRow("Cards:", CardDensity.allCases, $store.preferences.cardDensityRaw)
            row("Menu:") {
                Toggle("Show usage summary", isOn: $store.preferences.showUsage)
                Toggle("Needs attention only", isOn: $store.preferences.attentionOnly)
            }
            pickerRow("Usage period:", UsagePeriod.allCases, $store.preferences.periodRaw)
        }
    }

    // MARK: - General Tab

    @ViewBuilder
    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("General").font(.system(size: 13, weight: .bold))
            row("") {
                Toggle("Launch PoolBar at login", isOn: $loginEnabled)
                    .onValueChange(of: loginEnabled) { enabled in
                        let current = SMAppService.mainApp.status == .enabled
                        guard enabled != current else { return }
                        do {
                            if enabled { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                            loginError = SMAppService.mainApp.status == .requiresApproval
                                ? "Approve in System Settings → Login Items." : nil
                        } catch {
                            loginEnabled = SMAppService.mainApp.status == .enabled
                            loginError = error.localizedDescription
                        }
                    }
            }
            if let loginError {
                row("") { Text(loginError).font(.caption).foregroundStyle(.secondary) }
            }
            row("Shortcut:") { Toggle("Open menu with ⌥⌘P", isOn: $store.preferences.shortcut) }
            row("Notifications:") { Toggle("Quota, reset credit, and outage alerts", isOn: $store.preferences.alerts) }
            row("Local usage:") {
                Toggle("Scan local Claude / Codex CLI logs when no server is connected", isOn: $store.preferences.localUsageScan)
            }
            row("Status check:") {
                Toggle("Monitor Claude / OpenAI / GitHub service status pages", isOn: $store.preferences.providerStatusAlerts)
            }
            row("Credentials:") {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Credentials", selection: $credentialBackend) {
                        ForEach(CredentialStorageBackend.allCases) { backend in
                            Text(backend.displayName).tag(backend)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(migratingCredentials)
                    .onValueChange(of: credentialBackend) { backend in
                        migrateCredentialStorage(to: backend)
                    }
                    Text(credentialBackend.detailText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if migratingCredentials {
                        Text("Migrating credentials…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let credentialMigrationMessage {
                        Text(credentialMigrationMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            row("Updates:") {
                Button("Check for Updates…") { onCheckUpdates() }
            }
        }
    }

    private var agentsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Command Line").font(.system(size: 13, weight: .bold))
            Text("`poolbar status --json` reads the same quotas as the menu bar, for terminals and coding agents. It never prints tokens, API keys, or passwords.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Image(systemName: commandLink != nil ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(commandLink != nil ? Color.green : Color.secondary)
                Text(commandLink.map { "Installed at \(AgentSkillInstaller.displayPath($0, home: AgentSkillInstaller.defaultHome))" }
                    ?? "The poolbar command is not on your PATH yet")
                Spacer(minLength: 0)
                Button(commandLink != nil ? "Reinstall" : "Install Command") { installCommandLink() }
            }

            Divider().padding(.vertical, 4)

            HStack {
                Text("Agent Skill").font(.system(size: 13, weight: .bold))
                Spacer()
                Text(skillStateText)
                    .font(.caption)
                    .foregroundStyle(skillReport.universal == .outdated ? Color.orange : Color.secondary)
            }
            Text("Teaches coding agents to check quotas with the poolbar command before long or expensive runs.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: skillReport.universal == .notInstalled ? "circle" : "checkmark.circle.fill")
                        .foregroundStyle(skillReport.universal == .notInstalled ? Color.secondary : (skillReport.universal == .outdated ? Color.orange : Color.green))
                    Text("Universal — ~/.agents/skills/poolbar")
                    Text("always included").font(.caption2).foregroundStyle(.tertiary)
                }
                Text("Read directly by \(AgentSkillInstaller.universalAgentNames.joined(separator: ", ")).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 20)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Also link into:").font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(skillReport.targets) { status in
                    Toggle(isOn: Binding(
                        get: { selectedSkillAgents.contains(status.id) },
                        set: { on in
                            if on { selectedSkillAgents.insert(status.id) } else { selectedSkillAgents.remove(status.id) }
                        }
                    )) {
                        HStack(spacing: 5) {
                            Text(status.target.name)
                            skillTargetBadge(status)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .disabled(status.state == .foreign)
                    .help(AgentSkillInstaller.displayPath(
                        AgentSkillInstaller.linkLocation(for: status.target, home: AgentSkillInstaller.defaultHome),
                        home: AgentSkillInstaller.defaultHome
                    ))
                }
            }

            HStack(spacing: 8) {
                Button(skillInstallButtonTitle) { installSkill() }
                Button("Remove") { removeSkill() }
                    .disabled(skillReport.universal == .notInstalled && !skillReport.targets.contains { $0.state == .installed || $0.state == .outdated })
                Spacer()
            }
            Toggle("Update the installed skill when PoolBar updates", isOn: Binding(
                get: { skillAutoUpdate },
                set: { on in
                    skillAutoUpdate = on
                    AgentSkillInstaller.autoUpdateEnabled = on
                }
            ))
            .toggleStyle(.checkbox)
            .font(.caption)
            .help("Refreshes copies that are already installed. PoolBar never installs the skill on its own.")
            if let skillMessage {
                Text(skillMessage)
                    .font(.caption)
                    .foregroundStyle(skillMessageIsError ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            Divider().padding(.vertical, 4)

            Text("Prefer a package manager? The same skill installs from GitHub with:")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(AgentSkillInstaller.npxInstallCommand)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AgentSkillInstaller.npxInstallCommand, forType: .string)
                }
                .controlSize(.small)
            }
        }
        .onAppear { reloadAgentsTab() }
    }

    private var skillStateText: String {
        let installed = skillReport.installedVersion.map { "v\($0)" }
        let bundled = skillReport.bundledVersion.map { "v\($0)" }
        switch skillReport.universal {
        case .notInstalled: return "Not installed"
        case .installed: return installed.map { "Installed · \($0)" } ?? "Installed"
        case .outdated:
            if let installed, let bundled { return "Update available · \(installed) → \(bundled)" }
            return "Update available"
        case .foreign: return "Blocked by another \"poolbar\" skill"
        }
    }

    private var skillInstallButtonTitle: String {
        switch skillReport.universal {
        case .notInstalled, .foreign: return "Install Skill"
        case .outdated: return "Update Skill"
        case .installed: return "Save Links"
        }
    }

    @ViewBuilder
    private func skillTargetBadge(_ status: AgentSkillTargetStatus) -> some View {
        switch status.state {
        case .installed:
            Text("linked").font(.caption2).foregroundStyle(.green)
        case .outdated:
            Text("update").font(.caption2).foregroundStyle(.orange)
        case .foreign:
            Text("other skill").font(.caption2).foregroundStyle(.red)
        case .notInstalled:
            if !status.detected {
                Text("not found").font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    private func reloadAgentsTab() {
        skillReport = AgentSkillInstaller.report()
        commandLink = AgentSkillInstaller.commandLink()
    }

    private func installSkill() {
        let selected = AgentSkillInstaller.linkTargets.filter { selectedSkillAgents.contains($0.id) }
        do {
            // An up-to-date install only needs its links changed; leave the universal copy alone.
            var lines = try AgentSkillInstaller.install(targets: selected, refreshUniversal: skillReport.universal != .installed)
            for status in skillReport.targets where !selectedSkillAgents.contains(status.id)
                && (status.state == .installed || status.state == .outdated) {
                if AgentSkillInstaller.removeLink(for: status.target) { lines.append("Unlinked \(status.target.name)") }
            }
            skillMessage = lines.joined(separator: "\n")
            skillMessageIsError = false
        } catch {
            skillMessage = error.localizedDescription
            skillMessageIsError = true
        }
        reloadAgentsTab()
    }

    private func removeSkill() {
        skillMessage = AgentSkillInstaller.uninstall().joined(separator: "\n")
        skillMessageIsError = false
        reloadAgentsTab()
    }

    private func installCommandLink() {
        do {
            let link = try AgentSkillInstaller.installCommandLink()
            let shellPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
            let onPath = shellPath.split(separator: ":").contains { String($0) == link.deletingLastPathComponent().path }
            skillMessage = "Linked \(AgentSkillInstaller.displayPath(link, home: AgentSkillInstaller.defaultHome))"
                + (onPath ? "" : ". If your shell can't find it, add ~/.local/bin to PATH.")
            skillMessageIsError = false
        } catch {
            skillMessage = error.localizedDescription
            skillMessageIsError = true
        }
        reloadAgentsTab()
    }

    private func migrateCredentialStorage(to backend: CredentialStorageBackend) {
        guard !migratingCredentials, backend != PoolBarKeychain.backend else { return }
        migratingCredentials = true
        credentialMigrationMessage = nil
        Task { @MainActor in
            let result = PoolBarKeychain.migrate(to: backend)
            migratingCredentials = false
            credentialMigrationMessage = result.message
            if !result.success {
                credentialBackend = PoolBarKeychain.backend
            }
        }
    }

    private func directLoginButton(_ provider: ProviderKind, label: String) -> some View {
        Button {
            onStartDirectLogin(provider)
        } label: {
            HStack(spacing: 4) {
                Image(nsImage: providerIconImage(provider, size: 12))
                    .frame(width: 12, height: 12)
                Text("+ \(label)")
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

    private func pickerRow<Value: RawRepresentable & Hashable>(_ title: String, _ values: [Value], _ selection: Binding<String>) -> some View where Value.RawValue == String {
        row(title) {
            Picker(title, selection: selection) {
                ForEach(values, id: \.self) { value in Text(value.rawValue).tag(value.rawValue) }
            }.labelsHidden().fixedSize()
        }
    }
}

private extension View {
    @ViewBuilder
    func onValueChange<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(macOS 14.0, *) {
            onChange(of: value) { _, newValue in action(newValue) }
        } else {
            onChange(of: value, perform: action)
        }
    }
}

private func defaultServerURL(for kind: PoolSourceKind) -> String {
    switch kind {
    case .codexLB: return "http://127.0.0.1:2455"
    case .sub2api: return "http://127.0.0.1:8080"
    case .ccSwitch: return "~/.cc-switch/cc-switch.db"
    case .omniRoute, .nineRouter: return "http://127.0.0.1:20128"
    case .liteLLM: return "http://127.0.0.1:4000"
    case .openCodex: return "http://127.0.0.1:10100"
    default: return "http://127.0.0.1:9317"
    }
}

private extension PoolSourceKind {
    var usesCredentialField: Bool { !isReadOnlyGateway || requiresGatewayKey }

    var credentialLabel: String {
        if self == .sub2api { return "Admin Key:" }
        return requiresGatewayKey ? "API Key:" : "Password:"
    }

    var credentialHint: String {
        switch self {
        case .sub2api: return "Sub2API admin API key (x-api-key)"
        case .omniRoute: return "OmniRoute key with usage or quota access"
        case .liteLLM: return "LiteLLM virtual key"
        case .openCodex: return "opencodex management API token"
        default: return "Dashboard password (optional if open)"
        }
    }

    var gatewayHint: String? {
        switch self {
        case .ccSwitch: return "Auto-Detect checks the default local database. Provider and model reports use retained proxy requests only."
        case .nineRouter: return "Account, provider, model and chart data require direct read access to usage stats without dashboard login."
        case .omniRoute: return "Allow Usage Command exposes quotas. Key statistics require QUOTA_SELF_PANEL and self:usage. Use HTTPS outside localhost."
        case .liteLLM: return "Virtual key budgets and optional model spend by UTC date. Use the proxy root URL and HTTPS outside localhost."
        case .openCodex: return "Cached account quotas, usage and charts. Use the management URL and HTTPS outside localhost."
        default: return nil
        }
    }
}
