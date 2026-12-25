import SwiftUI

struct AddServiceView: View {
    @Environment(\.dismiss) private var dismiss

    let existing: Service?
    /// When set from the menu, we lock the service type and show its tailored form.
    let presetType: ServiceType?
    var onSave: (Service) -> Void

    @State private var name: String
    @State private var host: String
    @State private var port: String
    @State private var scheme: ServiceScheme
    @State private var group: String
    @State private var apiKey: String
    @State private var username: String
    @State private var password: String
    @State private var customIcon: String
    @State private var showIconPicker = false
    @State private var showValidationError = false
    @State private var isSanitizing = false
    @State private var checkInterval: Double
    @State private var notificationsEnabled: Bool
    @State private var allowSelfSignedCert: Bool
    @State private var customPingPath: String
    @State private var latencyDegradedMs: String
    @State private var failoverHost: String
    /// Empty/nil means "same as the primary address".
    @State private var failoverPort: String
    @State private var failoverScheme: ServiceScheme?
    @State private var failoverAllowSelfSignedCert: Bool
    @State private var homeNetworkOnly: Bool
    @State private var homeNetwork: String

    private static let intervalOptions: [(label: String, value: Double)] = [
        ("Default (global)", 0),
        ("5 seconds",   5),
        ("10 seconds",  10),
        ("15 seconds",  15),
        ("30 seconds",  30),
        ("45 seconds",  45),
        ("1 minute",    60),
        ("90 seconds",  90),
        ("2 minutes",   120),
        ("3 minutes",   180),
        ("5 minutes",   300),
        ("10 minutes",  600),
        ("15 minutes",  900),
        ("30 minutes",  1800),
        ("1 hour",      3600),
    ]

    init(existing: Service? = nil, serviceType: ServiceType? = nil,
         prefilledHost: String = "", prefilledPort: Int = 0,
         onSave: @escaping (Service) -> Void) {
        self.existing    = existing
        self.presetType  = existing == nil ? serviceType : nil
        self.onSave      = onSave
        let preset       = existing == nil ? serviceType : nil
        _name            = State(initialValue: existing?.name ?? preset?.displayName ?? "")
        _host            = State(initialValue: existing?.host ?? prefilledHost)
        let presetPort   = preset?.isCloudService == true ? 0 : (preset?.defaultPort ?? 0)
        let effectivePort = prefilledPort > 0 ? prefilledPort : presetPort
        _port            = State(initialValue: existing.map { String($0.port) } ?? (effectivePort > 0 ? String(effectivePort) : ""))
        _scheme          = State(initialValue: existing?.scheme ?? preset?.defaultScheme ?? .http)
        _group           = State(initialValue: existing?.group ?? "")
        _apiKey          = State(initialValue: existing?.apiKey ?? "")
        _username        = State(initialValue: existing?.username ?? "")
        _password        = State(initialValue: existing?.password ?? "")
        _checkInterval   = State(initialValue: existing?.checkInterval ?? 0)
        _notificationsEnabled = State(initialValue: existing?.notificationsEnabled ?? true)
        _allowSelfSignedCert  = State(initialValue: existing?.allowSelfSignedCert ?? false)
        _customPingPath       = State(initialValue: existing?.customPingPath ?? "")
        _latencyDegradedMs    = State(initialValue: existing?.latencyDegradedMs.map { String(Int($0)) } ?? "")
        _failoverHost         = State(initialValue: existing?.failoverHost ?? "")
        let second            = existing?.atSecondAddress
        _failoverPort         = State(initialValue: second.flatMap { $0.port == existing?.port ? nil : String($0.port) } ?? "")
        _failoverScheme       = State(initialValue: second.flatMap { $0.scheme == existing?.scheme ? nil : $0.scheme })
        _failoverAllowSelfSignedCert = State(initialValue: second?.allowSelfSignedCert ?? false)
        _homeNetworkOnly      = State(initialValue: existing?.homeNetworkOnly ?? false)
        _homeNetwork          = State(initialValue: existing?.homeNetwork ?? "")
        _customIcon           = State(initialValue: existing?.customIcon ?? existing.map { $0.serviceType.icon } ?? serviceType?.icon ?? "server.rack")
    }

