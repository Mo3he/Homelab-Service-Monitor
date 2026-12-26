# Homelab Service Monitor  
[![Sponsor](https://img.shields.io/badge/Sponsor%20My%20Work-EA4AAA?style=flat&logo=github&logoColor=white)](https://github.com/sponsors/Mo3he)
[![Buy Me A Coffee](https://img.shields.io/badge/Buy%20Me%20A%20Coffee-FFDD00?style=flat&logo=buy-me-a-coffee&logoColor=black)](https://www.buymeacoffee.com/mo3he)

A native iOS/iPadOS/macOS app for monitoring your self-hosted homelab services and cloud API quotas. Built with SwiftUI, no external dependencies.

Download it on the iOS App Store here  
[Homelab Service Monitor](https://apps.apple.com/se/app/homelab-service-monitor/id6765596012?l=en-GB)

## Features

### Monitoring
- HTTP/HTTPS/TCP health checks with live latency
- 32 built-in integrations with live metrics fetched from each service's API
- Latency sparkline and 30-check history per service
- Uptime percentage over 24h, 7 days, and 30 days (share of the checks this device made)
- Status event log across all services

### Self-hosted services
Home Assistant, AdGuard Home, Grafana, Portainer, Jellyfin, Plex, Sonarr, Radarr, Prowlarr, Overseerr, Proxmox, TrueNAS, Synology NAS, UGREEN NAS (UGOS Pro), Uptime Kuma, Traefik, Unifi Controller, Pi-hole, Nextcloud, Vaultwarden, Immich, Paperless-ngx, Frigate, ntfy, qBittorrent, OpenWrt, Glances, Nginx Proxy Manager, AXIS Camera Station, and Generic (any HTTP endpoint)

UGREEN NAS handles the UGOS Pro auth flow end-to-end: username + password + a one-time 2FA code on first setup, then a cached trust token reused for subsequent logins so the OTP isn't needed again.

Uptime Kuma (1.21 and newer) needs an API key from its settings. The app lists every monitor, and each one can have its own alert.

### Cloud API services
Dedicated monitoring for cloud APIs that don't require a host or port - just an API key:

- **GitHub** - repository stats (stars, forks, open issues, open PRs), Actions CI status per workflow, API rate limit
- **Anthropic Claude** - available models, API connectivity check
- **GitHub Copilot** - subscription plan, suggestion/acceptance stats, API rate limit

Cloud services skip the TCP/HTTP ping entirely and derive their status from whether the API call succeeds.

### Smart network handling
- Automatically pauses local-only services when you're off your home network, including names that lead to a private address
- Optional second address per service, with its own port and HTTP or HTTPS, tried when the first one can't be reached
- Uses a concurrent TCP probe, not WiFi SSID (no location permission needed)
- Per-service check intervals (30s to 15 min, independent of the global setting)

### Widgets
- **Overview widget** (small + medium + lock screen) — overall status summary; medium shows a configurable per-service list
- **Service widget** (small + medium + lock screen) — pin any service to a widget and see its live status and metrics
- **Monitor widget** (large) — up to 4 configurable services, each showing live status and up to 6 key metrics
- New widgets show your first services; long-press to choose others
- The time of the last check is shown, because a widget is only as fresh as the last check

### Notifications
- Checks run while the app is open. In the background iOS decides when the app may check (15 minutes at the earliest, configurable), so an alert can come later than the outage. For instant alerts, run a monitor at home such as Uptime Kuma
- Offline and recovery alerts per service (toggle per service)
- Time-sensitive interruption level for offline alerts
- **Per-metric alert rules** — tap the bell on any metric in the detail view to set a rule:
  - *When flagged* — fires when the metric enters its alert state
  - *When value changes* — fires whenever the metric's string value changes
  - *Custom threshold* — fires when the extracted numeric value crosses an above/below limit (e.g. CPU temp > 80°C, free space < 10 GB)
- **Summary notifications** — schedule recurring summaries that bundle the latest metrics from one or more services. Daily at a specific time, or every N hours. Total alert count is reflected as the badge.

### Organization
- Group services into custom sections
- Search and filter by status
- Reorder services and metrics by drag
- Per-metric hide/show (long-press any metric row in the detail view)

### Platform
- iPhone: tab bar layout
- iPad: three-column NavigationSplitView (services | detail | event log)
- Mac (Catalyst): full app with menu bar status indicator
- Onboarding flow on first launch

### Data
- Credentials stored securely in the system Keychain with iCloud Keychain sync enabled, so API keys and passwords are available across your own devices through Apple's end-to-end encrypted iCloud Keychain
- iCloud KV sync for configuration across devices: service list, metric alert rules, summary notification schedules, app settings, and view customization (group/metric ordering, hidden metrics). Device-specific settings (appearance, biometric lock, background refresh cadence) stay local
- Export services as JSON
- Export uptime report as a self-contained HTML file
- Import services from JSON

### Developer
- Siri Shortcuts integration: "Refresh Homelab Service Monitor", "Is [service] online in Homelab Service Monitor"
- Privacy manifest (PrivacyInfo.xcprivacy) declaring all required-reason API usage
- Export compliance declared (ITSAppUsesNonExemptEncryption = false)

## Requirements

- iOS 17+ / iPadOS 17+ / macOS 14+ (via Catalyst)
- Xcode 16+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## Getting Started

```bash
# Install XcodeGen if you don't have it
brew install xcodegen

# Clone and generate the project
git clone https://github.com/Mo3he/Homelab-Service-Monitor.git
cd Homelab-Service-Monitor
xcodegen generate --spec project.yml

# Open in Xcode
open HSM.xcodeproj
```

Build and run on a simulator or device. The widget extension is the `HSMWidget` scheme.

## Project Structure

```
HSM/Sources/
  App/              - Entry point, background refresh registration, notification routing
  Models/           - Service, ServiceType, ServiceStatus, UptimeStore, StatusHistory,
                      MetricAlertStore, MetricHistoryStore, MetricSummarySchedule
  Views/            - All SwiftUI views (iPhone, iPad, macOS, onboarding,
                      metric alert config, notification schedules, settings)
  ViewModels/       - HomeViewModel, LiveDataStore (in-memory live status/metrics cache)
  Services/         - PingService, ServiceStore, NetworkMonitor, KeychainHelper,
                      NotificationService, SummaryNotificationManager,
                      BackgroundRefreshCoordinator, StatusEventStore,
                      InsecureTrust, UptimeReportGenerator
    Integrations/   - One file per service type integration
  AppIntents/       - Siri Shortcuts / App Intents

HSMWidget/        - WidgetKit extension (Overview, Service, and Monitor widgets)
project.yml         - XcodeGen spec (source of truth for the Xcode project)
HSM/PrivacyInfo.xcprivacy - Privacy manifest
```

## Adding a New Integration

1. Add a case to `ServiceType.swift` with `displayName`, `icon`, `defaultPort`, `authMode`, etc.
2. Create `YourIntegration.swift` in `Services/Integrations/` conforming to `ServiceIntegration`
3. Register it in `IntegrationProvider.integration(for:)` in `ServiceIntegration.swift`
4. Add its color and subtitle in `ServicePickerView.swift`
5. Add it to `nameForNewerVersions` in `ServiceType.swift`: older versions on another device cannot read a type they do not know

## License

MIT
