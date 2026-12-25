import SwiftUI

struct EventLogView: View {
    @ObservedObject var vm: HomeViewModel
    /// Set when shown as a sheet, which needs a way out.
    var onDone: (() -> Void)?
    @State private var expandedEventID: UUID?
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            Group {
                if vm.events.isEmpty {
                    emptyState
                } else {
                    List {
                        let durations = durations
                        ForEach(days, id: \.day) { day, events in
                            Section(title(of: day)) {
                                ForEach(events) { event in
                                    EventLogRow(event: event, lasted: durations[event.id], isExpanded: expandedEventID == event.id)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            guard event.hasDetail else { return }
                                            withAnimation(.easeInOut(duration: 0.2)) {
                                                expandedEventID = expandedEventID == event.id ? nil : event.id
                                            }
                                        }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Status Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onDone {
                    ToolbarItem(placement: .topBarLeading) { Button("Done", action: onDone) }
                }
                if !vm.events.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear", role: .destructive) {
                            confirmClear = true
                        }
                        .alert("Clear the log?", isPresented: $confirmClear) {
                            Button("Clear", role: .destructive) { vm.clearEvents() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("All entries are removed. This cannot be undone.")
                        }
                    }
                }
            }
        }
    }

    /// The events per day, newest first.
    private var days: [(day: Date, events: [StatusEvent])] {
        Dictionary(grouping: vm.events) { Calendar.current.startOfDay(for: $0.timestamp) }
            .map { (day: $0.key, events: $0.value) }
            .sorted { $0.day > $1.day }
    }

    private func title(of day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month())
    }

    /// How long the service had the status that ended with an event.
    private var durations: [UUID: TimeInterval] {
        var result: [UUID: TimeInterval] = [:]
        var last: [UUID: StatusEvent] = [:]
        for event in vm.events.reversed() {   // oldest first
            if let before = last[event.serviceID], before.newStatus == event.oldStatus, event.oldStatus != .online {
                result[event.id] = event.timestamp.timeIntervalSince(before.timestamp)
            }
            last[event.serviceID] = event
        }
        return result
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            Text("No Events Yet")
                .font(.title2.bold())
            Text("Status changes will appear here\nas services go online or offline.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}

private struct EventLogRow: View {
    let event: StatusEvent
    /// How long it was offline or degraded before this.
    let lasted: TimeInterval?
    let isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: event.newStatus.icon)
                    .foregroundStyle(event.newStatus.color)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 3) {
                    Text(event.serviceName)
                        .font(.subheadline.bold())
                    HStack(spacing: 4) {
                        Text(event.oldStatus.label)
                            .foregroundStyle(event.oldStatus.color)
                        Image(systemName: "arrow.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(event.newStatus.label)
                            .foregroundStyle(event.newStatus.color)
                        if let lasted {
                            Text("after \(Duration.seconds(lasted).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)))")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    Text(event.timestamp, style: .time)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if event.hasDetail {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.vertical, 2)

            if isExpanded {
                VStack(alignment: .leading, spacing: 5) {
                    Divider()
                        .padding(.vertical, 4)
                    if let detail = event.errorDetail {
                        Label(detail, systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let code = event.httpStatusCode {
                        Label("HTTP \(code)", systemImage: "network")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let latency = event.latencyMs {
                        Label("\(Int(latency)) ms response time", systemImage: "clock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}
