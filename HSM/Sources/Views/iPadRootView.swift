import SwiftUI

/// iPad root: sidebar of services + persistent detail panel + event log in a third column.
struct iPadRootView: View {
    @EnvironmentObject private var vm: HomeViewModel
    @Environment(\.isEnabled) private var isEnabled
    @ObservedObject private var network = NetworkMonitor.shared
    @State private var selectedServiceID: UUID? = nil
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var showSettings = false
    /// The Log has its own column when there is room, see `body`.
    @State private var showLog = false
    @State private var showOverallHealth = false
    @State private var logHasColumn = true
    @State private var editingService: Service?
    @State private var serviceToDelete: Service?
    @State private var picker: ServicePickerView.Start?
    // scrollPosition removed - List naturally preserves scroll when ForEach identity is stable

    var body: some View {
        GeometryReader { geometry in
            SettledLayout(isWide: geometry.size.width >= 1500) { hasLogColumn in
                columns(withLog: hasLogColumn)
                    .onChange(of: hasLogColumn, initial: true) { _, new in logHasColumn = new }
            }
        }
        .focusedSceneValue(\.newService, isEnabled ? { picker = .list } : nil)
        .sheet(isPresented: $showLog) {
            EventLogView(vm: vm) { showLog = false }
        }
        .sheet(isPresented: $showOverallHealth) {
            OverallHealthView(vm: vm)
        }
        .sheet(item: $picker) { start in
            ServicePickerView(start: start) { vm.addService($0) }
        }
        .sheet(item: $editingService) { svc in
            AddServiceView(existing: svc) { vm.updateService($0) }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(vm: vm)
        }
        .alert(
            "Delete \(serviceToDelete?.name ?? "service")?",
            isPresented: .init(get: { serviceToDelete != nil }, set: { if !$0 { serviceToDelete = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let svc = serviceToDelete { vm.removeService(svc) }
                serviceToDelete = nil
            }
            Button("Cancel", role: .cancel) { serviceToDelete = nil }
        } message: {
            Text("This service and its history will be removed.")
        }
        .onAppear {
            #if targetEnvironment(macCatalyst)
            // Clear the macOS window title so the app name doesn't appear in the title bar.
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                scene.title = " "
            }
            #endif
        }
    }

    @ViewBuilder
    private func columns(withLog: Bool) -> some View {
        if withLog {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebar
            } content: {
                detailPanel
            } detail: {
                eventLogPanel
            }
        } else {
            // Three columns squeeze the list and the service unless the window is very wide.
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebar
                    .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 400)
            } detail: {
                detailPanel
            }
            .navigationSplitViewStyle(.balanced)
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $selectedServiceID) {
            if !network.isConnected {
                noInternetBanner
            } else if !network.canReachLocal && vm.services.contains(where: { network.isLocal($0) }) {
                networkBanner
            }
            if !vm.services.isEmpty {
                overallStatusRow
            }
            if !vm.services.isEmpty { serviceRows }
        }
        .onChange(of: vm.services.map(\.id), initial: true) { _, ids in
            // Start with a service instead of an empty page.
            if selectedServiceID.map({ !ids.contains($0) }) ?? true { selectedServiceID = firstShown }
        }
        .listStyle(.sidebar)
            .searchable(text: $vm.searchText, prompt: "Search services")
        .navigationTitle("")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 12) {
                    Button { vm.refreshAll() } label: {
                        if vm.isRefreshing { ProgressView().scaleEffect(0.8) }
                        else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(vm.isRefreshing)
                    .keyboardShortcut("r", modifiers: .command)
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                    .keyboardShortcut(",", modifiers: .command)
                    if !logHasColumn {
                        Button { showLog = true } label: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                        .accessibilityLabel("Log")
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { picker = .list } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New Service")
            }
        }
    }

    private var firstShown: UUID? {
        let ungrouped = vm.services.filter { $0.group == nil || $0.group!.isEmpty }
        guard let key = vm.displayGroupOrder(hasOther: !ungrouped.isEmpty).first else { return nil }
        return (key == HomeViewModel.otherSentinel ? ungrouped : vm.services.filter { $0.group == key }).first?.id
    }

    private var overallStatusRow: some View {
        iPadOverallStatusRow(vm: vm) { showOverallHealth = true }
    }

    @ViewBuilder
    private var serviceRows: some View {
        let grouped = !vm.groups.isEmpty && vm.searchText.isEmpty && vm.statusFilter == nil
        if grouped {
            let ungrouped = vm.filteredServices.filter { $0.group == nil || $0.group!.isEmpty }
            let order = vm.displayGroupOrder(hasOther: !ungrouped.isEmpty)
            ForEach(order, id: \.self) { key in
                let isOther = key == HomeViewModel.otherSentinel
                groupSection(title: isOther ? "Other" : key, groupKey: key,
                             items: isOther ? ungrouped : vm.filteredServices.filter { $0.group == key },
                             order: order)
            }
        } else {
            Section("Services") { rows(for: vm.filteredServices) }
        }
    }

    private func groupSection(title: String, groupKey: String, items: [Service], order: [String]) -> some View {
        let isCollapsed = vm.isGroupCollapsed(groupKey)
        return Section {
            if !isCollapsed { rows(for: items) }
        } header: {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        vm.toggleGroupCollapsed(groupKey)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                        Text(title)
                    }
                }
                .buttonStyle(.smallTarget)
                Spacer()
                if order.count > 1 {
                    Menu {
                        Button { withAnimation { vm.moveGroup(groupKey, by: -1, in: order) } } label: {
                            Label("Move Group Up", systemImage: "arrow.up")
                        }
                        .disabled(order.first == groupKey)
                        Button { withAnimation { vm.moveGroup(groupKey, by: 1, in: order) } } label: {
                            Label("Move Group Down", systemImage: "arrow.down")
                        }
                        .disabled(order.last == groupKey)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.subheadline)
                            .frame(width: 36, height: 28)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Reorder \(title)")
                }
            }
        }
    }

    private func rows(for list: [Service]) -> some View {
        ForEach(list) { service in
            sidebarRow(service: service)
                .tag(service.id)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) { serviceToDelete = service } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    Button { editingService = service } label: {
                        Label("Edit", systemImage: "pencil")
                    }.tint(.blue)
                }
                .contextMenu {
                    Button { editingService = service } label: { Label("Edit", systemImage: "pencil") }
                    Button { vm.duplicateService(service) } label: { Label("Duplicate", systemImage: "doc.on.doc") }
                    Button { Task { await vm.checkAndFetch(service) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    Divider()
                    Button(role: .destructive) { serviceToDelete = service } label: { Label("Delete", systemImage: "trash") }
                }
        }
        .onMove { vm.moveServices(within: list, from: $0, to: $1) }
    }

    private func sidebarRow(service: Service) -> some View {
        ServiceRowView(service: service, style: .plain)
    }

    @ViewBuilder
    private var noInternetBanner: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: "wifi.slash")
                    .foregroundStyle(.orange)
                Text("No internet connection - all service checks are paused.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var networkBanner: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: network.isOnWiFi ? "wifi.exclamationmark" : "wifi.slash")
                    .foregroundStyle(.orange)
                Text(network.isOnWiFi ? "Not your home network - local services paused." : "Off Wi-Fi - local services paused.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Check") {
                    if network.isOnWiFi { network.reprobeAndOverride() } else { vm.refreshAll() }
                }
                .font(.caption.bold()).buttonStyle(.bordered).controlSize(.small)
            }
        }
    }

    // MARK: - Content (detail)

    @ViewBuilder
    private var detailPanel: some View {
        if let id = selectedServiceID, vm.services.contains(where: { $0.id == id }) {
            iPadDetailView(serviceID: id, vm: vm)
                .id(id)
        } else if vm.services.isEmpty {
            ContentUnavailableView {
                Label("No Services Yet", systemImage: "server.rack")
            } description: {
                Text("Add a service to start monitoring your homelab and cloud APIs.")
            } actions: {
                Button { picker = .list } label: {
                    Label("Add Your First Service", systemImage: "plus.circle.fill")
                        .labelStyle(.titleAndIcon)
                }
                    .buttonStyle(.borderedProminent)
                Button("Scan My Network") { picker = .scan }
            }
        } else {
            ContentUnavailableView("Select a Service", systemImage: "server.rack", description: Text("Choose a service from the sidebar to see its status and metrics."))
        }
    }

    // MARK: - Detail (event log)

    private var eventLogPanel: some View {
        EventLogView(vm: vm)
    }
}

private struct iPadOverallStatusRow: View {
    @ObservedObject private var network = NetworkMonitor.shared
    @ObservedObject var vm: HomeViewModel
    let onTap: () -> Void
    @ObservedObject private var live = LiveDataStore.shared

    private var health: HealthSummary { live.health(of: vm.services) }
    private var overallHealth: ServiceStatus { health.tone }

    var body: some View {
        Section {
            Button(action: onTap) {
            HStack(spacing: 12) {
                StatusIndicatorView(status: overallHealth, size: 32)
                    .accessibilityHidden(true)   // the title says it
                VStack(alignment: .leading, spacing: 2) {
                    Text(health.title).font(.subheadline.bold())
                    Text(health.shown.map { "\(health.count($0)) \($0.label.lowercased())" }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let date = live.lastRefreshed {
                    Text(date, style: .relative)
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 2)
            }
            .buttonStyle(.wholeRow)
        } header: { Text("Overall Health") }
    }
}
