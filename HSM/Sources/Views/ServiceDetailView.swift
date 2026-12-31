import SwiftUI

/// The details of a service as a sheet (iPhone).
struct ServiceDetailView: View {
    let serviceID: UUID
    @ObservedObject var vm: HomeViewModel
    @ObservedObject private var live = LiveDataStore.shared

    @Environment(\.dismiss) private var dismiss
    @State private var editingService: Service?

    var body: some View {
        NavigationStack {
            if let service = vm.services.first(where: { $0.id == serviceID }) {
                ServiceDetailContent(service: service, vm: vm)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Edit") { editingService = service }
                        }
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            if let url = live.addressInUse(of: service).url {
                                Link(destination: url) { Label("Open in Browser", systemImage: "safari") }
                            }
                            Button("Done") { dismiss() }
                        }
                    }
                    .sheet(item: $editingService) { svc in
                        AddServiceView(existing: svc) { vm.updateService($0) }
                    }
            }
        }
    }
}

/// Status, values, response time, uptime and recent checks. The same on iPhone, iPad and Mac.
struct ServiceDetailContent: View {
    let service: Service
    @ObservedObject var vm: HomeViewModel
    @ObservedObject private var live = LiveDataStore.shared
    @ObservedObject private var network = NetworkMonitor.shared

    @State private var customizing = false
    @State private var selectedMetric: ServiceMetric?
    @State private var alertConfigMetric: ServiceMetric?

    private var serviceID: UUID { service.id }
    private var effectiveStatus: ServiceStatus { live.effectiveStatus(for: service) }
    private var history: [StatusSnapshot] { StatusHistoryStore.shared.snapshots(for: serviceID) }
    private var visibleMetrics: [ServiceMetric] { vm.visibleMetrics(for: serviceID) }
    private var hiddenMetrics: [ServiceMetric] { vm.hiddenMetricItems(for: serviceID) }

    var body: some View {
        List {
            statusSection(service: service)
            metricsSection
            responseTimeSection
            uptimeSection
            historySection
        }
        .environment(\.editMode, .constant(customizing ? .active : .inactive))
        .refreshable { await vm.checkAndFetch(service) }
        .listStyle(.insetGrouped)
        .navigationTitle(service.name)
        .navigationBarTitleDisplayMode(.large)
        .sheet(item: $selectedMetric) { metric in
            MetricDetailSheet(metric: metric, serviceName: service.name, serviceID: serviceID, vm: vm)
        }
        .sheet(item: $alertConfigMetric) { metric in
            MetricAlertConfigSheet(metric: metric, serviceID: serviceID, vm: vm)
        }
    }

