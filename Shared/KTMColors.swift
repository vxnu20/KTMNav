import SwiftUI

/// KTM orange, #FF6600 (same value as the AccentColor asset).
///
/// This replaces SwiftUI's built-in `.orange` (#FF9500) for the whole app and the
/// KTMNavWidgets extension, so code can keep writing `.orange`. Both declarations
/// are needed: SwiftUI resolves `.orange` through `Color` in some places
/// (`Color.orange`, `.tint(.orange)`) and through `ShapeStyle` in others
/// (`.foregroundStyle(.orange)`, `.stroke(.orange)`); declaring only one leaves
/// the other on Apple's orange.
private let ktmOrange = Color(red: 1.0, green: 0x66 / 255.0, blue: 0.0)

extension Color {
    static let orange = ktmOrange
}

extension ShapeStyle where Self == Color {
    static var orange: Color { ktmOrange }
}
