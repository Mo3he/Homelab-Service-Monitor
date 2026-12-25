import SwiftUI

struct OverallHealthView: View {
    @ObservedObject var vm: HomeViewModel
    @ObservedObject private var live = LiveDataStore.shared
    @Environment(\.dismiss) private var dismiss

    private func services(_ status: ServiceStatus) -> [Service] {
        vm.services.filter { live.restingStatus(for: $0) == status }
    }
    private var online:   [Service] { services(.online) }
    private var degraded: [Service] { services(.degraded) }
    private var offline:  [Service] { services(.offline) }
    private var unknown:  [Service] { services(.unknown) }
    private var paused:   [Service] { services(.paused) }
    @ObservedObject private var network = NetworkMonitor.shared
    private var total:    Int       { vm.services.count }

    private var health: HealthSummary { live.health(of: vm.services) }
    private var overallHealth: ServiceStatus { health.tone }

    var body: some View {
        NavigationStack {
            List {
                summarySection
                if !offline.isEmpty  { statusSection(services: offline,  status: .offline)  }
                if !degraded.isEmpty { statusSection(services: degraded, status: .degraded) }
                if !online.isEmpty   { statusSection(services: online,   status: .online)   }
                if !paused.isEmpty   { statusSection(services: paused,   status: .paused)   }
                if !unknown.isEmpty  { statusSection(services: unknown,  status: .unknown)  }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("System Health")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: - Summary card

    private var summarySection: some View {
        Section {
            VStack(spacing: 20) {
                HStack(spacing: 16) {
                    StatusIndicatorView(status: overallHealth, size: 64)
                        .accessibilityHidden(true)   // the title says it

                    VStack(alignment: .leading, spacing: 4) {
                        Text(health.title)
                            .font(.title2.bold())
                        if vm.isRefreshing {
                            ProgressView().controlSize(.small).accessibilityLabel("Refreshing")
                        } else if let date = live.lastRefreshed {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption2)
                                Text(date, style: .relative)
                                    .font(.caption)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()
                }

                // Progress bar breakdown
                if total > 0 {
                    GeometryReader { geo in
                        HStack(spacing: 3) {
                            bar(count: online.count,   total: total, color: .green,  width: geo.size.width)
                            bar(count: degraded.count, total: total, color: .orange, width: geo.size.width)
                            bar(count: offline.count,  total: total, color: .red,    width: geo.size.width)
                            if unknown.count + paused.count > 0 {
                                bar(count: unknown.count + paused.count, total: total, color: .gray, width: geo.size.width)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .frame(height: 10)
                }

                // Count pills
                HStack(spacing: 10) {
                    pill(count: online.count,   label: "Online",   color: .green)
                    pill(count: degraded.count, label: "Degraded", color: .orange)
                    pill(count: offline.count,  label: "Offline",  color: .red)
                    pill(count: paused.count,   label: "Paused",   color: .secondary)
                    pill(count: unknown.count,  label: "Unknown",  color: .secondary)
                    Spacer()
                    Text("\(total) total")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private func bar(count: Int, total: Int, color: Color, width: CGFloat) -> some View {
        if count > 0 {
            let w = max(6, CGFloat(count) / CGFloat(total) * width)
            color
                .frame(width: w, height: 10)
        }
    }

    @ViewBuilder
    private func pill(count: Int, label: String, color: Color) -> some View {
        if count > 0 {
            HStack(spacing: 4) {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
                Text("\(count) \(label)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(color == .secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(color))
            }
        }
    }

    // MARK: - Per-status service list

    private func statusSection(services: [Service], status: ServiceStatus) -> some View {
        Section {
            ForEach(services) { service in
                NavigationLink {
                    ServiceDetailContent(service: service, vm: vm)
                } label: {
                HStack(spacing: 12) {
                    Image(systemName: service.icon)
                        .foregroundStyle(status.color)
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(service.name)
                            .font(.subheadline.weight(.medium))
                        if status == .offline || status == .degraded, let reason = live.reason(for: service) {
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if let group = service.group, !group.isEmpty {
                            Text(group)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    if let latency = live.liveData[service.id]?.latencyMs ?? service.latencyMs,
                       status != .offline, status != .paused, !service.serviceType.isCloudService {
                        Text("\(Int(latency)) ms")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
                }
            }
        } header: {
            HStack(spacing: 6) {
                Image(systemName: status.icon).accessibilityHidden(true)
                Text("\(services.count) \(status.label)")
            }
                .foregroundStyle(status.color)
                .font(.caption.weight(.semibold))
        }
    }
}
