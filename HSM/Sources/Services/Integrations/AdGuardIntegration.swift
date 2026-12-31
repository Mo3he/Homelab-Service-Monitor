import SwiftUI

struct AdGuardIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        let base = baseURL(service)
        var headers: [String: String] = [:]
        if let user = service.username, !user.isEmpty {
            let pass = service.password ?? ""
            if let data = "\(user):\(pass)".data(using: .utf8) {
                headers["Authorization"] = "Basic \(data.base64EncodedString())"
            }
        }

        guard let url = URL(string: "\(base)/control/stats") else { throw IntegrationError.badURL }

        let json = try await fetchJSON(url: url, headers: headers)

        guard let d = json as? [String: Any] else { throw IntegrationError.unexpectedFormat }

        var metrics: [ServiceMetric] = []

        if let statusURL = URL(string: "\(base)/control/status"),
           let status = try? await fetchJSON(url: statusURL, headers: headers) as? [String: Any],
           let protection = AdGuardProtection(status) {
            metrics.append(protectionMetric(protection))
        }

        if let total = d["num_dns_queries"] as? Int {
            metrics.append(ServiceMetric(
                label: "Queries today",
                value: formatCount(total),
                icon: "globe",
                color: .blue
            ))
        }

        if let blocked = d["num_blocked_filtering"] as? Int,
           let total   = d["num_dns_queries"] as? Int, total > 0 {
            let pct = Double(blocked) / Double(total) * 100
            metrics.append(ServiceMetric(
                label: "Blocked",
                value: "\(formatCount(blocked)) (\(String(format: "%.1f", pct))%)",
                icon: "shield.fill",
                color: .green
            ))
        }

        // avg_processing_time may come back as Double or as a JSON number type
        let avgSec = (d["avg_processing_time"] as? Double)
                  ?? (d["avg_processing_time"] as? NSNumber).map { $0.doubleValue }
        if let avgSec {
            metrics.append(ServiceMetric(
                label: "Avg response",
                value: String(format: "%.1f ms", avgSec * 1000),
                icon: "timer",
                color: .secondary
            ))
        }

        return metrics
    }

    private func protectionMetric(_ protection: AdGuardProtection) -> ServiceMetric {
        switch protection {
        case .on:
            return ServiceMetric(label: "Protection", value: "On", icon: "checkmark.shield.fill", color: .green)
        case .paused(let minutes):
            return ServiceMetric(label: "Protection", value: "Off for \(minutes) min", icon: "shield.slash.fill", color: .orange)
        case .off:
            return ServiceMetric(label: "Protection", value: "Off", icon: "shield.slash.fill", color: .red, isAlert: true)
        case .notRunning:
            return ServiceMetric(label: "Protection", value: "DNS server not running", icon: "xmark.circle.fill", color: .red, isAlert: true)
        }
    }

    private func formatCount(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000     { return String(format: "%.1fK", Double(n) / 1_000) }
        return "\(n)"
    }
}
