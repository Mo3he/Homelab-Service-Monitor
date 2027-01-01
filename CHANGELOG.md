# Changelog

All notable changes to Homelab Service Monitor are documented here.

## [Unreleased]

## [1.3.0]
### Added
- UniFi: devices offline by name, access points and switches online, WiFi experience, updates and interruptions in the last 24 hours.
- Pi-hole 6, with the password of its web page or an app password. Pi-hole 5 still works.
- TrueNAS 26. It needs HTTPS: TrueNAS revokes an API key that arrives over plain HTTP, so the app does not send it then.
- TrueNAS: fullest pool and alerts below critical.
- Proxmox: nodes offline, fullest storage and failed backups in the last 24 hours.
- Problems that Sonarr and Radarr report, AdGuard Home protection, Portainer environments that are down, the fullest disk in Glances, and qBittorrent torrents with errors.
- Names instead of only numbers: updates and low batteries in Home Assistant, stopped and unhealthy containers in Portainer, and the next certificate that expires in Nginx Proxy Manager.
- UGREEN NAS: processor and memory in use (also in GB), and how full each volume is.
- Glances: hottest sensor, warnings, containers and uptime.
- Your own limits for the color of a value: tap the value, then Colors, and choose from where it is yellow, orange or red.
- What's New: shown once after an update, and always in Settings.
- Settings, Service list: the values in each row in your order, or problems first.
- Colors can also be off for a value. It then has no color and never counts as a problem.
- The page of a service shows all names, such as every low battery. For long lists such as "9: Door, Lock +7", tap the value.
- Glances: every disk, not only the main one.
### Changed
- The response time turns orange from 500 ms instead of 100 ms, or from the limit you set for the service.
- Glances: the hottest part of the processor instead of three cores. An alert on one core now watches that value.
- Proxmox: stopped virtual machines are no longer shown as a problem, and templates are not counted.
- Home Assistant: unavailable entities are only a number, without a warning color.
- Sonarr and Radarr: free space is that of the folder with the least space, not of all disks added up. Radarr does not count films that are not out yet as missing.
- GitHub: only the workflow runs of the default branch count, and a few open issues are no longer orange.
- UniFi, Proxmox, OpenWrt, qBittorrent, Pi-hole 6 and Vaultwarden keep their login instead of logging in at every check.
### Fixed
- iCloud sync: the order of groups and values, hidden values and notification schedules did not reach a new device, which even deleted them in iCloud. Update the app on all your devices.
- iCloud sync: deleted services came back, because a device with an old list overwrote the newer one in iCloud. Update the app on all your devices.
- UniFi OS (consoles such as the Dream Machine, and UniFi OS Server): the login was refused.
- Proxmox showed HTTP 501.
- Nginx Proxy Manager: certificates that expire soon were never counted.
- OpenWrt: a lost internet connection was shown as connected, and memory included the cache.
- qBittorrent: wrong numbers of downloading and seeding torrents.
- Vaultwarden: the admin token had no effect.
- TrueNAS: the uptime was missing.
- Glances: network traffic was always 0.
- Home Assistant: "Switchs" and "Binary_Sensors" are now "Switches" and "Binary sensors". Your alerts, order and hidden values stay.

## [1.2.0]
### Added
- Uptime Kuma, a second address per service with its own port and scheme, and Test Connection.
- Services at home show "Paused" while you are away.
- The port can be left empty: 443 for HTTPS, 80 for HTTP.
- A website with help. The app links to it in Settings and where a connection or login fails.
### Fixed
- Services behind a reverse proxy: the usual port (443 or 80) is no longer sent as part of the host name. qBittorrent refused every login because of it.
- Several names behind one reverse proxy: each host now has its own connections. Home Assistant could show HTTP 421 before.
- Settings shows a VPN that carries only the home addresses.
- Missing and repeated alerts, sign-in for qBittorrent 5.3 and Jellyfin 12, and missed taps when adding a service.
- An open form stays open, with what you typed, when the window is resized or a phone is folded.
- The welcome screens scroll in a short window instead of running under the buttons.
- The icon picker uses the whole width of a wide window.

## [1.1.3] - 2026-08-24 (not released, part of 1.2.0)
### Fixed
- GitHub integration: split "Open issues" out from "Open PRs" — GitHub's repo API lumps open pull requests into `open_issues_count`, which inflated the issue count for any repo with active PRs.
- Home screen: the "Add Your First Service" empty-state button was rendering without its icon inside the capsule.

## [1.1.2] - 2026-08-19
### Added
- AXIS Camera Station Pro service integration.

## [1.1.1] - prior release
### Fixed
- iCloud sync resurrecting deleted services.
