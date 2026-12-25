import SwiftUI

/// A small graph of recent values, oldest first.
struct SparklineView: View {
    let values: [Double]
    var height: CGFloat = 30
    var lineColor: Color = .accentColor

    var body: some View {
        if values.count >= 2 {
            GeometryReader { geo in
                let line = sparklinePath(values: values, in: geo.size)
                Path { area in
                    area.addPath(line)
                    area.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                    area.addLine(to: CGPoint(x: 0, y: geo.size.height))
                    area.closeSubpath()
                }
                .fill(LinearGradient(colors: [lineColor.opacity(0.25), .clear], startPoint: .top, endPoint: .bottom))
                line.stroke(lineColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            .frame(height: height)
            .accessibilityElement()
            .accessibilityLabel(accessibilityDescription)
        }
    }

    private var accessibilityDescription: String {
        guard let first = values.first, let last = values.last else { return "Trend" }
        let trend = last > first * 1.2 ? "increasing" : last < first * 0.8 ? "decreasing" : "stable"
        return "Trend, \(trend). Latest: \(last.formatted(.number.precision(.fractionLength(0...1))))"
    }

    private func sparklinePath(values: [Double], in size: CGSize) -> Path {
        let minVal = values.min() ?? 0
        let maxVal = values.max() ?? 1
        let range = max(maxVal - minVal, 1)

        return Path { path in
            for (index, value) in values.enumerated() {
                let x = size.width * CGFloat(index) / CGFloat(values.count - 1)
                let y = size.height * (1 - CGFloat((value - minVal) / range))
                if index == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
        }
    }
}
