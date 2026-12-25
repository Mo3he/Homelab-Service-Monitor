import SwiftUI

struct UptimeKumaIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        guard let url = URL(string: "\(baseURL(service))/metrics") else { throw IntegrationError.badURL }
        // The API key is the password, without a user name. No key: only works if the login is turned off.
        var headers: [String: String] = [:]
        if let key = service.apiKey, !key.isEmpty {
            headers["Authorization"] = "Basic " + Data(":\(key)".utf8).base64EncodedString()
        }
        let data = try await fetchData(url: url, headers: headers)
        guard let monitors = KumaMetrics.monitors(in: String(decoding: data, as: UTF8.self)) else {
            throw IntegrationError.unexpectedFormat
        }

        func count(_ status: KumaMonitor.Status) -> Int { monitors.filter { $0.status == status }.count }
        let downNames = monitors.filter { $0.status == .down }.map(\.name)
        let down = downNames.count, pending = count(.pending), maintenance = count(.maintenance)

        var metrics = [
            ServiceMetric(label: "Monitors up", value: "\(count(.up)) / \(monitors.count)", icon: "checkmark.circle.fill",
                          color: down == 0 ? .green : .secondary),
            ServiceMetric(label: "Monitors down", value: downText(downNames), icon: "xmark.circle.fill",
                          color: down == 0 ? .secondary : .red, isAlert: down > 0),
        ]
        if pending > 0 {
            metrics.append(ServiceMetric(label: "Pending", value: "\(pending)", icon: "clock.fill", color: .orange))
        }
        if maintenance > 0 {
            metrics.append(ServiceMetric(label: "In maintenance", value: "\(maintenance)", icon: "wrench.and.screwdriver.fill", color: .blue))
        }
        if let days = monitors.compactMap(\.certificateDays).min() {
            metrics.append(ServiceMetric(label: "Next certificate expiry", value: days == 1 ? "1 day" : "\(days) days", icon: "lock.fill",
                                         color: days < 14 ? .orange : .secondary, isAlert: days < 14))
        }
        return metrics + monitors.map(row)
    }

    /// "0", "1 (NAS)" or "3 (NAS, …)": the overview shows values without their labels.
    private func downText(_ names: [String]) -> String {
        guard let first = names.first else { return "0" }
        return "\(names.count) (\(first)\(names.count > 1 ? ", …" : ""))"
    }

    private func row(_ monitor: KumaMonitor) -> ServiceMetric {
        switch monitor.status {
        case .up:          return ServiceMetric(label: monitor.name, value: "Up", icon: "circle.fill", color: .green)
        case .down:        return ServiceMetric(label: monitor.name, value: "Down", icon: "xmark.circle.fill", color: .red, isAlert: true)
        case .maintenance: return ServiceMetric(label: monitor.name, value: "Maintenance", icon: "wrench.and.screwdriver.fill", color: .blue)
        case .pending, nil: return ServiceMetric(label: monitor.name, value: "Pending", icon: "clock.fill", color: .orange)
        }
    }
}
