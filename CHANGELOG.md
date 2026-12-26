# Changelog

All notable changes to Homelab Service Monitor are documented here.

## [Unreleased]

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
