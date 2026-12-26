import Foundation
import Network
import Combine
import Darwin

/// Monitors network path changes and probes whether local-network services are
/// reachable on the current WiFi. No entitlements required.
///
/// When the network changes, a fast TCP probe is sent to the local services in the store.
/// If one responds, all local services are checked normally. If not, they are skipped and
/// a banner is shown. On WiFi the user can override with "Check anyway".
@MainActor
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    @Published private(set) var isConnected = true
    /// What is known about reaching the home network from here.
    @Published private var reachability = LocalReachability()
    /// True from a network change until its probe has an answer.
    @Published private(set) var isProbing = false
    /// Names that resolved to private addresses only. Kept on this device, so that a name that
    /// exists only on the home DNS is still known as local away from home.
    @Published private var privateNames: Set<String>
    /// Current device IPv4 address on the active WiFi interface. Updated on each network change.
    @Published private(set) var currentLocalIP: String? = nil

    var isOnWiFi: Bool { reachability.isOnWiFi }
    /// Whether a VPN is on, for display. The network path names only a VPN that carries all traffic;
    /// one that carries just the home addresses shows up as an open tunnel. Says nothing about
    /// whether it leads home, see `canReachLocal`.
    @Published private(set) var isVPNOn = false

    /// Whether we expect local-network services to be reachable right now.
    var canReachLocal: Bool { DemoMode.isEnabled || reachability.canReachLocal }

    /// Whether a service exists only in the home network, by its address, by what its name
    /// resolved to, or because the user said so.
    func isLocal(_ service: Service) -> Bool {
        if service.isLocalNetwork { return true }
        guard !service.serviceType.isCloudService, HostKind(host: service.host) == .name else { return false }
        return privateNames.contains(HostKind.normalized(service.host))
    }

    /// Whether a specific service should be checked right now.
    func canReachService(_ service: Service) -> Bool {
        // If there is no network path at all, skip every service — checking would just
        // produce a flood of timeouts that mark everything offline when the real cause
        // is a dropped connection (airplane mode, VPN failed to connect, etc.).
        guard isConnected else { return false }
        guard isLocal(service) else { return true }
        // A second address may be reachable even when the primary local address is not —
        // always attempt so PingService can fall back.
        if service.atSecondAddress != nil { return true }
        return canReachLocal
    }

    /// Whether a failed check says something about the service, and not about this network.
    func failureCounts(for service: Service) -> Bool {
        guard isConnected else { return false }
        return !isLocal(service) || (canReachLocal && !isProbing)
    }

    /// Waits until this network has been probed. Before that, a failed check cannot be judged.
    func waitForProbe() async {
        for _ in 0..<60 where !pathIsKnown || isProbing {
            guard (try? await Task.sleep(nanoseconds: 100_000_000)) != nil else { return }
        }
    }

    /// Sent when a probe after a network change has an answer: more services may be reachable now.
    let networkSettled = PassthroughSubject<Void, Never>()

    private static let privateNamesKey = "hsm.privateNames"
    /// Names looked up since the last network change.
    private var lookedUpNames: Set<String> = []
    /// Device address when a local service last answered.
    private var lastHomeIP: String?
    private var pathIsKnown = false
    private var probeTask: Task<Void, Never>?
    private var probeNumber = 0

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "net.mohome.hsm.networkMonitor")
    private let probeQueue = DispatchQueue(label: "net.mohome.hsm.probe")
    /// Debounce timer to coalesce rapid NWPathMonitor updates.
    private var debounceTask: Task<Void, Never>?

    private init() {
        privateNames = Set(UserDefaults.standard.stringArray(forKey: Self.privateNamesKey) ?? [])
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                self.handlePathUpdate(path)
            }
        }
        monitor.start(queue: queue)
    }

    private func handlePathUpdate(_ path: NWPath) {
        let wasOnWiFi = reachability.isOnWiFi
        let wasConnected = isConnected
        pathIsKnown = true
        isConnected = path.status == .satisfied
        reachability.isOnWiFi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
        reachability.likelyVPN = path.usesInterfaceType(.other)
        updateVPN()
        currentLocalIP = isOnWiFi ? Self.currentWiFiIPv4() : nil

        // Another kind of network: forget the old answer and the user's "Refresh anyway".
        if isOnWiFi != wasOnWiFi || isConnected != wasConnected {
            reachability.userOverride = false
            reachability.probe = nil
        }
        lookedUpNames = []

        debounceTask?.cancel()
        guard isConnected else {
            probeTask?.cancel()
            probeTask = nil
            isProbing = false
            return
        }
        // Debounce: NWPathMonitor often fires multiple updates in quick succession.
        // Wait briefly before probing to coalesce them into a single probe.
        isProbing = true
        debounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000) // 0.5s
            guard !Task.isCancelled else { return }
            await self.probeAgain()
            guard !Task.isCancelled else { return }
            self.networkSettled.send()
        }
    }

    deinit {
        monitor.cancel()
    }

    // MARK: - Device IP

    /// Returns the IPv4 address on the primary WiFi interface (en0) or wired (en1).
    private static func currentWiFiIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(first) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = ptr {
            defer { ptr = ifa.pointee.ifa_next }
            let name = String(cString: ifa.pointee.ifa_name)
            guard (name == "en0" || name == "en1"),
                  let addr = ifa.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                              &hostname, socklen_t(hostname.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            return String(cString: hostname)
        }
        return nil
    }

    private func updateVPN() {
        // Without "ipsec": carriers use such a tunnel for calls over Wi-Fi.
        let isOn = isConnected && (reachability.likelyVPN || Self.hasTunnel(["utun", "ppp"]))
        if isOn != isVPNOn { isVPNOn = isOn }
    }

    /// Whether a VPN interface has an IPv4 address. The system's own tunnels have only IPv6 ones.
    private static func hasTunnel(_ kinds: [String] = ["utun", "ipsec", "ppp"]) -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        var next = list
        while let entry = next {
            next = entry.pointee.ifa_next
            let name = String(cString: entry.pointee.ifa_name)
            if kinds.contains(where: name.hasPrefix),
               entry.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_INET) { return true }
        }
        return false
    }

    /// Re-run the local reachability probe (e.g. after user taps "Check anyway").
    func reprobeAndOverride() {
        reachability.userOverride = true
        Task { await probeAgain() }
    }

    // MARK: - Probe

    /// Starts a new probe and waits for it. A newer probe replaces one that is still running.
    ///
    /// Runs on every kind of network: on mobile data it is the only way to notice a VPN that
    /// carries just the home addresses. It opens a TCP connection and sends no data.
    func probeAgain() async {
        probeTask?.cancel()
        probeNumber += 1
        let number = probeNumber
        isProbing = true
        updateVPN()
        let task = Task { @MainActor in
            await self.lookUpNames()
            let answered = await self.anyLocalServiceAnswers()
            guard number == self.probeNumber, !Task.isCancelled else { return }
            if let answered {
                // Through a VPN an answer says nothing about the network the device is in.
                if answered { self.lastHomeIP = Self.hasTunnel() ? nil : self.currentLocalIP }
                self.reachability.probe = LocalReachability.result(
                    answered: answered, deviceIP: self.currentLocalIP, lastHomeIP: self.lastHomeIP)
            } else {
                self.reachability.probe = nil   // nothing to ask, so nothing is known
            }
            self.isProbing = false
        }
        probeTask = task
        await task.value
    }

    /// For background tasks: the system may have woken the app on another network, so wait for
    /// a fresh answer before anything is checked.
    func refreshForBackgroundTask() async {
        for _ in 0..<10 where !pathIsKnown {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard isConnected else { return }
        await probeAgain()
    }

    /// Tries all local services at once; true as soon as any one answers, nil without any.
    private func anyLocalServiceAnswers() async -> Bool? {
        let targets = ServiceStore.shared.services
            .filter { isLocal($0) && $0.port > 0 }
            .map { (host: $0.host, port: UInt16(clamping: $0.port)) }
        guard !targets.isEmpty else { return nil }
        return await withTaskGroup(of: Bool.self) { group in
            for (host, port) in targets {
                group.addTask { await self.quickTCPProbe(host: host, port: port) }
            }
            for await result in group where result {
                group.cancelAll()
                return true
            }
            return false
        }
    }

    // MARK: - Names

    /// Looks up names that were not looked up on this network yet and remembers which ones lead
    /// to private addresses only. A name without an answer keeps what was known: away from home
    /// a home-only name does not exist. A public answer makes the service a public one again.
    func lookUpNames() async {
        let names = Set(ServiceStore.shared.services
            .filter { !$0.serviceType.isCloudService && HostKind(host: $0.host) == .name }
            .map { HostKind.normalized($0.host) })
            .subtracting(lookedUpNames)
        guard !names.isEmpty else { return }
        lookedUpNames.formUnion(names)

        let answers = await withTaskGroup(of: (String, [String]).self) { group in
            for name in names { group.addTask { (name, await Self.addresses(of: name)) } }
            var all: [String: [String]] = [:]
            for await (name, addresses) in group { all[name] = addresses }
            return all
        }
        var known = privateNames
        for (name, addresses) in answers where !addresses.isEmpty {
            if HostKind.allPrivate(addresses) { known.insert(name) } else { known.remove(name) }
        }
        guard known != privateNames else { return }
        privateNames = known
        UserDefaults.standard.set(known.sorted(), forKey: Self.privateNamesKey)
    }

    /// DNS lookup that gives up after 2 seconds.
    private nonisolated static func addresses(of name: String) async -> [String] {
        await withCheckedContinuation { continuation in
            let state = ProbeState()
            let queue = DispatchQueue(label: "net.mohome.hsm.lookup")
            DispatchQueue.global(qos: .utility).async {
                let found = resolve(name)
                queue.async {
                    guard !state.resumed else { return }
                    state.resumed = true
                    continuation.resume(returning: found)
                }
            }
            queue.asyncAfter(deadline: .now() + 2) {
                guard !state.resumed else { return }
                state.resumed = true
                continuation.resume(returning: [])
            }
        }
    }

    private nonisolated static func resolve(_ name: String) -> [String] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var found: [String] = []
        var next = list
        while let info = next {
            next = info.pointee.ai_next
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &text, socklen_t(text.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                found.append(String(cString: text))
            }
        }
        return found
    }

    /// Fast TCP connect with a 2-second timeout. Returns true if the port is open.
    private func quickTCPProbe(host: String, port: UInt16) async -> Bool {
        let queue = self.probeQueue
        return await withCheckedContinuation { continuation in
            let connection = NWConnection(
                host: NWEndpoint.Host(host),
                port: NWEndpoint.Port(rawValue: port)!,
                using: .tcp
            )
            // Wrap the resumed flag in a reference type so the state-update closure and
            // the asyncAfter timeout share the same value without Swift 6 complaining
            // about captured-var-in-concurrent-code (both run on `queue`, so this is
            // safe in practice; the box just makes that explicit to the compiler).
            let state = ProbeState()

            connection.stateUpdateHandler = { connState in
                guard !state.resumed else { return }
                switch connState {
                case .ready:
                    state.resumed = true
                    connection.cancel()
                    continuation.resume(returning: true)
                case .failed, .cancelled:
                    state.resumed = true
                    continuation.resume(returning: false)
                default:
                    break
                }
            }

            connection.start(queue: queue)

            queue.asyncAfter(deadline: .now() + 2) {
                guard !state.resumed else { return }
                state.resumed = true
                connection.cancel()
                continuation.resume(returning: false)
            }
        }
    }
}

/// Reference-type holder for the probe's `resumed` flag. All closures that
/// touch it run on one serial queue, so no atomic is
/// needed.
private final class ProbeState: @unchecked Sendable {
    var resumed = false
}
