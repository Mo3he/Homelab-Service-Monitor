import SwiftUI

/// Buttons with the plain style react only where something is drawn: a tap between the name and the
/// arrow of a row did nothing. This style makes the whole area react, and a bit around it.
struct WholeAreaButtonStyle: ButtonStyle {
    var horizontal: CGFloat = 0
    var vertical: CGFloat = 0

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(TapArea(horizontal: horizontal, vertical: vertical))
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

extension ButtonStyle where Self == WholeAreaButtonStyle {
    /// A button that fills a list row, including the empty edge of the row.
    static var wholeRow: WholeAreaButtonStyle { .init(horizontal: 16, vertical: 14) }
    /// A small button, such as a single symbol. Fingers need more room than the symbol has.
    static var smallTarget: WholeAreaButtonStyle { .init(horizontal: 5, vertical: 12) }
}

struct TapArea: Shape {
    var horizontal: CGFloat = 16
    var vertical: CGFloat = 14
    func path(in rect: CGRect) -> Path { Path(rect.insetBy(dx: -horizontal, dy: -vertical)) }
}
