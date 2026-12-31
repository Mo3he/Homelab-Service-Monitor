import SwiftUI

/// Lets the user choose from where on a value is yellow, orange or red.
struct MetricColorSheet: View {
    let metric: ServiceMetric
    let serviceID: UUID
    @ObservedObject var vm: HomeViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var isCustom: Bool
    @State private var higherIsWorse: Bool
    @State private var texts: [MetricColorRule.Level: String]
    private let unit: String

    init(metric: ServiceMetric, serviceID: UUID, vm: HomeViewModel) {
        self.metric = metric
        self.serviceID = serviceID
        self.vm = vm
        let rule = MetricColorRules.rule(serviceID, metric.label)
        unit = rule?.unit ?? MetricReading(metric.value)?.unit ?? ""
        _isCustom = State(initialValue: rule != nil)
        _higherIsWorse = State(initialValue: rule?.higherIsWorse ?? !metric.value.contains(" free"))
        var texts: [MetricColorRule.Level: String] = [:]
        for level in MetricColorRule.Level.allCases { texts[level] = rule?[level].map { formatThresholdValue($0) } ?? "" }
        _texts = State(initialValue: texts)
    }

    /// In many countries the number pad has a comma.
    private func number(_ level: MetricColorRule.Level) -> Double? {
        Double((texts[level] ?? "").replacingOccurrences(of: ",", with: "."))
    }

    private var rule: MetricColorRule {
        MetricColorRule(higherIsWorse: higherIsWorse, yellow: number(.yellow), orange: number(.orange), red: number(.red), unit: unit)
    }

    /// A text that is no number must not be dropped silently.
    private var isValid: Bool {
        !isCustom || (!rule.isEmpty && MetricColorRule.Level.allCases.allSatisfy { (texts[$0] ?? "").isEmpty || number($0) != nil })
    }

    private var preview: Color { isCustom && isValid ? metric.applying(rule).color : metric.color }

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
                    Picker("Colors", selection: $isCustom) {
                        Text("Automatic").tag(false)
                        Text("My limits").tag(true)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    if !isCustom { Text("The app chooses the color.") }
                }

                if isCustom {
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
                        vm.setMetricColorRule(isCustom ? rule : nil, serviceID: serviceID, label: metric.label)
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
