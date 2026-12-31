import SwiftUI

// Shared rate-limit cache so all service instances using the same token
// report the same value within a refresh cycle.
private actor GitHubRateLimitCache {
    struct Entry { let remaining: Int; let limit: Int; let date: Date }
    private var store: [String: Entry] = [:]
    private let ttl: TimeInterval = 60

    static let shared = GitHubRateLimitCache()

    func get(token: String) -> Entry? {
        guard let e = store[token], Date().timeIntervalSince(e.date) < ttl else { return nil }
        return e
    }

    func set(token: String, remaining: Int, limit: Int) {
        store[token] = Entry(remaining: remaining, limit: limit, date: Date())
    }
}

struct GitHubIntegration: ServiceIntegration {
    private let apiBase = "https://api.github.com"

    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        var headers: [String: String] = [
            "Accept": "application/vnd.github.v3+json",
            "X-GitHub-Api-Version": "2022-11-28"
        ]
        if let token = service.apiKey, !token.isEmpty {
            headers["Authorization"] = "Bearer \(token)"
        }

        var metrics: [ServiceMetric] = []

        // Repo-specific metrics when a repository path (owner/repo) is configured
        let repoPath = service.username?.trimmingCharacters(in: .whitespaces) ?? ""
        if !repoPath.isEmpty && repoPath.contains("/") {
            let repo = await repository(path: repoPath, headers: headers)
            if let repo { metrics += await repoInfo(repo, path: repoPath, headers: headers) }
            metrics += await actionsRuns(path: repoPath, branch: repo?["default_branch"] as? String, headers: headers)
            metrics += await releaseDownloads(path: repoPath, headers: headers)
        }

        // Rate limit — shared cache per token so all repos with the same key
        // report the same value within a 60-second window.
        let cacheKey = service.apiKey ?? ""
        var rlEntry = await GitHubRateLimitCache.shared.get(token: cacheKey)
        if rlEntry == nil,
           let url = URL(string: "\(apiBase)/rate_limit"),
           let json = try? await fetchJSON(url: url, headers: headers) as? [String: Any] {
            let rate = (json["resources"] as? [String: Any]).flatMap { $0["core"] as? [String: Any] }
                    ?? json["rate"] as? [String: Any]
            if let r = rate?["remaining"] as? Int, let l = rate?["limit"] as? Int {
                await GitHubRateLimitCache.shared.set(token: cacheKey, remaining: r, limit: l)
                rlEntry = .init(remaining: r, limit: l, date: .now)
            }
        }
        if let entry = rlEntry {
            let pct = entry.limit > 0 ? Double(entry.remaining) / Double(entry.limit) * 100 : 100
            metrics.append(ServiceMetric(
                label: "API rate limit",
                value: "\(entry.remaining) / \(entry.limit)",
                icon: "gauge.medium",
                color: pct < 20 ? .red : pct < 50 ? .orange : .green,
                isAlert: entry.remaining < 10
            ))
        }

        // Authenticated user
        if let token = service.apiKey, !token.isEmpty,
           let url = URL(string: "\(apiBase)/user"),
           let user = try? await fetchJSON(url: url, headers: headers) as? [String: Any],
           let login = user["login"] as? String {
            metrics.append(ServiceMetric(
                label: "Signed in as",
                value: "@\(login)",
                icon: "person.fill",
                color: .primary
            ))
        }

