import SwiftUI

struct GlancesIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        let base = baseURL(service)
        let api = await resolvedAPIBase(base: base)

        async let cpu     = fetchJSON(url: URL(string: "\(api)/cpu")!)
        async let mem     = fetchJSON(url: URL(string: "\(api)/mem")!)
        async let fs      = fetchJSON(url: URL(string: "\(api)/fs")!)
        async let load    = fetchJSON(url: URL(string: "\(api)/load")!)
        async let net     = fetchJSON(url: URL(string: "\(api)/network")!)
        async let swap    = fetchJSON(url: URL(string: "\(api)/memswap")!)
        async let sensors = fetchJSON(url: URL(string: "\(api)/sensors")!)
        async let alerts  = fetchJSON(url: URL(string: "\(api)/alert")!)
        async let containers = fetchJSON(url: URL(string: "\(api)/containers")!)
        async let uptime  = fetchData(url: URL(string: "\(api)/uptime")!)

        var metrics: [ServiceMetric] = []

        if let c = try? await cpu as? [String: Any],
           let total = c["total"] as? Double {
            metrics.append(ServiceMetric(
                label: "CPU",
                value: String(format: "%.1f%%", total),
                icon: "cpu",
                color: gaugeColor(total, warn: 70, crit: 90)
            ))
        }

        if let m = try? await mem as? [String: Any],
           let pct = m["percent"] as? Double {
            let used  = (m["used"]  as? Int).map { formatBytes($0) } ?? ""
            let total = (m["total"] as? Int).map { formatBytes($0) } ?? ""
            metrics.append(ServiceMetric(
                label: "RAM",
                value: total.isEmpty ? String(format: "%.1f%%", pct) : "\(used) / \(total)",
                icon: "memorychip",
                color: gaugeColor(pct, warn: 75, crit: 90)
            ))
        }

        let disks = (try? await fs as? [[String: Any]]) ?? []
        if let root = disks.first(where: { ($0["mnt_point"] as? String) == "/" }) ?? disks.first,
           let pct = root["percent"] as? Double {
            let used  = (root["used"]  as? Int).map { formatBytes($0) } ?? ""
            let size  = (root["size"]  as? Int).map { formatBytes($0) } ?? ""
            metrics.append(ServiceMetric(
                label: "Disk",
                value: size.isEmpty ? String(format: "%.1f%%", pct) : "\(used) / \(size)",
                icon: "internaldrive",
                color: gaugeColor(pct, warn: 80, crit: 95)
            ))
        }
        if let fullest = FullestDisk(disks) {
            metrics.append(ServiceMetric(
                label: "Fullest disk",
                value: String(format: "%.0f%% ", fullest.percent) + fullest.path,
                icon: "internaldrive",
                color: gaugeColor(fullest.percent, warn: 80, crit: 95),
                isAlert: fullest.percent >= 95
            ))
        }

        if let l = try? await load as? [String: Any],
           let min1 = l["min1"] as? Double {
            metrics.append(ServiceMetric(
                label: "Load",
                value: String(format: "%.2f", min1),
                icon: "waveform.path.ecg",
                color: .primary
            ))
        }

        if let nets = try? await net as? [[String: Any]], let traffic = GlancesNetwork(nets) {
            metrics.append(ServiceMetric(
                label: "Network",
                value: "↓\(formatBytesPerSec(traffic.received))  ↑\(formatBytesPerSec(traffic.sent))",
                icon: "arrow.up.arrow.down",
                color: .blue
            ))
        }

        if let s = try? await swap as? [String: Any],
           let pct = s["percent"] as? Double, pct > 0 {
            let used  = (s["used"]  as? Int).map { formatBytes($0) } ?? ""
            let total = (s["total"] as? Int).map { formatBytes($0) } ?? ""
            metrics.append(ServiceMetric(
                label: "Swap",
                value: total.isEmpty ? String(format: "%.1f%%", pct) : "\(used) / \(total)",
                icon: "arrow.up.arrow.down.square",
                color: gaugeColor(pct, warn: 50, crit: 80)
            ))
        }

        if let list = try? await sensors as? [[String: Any]] {
            let temperatures = GlancesTemperatures(list)
            if let cpu = temperatures.cpu {
                metrics.append(ServiceMetric(label: "CPU temp", value: String(format: "%.0f°C", cpu.value), icon: "cpu",
                                             color: gaugeColor(cpu.value, warn: cpu.warning, crit: cpu.critical),
                                             isAlert: cpu.value >= cpu.critical))
            }
            if let other = temperatures.other {
                metrics.append(ServiceMetric(label: "Hottest sensor", value: String(format: "%.0f°C ", other.value) + other.name,
                                             icon: "thermometer.medium",
                                             color: gaugeColor(other.value, warn: other.warning, crit: other.critical),
                                             isAlert: other.value >= other.critical))
            }
        }

        if let list = try? await alerts as? [Any] {
            let warnings = glancesWarnings(list)
            metrics.append(ServiceMetric(label: "Warnings", value: UnifiDevices.text(warnings),
                                         icon: warnings.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                         color: warnings.isEmpty ? .green : .orange, isAlert: !warnings.isEmpty))
        }

        if let list = try? await containers as? [[String: Any]], !list.isEmpty {
            let running = list.filter { ["running", "healthy"].contains($0["status"] as? String ?? $0["Status"] as? String ?? "") }.count
            metrics.append(ServiceMetric(label: "Containers", value: "\(running) running / \(list.count) total",
                                         icon: "shippingbox.fill", color: .secondary))
        }

        // "5 days, 14:55:40", with the quotes.
        if let data = try? await uptime, let text = try? JSONDecoder().decode(String.self, from: data), !text.isEmpty {
            metrics.append(ServiceMetric(label: "Uptime", value: text.replacingOccurrences(of: #":\d\d$"#, with: "", options: .regularExpression),
                                         icon: "clock.fill", color: .secondary))
        }

        return metrics
    }

    /// Cache resolved API version per base URL so we only probe once per host.
    /// Entry expires after 24 hours so a v3→v4 upgrade is picked up without an app restart.
    private static var versionCache: [String: (base: String, expiry: Date)] = [:]
    /// Several Glances services are checked at the same time.
    private static let cacheLock = NSLock()

    /// Try Glances API v4 first; fall back to v3 for older installations.
    private func resolvedAPIBase(base: String) async -> String {
        if let entry = Self.cacheLock.withLock({ Self.versionCache[base] }), entry.expiry > Date() {
            return entry.base
        }
        let resolved: String
        if let url = URL(string: "\(base)/api/4/cpu"),
           let result = try? await fetchJSON(url: url) as? [String: Any],
           result["total"] != nil {
            resolved = "\(base)/api/4"
        } else {
            resolved = "\(base)/api/3"
        }
        Self.cacheLock.withLock { Self.versionCache[base] = (base: resolved, expiry: Date().addingTimeInterval(86400)) }
        return resolved
    }

    private func gaugeColor(_ val: Double, warn: Double, crit: Double) -> SwiftUI.Color {
        if val >= crit { return .red }
        if val >= warn { return .orange }
        return .green
    }

    private func formatBytes(_ bytes: Int) -> String {
        let kb = Double(bytes) / 1024
        let mb = kb / 1024
        let gb = mb / 1024
        if gb >= 1  { return String(format: "%.1f GB", gb) }
        if mb >= 1  { return String(format: "%.0f MB", mb) }
        return String(format: "%.0f KB", kb)
    }

    private func formatBytesPerSec(_ bps: Double) -> String {
        let kb = bps / 1024
        let mb = kb / 1024
        if mb >= 1  { return String(format: "%.1f MB/s", mb) }
        return String(format: "%.0f KB/s", kb)
    }
}
