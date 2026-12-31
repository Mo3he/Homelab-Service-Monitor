import SwiftUI
import Security

private enum UGreenAuthError: Error {
    case totpSecretMissing
    case totpFailed
    case rsaFailed
    case loginFailed
}

struct UGreenNASIntegration: ServiceIntegration {
    private static let sessionKeychainPrefix = "ugnas-session-"

    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        let hasCredentials = !(service.username ?? "").isEmpty && !(service.password ?? "").isEmpty

        if hasCredentials {
            return try await fetchWithAutoReauth(service: service)
        } else if let token = service.apiKey, !token.isEmpty {
            // Legacy mode: manual session token stored in apiKey
            return try await fetchWithToken(service: service, token: token, isLegacy: true)
        } else {
            return [ServiceMetric(
                label: "Credentials required",
                value: "Swipe \u{2192} Edit",
                icon: "person.fill.questionmark",
                color: .orange
            )]
        }
    }

    // MARK: - Auto-reauth flow

    private func fetchWithAutoReauth(service: Service) async throws -> [ServiceMetric] {
        let cacheKey = Self.sessionKeychainPrefix + service.id.uuidString

        do {
            let token = try await resolveToken(service: service, cacheKey: cacheKey, forceRefresh: false)
            let result = try await fetchWithToken(service: service, token: token, isLegacy: false)
            // Session expired - reauth once
            if result.count == 1 && result[0].icon == "lock.rotation" {
                let fresh = try await resolveToken(service: service, cacheKey: cacheKey, forceRefresh: true)
                return try await fetchWithToken(service: service, token: fresh, isLegacy: false)
            }
            return result
        } catch UGreenAuthError.totpSecretMissing {
            throw IntegrationError.signInNeeded("One-time code needed. Enter a current code in Edit.")
        } catch UGreenAuthError.totpFailed {
            throw IntegrationError.signInNeeded("The one-time code is wrong or has expired. Enter a new one in Edit.")
        } catch UGreenAuthError.loginFailed {
            throw IntegrationError.authFailed
        }
    }

    private func resolveToken(service: Service, cacheKey: String, forceRefresh: Bool) async throws -> String {
        if !forceRefresh, let cached = KeychainHelper.load(account: cacheKey), !cached.isEmpty {
            return cached
        }
        let token = try await authenticate(service: service)
        KeychainHelper.save(token, account: cacheKey)
        return token
    }

    // MARK: - Metrics fetch

    private func fetchWithToken(service: Service, token: String, isLegacy: Bool) async throws -> [ServiceMetric] {
        let base = baseURL(service)
        let t = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token

        async let machineResult  = fetchJSON(url: URL(string: "\(base)/ugreen/v1/sysinfo/machine/common?token=\(t)")!)
        async let firmwareResult = fetchJSON(url: URL(string: "\(base)/ugreen/v1/firmware/version/is_new?token=\(t)")!)
        async let useResult      = fetchJSON(url: URL(string: "\(base)/ugreen/v1/taskmgr/stat/get_all?token=\(t)")!)
        async let volumesResult  = fetchJSON(url: URL(string: "\(base)/ugreen/v1/filemgr/getVolumes?token=\(t)")!)

        var metrics: [ServiceMetric] = []

        if let machine = try? await machineResult as? [String: Any] {
            if (machine["code"] as? Int) == 1024 {
                let hint = isLegacy ? "Open DevTools Console, look for [setToken] token: and update in Edit" : "Re-authenticating..."
                return [ServiceMetric(label: "Session expired", value: hint, icon: "lock.rotation", color: .orange, isAlert: true)]
            }
            if let data = machine["data"] as? [String: Any] {
                var use = UGreenUse(try? await useResult)
                if use.memory == nil {
                    use = UGreenUse(try? await fetchJSON(url: URL(string: "\(base)/ugreen/v1/taskmgr/stat/overview?token=\(t)")!))
                }
                if let common = data["common"] as? [String: Any] {
                    if let v = common["system_version"] as? String, !v.isEmpty {
                        metrics.append(ServiceMetric(label: "OS Version", value: v, icon: "tag.fill", color: .secondary))
                    }
                    if let uptime = common["run_time"] as? Int {
                        metrics.append(ServiceMetric(label: "Uptime", value: formatUptime(uptime), icon: "clock.fill", color: .secondary))
                    }
                }
                if let cpu = use.cpu {
                    metrics.append(ServiceMetric(label: "CPU", value: String(format: "%.0f%%", cpu), icon: "cpu",
                                                 color: cpu >= 90 ? .red : cpu >= 70 ? .orange : .green))
                }
                if let hw = data["hardware"] as? [String: Any] {
                    if let cpus = hw["cpu"] as? [[String: Any]], let cpu = cpus.first,
                       let temp = cpu["temperature"] as? Int {
                        let color: Color = temp >= 80 ? .red : temp >= 70 ? .orange : .green
                        metrics.append(ServiceMetric(label: "CPU Temp", value: "\(temp)\u{b0}C", icon: "thermometer.medium", color: color, isAlert: temp >= 80))
                    }
                    if let mems = hw["mem"] as? [[String: Any]] {
                        let total = mems.compactMap { $0["size"] as? Int }.reduce(0, +)
                        let size = String(format: "%.0f GB", Double(total) / 1_073_741_824)
                        if let used = use.memory {
                            metrics.append(ServiceMetric(label: "RAM", value: String(format: "%.0f%%", used) + (use.memoryUsed.map { String(format: ", %.1f", $0 / 1_073_741_824) } ?? "")
                                                            + (total > 0 ? " of \(size)" : ""),
                                                         icon: "memorychip.fill", color: used >= 90 ? .red : used >= 75 ? .orange : .green))
                        } else if total > 0 {
                            metrics.append(ServiceMetric(label: "RAM", value: "\(size) installed", icon: "memorychip.fill", color: .secondary))
                        }
                    }
                }
            }
        }

        if let fw = try? await firmwareResult as? [String: Any],
           let fwData = fw["data"] as? [String: Any],
           let hasVersion = fwData["has_version"] as? Bool, hasVersion {
            let ver = (fwData["publish_version"] as? Int).map { formatFirmwareVersion($0) } ?? "Available"
            metrics.append(ServiceMetric(label: "Update available", value: ver, icon: "arrow.down.circle.fill", color: .orange, isAlert: true))
        }

        if let vols = try? await volumesResult as? [String: Any],
           let volData = vols["data"] as? [String: Any],
           let result = volData["result"] as? [[String: Any]] {
            for vol in result {
                let name    = vol["name"]     as? String ?? "Volume"
                let free    = vol["free"]     as? Int    ?? 0
                let total   = vol["all"]      as? Int    ?? 0
                let desc    = vol["describe"] as? String ?? ""
                let label   = desc.isEmpty ? name : "\(name) (\(desc))"
                let pctUsed = total > 0 ? Double(total - free) / Double(total) : 0
                let color: Color = pctUsed >= 0.9 ? .red : pctUsed >= 0.75 ? .orange : .green
                metrics.append(ServiceMetric(label: label, value: "\(formatBytes(free)) free" + (total > 0 ? String(format: ", %.0f%% used", pctUsed * 100) : ""), icon: "externaldrive.fill", color: color, isAlert: pctUsed >= 0.9))
            }
        }

        return metrics
    }

    // MARK: - Authentication

    private func authenticate(service: Service) async throws -> String {
        let base = baseURL(service)
        guard let username = service.username, !username.isEmpty,
              let password = service.password, !password.isEmpty else {
            throw UGreenAuthError.loginFailed
        }

        // Step 1: Get RSA public key
        var checkReq = URLRequest(url: URL(string: "\(base)/ugreen/v1/verify/check")!)
        checkReq.httpMethod = "POST"
        checkReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        checkReq.httpBody = try JSONSerialization.data(withJSONObject: ["username": username])
        let (_, checkResp) = try await IntegrationHTTP.session.data(for: checkReq)
        guard let httpResp = checkResp as? HTTPURLResponse,
              let rsaB64 = httpResp.value(forHTTPHeaderField: "x-rsa-token"),
              let pemData = Data(base64Encoded: rsaB64),
              let pem = String(data: pemData, encoding: .utf8) else {
            throw UGreenAuthError.loginFailed
        }

        // Step 2: RSA-encrypt password with UGOS custom encoding
        let encrypted = try rsaPKCS1Encrypt(pem: pem, plaintext: Data(password.utf8))
        let encodedPw = ugreenEncode(encrypted.hexString)

        var loginReq = URLRequest(url: URL(string: "\(base)/ugreen/v1/verify/login")!)
        loginReq.httpMethod = "POST"
        loginReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let trustKey = "ugnas-trust-\(service.id.uuidString)"
        let storedTrust = KeychainHelper.load(account: trustKey)
        var loginBody: [String: Any] = [
            "username": username, "password": encodedPw,
            "keepalive": true, "otp": true, "is_simple": false
        ]
        if let trust = storedTrust, !trust.isEmpty {
            loginBody["trust_token"] = trust
            loginBody["trust_info"] = ["client_type": "web", "system": "iOS", "dev_name": "HSM"]
        }
        loginReq.httpBody = try JSONSerialization.data(withJSONObject: loginBody)
        let (loginData, _) = try await IntegrationHTTP.session.data(for: loginReq)
        guard let loginJSON = try JSONSerialization.jsonObject(with: loginData) as? [String: Any],
              let loginBodyResp = loginJSON["data"] as? [String: Any] else {
            throw UGreenAuthError.loginFailed
        }

        // If 2FA is disabled or trust token was accepted, login gives us the token directly
        if let token = loginBodyResp["token"] as? String, !token.isEmpty {
            return token
        }

        guard let tokenId = loginBodyResp["token_id"] as? String else {
            throw UGreenAuthError.loginFailed
        }

        // Step 3: 2FA - use the one-time code the user entered
        let otpCode = service.apiKey ?? ""
        guard !otpCode.isEmpty else { throw UGreenAuthError.totpSecretMissing }

        var codeReq = URLRequest(url: URL(string: "\(base)/ugreen/v1/verify/code/login")!)
        codeReq.httpMethod = "POST"
        codeReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        codeReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "code": otpCode, "type": 1, "token_id": tokenId,
            "trust_info": ["client_type": "web", "system": "iOS", "dev_name": "HSM"],
            "trust": true
        ])
        let (codeData, _) = try await IntegrationHTTP.session.data(for: codeReq)
        guard let codeJSON = try JSONSerialization.jsonObject(with: codeData) as? [String: Any],
              (codeJSON["code"] as? Int) == 200,
              let codeBody = codeJSON["data"] as? [String: Any],
              let token = codeBody["token"] as? String else {
            throw UGreenAuthError.totpFailed
        }
        // Store trust token so next login can skip 2FA
        if let trustToken = codeBody["trust_token"] as? String, !trustToken.isEmpty {
            KeychainHelper.save(trustToken, account: trustKey)
        }
        return token
    }

    // MARK: - RSA PKCS#1 encryption

    private func rsaPKCS1Encrypt(pem: String, plaintext: Data) throws -> Data {
        let stripped = pem
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix("-----") && !$0.isEmpty }
            .joined()
        guard let spki = Data(base64Encoded: stripped),
              let pkcs1 = extractPKCS1FromSPKI(spki) else {
            throw UGreenAuthError.rsaFailed
        }
        let attrs: [String: Any] = [
            kSecAttrKeyType  as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic
        ]
        var cfErr: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &cfErr) else {
            throw UGreenAuthError.rsaFailed
        }
        guard let encrypted = SecKeyCreateEncryptedData(secKey, .rsaEncryptionPKCS1, plaintext as CFData, &cfErr) else {
            throw UGreenAuthError.rsaFailed
        }
        return encrypted as Data
    }

    /// Strips the SPKI ASN.1 wrapper to get the raw PKCS#1 RSA public key bytes.
    private func extractPKCS1FromSPKI(_ spki: Data) -> Data? {
        let bytes = [UInt8](spki)
        var idx = 0
        func readLength() -> Int {
            guard idx < bytes.count else { return 0 }
            let first = bytes[idx]; idx += 1
            if first & 0x80 == 0 { return Int(first) }
            let n = Int(first & 0x7f)
            var len = 0
            for _ in 0..<n { guard idx < bytes.count else { break }; len = (len << 8) | Int(bytes[idx]); idx += 1 }
            return len
        }
        // Outer SEQUENCE
        guard idx < bytes.count, bytes[idx] == 0x30 else { return nil }; idx += 1; _ = readLength()
        // AlgorithmIdentifier SEQUENCE - read length and skip
        guard idx < bytes.count, bytes[idx] == 0x30 else { return nil }; idx += 1
        let algLen = readLength(); idx += algLen
        // BIT STRING
        guard idx < bytes.count, bytes[idx] == 0x03 else { return nil }; idx += 1; _ = readLength()
        // Unused bits indicator (always 0x00 for RSA)
        guard idx < bytes.count, bytes[idx] == 0x00 else { return nil }; idx += 1
        return Data(bytes[idx...])
    }

    // MARK: - UGOS custom hex-to-base64 encoding (h() from ugos_main.js)

    private func ugreenEncode(_ hex: String) -> String {
        let b64 = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
        var result = ""
        let chars = Array(hex)
        var pos = 0
        while pos + 3 <= chars.count {
            if let val = Int(String(chars[pos..<pos+3]), radix: 16) {
                result.append(b64[val >> 6])
                result.append(b64[val & 63])
            }
            pos += 3
        }
        let rem = chars.count - pos
        if rem == 1, let val = Int(String(chars[pos]), radix: 16) {
            result.append(b64[val << 2])
        } else if rem == 2, let val = Int(String(chars[pos..<pos+2]), radix: 16) {
            result.append(b64[val >> 2])
            result.append(b64[(val & 3) << 4])
        }
        while result.count % 4 != 0 { result.append("=") }
        return result
    }

    // MARK: - Formatters

    private func formatUptime(_ seconds: Int) -> String {
        let d = seconds / 86400, h = (seconds % 86400) / 3600
        if d > 0 { return "\(d)d \(h)h" }
        return "\(h)h \((seconds % 3600) / 60)m"
    }

    private func formatBytes(_ bytes: Int) -> String {
        let tb = Double(bytes) / 1_000_000_000_000
        if tb >= 1 { return String(format: "%.1f TB", tb) }
        let gb = Double(bytes) / 1_000_000_000
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", Double(bytes) / 1_000_000)
    }

    private func formatFirmwareVersion(_ v: Int) -> String {
        let s = String(format: "%09d", v)
        return "\(Int(s.prefix(1)) ?? 0).\(Int(s.dropFirst(1).prefix(2)) ?? 0).\(Int(s.dropFirst(3).prefix(2)) ?? 0).\(s.suffix(4))"
    }
}

private extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