    private func smallLabel(_ text: String, _ icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(text)
        }
        .font(.caption2)
    }

    private func statusSection(service: Service) -> some View {
        Section("Status") {
            HStack(spacing: 14) {
                StatusIndicatorView(status: effectiveStatus, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(effectiveStatus.label)
                        .font(.headline)
                    // The address on a line of its own: a long one would wrap beside the label.
                    VStack(alignment: .leading, spacing: 3) {
                        let usingFailover = live.liveData[serviceID]?.usingFailover == true
                        Text(usingFailover ? (service.failoverDisplayURL ?? service.displayURL) : service.displayURL)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if usingFailover {
                            smallLabel("Second address", "arrow.triangle.2.circlepath")
                                .foregroundStyle(.orange)
                        } else if NetworkMonitor.shared.isLocal(service) {
                            smallLabel("Local", "wifi")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                if effectiveStatus != .paused, !service.serviceType.isCloudService, let latency = live.liveData[serviceID]?.latencyMs ?? service.latencyMs {
                    VStack(alignment: .trailing) {
                        Text(String(format: "%.0f ms", latency))
                            .font(.title3.bold().monospacedDigit())
                        Text("response time")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
            .padding(.vertical, 4)

            if effectiveStatus == .paused {
                Label("Cannot be reached from this network, so it is not checked. No message is sent.", systemImage: "pause.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let reason = live.reason(for: service) {
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            }
            if effectiveStatus == .offline || effectiveStatus == .degraded {
                WebLink("Get Help", icon: "questionmark.circle", url: Website.connectionHelp)
                    .font(.subheadline)
            }

            // A plain web service has it among its values already.
            if !service.serviceType.isCloudService, !visibleMetrics.contains(where: { $0.label == "HTTP Status" }), let code = live.liveData[serviceID]?.httpStatusCode ?? service.httpStatusCode {
                LabeledContent("HTTP Status", value: "\(code)")
            }
            if let date = live.liveData[serviceID]?.lastChecked ?? service.lastChecked {
                LabeledContent("Last checked") {
                    Text(date, style: .relative)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Live metrics

    @ViewBuilder
    private var metricsSection: some View {
        if !visibleMetrics.isEmpty || !hiddenMetrics.isEmpty {
            Section {
                ForEach(visibleMetrics) { metric in
                    if customizing {
                        HStack(spacing: 12) {
                            visibilityButton(metric, hide: true)
                            metricRow(metric)
                        }
                    } else {
                        Button { selectedMetric = metric } label: { metricRow(metric) }
                            .buttonStyle(.wholeRow)
                            .contextMenu {
                                Button { alertConfigMetric = metric } label: { Label("Alert…", systemImage: "bell") }
                                Button { setHidden(metric, true) } label: { Label("Hide", systemImage: "eye.slash") }
                            }
                    }
                }
                .onMove { vm.moveMetrics(for: serviceID, from: $0, to: $1) }
            } header: {
                HStack {
                    Text("Live Metrics")
                    Spacer()
                    Button(customizing ? "Done" : "Customize") {
                        withAnimation { customizing.toggle() }
                    }
                    .font(.subheadline)
                    .textCase(nil)
                    .buttonStyle(.smallTarget)
                    .foregroundStyle(.tint)
                }
            } footer: {
                if customizing {
                    Text("Drag to change the order. The first ones are shown in the list of services.")
                } else if !hiddenMetrics.isEmpty {
                    Text("\(hiddenMetrics.count) hidden")
                }
            }
        }

        if customizing, !hiddenMetrics.isEmpty {
            Section("Hidden") {
                ForEach(hiddenMetrics) { metric in
                    HStack(spacing: 12) {
                        visibilityButton(metric, hide: false)
                        metricRow(metric).opacity(0.5)
                    }
                }
            }
        }
    }

    private func setHidden(_ metric: ServiceMetric, _ hidden: Bool) {
        withAnimation { vm.setMetricHidden(hidden, serviceID: serviceID, label: metric.label) }
    }

    private func visibilityButton(_ metric: ServiceMetric, hide: Bool) -> some View {
        Button { setHidden(metric, hide) } label: {
            Image(systemName: hide ? "minus.circle.fill" : "plus.circle.fill")
                .font(.title3)
                .foregroundStyle(.white, hide ? .red : .green)
        }
        .buttonStyle(.smallTarget)
        .accessibilityLabel(hide ? "Hide \(metric.title)" : "Show \(metric.title)")
    }

    private func metricRow(_ metric: ServiceMetric) -> some View {
        HStack(spacing: 12) {
            Image(systemName: metric.icon)
                .foregroundStyle(metric.color)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(metric.title)
                .foregroundStyle(metric.isAlert ? metric.color : .primary)
            if vm.hasMetricAlert(serviceID: serviceID, label: metric.label) {
                Image(systemName: "bell.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Alert set")
            }
            Spacer(minLength: 8)
            Text(metric.value)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .foregroundStyle(metric.isAlert ? metric.color : .secondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Response time

    @ViewBuilder
    private var responseTimeSection: some View {
        let values = history.compactMap(\.latencyMs)
        if !service.serviceType.isCloudService, values.count >= 2 {
            Section("Response Time") {
                VStack(spacing: 12) {
                    SparklineView(values: values, height: 44)
                    HStack {
                        figure("Fastest", milliseconds(values.min() ?? 0))
                        figure("Average", milliseconds(values.reduce(0, +) / Double(values.count)))
                        figure("Slowest", milliseconds(values.max() ?? 0))
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func milliseconds(_ value: Double) -> String { String(format: "%.0f ms", value) }

    private func figure(_ title: String, _ value: String, color: Color = .primary) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.headline.monospacedDigit()).foregroundStyle(color)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Uptime

    @ViewBuilder
    private var uptimeSection: some View {
        if !service.serviceType.isCloudService, let since = UptimeStore.shared.firstRecord(for: serviceID),
           UptimeStore.shared.uptimePercent(for: serviceID, days: 30) != nil {
            // A longer period only counts once there is more than the shorter one to show.
            let age = Date().timeIntervalSince(since) / 86400
            Section {
                HStack {
                    if let day = UptimeStore.shared.uptimePercent(for: serviceID, days: 1) {
                        uptimeFigure("24 hours", day)
                    }
                    if age > 1, let week = UptimeStore.shared.uptimePercent(for: serviceID, days: 7) {
                        uptimeFigure("7 days", week)
                    }
                    if age > 7, let month = UptimeStore.shared.uptimePercent(for: serviceID, days: 30) {
                        uptimeFigure("30 days", month)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Uptime")
            } footer: {
                Text("Share of checks that found it online, since \(since.formatted(date: .abbreviated, time: .shortened)). There are no checks while the app is not running.")
            }
        }
    }

    private func uptimeFigure(_ title: String, _ percent: Double) -> some View {
        figure(title, String(format: "%.1f%%", percent), color: percent >= 99 ? .green : percent >= 95 ? .orange : .red)
    }

    // MARK: - Recent checks

    @ViewBuilder
    private var historySection: some View {
        if !history.isEmpty {
            Section("Recent Checks") {
                ForEach(history.reversed().prefix(10)) { snap in
                    HStack {
                        Image(systemName: snap.status.icon)
                            .foregroundStyle(snap.status.color)
                            .frame(width: 20)
                        Text(snap.status.label)
                            .font(.subheadline)
                        Spacer()
                        if let ms = snap.latencyMs {
                            Text(String(format: "%.0f ms", ms))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(snap.timestamp, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }
}
