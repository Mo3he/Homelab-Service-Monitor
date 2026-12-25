import Foundation

/// One monitor of an Uptime Kuma server.
struct KumaMonitor: Equatable {
    enum Status: Int { case down, up, pending, maintenance }
    var name: String
    var status: Status?
    /// Days until the certificate of the monitored site expires.
    var certificateDays: Int?
}

/// Reads the page /metrics of Uptime Kuma 1.21 and newer (Prometheus text format).
enum KumaMetrics {
    /// nil if the text is something else, for example the web page of another service.
    static func monitors(in text: String) -> [KumaMonitor]? {
        guard text.contains("monitor_status") else { return nil }
        var found: [String: KumaMonitor] = [:]
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("monitor_") {
            guard let sample = sample(in: line), let name = sample.labels["monitor_name"],
                  sample.labels["monitor_type"] != "group" else { continue }   // its members are listed too
            // 1.x has no id. There the address tells two monitors with one name apart.
            let id = sample.labels["monitor_id"] ?? ["name", "type", "url", "hostname", "port"]
                .map { sample.labels["monitor_\($0)"] ?? "" }.joined(separator: "\n")
            var monitor = found[id] ?? KumaMonitor(name: name)
            switch sample.name {
            case "monitor_status":
                monitor.status = Int(exactly: sample.value).flatMap(KumaMonitor.Status.init)
            case "monitor_cert_days_remaining":
                monitor.certificateDays = Int(exactly: sample.value.rounded())
            default:
                continue
            }
            found[id] = monitor
        }
        // Alerts go by name. So monitors with one name get a number that stays the same.
        var used: [String: Int] = [:]
        let named = found.filter { $0.value.status != nil }
            .sorted { $0.key.compare($1.key, options: .numeric) == .orderedAscending }
            .map { _, monitor in
                var monitor = monitor
                used[monitor.name, default: 0] += 1
                if let count = used[monitor.name], count > 1 { monitor.name += " (\(count))" }
                return monitor
            }
        // The ones with a problem first.
        return named.sorted {
            let up = ($0.status == .up, $1.status == .up)
            return up.0 != up.1 ? !up.0 : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// name{label="value",other="value"} 1
    private static func sample(in line: Substring) -> (name: String, labels: [String: String], value: Double)? {
        guard let open = line.firstIndex(of: "{") else { return nil }
        var labels: [String: String] = [:]
        var key = "", text = "", quoted = false, escaped = false
        var index = line.index(after: open)
        while index < line.endIndex {
            let c = line[index]
            index = line.index(after: index)
            if quoted {
                if escaped { text.append(c == "n" ? "\n" : c); escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { quoted = false; labels[key] = text; key = ""; text = "" }
                else { text.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == "}" { break }
            else if c != "=" && c != "," && c != " " { key.append(c) }
        }
        guard let first = line[index...].split(separator: " ").first, let value = Double(first), value.isFinite else { return nil }
        return (String(line[..<open]), labels, value)
    }
}