        return metrics
    }

    // MARK: - Helpers

    private func repository(path: String, headers: [String: String]) async -> [String: Any]? {
        guard let url = URL(string: "\(apiBase)/repos/\(path)") else { return nil }
        return try? await fetchJSON(url: url, headers: headers) as? [String: Any]
    }

    private func repoInfo(_ repo: [String: Any], path: String, headers: [String: String]) async -> [ServiceMetric] {
        var metrics: [ServiceMetric] = []
        if let stars = repo["stargazers_count"] as? Int {
            metrics.append(ServiceMetric(
                label: "Stars",
                value: formatCount(stars),
                icon: "star.fill",
                color: .yellow
            ))
        }
        if let forks = repo["forks_count"] as? Int {
            metrics.append(ServiceMetric(
                label: "Forks",
                value: formatCount(forks),
                icon: "tuningfork",
                color: .secondary
            ))
        }
        if let total = repo["open_issues_count"] as? Int {
            metrics += await issuesAndPullRequests(total: total, path: path, headers: headers)
        }
        if let watchers = repo["subscribers_count"] as? Int {
            metrics.append(ServiceMetric(
                label: "Watchers",
                value: formatCount(watchers),
                icon: "eye.fill",
                color: .secondary
            ))
        }
        return metrics
    }

    /// GitHub's `open_issues_count` lumps open pull requests in with open issues. They are counted
    /// here and not with the search API, which allows only 10 to 30 requests a minute.
    private func issuesAndPullRequests(total: Int, path: String, headers: [String: String]) async -> [ServiceMetric] {
        let prs = total == 0 ? 0 : await openPullRequests(path: path, headers: headers)
        let issues = max(0, total - (prs ?? 0))
        var metrics = [ServiceMetric(
            // Without the number of pull requests the total is all there is, so say what it is.
            label: prs == nil ? "Open issues and PRs" : "Open issues",
            value: "\(issues)",
            icon: "exclamationmark.circle",
            color: issues > 50 ? .red : .primary,
            isAlert: issues > 50
        )]
        if let prs {
            metrics.append(ServiceMetric(
                label: "Open PRs",
                value: "\(prs)",
                icon: "arrow.triangle.pull",
                color: .secondary
            ))
        }
        return metrics
    }

    /// nil when GitHub does not tell, for example because the token has no access to pull requests.
    private func openPullRequests(path: String, headers: [String: String]) async -> Int? {
        guard let url = URL(string: "\(apiBase)/repos/\(path)/pulls?state=open&per_page=1") else { return nil }
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        guard let (data, response) = try? await IntegrationHTTP.session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let page = try? JSONSerialization.jsonObject(with: data) as? [Any]
        else { return nil }
        return PageLinks.lastPage(in: http.value(forHTTPHeaderField: "Link")) ?? page.count
    }

    /// Only of the main branch: a failed try on another one says nothing about the project.
    private func actionsRuns(path: String, branch: String?, headers: [String: String]) async -> [ServiceMetric] {
        let filter = branch.map { "&branch=" + FormBody.escape($0) } ?? ""
        guard let url = URL(string: "\(apiBase)/repos/\(path)/actions/runs?per_page=30\(filter)"),
              let json = try? await fetchJSON(url: url, headers: headers) as? [String: Any],
              let runs = json["workflow_runs"] as? [[String: Any]], !runs.isEmpty
        else { return [] }

        var metrics: [ServiceMetric] = []
        for run in countedRuns(runs) {
            guard let name = run["name"] as? String else { continue }
            let conclusion = run["conclusion"] as? String
            let status = run["status"] as? String
            let (icon, color, label) = actionsDisplay(status: status, conclusion: conclusion)
            metrics.append(ServiceMetric(
                label: "CI: \(name)",
                value: label,
                icon: icon,
                color: color,
                isAlert: conclusion == "failure"
            ))
        }
        return metrics
    }

    private func releaseDownloads(path: String, headers: [String: String]) async -> [ServiceMetric] {
        guard let url = URL(string: "\(apiBase)/repos/\(path)/releases?per_page=100"),
              let json = try? await fetchJSON(url: url, headers: headers) as? [[String: Any]],
              !json.isEmpty
        else { return [] }

        var totalDownloads = 0
        for release in json {
            let assets = release["assets"] as? [[String: Any]] ?? []
            for asset in assets {
                totalDownloads += asset["download_count"] as? Int ?? 0
            }
        }

        var metrics: [ServiceMetric] = [
            ServiceMetric(
                label: "Total downloads",
                value: formatCount(totalDownloads),
                icon: "arrow.down.circle.fill",
                color: .green
            )
        ]

        if let latest = json.first {
            let latestAssets = latest["assets"] as? [[String: Any]] ?? []
            let latestDownloads = latestAssets.reduce(0) { $0 + ($1["download_count"] as? Int ?? 0) }
            let tag = latest["tag_name"] as? String ?? "latest"
            metrics.append(ServiceMetric(
                label: "\(tag) downloads",
                value: formatCount(latestDownloads),
                icon: "shippingbox.fill",
                color: .secondary
            ))
        }

        return metrics
    }

    private func formatCount(_ n: Int) -> String {
        n >= 1_000 ? String(format: "%.1fk", Double(n) / 1_000.0) : "\(n)"
    }

    private func actionsDisplay(status: String?, conclusion: String?) -> (String, Color, String) {
        switch conclusion {
        case "success":   return ("checkmark.circle.fill", .green,    "Passing")
        case "failure":   return ("xmark.circle.fill",    .red,       "Failed")
        case "cancelled": return ("slash.circle.fill",    .secondary, "Cancelled")
        case "skipped":   return ("forward.circle.fill",  .secondary, "Skipped")
        default:
            switch status {
            case "in_progress": return ("arrow.clockwise.circle.fill", .orange,    "Running")
            case "queued":      return ("clock.fill",                  .secondary, "Queued")
            default:            return ("circle.fill",                 .secondary, "Unknown")
            }
        }
    }
}
