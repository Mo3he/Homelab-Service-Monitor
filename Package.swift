// swift-tools-version:5.9
// Only for `swift test`: checks the rules that need no screen. The app itself is built from
// HSM.xcodeproj / project.yml.
import PackageDescription

let package = Package(
    name: "HSMCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(name: "HSMCore", path: "HSM/Sources/Models",
                sources: ["Service.swift", "ServiceAddress.swift", "CheckRules.swift", "ServiceStatus.swift", "ServiceType.swift", "ServiceMetric.swift", "MetricColorRule.swift", "WhatsNew.swift",
                          "KumaMetrics.swift", "ServiceReadings.swift", "ServiceSync.swift", "MetricSummarySchedule.swift", "RatingRule.swift", "UptimeLog.swift"]),
        .testTarget(name: "HSMCoreTests", dependencies: ["HSMCore"], path: "Tests/HSMCoreTests")
    ]
)
