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
    @State private var testTask: Task<Void, Never>?
    @State private var testLines: [ConnectionTest.Line] = []
    @State private var testedInput: [String]?
    /// Set when the form is a page inside the "Add Service" sheet, which has its own back button.
    private let closeSheet: (() -> Void)?
    private enum AddressField { case name, group, first, second, port, secondPort, path, slow }
    @FocusState private var addressField: AddressField?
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
         closeSheet: (() -> Void)? = nil,
         onSave: @escaping (Service) -> Void) {
        self.existing    = existing
        self.presetType  = existing == nil ? serviceType : nil
        self.closeSheet  = closeSheet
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
        if let existing, existing.serviceType != .generic { return existing.serviceType }
        return ServiceType.detect(from: name)
    }

    private var isCloudService: Bool { effectiveType.isCloudService }

    var body: some View {
        if closeSheet == nil {
            NavigationStack { form }
        } else {
            form
        }
    }

    private var form: some View {
        ScrollViewReader { scroll in
            Form {
                if isCloudService {
                    cloudServiceForm
                } else {
                    selfHostedForm
                }
            }
            .onChange(of: testLines) { _, lines in
                // The result can be below the edge of the screen.
                if let last = lines.last { withAnimation { scroll.scrollTo(last.id, anchor: .center) } }
            }
        }
        .onDisappear { testTask?.cancel() }
        .onChange(of: addressField) { old, _ in
            if old == .first { splitHost() }
            if old == .second { splitSecondHost() }
        }
        .navigationTitle(isEditing ? "Edit \(effectiveType == .generic ? "Service" : effectiveType.displayName)" : "Add \(presetType?.displayName ?? "Service")")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if closeSheet == nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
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

    // MARK: - Cloud service form (GitHub, Claude, Copilot...)

    private var iconPickerRow: some View {
        Button {
            showIconPicker = true
        } label: {
            HStack {
                Text("Icon")
                    .foregroundStyle(Color.primary)
                Spacer()
                Image(systemName: customIcon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Color.secondary)
                    .frame(width: 28)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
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

        testSection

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
        Section {
            LabeledContent("Name") {
                TextField("Name", text: $name)
                    .textInputAutocapitalization(.words)
                    .multilineTextAlignment(.trailing)
                    .focused($addressField, equals: .name)
            }
            .modifier(TapToEdit { addressField = .name })
            iconPickerRow

            Picker("Scheme", selection: $scheme) {
                ForEach(ServiceScheme.allCases, id: \.self) { s in
                    Text(s.label).tag(s)
                }
            }
            .pickerStyle(.segmented)

            LabeledContent("Host") {
                TextField("Name or IP address", text: $host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .onChange(of: host) { old, new in
                        if HostParts.isPaste(from: old, to: new) { splitHost() }
                    }
                    .multilineTextAlignment(.trailing)
                    .focused($addressField, equals: .first)
            }
            .modifier(TapToEdit { addressField = .first })

            LabeledContent("Port") {
                TextField("Port", text: $port, prompt: Text(usualPort(of: scheme)))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .focused($addressField, equals: .port)
            }
            .modifier(TapToEdit { addressField = .port })

            LabeledContent("Group") {
                TextField("Optional", text: $group)
                    .textInputAutocapitalization(.words)
                    .multilineTextAlignment(.trailing)
                    .focused($addressField, equals: .group)
            }
            .modifier(TapToEdit { addressField = .group })

            Picker("Refresh interval", selection: $checkInterval) {
                ForEach(Self.intervalOptions, id: \.value) { opt in
                    Text(opt.label).tag(opt.value)
                }
            }
            .pickerStyle(.menu)

            Toggle("Notifications", isOn: $notificationsEnabled)
        } header: {
            Text("Service Details")
        } footer: {
            plainHTTPNote(scheme: scheme, host: host)
        }

        authSection
            .onChange(of: effectiveType) { oldType, newType in
                guard oldType != newType else { return }
                apiKey   = ""
                username = ""
                password = ""
            }

        testSection

        Section {
            // TCP-only services don't have an HTTP path concept; only show the field
            // when the scheme is HTTP/HTTPS.
            if scheme.isHTTP {
                LabeledContent("Path") {
                    TextField("Automatic", text: $customPingPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .multilineTextAlignment(.trailing)
                        .focused($addressField, equals: .path)
                }
                .modifier(TapToEdit { addressField = .path })
            }
            LabeledContent("Slow above (ms)") {
                TextField("Off", text: $latencyDegradedMs)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .focused($addressField, equals: .slow)
            }
            .modifier(TapToEdit { addressField = .slow })
        } header: {
            Text("Advanced")
        } footer: {
            if scheme.isHTTP {
                Text("Path: the page that is checked, for example /health. Slow above: slower answers show the service as degraded.")
            } else {
                Text("Slower answers show the service as degraded.")
            }
        }

        Section {
            TextField("Host or IP address (optional)", text: $failoverHost)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .focused($addressField, equals: .second)
                .onChange(of: failoverHost) { old, new in
                    if HostParts.isPaste(from: old, to: new) { splitSecondHost() }
                }
                .modifier(TapToEdit { addressField = .second })
            if hasSecondAddress {
                LabeledContent("Port") {
                    TextField("Port", text: $failoverPort, prompt: Text(port.isEmpty ? usualPort(of: secondScheme) : port))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .focused($addressField, equals: .secondPort)
                }
                .modifier(TapToEdit { addressField = .secondPort })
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
                if hasSecondAddress { plainHTTPNote(scheme: secondScheme, host: failoverHost) }
                if hasSecondAddress, secondScheme == .http, HostKind(host: failoverHost) != .local {
                    Label("HTTP sends your login unencrypted, unless a VPN protects the connection. Use HTTPS for a public address.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if hasSecondAddress, secondScheme == .https {
                    ownCertificateNote(on: failoverAllowSelfSignedCert, host: failoverHost)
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
                VStack(alignment: .leading, spacing: 6) {
                    Text("Trusts invalid TLS certs for this host only. Use for homelab services with self-issued certs. Off by default.")
                    ownCertificateNote(on: allowSelfSignedCert, host: host)
                }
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

    /// Says before saving what would otherwise only show up as a failed check.
    @ViewBuilder
    private func plainHTTPNote(scheme: ServiceScheme, host: String) -> some View {
        let parts = HostParts(host)
        if (parts.scheme ?? scheme) == .http, HostKind.blocksPlainHTTP(parts.host) {
            Label("This will not work with HTTP: iOS blocks it for a full name like \(parts.host). Choose HTTPS, or enter the IP address.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    /// iOS refuses the connection before the app is asked, so the switch alone cannot help there.
    @ViewBuilder
    private func ownCertificateNote(on: Bool, host: String) -> some View {
        let name = HostParts(host).host
        if on, !name.isEmpty, !HostKind.acceptsOwnCertificate(name) {
            Label("This will not work with a full name like \(name): iOS accepts self-signed certificates only for IP addresses, names without a dot and .local names. Enter the IP address, or use a trusted certificate (for example from Let's Encrypt).",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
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
        return !host.trimmingCharacters(in: .whitespaces).isEmpty
            && (Int(port) != nil || HostParts(host).port != nil || (port.isEmpty && scheme.defaultPort > 0))
    }

    /// What an empty port field stands for. TCP has no usual port.
    private func usualPort(of scheme: ServiceScheme) -> String {
        scheme.defaultPort > 0 ? String(scheme.defaultPort) : "Port"
    }

    private var hasSecondAddress: Bool { !failoverHost.trimmingCharacters(in: .whitespaces).isEmpty }
    private var secondScheme: ServiceScheme { scheme.isHTTP ? failoverScheme ?? scheme : scheme }

    // MARK: - Host sanitizer (self-hosted)

    /// Moves a scheme and port that are part of the text into their own fields. What the user
    /// wrote with the address wins over a preset port. Typed text is only split when the field is
    /// left, because "nas:18443" would otherwise be split after the first digit.
    private func splitHost() {
        let parts = HostParts(host)
        if let s = parts.scheme { scheme = s }
        if let p = parts.port { port = String(p) }
        if parts.host != host { host = parts.host }
    }

    private func splitSecondHost() {
        let parts = HostParts(failoverHost)
        if let s = parts.scheme, s.isHTTP == scheme.isHTTP { failoverScheme = s }
        if let p = parts.port { failoverPort = String(p) }
        if parts.host != failoverHost { failoverHost = parts.host }
    }

    // MARK: - Test connection

    /// Everything a test depends on. A result is only shown as long as this stays the same.
    private var testInput: [String] {
        [host, port, scheme.rawValue, apiKey, username, password, customPingPath, latencyDegradedMs,
         "\(allowSelfSignedCert)", failoverHost, failoverPort, failoverScheme?.rawValue ?? "", "\(failoverAllowSelfSignedCert)"]
    }

    private var testSection: some View {
        Section {
            Button(action: test) {
                HStack {
                    Text("Test Connection")
                    Spacer()
                    if isTesting { ProgressView() }
                }
            }
            .buttonStyle(.wholeRow)
            .foregroundStyle(isValid && !isTesting ? Color.accentColor : Color.secondary)
            .disabled(!isValid || isTesting)
            if testedInput == testInput {
                ForEach(testLines) { line in
                    Label {
                        Text(line.text)
                    } icon: {
                        Image(systemName: line.kind == .good ? "checkmark.circle.fill" : line.kind == .bad ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(line.kind == .good ? Color.green : line.kind == .bad ? .red : .orange)
                    }
                    .font(.subheadline)
                }
                if testLines.contains(where: { $0.kind != .good }) {
                    WebLink("Get Help", icon: "questionmark.circle", url: Website.connectionHelp)
                        .font(.subheadline)
                }
            }
        }
    }

    private var isTesting: Bool { testTask != nil }

    private func test() {
        guard let service = draft() else { showValidationError = true; return }
        addressField = nil
        testLines = []
        let input = testInput
        testTask = Task {
            let lines = await ConnectionTest.run(service)
            testTask = nil
            guard !Task.isCancelled else { return }
            testedInput = input
            testLines = lines
            UIAccessibility.post(notification: .announcement, argument: lines.map(\.text).joined(separator: " "))
        }
    }

    // MARK: - Submit

    private func close() {
        if let closeSheet { closeSheet() } else { dismiss() }
    }

    private func submit() {
        guard let service = draft() else { showValidationError = true; return }
        onSave(service)
        close()
    }

    /// The service as it is typed in, or nil when something is missing.
    private func draft() -> Service? {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)

        if isCloudService {
            guard !trimmedName.isEmpty else { return nil }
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
            return service
        }

        splitHost()   // the field may still have the focus
        splitSecondHost()
        let portInt = port.isEmpty ? scheme.defaultPort : Int(port) ?? 0
        guard (1...65535).contains(portInt) else {
            return nil
        }
        let secondPort = failoverPort.isEmpty ? (port.isEmpty ? secondScheme.defaultPort : portInt) : Int(failoverPort) ?? 0
        guard !hasSecondAddress || (1...65535).contains(secondPort) else {
            return nil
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
        service.serviceType    = effectiveType   // not guessed from the name: "Downloads" may be qBittorrent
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
        return service
    }
}

/// Puts the cursor in the field when its row is tapped next to the text, too.
private struct TapToEdit: ViewModifier {
    let focus: () -> Void
    func body(content: Content) -> some View {
        content
            .contentShape(TapArea())
            .onTapGesture(perform: focus)
    }
}