    private var isEditing: Bool { existing != nil }

    /// The effective service type: locked to presetType when adding, otherwise auto-detected from name.
    private var effectiveType: ServiceType {
        if let preset = presetType { return preset }
        if let existing { return existing.serviceType }
        return ServiceType.detect(from: name)
    }

    private var isCloudService: Bool { effectiveType.isCloudService }

    var body: some View {
        NavigationStack {
            Form {
                if isCloudService {
                    cloudServiceForm
                } else {
                    selfHostedForm
                }
            }
            .navigationTitle(isEditing ? "Edit \(effectiveType.displayName)" : "Add \(presetType?.displayName ?? "Service")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isEditing ? "Save" : "Add") { submit() }
                        .disabled(!isValid)
                }
            }
            .alert("Invalid Input", isPresented: $showValidationError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(isCloudService
                     ? "Please enter a name."
                     : "Please enter a valid host and port number.")
            }
        }
    }

    // MARK: - Cloud service form (GitHub, Claude, Copilot...)

    private var iconPickerRow: some View {
        Button {
            showIconPicker = true
        } label: {
            HStack {
                Text("Icon")
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: customIcon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .sheet(isPresented: $showIconPicker) {
            IconPickerView(selectedIcon: $customIcon)
        }
    }

    @ViewBuilder
    private var cloudServiceForm: some View {
        Section {
            TextField("Name", text: $name)
                .textInputAutocapitalization(.words)
            iconPickerRow
            TextField("Group (optional)", text: $group)
                .textInputAutocapitalization(.words)
        } header: {
            Text("Service")
        } footer: {
            Text("\(effectiveType.displayName) is a cloud service. No host or port required.")
        }

        Section {
            if effectiveType.authMode == .tokenWithRepo {
                TextField(effectiveType.usernameLabel, text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            SecureField(effectiveType.apiKeyLabel, text: $apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("Authentication")
        } footer: {
            if let hint = effectiveType.apiKeyHint {
                Text(hint)
            }
        }

        Section {
            Picker("Refresh interval", selection: $checkInterval) {
                ForEach(Self.intervalOptions, id: \.value) { opt in
                    Text(opt.label).tag(opt.value)
                }
            }
            .pickerStyle(.menu)
            Toggle("Notifications", isOn: $notificationsEnabled)
        } header: {
            Text("Options")
        }
    }

    // MARK: - Self-hosted service form

    @ViewBuilder
    private var selfHostedForm: some View {
        Section("Service Details") {
            TextField("Name (e.g. Glances)", text: $name)
                .textInputAutocapitalization(.words)
            iconPickerRow

            Picker("Scheme", selection: $scheme) {
                ForEach(ServiceScheme.allCases, id: \.self) { s in
                    Text(s.label).tag(s)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: scheme) { _, new in
                if port.isEmpty && new.defaultPort > 0 { port = String(new.defaultPort) }
            }

            TextField("Host or IP address", text: $host)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .onChange(of: host) { _, newValue in
                    guard !isSanitizing else { return }
                    isSanitizing = true
                    sanitizeHost(newValue)
                    isSanitizing = false
                }

            TextField("Port", text: $port)
                .keyboardType(.numberPad)

            TextField("Group (optional)", text: $group)
                .textInputAutocapitalization(.words)

            Picker("Refresh interval", selection: $checkInterval) {
                ForEach(Self.intervalOptions, id: \.value) { opt in
                    Text(opt.label).tag(opt.value)
                }
            }
            .pickerStyle(.menu)

            Toggle("Notifications", isOn: $notificationsEnabled)
        }

        authSection
            .onChange(of: effectiveType) { oldType, newType in
                guard oldType != newType else { return }
                apiKey   = ""
                username = ""
                password = ""
            }

        Section {
            // TCP-only services don't have an HTTP path concept; only show the field
            // when the scheme is HTTP/HTTPS.
            if scheme.isHTTP {
                TextField("/health", text: $customPingPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
            }
            TextField("Degraded above (ms, optional)", text: $latencyDegradedMs)
                .keyboardType(.numberPad)
        } header: {
            Text("Advanced")
        } footer: {
            if scheme.isHTTP {
                Text("Custom ping path (e.g. \"/health\") overrides the integration default. Latency threshold marks the service as degraded when responses exceed this value.")
            } else {
                Text("Latency threshold marks the service as degraded when responses exceed this value.")
            }
        }

        Section {
            TextField("Host or IP address (optional)", text: $failoverHost)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .onChange(of: failoverHost) { _, newValue in
                    let parts = HostParts(newValue)
                    if let s = parts.scheme, s.isHTTP == scheme.isHTTP { failoverScheme = s }
                    if let p = parts.port, failoverPort.isEmpty { failoverPort = String(p) }
                    if parts.host != newValue { failoverHost = parts.host }
                }
            if hasSecondAddress {
                TextField(port.isEmpty ? "Port" : "Port (\(port) if empty)", text: $failoverPort)
                    .keyboardType(.numberPad)
                if scheme.isHTTP {
                    Picker("Scheme", selection: $failoverScheme) {
                        Text("Same (\(scheme.label))").tag(ServiceScheme?.none)
                        Text("HTTP").tag(ServiceScheme?.some(.http))
                        Text("HTTPS").tag(ServiceScheme?.some(.https))
                    }
                    if secondScheme == .https {
                        Toggle("Allow self-signed certificate", isOn: $failoverAllowSelfSignedCert)
                    }
                }
            }
        } header: {
            Text("Second address")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Tried when the first address can't be reached, for example a public or VPN address. Your login or API key is sent there too.")
                if hasSecondAddress, secondScheme == .http, HostKind(host: failoverHost) != .local {
                    Label("HTTP sends your login unencrypted, unless a VPN protects the connection. Use HTTPS for a public address.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }

        Section {
            Toggle("Only on my home network", isOn: $homeNetworkOnly)
        } footer: {
            Text("Pauses this service when you are away instead of reporting it as offline. Private IP addresses, and names that lead to one, are recognized without this.")
        }

        if scheme == .https {
            Section {
                Toggle("Allow self-signed certificate", isOn: $allowSelfSignedCert)
            } footer: {
                Text("Trusts invalid TLS certs for this host only. Use for homelab services with self-issued certs. Off by default.")
            }
        }

        Section {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)
                Text(effectiveType == .generic
                     ? "HSM will monitor HTTP status and response time."
                     : "Detected as \(effectiveType.displayName). HSM will fetch live metrics from its API.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Auth section (self-hosted only)

    @ViewBuilder
    private var authSection: some View {
        switch effectiveType.authMode {
        case .tokenWithRepo:
            Section {
                TextField(effectiveType.usernameLabel, text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField(effectiveType.apiKeyLabel, text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Authentication")
            } footer: {
                if let hint = effectiveType.apiKeyHint { Text(hint) }
            }

        case .token:
            Section {
                SecureField(effectiveType.apiKeyLabel, text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Authentication")
            } footer: {
                if let hint = effectiveType.apiKeyHint { Text(hint) }
            }

        case .credentials:
            Section {
                TextField(effectiveType.usernameLabel, text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if effectiveType == .ugreenNas || effectiveType == .synology {
                    SecureField("One-Time Code (if 2FA is enabled)", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.numberPad)
                }
            } header: {
                Text("Authentication")
            } footer: {
                if let hint = effectiveType.credentialsHint { Text(hint) }
            }

        case .none:
            EmptyView()
        }
    }

    // MARK: - Validation

    private var isValid: Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return false }
        if isCloudService { return true }
        return !host.trimmingCharacters(in: .whitespaces).isEmpty && Int(port) != nil
    }

    private var hasSecondAddress: Bool { !failoverHost.trimmingCharacters(in: .whitespaces).isEmpty }
    private var secondScheme: ServiceScheme { scheme.isHTTP ? failoverScheme ?? scheme : scheme }

    // MARK: - Host sanitizer (self-hosted)

    private func sanitizeHost(_ raw: String) {
        let parts = HostParts(raw)
        if let s = parts.scheme { scheme = s }
        if let p = parts.port, port.isEmpty { port = String(p) }
        if parts.host != raw { host = parts.host }
    }

    // MARK: - Submit

    private func submit() {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)

        if isCloudService {
            guard !trimmedName.isEmpty else { showValidationError = true; return }
            // Cloud services get a hardcoded host; port is irrelevant but must be valid.
            let cloudHost = effectiveType.cloudServiceHost ?? "0.0.0.0"
            var service = Service(
                id: existing?.id ?? UUID(),
                name: trimmedName,
                host: cloudHost,
                port: 443,
                scheme: .https,
                group: group.trimmingCharacters(in: .whitespaces).isEmpty ? nil : group.trimmingCharacters(in: .whitespaces),
                apiKey:   apiKey.isEmpty   ? nil : apiKey.trimmingCharacters(in: .whitespaces),
                username: username.isEmpty ? nil : username.trimmingCharacters(in: .whitespaces),
                password: nil
            )
            service.serviceType          = effectiveType
            service.status               = existing?.status ?? .unknown
            service.lastChecked          = existing?.lastChecked
            service.checkInterval        = checkInterval > 0 ? checkInterval : nil
            service.notificationsEnabled = notificationsEnabled
            service.customIcon           = customIcon != effectiveType.icon ? customIcon : nil
            onSave(service)
            dismiss()
            return
        }

        guard let portInt = Int(port), portInt > 0, portInt <= 65535 else {
            showValidationError = true
            return
        }
        let secondPort = failoverPort.isEmpty ? portInt : Int(failoverPort) ?? 0
        guard !hasSecondAddress || (1...65535).contains(secondPort) else {
            showValidationError = true
            return
        }
        var service = Service(
            id: existing?.id ?? UUID(),
            name: trimmedName,
            host: host.trimmingCharacters(in: .whitespaces),
            port: portInt,
            scheme: scheme,
            group: group.trimmingCharacters(in: .whitespaces).isEmpty ? nil : group.trimmingCharacters(in: .whitespaces),
            apiKey:   apiKey.isEmpty   ? nil : apiKey.trimmingCharacters(in: .whitespaces),
            username: username.isEmpty ? nil : username.trimmingCharacters(in: .whitespaces),
            password: password.isEmpty ? nil : password
        )
        service.status         = existing?.status ?? .unknown
        service.latencyMs      = existing?.latencyMs
        service.lastChecked    = existing?.lastChecked
        service.httpStatusCode = existing?.httpStatusCode
        service.checkInterval  = checkInterval > 0 ? checkInterval : nil
        service.notificationsEnabled = notificationsEnabled
        service.allowSelfSignedCert  = scheme == .https ? allowSelfSignedCert : false
        let trimmedPath = customPingPath.trimmingCharacters(in: .whitespaces)
        service.customPingPath = scheme.isHTTP && !trimmedPath.isEmpty ? trimmedPath : nil
        service.latencyDegradedMs = Double(latencyDegradedMs).flatMap { $0 > 0 ? $0 : nil }
        service.customIcon   = customIcon != effectiveType.icon ? customIcon : nil
        let trimmedFailover  = failoverHost.trimmingCharacters(in: .whitespaces)
        if !trimmedFailover.isEmpty {
            // Port and scheme are always written, see `Service.keepingNewerFields`.
            service.failoverHost   = trimmedFailover
            service.failoverPort   = secondPort
            service.failoverScheme = secondScheme
            service.failoverAllowSelfSignedCert = secondScheme == .https && failoverAllowSelfSignedCert
        }
        service.homeNetworkOnly = homeNetworkOnly
        let trimmedSubnet    = homeNetwork.trimmingCharacters(in: .whitespaces)
        service.homeNetwork  = trimmedSubnet.isEmpty ? nil : trimmedSubnet
        onSave(service)
        dismiss()
    }
}

