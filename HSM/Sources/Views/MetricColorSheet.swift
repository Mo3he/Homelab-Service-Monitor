import SwiftUI

/// Lets the user choose from where on a value is yellow, orange or red, or that it has no colour.
struct MetricColorSheet: View {
    private enum Mode { case automatic, limits, off }

    let metric: ServiceMetric
    /// Limits need a number.
    let hasNumber: Bool
    let serviceID: UUID
    @ObservedObject var vm: HomeViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var mode: Mode
    @State private var higherIsWorse: Bool
    @State private var texts: [MetricColorRule.Level: String]
    private let unit: String

    init(metric: ServiceMetric, hasNumber: Bool, serviceID: UUID, vm: HomeViewModel) {
        self.metric = metric
        self.hasNumber = hasNumber
        self.serviceID = serviceID
        self.vm = vm
        let rule = MetricColorRules.rule(serviceID, metric.label)
        let own = rule?.isOff == true ? nil : rule
        unit = own?.unit ?? MetricReading(metric.value)?.unit ?? ""
        _mode = State(initialValue: rule == nil ? .automatic : rule?.isOff == true ? .off : .limits)
        _higherIsWorse = State(initialValue: rule?.higherIsWorse ?? !metric.value.contains(" free"))
        var texts: [MetricColorRule.Level: String] = [:]
        for level in MetricColorRule.Level.allCases { texts[level] = rule?[level].map { formatThresholdValue($0) } ?? "" }
        _texts = State(initialValue: texts)
    }

    /// In many countries the number pad has a comma.
    private func number(_ level: MetricColorRule.Level) -> Double? {
        Double((texts[level] ?? "").replacingOccurrences(of: ",", with: "."))
    }

    private var limits: MetricColorRule {
        MetricColorRule(higherIsWorse: higherIsWorse, yellow: number(.yellow), orange: number(.orange), red: number(.red), unit: unit)
    }

    /// A text that is no number must not be dropped silently.
    private var isValid: Bool {
        mode != .limits || (!limits.isEmpty && MetricColorRule.Level.allCases.allSatisfy { (texts[$0] ?? "").isEmpty || number($0) != nil })
    }

    /// What Save stores. nil: the app chooses.
    private var rule: MetricColorRule? {
        switch mode {
        case .automatic: return nil
        case .limits:    return limits
        case .off:       return .off
        }
    }

    private var preview: Color { isValid ? metric.applying(rule).color : metric.color }

    private var modeText: String {
        switch mode {
        case .automatic: return "The app chooses the color."
        case .limits:    return ""
        case .off:       return "The value has no color and never counts as a problem, also not for an alert \u{201C}When flagged\u{201D}."
        }
    }

    private var reading: String {
        guard let reading = MetricReading(metric.value) else { return "" }
        return "The value now reads as \(formatThresholdValue(reading.number.rounded(toPlaces: 1)))\(suffix(reading.unit)). "
    }

    private func suffix(_ unit: String) -> String { unit.isEmpty || unit == "%" || unit.hasPrefix("°") ? unit : " " + unit }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Image(systemName: metric.icon).foregroundStyle(preview).frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(metric.title).font(.headline)
                            Text("Current: \(metric.value)").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    Picker("Colors", selection: $mode) {
                        Text("Automatic").tag(Mode.automatic)
                        if hasNumber || mode == .limits { Text("My limits").tag(Mode.limits) }
                        Text("Off").tag(Mode.off)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    if mode != .limits { Text(modeText) }
                }

                if mode == .limits {
                    Section {
                        Picker("Worse when", selection: $higherIsWorse) {
                            Text("Higher").tag(true)
                            Text("Lower").tag(false)
                        }
                        ForEach(MetricColorRule.Level.allCases, id: \.self) { level in
                            HStack {
                                Image(systemName: "circle.fill").foregroundStyle(level.color).accessibilityHidden(true)
                                Text("\(level.rawValue.capitalized) \(higherIsWorse ? "from" : "at or below")")
                                Spacer()
                                TextField("Never", text: Binding(get: { texts[level] ?? "" }, set: { texts[level] = $0 }))
                                    .keyboardType(.decimalPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(maxWidth: 120)
                                    .accessibilityLabel("\(level.rawValue.capitalized) limit")
                                if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
                            }
                        }
                    } header: {
                        Text("Limits")
                    } footer: {
                        Text(reading + "Leave a color empty if you do not want it. The value is green when no limit is reached. When one is, the value counts as a problem, also for an alert \u{201C}When flagged\u{201D}.")
                    }
                }
            }
            .navigationTitle("Colors")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        vm.setMetricColorRule(rule, serviceID: serviceID, label: metric.label)
                        dismiss()
                    }
                    .disabled(!isValid)
                }
            }
        }
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10, Double(places))
        return (self * factor).rounded() / factor
    }
}
